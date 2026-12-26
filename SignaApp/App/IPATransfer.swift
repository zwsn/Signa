import Foundation
import SignaCore

/// Stateless file and network operations; the importing task owns cancellation and cleanup.
enum IPATransfer {
    static func ipaFilename(_ raw: String) -> String {
        let cleaned = raw.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        let trimmed = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !trimmed.isEmpty else { return "app.ipa" }
        let name = trimmed.lowercased().hasSuffix(".ipa") ? trimmed : "\(trimmed).ipa"
        return name.utf8.count <= 255 ? name : "app.ipa"
    }

    // Nonisolated async work runs off the main actor in the importing task itself,
    // so the existing chunk-level cancellation check observes the caller's flag.
    static func inspectLocalIPA(at url: URL) async throws -> InspectedIPAMetadata {
        try Task.checkCancellation()
        return try IPAInspector.inspect(ipaURL: url)
    }

    static func transferLocalIPA(
        from sourceURL: URL,
        to destinationURL: URL,
        move: Bool,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        if move {
            do {
                try fm.moveItem(at: sourceURL, to: destinationURL)
                return
            } catch {
                try Task.checkCancellation()
                // Some providers only allow a coordinated copy.
            }
        }
        let didAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }
        guard fm.createFile(atPath: destinationURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var coordinationError: NSError?
        var copyError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: sourceURL, options: [], error: &coordinationError) { coordinatedURL in
            do {
                let expected = (try? fm.attributesOfItem(atPath: coordinatedURL.path)[.size] as? NSNumber)?.int64Value ?? -1
                let reader = try FileHandle(forReadingFrom: coordinatedURL)
                defer { try? reader.close() }
                let writer = try FileHandle(forWritingTo: destinationURL)
                defer { try? writer.close() }

                let chunkSize = 256 * 1024
                var totalCopied: Int64 = 0
                var lastEmitTime = ContinuousClock.now
                let minInterval: Duration = .milliseconds(70)

                while true {
                    try Task.checkCancellation()
                    guard let chunk = try reader.read(upToCount: chunkSize), !chunk.isEmpty else {
                        break
                    }
                    try writer.write(contentsOf: chunk)
                    totalCopied += Int64(chunk.count)
                    let now = ContinuousClock.now
                    if now - lastEmitTime >= minInterval {
                        lastEmitTime = now
                        onProgress(totalCopied, expected)
                    }
                }
                try writer.synchronize()
                onProgress(totalCopied, expected > 0 ? expected : totalCopied)
            } catch {
                copyError = error
            }
        }
        if let copyError {
            throw copyError
        }
        if let coordinationError {
            throw coordinationError
        }
    }

    static func downloadHTTPSIPAWithProgress(
        from url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        let delegate = StreamingIPADownloadDelegate(destinationURL: destinationURL, onProgress: onProgress)
        let config = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.timeoutInterval = 180
        let task = session.downloadTask(with: request)

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.start(task: task, continuation: continuation)
            }
        } onCancel: {
            delegate.cancel()
        }
    }
}

private final class StreamingIPADownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var task: URLSessionDownloadTask?
    private var blockedURL: String?
    private var finished = false
    private var moveError: Error?
    private var lastEmit = ContinuousClock.now

    init(destinationURL: URL, onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
    }

    func start(task: URLSessionDownloadTask, continuation: CheckedContinuation<Void, Error>) {
        // Publish the continuation before cancellation can reach the URLSession task.
        lock.lock()
        self.task = task
        self.continuation = continuation
        lock.unlock()
        if Task.isCancelled {
            task.cancel()
        } else {
            task.resume()
        }
    }

    func cancel() {
        lock.lock()
        let activeTask = task
        lock.unlock()
        activeTask?.cancel()
    }

    private func resumeOnce(with result: Result<Void, Error>) {
        lock.lock()
        guard !finished, let cont = continuation else {
            lock.unlock()
            return
        }
        finished = true
        continuation = nil
        task = nil
        lock.unlock()
        cont.resume(with: result)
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
            blockedURL = request.url?.absoluteString ?? "http"
            lock.unlock()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = ContinuousClock.now
        lock.lock()
        let shouldEmit = (now - lastEmit >= .milliseconds(70))
            || (totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite)
        if shouldEmit {
            lastEmit = now
        }
        lock.unlock()
        if shouldEmit {
            onProgress(totalBytesWritten, totalBytesExpectedToWrite)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            lock.lock()
            moveError = SignaNetworkError.httpStatus(http.statusCode)
            lock.unlock()
            return
        }
        if let finalURL = downloadTask.response?.url, finalURL.scheme?.lowercased() != "https" {
            lock.lock()
            moveError = SourceParserError.insecureSchemeBlocked(finalURL.absoluteString)
            lock.unlock()
            return
        }
        do {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: location, to: destinationURL)
        } catch {
            lock.lock()
            moveError = error
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let blocked = blockedURL
        let fileErr = moveError
        lock.unlock()

        if let blocked {
            resumeOnce(with: .failure(SourceParserError.insecureSchemeBlocked(blocked)))
            return
        }
        if let fileErr {
            resumeOnce(with: .failure(fileErr))
            return
        }
        if let error {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                resumeOnce(with: .failure(CancellationError()))
            } else {
                resumeOnce(with: .failure(error))
            }
            return
        }
        resumeOnce(with: .success(()))
    }
}
