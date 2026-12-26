import Foundation
import SignaCore

/// Preserve the original lightweight task description across upgrades. Only the in-process
/// key includes the feed endpoint; a private feed URL never goes into taskDescription.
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

/// All task registrations, app callbacks and system completion handlers are MainActor-only.
/// Delegate methods run on URLSession's private serial queue and enqueue terminal events in order.
@MainActor
final class BackgroundIPADownloadManager: NSObject {
    static let shared = BackgroundIPADownloadManager()
    static let identifier = "\(Bundle.main.bundleIdentifier ?? "com.signa.app").ipa-downloads"

    private enum Registration {
        case active(SourceDownloadContext?)
        case cancelled
    }
    private var registrations: [Int: Registration] = [:]
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var completionHandler: (() -> Void)?
    private var finishedEvents = false
    // Non-nil only during the one launch-time URLSession snapshot. Delegate callbacks
    // may overtake the snapshot, including a task's terminal event.
    private var endedDuringReconnect: Set<Int>?
    private nonisolated let state: DownloadDelegateState
    private var backgroundSession: URLSession?

    var onRestore: ((String, URL) -> SourceDownloadContext?)?
    var onProgress: ((SourceDownloadContext, Int64, Int64) -> Void)?
    var onComplete: ((SourceDownloadContext?, URL) async -> Void)?
    var onFailure: ((SourceDownloadContext?, Error) -> Void)?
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
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        backgroundSession = session
        reconnect { await session.allTasks }
    }

    @discardableResult
    func reconnect(_ fetch: @escaping @MainActor () async -> [URLSessionTask]) -> Task<Void, Never> {
        precondition(endedDuringReconnect == nil)
        endedDuringReconnect = []
        return Task { @MainActor in
            let snapshot = await fetch()
            for case let task as URLSessionDownloadTask in snapshot {
                let id = task.taskIdentifier
                guard task.state == .running || task.state == .suspended,
                      endedDuringReconnect?.contains(id) == false, registrations[id] == nil,
                      case .active(let context?) = registration(for: task) else { continue }
                onProgress?(context, task.countOfBytesReceived, task.countOfBytesExpectedToReceive)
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

    func startDownload(context: SourceDownloadContext, from url: URL) throws -> Bool {
        guard tasks[context.key] == nil else { return false }
        let verified = try UniversalSourceParser.validateHTTPSURL(url.absoluteString)
        guard let backgroundSession else { throw URLError(.backgroundSessionWasDisconnected) }
        var request = URLRequest(url: verified)
        request.timeoutInterval = 300
        let task = backgroundSession.downloadTask(with: request)
        task.taskDescription = context.taskDescription
        registrations[task.taskIdentifier] = .active(context)
        tasks[context.key] = task
        task.resume()
        return true
    }

    func cancelDownload(key: String) {
        guard let task = tasks.removeValue(forKey: key) else { return }
        if registrations[task.taskIdentifier] != nil {
            registrations[task.taskIdentifier] = .cancelled
            task.cancel()
        }
    }

    private func registration(for task: URLSessionDownloadTask) -> Registration {
        let id = task.taskIdentifier
        if let known = registrations[id] { return known }
        // The startup snapshot and the first delegate callback may arrive in either order.
        var context: SourceDownloadContext?
        if let description = task.taskDescription, let url = task.originalRequest?.url {
            context = onRestore?(description, url)
        }
        if let context {
            guard tasks[context.key] == nil else {
                registrations[id] = .cancelled
                task.cancel()
                return .cancelled
            }
            tasks[context.key] = task
        }
        registrations[id] = .active(context)
        return .active(context)
    }

    private func receive(_ task: URLSessionDownloadTask, result: Result<URL, Error>) {
        endedDuringReconnect?.insert(task.taskIdentifier)
        let registration = registration(for: task)
        registrations.removeValue(forKey: task.taskIdentifier)
        guard case .active(let context) = registration else {
            if case .success(let url) = result { state.releaseFile(url) }
            finishEventsIfReady()
            return
        }
        switch result {
        case .failure(let error):
            if let context { tasks.removeValue(forKey: context.key) }
            onFailure?(context, error)
        case .success(let url):
            Task { @MainActor in
                defer {
                    if let context, tasks[context.key]?.taskIdentifier == task.taskIdentifier {
                        tasks.removeValue(forKey: context.key)
                    }
                    state.releaseFile(url)
                    finishEventsIfReady()
                }
                if let context, tasks[context.key]?.taskIdentifier != task.taskIdentifier { return }
                await onComplete?(context, url)
            }
        }
    }

    func clearStagingIfIdle() {
        state.clearStagingIfIdle()
    }

    nonisolated static func stagingDirectory() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let dir = base.appendingPathComponent("Signa/Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

/// Per-task data is confined to the session's serial delegate queue. Only staged file
/// ownership crosses queues; cache clearing must never race a move or an import.
private final class DownloadDelegateState: @unchecked Sendable {
    private var outcomes: [Int: Result<URL, Error>] = [:]
    private var lastProgressEmit: [Int: ContinuousClock.Instant] = [:]
    private let stagingRoot: URL?
    private let lock = NSLock()
    private var pendingFiles = 0

    init(stagingRoot: URL?) { self.stagingRoot = stagingRoot }

    var hasPendingFiles: Bool {
        lock.withLock { pendingFiles != 0 }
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
                let dir = try stagingRoot ?? BackgroundIPADownloadManager.stagingDirectory()
                let destination = dir.appendingPathComponent("\(UUID().uuidString).ipa")
                try FileManager.default.moveItem(at: location, to: destination)
                pendingFiles += 1
                return destination
            }
        }
    }

    /// didCompleteWithError is the single terminal event, including after a successful stage.
    func finish(id: Int, error: Error?) -> Result<URL, Error> {
        lastProgressEmit.removeValue(forKey: id)
        guard let result = outcomes.removeValue(forKey: id) else {
            return .failure(error ?? URLError(.cannotCreateFile))
        }
        if let error, case .success(let url) = result {
            releaseFile(url)
            return .failure(error)
        }
        return result
    }

    func releaseFile(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        lock.withLock { pendingFiles -= 1 }
    }

    func clearStagingIfIdle() {
        guard lock.try() else { return }
        defer { lock.unlock() }
        guard pendingFiles == 0, let dir = try? stagingRoot ?? BackgroundIPADownloadManager.stagingDirectory() else { return }
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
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
        let result = state.finish(id: task.taskIdentifier, error: error)
        DispatchQueue.main.async { self.receive(download, result: result) }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            self.finishedEvents = true
            self.finishEventsIfReady()
        }
    }
}
