import Foundation
import SignaCore

/// All task registrations, app callbacks and system completion handlers are MainActor-only.
/// Delegate methods run on URLSession's private serial queue and enqueue terminal events in order.
@MainActor
final class BackgroundIPADownloadManager: NSObject {
    static let shared = BackgroundIPADownloadManager()
    static let identifier = "\(Bundle.main.bundleIdentifier ?? "com.signa.app").ipa-downloads"

    private enum Registration {
        case active(IPADownloadContext?)
        case cancelled
    }
    // Tapping a source while the system task list is in flight should adopt its
    // existing transfer, not start over and cancel the partially downloaded one.
    private enum SourceStart {
        case requested(SourceDownloadContext, URL)
        case cancelled
    }
    private var startsDuringLookup: [String: SourceStart]?
    private var registrations: [Int: Registration] = [:]
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var directHandoff: Task<Void, Never>?
    private var completionHandler: (() -> Void)?
    private var finishedEvents = false
    // Non-nil only during the one launch-time URLSession snapshot. Delegate callbacks
    // may overtake the snapshot, including a task's terminal event.
    private var endedDuringReconnect: Set<Int>?
    private nonisolated let state: DownloadDelegateState
    private var backgroundSession: URLSession?

    var onRestore: ((String, URL) -> SourceDownloadContext?)?
    var onRestoreOrigin: ((DownloadOrigin) -> SourceDownloadContext?)?
    var onRecover: ((PendingIPADownload) async -> Void)?
    var onProgress: ((IPADownloadContext, Int64, Int64) -> Void)?
    var onComplete: ((IPADownloadContext?, PendingIPADownload) async -> Void)?
    var onFailure: ((IPADownloadContext?, Error) -> Void)?
    var onFinishEvents: ((@escaping () -> Void) -> Void)?

    init(stagingRoot: URL? = nil) {
        state = DownloadDelegateState(stagingRoot: stagingRoot)
        super.init()
    }

    /// Reconnect only once the app has installed its callbacks, including on a background launch.
    func activate() {
        guard backgroundSession == nil else { return }
        let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.waitsForConnectivity = true
        config.httpMaximumConnectionsPerHost = 4
        attach(URLSession(configuration: config, delegate: self, delegateQueue: nil))
    }

    @discardableResult
    func attach(_ session: URLSession) -> Task<Void, Never> {
        precondition(backgroundSession == nil)
        backgroundSession = session
        return reconnect { await session.allTasks }
    }

    @discardableResult
    func reconnect(_ fetch: @escaping @MainActor () async -> [URLSessionTask]) -> Task<Void, Never> {
        precondition(endedDuringReconnect == nil)
        endedDuringReconnect = []
        startsDuringLookup = [:]
        return Task { @MainActor in
            let snapshot = await fetch()
            var live = Set<UUID>()
            for case let task as URLSessionDownloadTask in snapshot {
                let id = task.taskIdentifier
                if task.state == .running || task.state == .suspended,
                   endedDuringReconnect?.contains(id) == false, registrations[id] == nil,
                   case .active(let context?) = registration(for: task) {
                    onProgress?(context, task.countOfBytesReceived, task.countOfBytesExpectedToReceive)
                }
                if task.state != .completed, let token = PendingIPADownload.identifier(task.taskDescription) {
                    live.insert(token)
                }
            }
            // Only unmatched user requests can start new transfers. Do not wait
            // for potentially expensive inspection of unrelated staged files.
            let waiting = startsDuringLookup ?? [:]
            startsDuringLookup = nil
            for case .requested(let source, let url) in waiting.values {
                do {
                    _ = try startDownload(context: .source(source), from: url)
                } catch {
                    onFailure?(.source(source), error)
                }
            }
            // Recover interrupted local hand-offs one at a time, without restarting HTTP requests.
            if let onRecover, let directory = try? state.directory() {
                let pendingFiles = await PendingIPADownload.scan(in: directory, excluding: live) { [state] ticket in
                    state.retireIfIdle(ticket)
                }
                for pending in pendingFiles {
                    guard state.claim(pending) else { continue }
                    await onRecover(pending)
                    state.release(pending)
                }
            }
            endedDuringReconnect = nil
            finishEventsIfReady()
        }
    }

    func registerBackgroundCompletionHandler(identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == Self.identifier else { completionHandler(); return }
        if let previous = self.completionHandler {
            self.completionHandler = { previous(); completionHandler() }
        } else {
            self.completionHandler = completionHandler
        }
        finishEventsIfReady()
    }

    private func finishEventsIfReady() {
        guard finishedEvents, let completionHandler, endedDuringReconnect == nil, !state.hasPendingFiles else { return }
        finishedEvents = false
        self.completionHandler = nil
        if let onFinishEvents {
            onFinishEvents(completionHandler)
        } else {
            completionHandler()
        }
    }

    func startDownload(context: IPADownloadContext, from url: URL) throws -> Bool {
        guard tasks[context.key] == nil else { return false }
        let verified = try UniversalSourceParser.validateHTTPSURL(url.absoluteString)
        guard let backgroundSession else { throw URLError(.backgroundSessionWasDisconnected) }
        if let source = context.source, startsDuringLookup != nil {
            if case .requested? = startsDuringLookup?[source.key] { return false }
            startsDuringLookup?[source.key] = .requested(source, verified)
            return true
        }
        var request = URLRequest(url: verified)
        request.timeoutInterval = context.direct == nil ? 300 : 180
        if context.direct != nil { request.httpShouldHandleCookies = false }
        let task = backgroundSession.downloadTask(with: request)
        do {
            try register(task, context: context)
        } catch {
            registrations[task.taskIdentifier] = .cancelled
            task.cancel()
            throw error
        }
        task.resume()
        return true
    }

    /// The request is still suspended. Failure to journal must not start an untracked transfer.
    func register(_ task: URLSessionDownloadTask, context: IPADownloadContext) throws {
        let ticket = PendingIPADownload(
            in: try state.directory(create: true), context: context.source, request: task.originalRequest?.url,
            direct: context.direct, sessionTaskID: task.taskIdentifier
        )
        try ticket.save()
        task.taskDescription = ticket.taskDescription
        registrations[task.taskIdentifier] = .active(context)
        tasks[context.key] = task
    }

    func cancelDownload(key: String) {
        if case .requested? = startsDuringLookup?[key] { startsDuringLookup?[key] = .cancelled }
        guard let task = tasks.removeValue(forKey: key) else { return }
        if key == IPADownloadContext.directKey, let handoff = directHandoff {
            directHandoff = nil
            handoff.cancel()
            return
        }
        state.discard(task)
        if registrations[task.taskIdentifier] != nil {
            registrations[task.taskIdentifier] = .cancelled
            task.cancel()
        }
    }

    private func canAdopt(_ key: String) -> Bool {
        if case .cancelled? = startsDuringLookup?[key] { return false }
        startsDuringLookup?.removeValue(forKey: key)
        return tasks[key] == nil
    }

    private func registration(for task: URLSessionDownloadTask) -> Registration {
        let id = task.taskIdentifier
        if let known = registrations[id] { return known }
        // The startup snapshot and the first delegate callback may arrive in either order.
        var context: IPADownloadContext?
        if let transfer = try? PendingIPADownload.registered(in: state.directory(), for: task) {
            if let direct = transfer.directContext(for: task) {
                context = .direct(direct)
            } else if let origin = transfer.origin, let source = onRestoreOrigin?(origin) {
                context = .source(source)
            }
        } else if let description = task.taskDescription, let url = task.originalRequest?.url {
            context = onRestore?(description, url).map(IPADownloadContext.source)
        }
        if let context {
            guard canAdopt(context.key) else {
                registrations[id] = .cancelled
                state.discard(task)
                task.cancel()
                return .cancelled
            }
            tasks[context.key] = task
        }
        registrations[id] = .active(context)
        return .active(context)
    }

    private func receive(_ task: URLSessionDownloadTask, result: Result<PendingIPADownload, Error>?) {
        endedDuringReconnect?.insert(task.taskIdentifier)
        // Recovery or a prior callback already owns this file. Never manufacture
        // a second registration or let a late callback touch a replacement task.
        guard let result else {
            if case .active(let context?) = registrations.removeValue(forKey: task.taskIdentifier),
               tasks[context.key]?.taskIdentifier == task.taskIdentifier {
                tasks.removeValue(forKey: context.key)
                onFailure?(context, URLError(.cancelled))
            }
            finishEventsIfReady()
            return
        }
        let registration = registration(for: task)
        registrations.removeValue(forKey: task.taskIdentifier)
        guard case .active(let context) = registration else {
            if case .success(let pending) = result {
                pending.discard()
                state.release(pending)
            }
            finishEventsIfReady()
            return
        }
        switch result {
        case .failure(let error):
            state.discard(task)
            if let context { tasks.removeValue(forKey: context.key) }
            onFailure?(context, error)
        case .success(let pending):
            let handoff = Task { @MainActor in
                defer {
                    if let context, tasks[context.key]?.taskIdentifier == task.taskIdentifier {
                        tasks.removeValue(forKey: context.key)
                        if context.direct != nil { directHandoff = nil }
                    }
                    state.release(pending)
                    finishEventsIfReady()
                }
                if let context, tasks[context.key]?.taskIdentifier != task.taskIdentifier {
                    pending.discard()
                    return
                }
                await onComplete?(context, pending)
            }
            if context?.direct != nil { directHandoff = handoff }
        }
    }
}

extension BackgroundIPADownloadManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard request.url?.scheme?.lowercased() == "https" else {
            state.block(id: task.taskIdentifier, url: request.url?.absoluteString ?? "http")
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard state.shouldEmitProgress(
            id: downloadTask.taskIdentifier, bytesWritten: totalBytesWritten, totalExpected: totalBytesExpectedToWrite
        ) else { return }
        DispatchQueue.main.async {
            guard case .active(let context?) = self.registration(for: downloadTask) else { return }
            self.onProgress?(context, totalBytesWritten, totalBytesExpectedToWrite)
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        state.stage(task: downloadTask, location: location)
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let download = task as? URLSessionDownloadTask else { return }
        let result = state.finish(task: download, error: error)
        DispatchQueue.main.async { self.receive(download, result: result) }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            self.finishedEvents = true
            self.finishEventsIfReady()
        }
    }
}
