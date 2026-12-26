import Foundation
import SignaCore

public enum AddSourceOutcome: Equatable, Sendable {
    case duplicate(existingID: String)
    case started(pendingID: UUID)
}

extension SignaAppViewModel {
    private static let sourceRefreshLimit = 4

    struct QueuedSourceRefresh {
        let id: String
        let token: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    public var sourceConflicts: [String: [SourceAppCandidate]] {
        guard sources.count > 1 else { return [:] }
        let parsedFeeds = sources.compactMap(\.feed)
        guard parsedFeeds.count > 1 else { return [:] }
        return SourceConflictDetector.findConflicts(in: parsedFeeds)
    }

    public var searchableSourceApps: [SourceAppEntry] {
        let query = sourceSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var results = [SourceAppEntry]()
        for source in sources {
            guard let entries = source.feed?.apps, !entries.isEmpty else { continue }
            if query.isEmpty {
                if results.isEmpty { results = entries } else { results.append(contentsOf: entries) }
            } else if source.hostname.lowercased().contains(query) {
                results.append(contentsOf: entries)
            } else {
                for entry in entries where entry.name.lowercased().contains(query)
                    || entry.bundleIdentifier.lowercased().contains(query) {
                    results.append(entry)
                }
            }
        }
        return results
    }

    public var availableUpdates: [(entry: SourceAppEntry, existing: ImportedAppItem)] {
        let library = apps
        guard !library.isEmpty else { return [] }
        var seen = Set<UUID>()
        var results: [(SourceAppEntry, ImportedAppItem)] = []
        for source in sources {
            guard let appsInFeed = source.feed?.apps, !appsInFeed.isEmpty,
                  library.contains(where: { !$0.isSigned && $0.sourceURL == source.feedURL }) else { continue }
            for entry in appsInFeed {
                if case .updateAvailable(let existing) = Self.libraryMatch(for: entry, in: library),
                   seen.insert(existing.id).inserted {
                    results.append((entry, existing))
                }
            }
        }
        return results
    }

    public func libraryMatch(for entry: SourceAppEntry) -> SourceLibraryMatch {
        Self.libraryMatch(for: entry, in: apps)
    }

    private static func libraryMatch(for entry: SourceAppEntry, in library: [ImportedAppItem]) -> SourceLibraryMatch {
        guard !library.isEmpty else { return .notDownloaded }
        let bundleID = entry.bundleIdentifier.lowercased()
        var olderIndex: Int?
        var manualIndex: Int?
        for (index, item) in library.enumerated() where !item.isSigned {
            guard item.bundleIdentifier.lowercased() == bundleID else { continue }
            guard let origin = item.sourceURL else {
                // A file or direct URL has no proven feed. It can be opened, not auto-updated.
                if manualIndex == nil { manualIndex = index }
                continue
            }
            guard origin == entry.sourceURL else { continue }
            let version = item.sourceVersion ?? item.version
            if entry.version.compare(version, options: .numeric) != .orderedDescending {
                return .inLibrary(item)
            }
            // A more recent manual downgrade must not hide an already present current copy.
            if olderIndex == nil { olderIndex = index }
        }
        if let olderIndex { return .updateAvailable(existing: library[olderIndex]) }
        if let manualIndex { return .inLibrary(library[manualIndex]) }
        return .notDownloaded
    }

    public func previewSourceFeed(from rawURL: String) async throws -> ParsedSourceFeed {
        let url = try UniversalSourceParser.validateHTTPSURL(rawURL)
        let data = try await sourceDataLoader(url)
        return try UniversalSourceParser.parse(data: data, sourceURL: url)
    }

    static func fetchSourceData(from url: URL) async throws -> Data {
        let delegate = SignaHTTPSOnlyRedirectDelegate()
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            if let blocked = delegate.blockedInsecureRedirectURL {
                throw SourceParserError.insecureSchemeBlocked(blocked)
            }
            throw error
        }
        if let blocked = delegate.blockedInsecureRedirectURL {
            throw SourceParserError.insecureSchemeBlocked(blocked)
        }
        guard let http = response as? HTTPURLResponse else {
            throw SignaNetworkError.httpStatus(0)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SignaNetworkError.httpStatus(http.statusCode)
        }
        if let finalURL = response.url, finalURL.scheme?.lowercased() != "https" {
            throw SourceParserError.insecureSchemeBlocked(finalURL.absoluteString)
        }
        return data
    }

    // Match the HTTPS request target without rewriting stored IDs, origin URLs or signed queries.
    private static func sameSourceEndpoint(_ lhs: URL, _ rhs: URL) -> Bool {
        if lhs == rhs { return true }
        guard let host = lhs.host, let otherHost = rhs.host,
              host.caseInsensitiveCompare(otherHost) == .orderedSame,
              lhs.scheme?.lowercased() == "https", rhs.scheme?.lowercased() == "https",
              lhs.user == nil, rhs.user == nil, lhs.password == nil, rhs.password == nil,
              (lhs.port ?? 443) == (rhs.port ?? 443),
              lhs.query(percentEncoded: true) == rhs.query(percentEncoded: true) else { return false }
        let left = lhs.path(percentEncoded: true)
        let right = rhs.path(percentEncoded: true)
        return (left.isEmpty ? "/" : left) == (right.isEmpty ? "/" : right)
    }

    func subscribedSource(for url: URL) -> SubscribedSource? {
        sources.first { Self.sameSourceEndpoint($0.feedURL, url) }
    }

    /// Direct Add Source (no preview step): validates HTTPS synchronously, adds a compact pending row,
    /// and resolves into either a subscribed source card or an inline single-row retry icon.
    @discardableResult
    public func addSource(rawURL: String) throws -> AddSourceOutcome {
        let url = try UniversalSourceParser.validateHTTPSURL(rawURL)
        if let existing = subscribedSource(for: url) {
            return .duplicate(existingID: existing.id)
        }
        if let pending = pendingSourceAdds.first(where: { Self.sameSourceEndpoint($0.feedURL, url) }) {
            if case .failed = pending.status {
                retryPendingSourceAdd(id: pending.id)
            }
            return .started(pendingID: pending.id)
        }
        let host = url.host ?? url.absoluteString
        let pending = PendingSourceAdd(feedURL: url, hostname: host, status: .adding)
        pendingSourceAdds.insert(pending, at: 0)
        Task { await performPendingSourceAdd(id: pending.id, url: url) }
        return .started(pendingID: pending.id)
    }

    public func retryPendingSourceAdd(id: UUID) {
        guard let idx = pendingSourceAdds.firstIndex(where: { $0.id == id }),
              case .failed = pendingSourceAdds[idx].status else { return }
        let url = pendingSourceAdds[idx].feedURL
        pendingSourceAdds[idx].status = .adding
        Task { await performPendingSourceAdd(id: id, url: url) }
    }

    public func removePendingSourceAdd(id: UUID) {
        pendingSourceAdds.removeAll { $0.id == id }
    }

    private func performPendingSourceAdd(id: UUID, url: URL) async {
        guard pendingSourceAdds.contains(where: { $0.id == id }) else { return }
        do {
            let data = try await sourceDataLoader(url)
            try finishPendingSourceAdd(id: id, data: data)
        } catch {
            guard let idx = pendingSourceAdds.firstIndex(where: { $0.id == id }) else { return }
            pendingSourceAdds[idx].status = .failed(error.localizedDescription)
        }
    }

    func finishPendingSourceAdd(id: UUID, data: Data) throws {
        // A removed request must not consume a later add of the same URL.
        guard let index = pendingSourceAdds.firstIndex(where: { $0.id == id }) else { return }
        let feed = try UniversalSourceParser.parse(data: data, sourceURL: pendingSourceAdds[index].feedURL)
        pendingSourceAdds.remove(at: index)
        guard subscribedSource(for: feed.sourceURL) == nil else { return }
        sources.insert(
            SubscribedSource(
                feedURL: feed.sourceURL,
                hostname: feed.sourceHostname,
                name: feed.name,
                subtitle: feed.subtitle,
                lastRefreshedAt: Date(),
                lastError: nil,
                feed: feed
            ),
            at: 0
        )
    }

    public func subscribe(to feed: ParsedSourceFeed) {
        guard subscribedSource(for: feed.sourceURL) == nil else { return }
        sources.append(
            SubscribedSource(
                feedURL: feed.sourceURL,
                hostname: feed.sourceHostname,
                name: feed.name,
                subtitle: feed.subtitle,
                lastRefreshedAt: Date(),
                lastError: nil,
                feed: feed
            )
        )
    }

    public func removeSource(id: String) {
        cancelQueuedRefresh(id: id)
        sources.removeAll { $0.id == id }
    }

    private static func isOfflineNetworkError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            return true
        default:
            return false
        }
    }

    private func cancelQueuedRefresh(id: String, token: UUID? = nil) {
        guard let index = queuedSourceRefreshes.firstIndex(where: {
            $0.id == id && (token == nil || $0.token == token)
        }) else { return }
        queuedSourceRefreshes.remove(at: index).continuation.resume(returning: false)
    }

    // Only overlapping batches or individual refreshes need to wait. A cancellation
    // from an old task must never consume a new request for the same URL.
    private func waitForRefreshSlot(id: String) async -> Bool {
        guard !refreshingSourceIDs.contains(id),
              !queuedSourceRefreshes.contains(where: { $0.id == id }) else { return false }
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queuedSourceRefreshes.append(.init(id: id, token: token, continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelQueuedRefresh(id: id, token: token) }
        }
    }

    public func refreshSource(id: String, silentOfflineFailure: Bool = false) async {
        guard !Task.isCancelled, let index = sources.firstIndex(where: { $0.id == id }) else { return }
        let previousRefresh = sources[index].lastRefreshedAt
        let mustWait = refreshingSourceIDs.count >= Self.sourceRefreshLimit
        if mustWait {
            guard await waitForRefreshSlot(id: id) else { return }
        } else {
            guard refreshingSourceIDs.insert(id).inserted else { return }
        }
        defer {
            refreshingSourceIDs.remove(id)
            if !queuedSourceRefreshes.isEmpty {
                // Reserve the slot before resuming: another main-actor job may run first.
                let next = queuedSourceRefreshes.removeFirst()
                refreshingSourceIDs.insert(next.id)
                next.continuation.resume(returning: true)
            }
        }
        if mustWait {
            guard !Task.isCancelled,
                  sources.contains(where: { $0.id == id && $0.lastRefreshedAt == previousRefresh }) else { return }
        }
        do {
            let feed = try await previewSourceFeed(from: id)
            finishSourceRefresh(id: id, previousRefresh: previousRefresh, result: .success(feed))
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            if silentOfflineFailure, Self.isOfflineNetworkError(error) { return }
            finishSourceRefresh(id: id, previousRefresh: previousRefresh, result: .failure(error))
        }
    }

    func finishSourceRefresh(id: String, previousRefresh: Date?, result: Result<ParsedSourceFeed, Error>) {
        // A subscription removed and re-added at the same URL has its own snapshot.
        guard !Task.isCancelled,
              let index = sources.firstIndex(where: { $0.id == id && $0.lastRefreshedAt == previousRefresh })
        else { return }
        var source = sources[index]
        switch result {
        case .success(let feed):
            source.name = feed.name
            source.subtitle = feed.subtitle
            source.feed = feed
            source.lastRefreshedAt = Date()
            source.lastError = nil
        case .failure(let error):
            source.lastError = error.localizedDescription
        }
        // Commit once so observers and persistence never see a partially refreshed feed.
        sources[index] = source
    }

    public func refreshAllSources(silentOfflineFailure: Bool = false) async {
        let ids = sources.map(\.id)
        guard !ids.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            var nextIndex = 0
            while nextIndex < min(Self.sourceRefreshLimit, ids.count) {
                let id = ids[nextIndex]
                nextIndex += 1
                group.addTask { await self.refreshSource(id: id, silentOfflineFailure: silentOfflineFailure) }
            }
            while await group.next() != nil, nextIndex < ids.count {
                let id = ids[nextIndex]
                nextIndex += 1
                group.addTask { await self.refreshSource(id: id, silentOfflineFailure: silentOfflineFailure) }
            }
        }
    }
}

/// Single-request HTTPS redirect policy for feed retrieval.
private final class SignaHTTPSOnlyRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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
