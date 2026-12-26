import Foundation
import SignaCore

/// Keep the old task description readable across upgrades. New tasks use only an opaque ID.
struct SourceDownloadContext: Sendable {
    let key: String
    let name: String
    let bundleIdentifier: String
    let hostname: String
    let sourceURL: URL
    let version: String

    init(entry: SourceAppEntry, version: String) {
        key = Self.key(for: entry, version: version)
        name = entry.name
        bundleIdentifier = entry.bundleIdentifier
        hostname = entry.sourceHostname
        sourceURL = entry.sourceURL
        self.version = version
    }

    init(origin: DownloadOrigin, source: SubscribedSource) {
        key = "\(source.feedURL.absoluteString)::\(origin.bundleIdentifier)::\(origin.version)"
        name = origin.name
        bundleIdentifier = origin.bundleIdentifier
        hostname = source.hostname
        sourceURL = source.feedURL
        version = origin.version
    }

    static func key(for entry: SourceAppEntry, version: String) -> String {
        "\(entry.sourceURL.absoluteString)::\(entry.bundleIdentifier)::\(version)"
    }

    var taskDescription: String { "\(hostname)::\(bundleIdentifier)::\(version)" }

    var initialState: SourceDownloadState {
        SourceDownloadState(key: key, bundleIdentifier: bundleIdentifier, version: version, sourceHostname: hostname)
    }

    /// Called only for a task not created in this process. Never guess between two
    /// channels sharing an IPA or attach a new feed version to an older download.
    static func restore(description: String, originalURL: URL, sources: [SubscribedSource]) -> Self? {
        var result: Self?
        for source in sources {
            guard description.hasPrefix("\(source.hostname)::"), let feed = source.feed else { continue }
            let remainder = description.dropFirst(source.hostname.count + 2)
            guard let separator = remainder.range(of: "::") else { continue }
            let bundleID = remainder[..<separator.lowerBound]
            let version = remainder[separator.upperBound...]
            guard !bundleID.isEmpty, !version.isEmpty else { continue }
            for entry in feed.apps where entry.bundleIdentifier == bundleID && entry.sourceURL == source.feedURL {
                guard (entry.version == version && entry.downloadURL == originalURL)
                        || entry.versions.contains(where: { $0.version == version && $0.downloadURL == originalURL })
                else { continue }
                if let result, result.sourceURL != source.feedURL { return nil }
                result = Self(entry: entry, version: String(version))
                break
            }
        }
        return result
    }
}

struct DirectIPAContext: Sendable {
    let id: UUID
    let name: String
    let hostname: String
}

enum IPADownloadContext: Sendable {
    case source(SourceDownloadContext)
    case direct(DirectIPAContext)

    // The existing Apps import card represents one user-initiated import at a time.
    static let directKey = "signa:direct-import"
    var key: String {
        switch self {
        case .source(let source): source.key
        case .direct: Self.directKey
        }
    }
    var source: SourceDownloadContext? {
        if case .source(let source) = self { return source }
        return nil
    }
    var direct: DirectIPAContext? {
        if case .direct(let direct) = self { return direct }
        return nil
    }
}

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

/// Per-task data is confined to the session's serial delegate queue. Only staged file
/// ownership crosses queues. A launch scan and a terminal callback must not import twice.
private final class DownloadDelegateState: @unchecked Sendable {
    private var outcomes: [Int: Result<PendingIPADownload, Error>] = [:]
    private var lastProgressEmit: [Int: ContinuousClock.Instant] = [:]
    private let stagingRoot: URL?
    private let lock = NSLock()
    private var pendingFiles = Set<UUID>()

    init(stagingRoot: URL?) { self.stagingRoot = stagingRoot }

    var hasPendingFiles: Bool {
        lock.withLock { !pendingFiles.isEmpty }
    }

    func directory(create: Bool = false) throws -> URL {
        let fm = FileManager.default
        let dir = try stagingRoot ?? fm.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: create
        ).appendingPathComponent("Signa/Downloads", isDirectory: true)
        if create { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        guard ManagedIPAStorage.isDirectory(dir) else { throw CocoaError(.fileReadNoSuchFile) }
        return dir
    }

    func shouldEmitProgress(id: Int, bytesWritten: Int64, totalExpected: Int64) -> Bool {
        let now = ContinuousClock.now
        if !(totalExpected > 0 && bytesWritten >= totalExpected),
           let previous = lastProgressEmit[id], now - previous < .milliseconds(80) {
            return false
        }
        lastProgressEmit[id] = now
        return true
    }

    func block(id: Int, url: String) {
        outcomes[id] = .failure(SourceParserError.insecureSchemeBlocked(url))
    }

    func stage(task: URLSessionDownloadTask, location: URL) {
        let id = task.taskIdentifier
        guard outcomes[id] == nil else { return }
        outcomes[id] = Result {
            if let http = task.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw SignaNetworkError.httpStatus(http.statusCode)
            }
            if let finalURL = task.response?.url, finalURL.scheme?.lowercased() != "https" {
                throw SourceParserError.insecureSchemeBlocked(finalURL.absoluteString)
            }
            // URLSession removes location when this callback returns. Claim the file synchronously.
            return try lock.withLock {
                let dir = try directory(create: true)
                let pending = try PendingIPADownload.registered(in: dir, for: task) ?? PendingIPADownload(in: dir)
                guard !pending.preparedForPublication, !pendingFiles.contains(pending.id) else {
                    throw CocoaError(.fileWriteFileExists)
                }
                try pending.stageTemporaryFile(at: location)
                pendingFiles.insert(pending.id)
                return pending
            }
        }
    }

    /// didCompleteWithError is the single terminal event, including after a successful stage.
    func finish(task: URLSessionDownloadTask, error: Error?) -> Result<PendingIPADownload, Error>? {
        let id = task.taskIdentifier
        lastProgressEmit.removeValue(forKey: id)
        let result = outcomes.removeValue(forKey: id)
        if case .success(let pending) = result {
            if let error {
                pending.discard()
                release(pending)
                return .failure(error)
            }
            return result
        }
        let failure = result ?? .failure(error ?? URLError(.cannotCreateFile))
        let token = PendingIPADownload.identifier(task.taskDescription)
            ?? (try? PendingIPADownload.registered(in: directory(), for: task))?.id
        guard let token else { return failure }
        // A task may deliver didComplete in a different process than didFinishDownloading.
        // Resolve the claim and check for an earlier acknowledgement in one critical section.
        return lock.withLock {
            guard !pendingFiles.contains(token) else { return nil }
            do {
                guard let pending = try PendingIPADownload.registered(in: directory(), for: task),
                      !pending.preparedForPublication else { return nil }
                guard result == nil, error == nil, FileManager.default.fileExists(atPath: pending.stagedURL.path) else {
                    if error != nil { _ = unlink(pending.stagedURL.path) }
                    return failure
                }
                pendingFiles.insert(token)
                return .success(pending)
            } catch let e as POSIXError where e.code == .ENOENT {
                return nil
            } catch {
                return failure
            }
        }
    }

    func claim(_ pending: PendingIPADownload) -> Bool {
        lock.withLock {
            guard !pendingFiles.contains(pending.id),
                  FileManager.default.fileExists(atPath: pending.stagedURL.path)
                    || (pending.preparedForPublication && FileManager.default.fileExists(atPath: pending.ticketURL.path))
            else { return false }
            pendingFiles.insert(pending.id)
            return true
        }
    }

    func release(_ pending: PendingIPADownload) {
        _ = lock.withLock { pendingFiles.remove(pending.id) }
    }

    func retireIfIdle(_ pending: PendingIPADownload) {
        lock.withLock {
            guard !pendingFiles.contains(pending.id) else { return }
            pending.retireIfEmpty()
        }
    }

    func discard(_ task: URLSessionDownloadTask) {
        lock.withLock {
            guard let ticket = try? PendingIPADownload.registered(in: directory(), for: task),
                  !ticket.preparedForPublication else { return }
            ticket.discard()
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
