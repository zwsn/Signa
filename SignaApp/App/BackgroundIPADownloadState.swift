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

/// Per-task data is confined to the session's serial delegate queue. Only staged file
/// ownership crosses queues. A launch scan and a terminal callback must not import twice.
final class DownloadDelegateState: @unchecked Sendable {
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
