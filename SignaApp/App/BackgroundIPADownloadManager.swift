import Foundation
import SignaCore

/// Shared HTTPS-only redirect guard enforcing zero plaintext HTTP downgrade across feeds, images, and IPA downloads.
final class SignaHTTPSOnlyRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var _blockedURL: String?

    var blockedInsecureRedirectURL: String? {
        lock.lock()
        defer { lock.unlock() }
        return _blockedURL
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard request.url?.scheme?.lowercased() == "https" else {
            lock.lock()
            _blockedURL = request.url?.absoluteString ?? "http"
            lock.unlock()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

/// Background-capable HTTPS-only IPA download manager with live progress and safe staging.
/// Files are moved out of iOS's ephemeral `location` synchronously inside `didFinishDownloadingTo`
/// before returning so downloads survive app suspension and backgrounding cleanly.
@MainActor
final class BackgroundIPADownloadManager: NSObject {
    static let shared = BackgroundIPADownloadManager()

    private let state = DownloadDelegateState()
    private var completionHandlers: [String: () -> Void] = [:]
    private var backgroundSession: URLSession!

    var onProgress: ((_ key: String, _ bytesWritten: Int64, _ totalBytesExpected: Int64) -> Void)? {
        get { state.getProgressHandler() }
        set { state.setProgressHandler(newValue) }
    }

    var onComplete: ((_ key: String, _ localFileURL: URL) -> Void)? {
        get { state.getCompleteHandler() }
        set { state.setCompleteHandler(newValue) }
    }

    var onFailure: ((_ key: String, _ error: Error) -> Void)? {
        get { state.getFailureHandler() }
        set { state.setFailureHandler(newValue) }
    }

    private override init() {
        super.init()
        let baseID = Bundle.main.bundleIdentifier ?? "com.signa.app"
        let config = URLSessionConfiguration.background(withIdentifier: "\(baseID).ipa-downloads")
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.waitsForConnectivity = true
        config.httpMaximumConnectionsPerHost = 4
        self.backgroundSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func registerBackgroundCompletionHandler(identifier: String, completionHandler: @escaping () -> Void) {
        completionHandlers[identifier] = completionHandler
    }

    fileprivate func flushCompletionHandler(for identifier: String) {
        if let handler = completionHandlers.removeValue(forKey: identifier) {
            handler()
        }
    }

    func startDownload(key: String, from url: URL) throws {
        let verified = try UniversalSourceParser.validateHTTPSURL(url.absoluteString)
        if state.hasTask(for: key) {
            return
        }
        var request = URLRequest(url: verified)
        request.timeoutInterval = 300
        let task = backgroundSession.downloadTask(with: request)
        task.taskDescription = key
        state.register(task: task, key: key)
        task.resume()
    }

    func cancelDownload(key: String) {
        guard let task = state.removeTask(for: key) else { return }
        task.cancel()
    }

    nonisolated static func stagingDirectory() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = base.appendingPathComponent("Signa/Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

private final class DownloadDelegateState: @unchecked Sendable {
    private let lock = NSLock()
    private var taskIDToKey: [Int: String] = [:]
    private var keyToTask: [String: URLSessionDownloadTask] = [:]
    private var blockedRedirects: [Int: String] = [:]
    private var completedTaskIDs: Set<Int> = []
    private var lastProgressEmit: [String: ContinuousClock.Instant] = [:]
    private var progressHandler: (@MainActor (_ key: String, _ bytesWritten: Int64, _ totalBytesExpected: Int64) -> Void)?
    private var completeHandler: (@MainActor (_ key: String, _ localFileURL: URL) -> Void)?
    private var failureHandler: (@MainActor (_ key: String, _ error: Error) -> Void)?

    func setProgressHandler(_ handler: (@MainActor (String, Int64, Int64) -> Void)?) {
        lock.lock()
        progressHandler = handler
        lock.unlock()
    }

    func getProgressHandler() -> (@MainActor (String, Int64, Int64) -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        return progressHandler
    }

    func setCompleteHandler(_ handler: (@MainActor (String, URL) -> Void)?) {
        lock.lock()
        completeHandler = handler
        lock.unlock()
    }

    func getCompleteHandler() -> (@MainActor (String, URL) -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        return completeHandler
    }

    func setFailureHandler(_ handler: (@MainActor (String, Error) -> Void)?) {
        lock.lock()
        failureHandler = handler
        lock.unlock()
    }

    func getFailureHandler() -> (@MainActor (String, Error) -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        return failureHandler
    }

    func hasTask(for key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return keyToTask[key] != nil
    }

    func register(task: URLSessionDownloadTask, key: String) {
        lock.lock()
        taskIDToKey[task.taskIdentifier] = key
        keyToTask[key] = task
        lock.unlock()
    }

    func removeTask(for key: String) -> URLSessionDownloadTask? {
        lock.lock()
        defer { lock.unlock() }
        lastProgressEmit.removeValue(forKey: key)
        guard let task = keyToTask.removeValue(forKey: key) else { return nil }
        taskIDToKey.removeValue(forKey: task.taskIdentifier)
        blockedRedirects.removeValue(forKey: task.taskIdentifier)
        completedTaskIDs.insert(task.taskIdentifier)
        return task
    }

    func shouldEmitProgress(for key: String, bytesWritten: Int64, totalExpected: Int64) -> Bool {
        let now = ContinuousClock.now
        lock.lock()
        defer { lock.unlock() }
        if totalExpected > 0 && bytesWritten >= totalExpected {
            lastProgressEmit[key] = now
            return true
        }
        guard let previous = lastProgressEmit[key] else {
            lastProgressEmit[key] = now
            return true
        }
        if now - previous >= .milliseconds(80) {
            lastProgressEmit[key] = now
            return true
        }
        return false
    }

    func key(for task: URLSessionTask) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return taskIDToKey[task.taskIdentifier] ?? task.taskDescription
    }

    func recordBlockedRedirect(taskID: Int, url: String) {
        lock.lock()
        blockedRedirects[taskID] = url
        lock.unlock()
    }

    func consumeBlockedRedirect(taskID: Int) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return blockedRedirects.removeValue(forKey: taskID)
    }

    func markHandledAndDetach(task: URLSessionTask) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if completedTaskIDs.contains(task.taskIdentifier) {
            return nil
        }
        completedTaskIDs.insert(task.taskIdentifier)
        let key = taskIDToKey.removeValue(forKey: task.taskIdentifier) ?? task.taskDescription
        if let key {
            keyToTask.removeValue(forKey: key)
            lastProgressEmit.removeValue(forKey: key)
        }
        return key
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
            state.recordBlockedRedirect(taskID: task.taskIdentifier, url: request.url?.absoluteString ?? "http")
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
        guard let key = state.key(for: downloadTask),
              let handler = state.getProgressHandler(),
              state.shouldEmitProgress(for: key, bytesWritten: totalBytesWritten, totalExpected: totalBytesExpectedToWrite) else {
            return
        }
        Task { @MainActor in
            handler(key, totalBytesWritten, totalBytesExpectedToWrite)
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let key = state.markHandledAndDetach(task: downloadTask) else {
            return
        }
        if let blocked = state.consumeBlockedRedirect(taskID: downloadTask.taskIdentifier) {
            if let failure = state.getFailureHandler() {
                Task { @MainActor in failure(key, SourceParserError.insecureSchemeBlocked(blocked)) }
            }
            return
        }
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let code = http.statusCode
            if let failure = state.getFailureHandler() {
                Task { @MainActor in failure(key, SignaNetworkError.httpStatus(code)) }
            }
            return
        }
        if let finalURL = downloadTask.response?.url, finalURL.scheme?.lowercased() != "https" {
            let raw = finalURL.absoluteString
            if let failure = state.getFailureHandler() {
                Task { @MainActor in failure(key, SourceParserError.insecureSchemeBlocked(raw)) }
            }
            return
        }

        do {
            let dir = try Self.stagingDirectory()
            let destURL = dir.appendingPathComponent("\(UUID().uuidString).ipa")
            try FileManager.default.moveItem(at: location, to: destURL)
            if let complete = state.getCompleteHandler() {
                Task { @MainActor in complete(key, destURL) }
            }
        } catch {
            if let failure = state.getFailureHandler() {
                Task { @MainActor in failure(key, error) }
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let key = state.markHandledAndDetach(task: task) else {
            return
        }
        if let blocked = state.consumeBlockedRedirect(taskID: task.taskIdentifier) {
            if let failure = state.getFailureHandler() {
                Task { @MainActor in failure(key, SourceParserError.insecureSchemeBlocked(blocked)) }
            }
            return
        }
        if let error {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                return
            }
            if let failure = state.getFailureHandler() {
                Task { @MainActor in failure(key, error) }
            }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        guard let identifier = session.configuration.identifier else { return }
        Task { @MainActor in
            BackgroundIPADownloadManager.shared.flushCompletionHandler(for: identifier)
        }
    }
}
