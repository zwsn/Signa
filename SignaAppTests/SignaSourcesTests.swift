import Foundation
import Observation
import SignaCore
import XCTest

/// Hold the first wave at the data boundary. No URL registrations, live requests, or timing sleeps.
@MainActor
private final class FeedRequests {
    static let data = Data("""
    {"name":"Refreshed","apps":[
        {"name":"Reader","bundleIdentifier":"org.example.reader","version":"1.10","downloadURL":"https://cdn.example/reader.ipa"}
    ]}
    """.utf8)

    var reply: Result<Data, Error> = .success(data)
    private(set) var requests: [URL] = []
    private(set) var peak = 0
    private var active = 0
    private var held: [CheckedContinuation<Void, Never>] = []
    private var holdCount: Int
    private let ready = XCTestExpectation(description: "first wave reached the data loader")

    init(holding count: Int = 0) { holdCount = count }

    func load(_ url: URL) async throws -> Data {
        requests.append(url)
        active += 1
        peak = max(peak, active)
        defer { active -= 1 }
        if held.count < holdCount {
            await withCheckedContinuation { continuation in
                held.append(continuation)
                if held.count == holdCount { ready.fulfill() }
            }
        }
        return try reply.get()
    }

    func waitForFirstWave() async {
        let result = await XCTWaiter.fulfillment(of: [ready], timeout: 3)
        XCTAssertEqual(result, .completed)
    }

    func release() {
        holdCount = 0
        for continuation in held { continuation.resume() }
        held.removeAll()
    }

    func source(_ index: Int) -> SubscribedSource {
        SubscribedSource(
            feedURL: URL(string: "https://feed.example/\(index)")!, hostname: "feed.example",
            name: "Original \(index)", lastRefreshedAt: Date(timeIntervalSince1970: 100), lastError: "previous"
        )
    }

    func model(count: Int = 1) -> SignaAppViewModel {
        let model = SignaAppViewModel(
            signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore(),
            stateStore: nil, sourceDataLoader: load
        )
        model.sources = (0..<count).map(source)
        return model
    }
}

final class SignaSourcesTests: XCTestCase {
    @MainActor
    func testLaunchIsSingleShotEvenDuringSuspensionAndAfterSubscriptionsChange() async {
        let probe = FeedRequests(holding: 1)
        let model = probe.model()
        let initial = model.sources[0]
        let launch = Task { await model.refreshSourcesOnLaunchIfNeeded() }
        await probe.waitForFirstWave()
        model.sources.append(probe.source(1))
        await model.refreshSourcesOnLaunchIfNeeded()
        await model.refreshSource(id: initial.id) // Same in-flight source must not start a second request.
        XCTAssertEqual(probe.requests, [initial.feedURL])
        probe.release()
        await launch.value
        await model.refreshSourcesOnLaunchIfNeeded()
        XCTAssertEqual(probe.requests, [initial.feedURL])
        XCTAssertEqual(model.sources.map(\.name), ["Refreshed", "Original 1"])
        XCTAssertNil(model.sources[0].lastError)
        XCTAssertNotEqual(model.sources[0].lastRefreshedAt, initial.lastRefreshedAt)
        XCTAssertTrue(model.refreshingSourceIDs.isEmpty)
    }

    @MainActor
    func testEmptyLaunchDoesNotConsumeAFutureManualRefresh() async {
        let probe = FeedRequests()
        let model = probe.model(count: 0)
        await model.refreshSourcesOnLaunchIfNeeded()
        model.sources = [probe.source(0)]
        await model.refreshSourcesOnLaunchIfNeeded()
        XCTAssertTrue(probe.requests.isEmpty)
        await model.refreshAllSources()
        XCTAssertEqual(probe.requests, model.sources.map(\.feedURL))
    }

    @MainActor
    func testLaunchAndManualBatchesBoundConcurrencyAndRefreshEverySourceExactlyOnce() async {
        for launch in [true, false] {
            let probe = FeedRequests(holding: 4)
            let model = probe.model(count: 13)
            let expected = model.sources.map(\.feedURL)
            let batch = Task {
                if launch { await model.refreshSourcesOnLaunchIfNeeded() }
                else { await model.refreshAllSources() }
            }
            await probe.waitForFirstWave()
            XCTAssertEqual(model.refreshingSourceIDs.count, 4)
            XCTAssertEqual(Set(probe.requests), Set(expected.prefix(4)))
            probe.release()
            await batch.value
            XCTAssertEqual(probe.peak, 4)
            XCTAssertEqual(probe.requests.count, expected.count)
            XCTAssertEqual(Set(probe.requests), Set(expected))
            XCTAssertTrue(model.sources.allSatisfy { $0.feed?.name == "Refreshed" && $0.lastError == nil })
            XCTAssertTrue(model.refreshingSourceIDs.isEmpty)
        }
    }

    @MainActor
    func testAnIndividualRefreshOverlappingLaunchSharesTheFourRequestLimit() async {
        let probe = FeedRequests(holding: 4)
        let model = probe.model(count: 4)
        let launch = Task { await model.refreshSourcesOnLaunchIfNeeded() }
        await probe.waitForFirstWave()
        let added = probe.source(4)
        model.sources.append(added)
        // Both calls run on the main actor. The release can only run when the fifth
        // request yields, so a per-batch-only cap will deterministically peak at five.
        let release = Task { @MainActor in probe.release() }
        await model.refreshSource(id: added.id)
        await release.value
        await launch.value
        XCTAssertEqual(probe.peak, 4)
        XCTAssertEqual(probe.requests.count, 5)
        XCTAssertEqual(Set(probe.requests), Set(model.sources.map(\.feedURL)))
        XCTAssertTrue(model.sources.allSatisfy { $0.feed != nil })
        XCTAssertTrue(model.refreshingSourceIDs.isEmpty)
    }

    @MainActor
    func testConcurrentIndividualRefreshesCoalesceQueuedDuplicatesAndDrainEverySlot() async {
        let probe = FeedRequests(holding: 4)
        let model = probe.model(count: 11)
        let urls = model.sources.map(\.feedURL)
        let entered = XCTestExpectation(description: "all requests started or queued")
        entered.expectedFulfillmentCount = urls.count * 2
        let tasks = (urls + urls).map { url in
            Task { @MainActor in
                entered.fulfill()
                await model.refreshSource(id: url.absoluteString)
            }
        }
        let result = await XCTWaiter.fulfillment(of: [entered], timeout: 3)
        XCTAssertEqual(result, .completed)
        XCTAssertEqual(probe.requests.count, 4)
        XCTAssertEqual(model.refreshingSourceIDs.count, 4)
        probe.release()
        for task in tasks { await task.value }
        XCTAssertEqual(probe.peak, 4)
        XCTAssertEqual(probe.requests.count, urls.count)
        XCTAssertEqual(Set(probe.requests), Set(urls))
        XCTAssertTrue(model.refreshingSourceIDs.isEmpty)
    }

    @MainActor
    func testCancelledAndRemovedWaitersFinishBeforeAnySlotOpensAndCanRetry() async {
        let probe = FeedRequests(holding: 4)
        let model = probe.model(count: 4)
        let batch = Task { await model.refreshAllSources() }
        await probe.waitForFirstWave()
        let cancelled = probe.source(4)
        let removed = probe.source(5)
        model.sources += [cancelled, removed]
        let started = XCTestExpectation(description: "both waiters entered")
        let ended = XCTestExpectation(description: "both waiters released")
        started.expectedFulfillmentCount = 2
        ended.expectedFulfillmentCount = 2
        let waiters = [cancelled, removed].map { source in
            Task { @MainActor in
                started.fulfill()
                await model.refreshSource(id: source.id)
                ended.fulfill()
            }
        }
        let entered = await XCTWaiter.fulfillment(of: [started], timeout: 3)
        XCTAssertEqual(entered, .completed)
        waiters[0].cancel()
        model.removeSource(id: removed.id)
        let released = await XCTWaiter.fulfillment(of: [ended], timeout: 3)
        XCTAssertEqual(released, .completed)
        XCTAssertEqual(probe.requests.count, 4)
        probe.release()
        await batch.value
        for waiter in waiters { await waiter.value }
        model.sources.append(removed)
        await model.refreshSource(id: cancelled.id)
        await model.refreshSource(id: removed.id)
        XCTAssertEqual(Array(probe.requests.suffix(2)), [cancelled.feedURL, removed.feedURL])
        XCTAssertEqual(probe.requests.count, 6)
        XCTAssertTrue(model.refreshingSourceIDs.isEmpty)
    }

    @MainActor
    func testCancellingSuspendedBatchReleasesIDsAndNeverPublishesLateResponses() async {
        let probe = FeedRequests(holding: 4)
        let model = probe.model(count: 9)
        let cached = model.sources
        let batch = Task { await model.refreshAllSources() }
        await probe.waitForFirstWave()
        batch.cancel()
        probe.release()
        await batch.value
        XCTAssertEqual(probe.requests.count, 4)
        XCTAssertEqual(model.sources, cached)
        XCTAssertTrue(model.refreshingSourceIDs.isEmpty)
        await model.refreshAllSources()
        XCTAssertTrue(model.sources.allSatisfy { $0.lastError == nil && $0.feed != nil })
    }

    @MainActor
    func testOfflineLaunchPreservesCachedFeedButManualRefreshReportsAndThenClearsFailure() async throws {
        let offline: [URLError.Code] = [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff]
        for code in offline {
            let probe = FeedRequests()
            let model = probe.model()
            let url = model.sources[0].feedURL
            model.sources[0].feed = try UniversalSourceParser.parse(data: FeedRequests.data, sourceURL: url)
            let cached = model.sources[0]
            let error = URLError(code)
            probe.reply = .failure(error)
            await model.refreshSourcesOnLaunchIfNeeded()
            XCTAssertEqual(model.sources, [cached])
            XCTAssertEqual(probe.requests, [url])
            XCTAssertTrue(model.refreshingSourceIDs.isEmpty)
            await model.refreshAllSources()
            var failed = cached
            failed.lastError = error.localizedDescription
            XCTAssertEqual(model.sources, [failed])
            probe.reply = .success(FeedRequests.data)
            await model.refreshSource(id: cached.id)
            XCTAssertNil(model.sources[0].lastError)
            XCTAssertEqual(model.sources[0].name, "Refreshed")
            XCTAssertEqual(probe.requests.count, 3)
        }
    }

    @MainActor
    func testColdLaunchStillReportsTimeoutHTTPAndInvalidFeedsButCancellationIsSilent() async {
        for error: Error in [URLError(.timedOut), SignaNetworkError.httpStatus(503)] {
            let probe = FeedRequests()
            let model = probe.model()
            probe.reply = .failure(error)
            await model.refreshSourcesOnLaunchIfNeeded()
            XCTAssertEqual(model.sources[0].lastError, error.localizedDescription)
            XCTAssertTrue(model.refreshingSourceIDs.isEmpty)
        }
        let probe = FeedRequests()
        let model = probe.model()
        probe.reply = .success(Data("{".utf8))
        await model.refreshSourcesOnLaunchIfNeeded()
        let failed = model.sources[0]
        XCTAssertFalse(failed.lastError?.isEmpty ?? true)
        XCTAssertNotEqual(failed.lastError, "previous")
        for error: Error in [CancellationError(), URLError(.cancelled)] {
            probe.reply = .failure(error)
            await model.refreshAllSources()
            XCTAssertEqual(model.sources, [failed])
            XCTAssertTrue(model.refreshingSourceIDs.isEmpty)
        }
    }

    @MainActor
    func testURLValidationPrecedesIOAndKeepsCaseSensitivePathAndQuery() async throws {
        let probe = FeedRequests()
        let model = probe.model(count: 0)
        let url = "https://feed.example:8443/Releases/vA?channel=Test%2FB&tag=Z"
        let parsed = try await model.previewSourceFeed(from: " \n\(url)\t")
        XCTAssertEqual(parsed.sourceURL.absoluteString, url)
        XCTAssertEqual(probe.requests, [parsed.sourceURL])
        for invalid in ["", "  ", "no-scheme", "http://feed.example/apps", "https:///list", "https://name@feed.example"] {
            XCTAssertThrowsError(try model.addSource(rawURL: invalid)) { XCTAssertTrue($0 is SourceParserError) }
        }
        XCTAssertTrue(model.pendingSourceAdds.isEmpty)
        XCTAssertEqual(probe.requests.count, 1)
    }

    @MainActor
    func testAddingTheSameURLReusesPendingRequestThenReturnsSubscribedID() throws {
        let probe = FeedRequests()
        let model = probe.model(count: 0)
        let raw = "https://feed.example/Apps?channel=stable"
        let first = try model.addSource(rawURL: " \(raw)\n")
        let pending = try XCTUnwrap(model.pendingSourceAdds.first)
        XCTAssertEqual(first, .started(pendingID: pending.id))
        XCTAssertEqual(try model.addSource(rawURL: raw), first)
        XCTAssertEqual(model.pendingSourceAdds, [pending])
        // Resolve on the main actor before the scheduled task can start.
        try model.finishPendingSourceAdd(id: pending.id, data: FeedRequests.data)
        let subscribed = try XCTUnwrap(model.sources.first)
        XCTAssertEqual(try model.addSource(rawURL: "\t\(raw) "), .duplicate(existingID: subscribed.id))
        model.subscribe(to: try XCTUnwrap(subscribed.feed))
        XCTAssertEqual(model.sources, [subscribed])
        XCTAssertTrue(model.pendingSourceAdds.isEmpty)
        XCTAssertTrue(probe.requests.isEmpty)
    }

    @MainActor
    func testEquivalentHTTPSOriginsReuseRowsWithoutChangingTheStoredURLOrQuery() throws {
        let probe = FeedRequests()
        let model = probe.model(count: 0)
        let original = "https://feed.example/Apps?channel=Test%2FB&tag=A"
        let alias = "HTTPS://FEED.EXAMPLE:443/Apps?channel=Test%2FB&tag=A#section"
        let first = try model.addSource(rawURL: original)
        let pending = try XCTUnwrap(model.pendingSourceAdds.first)
        XCTAssertEqual(try model.addSource(rawURL: alias), first)
        XCTAssertEqual(model.pendingSourceAdds, [pending])
        try model.finishPendingSourceAdd(id: pending.id, data: FeedRequests.data)
        XCTAssertEqual(try model.addSource(rawURL: alias), .duplicate(existingID: original))
        let aliasFeed = try UniversalSourceParser.parse(data: FeedRequests.data, sourceURL: XCTUnwrap(URL(string: alias)))
        model.subscribe(to: aliasFeed)
        XCTAssertEqual(model.sources.map(\.id), [original])
        XCTAssertEqual(model.sources.first?.feed?.apps.first?.sourceURL.absoluteString, original)
        let late = PendingSourceAdd(feedURL: aliasFeed.sourceURL, hostname: "feed.example")
        model.pendingSourceAdds = [late]
        try model.finishPendingSourceAdd(id: late.id, data: FeedRequests.data)
        XCTAssertEqual(model.sources.map(\.id), [original])
        for different in [
            "https://feed.example/apps?channel=Test%2FB&tag=A",
            "https://feed.example/Apps/?channel=Test%2FB&tag=A",
            "https://feed.example/Apps?channel=Test%2FB&tag=B",
            "https://feed.example:8443/Apps?channel=Test%2FB&tag=A",
            "https://feed.example/Apps?channel=Test/B&tag=A",
        ] {
            guard case .started(let id) = try model.addSource(rawURL: different) else {
                return XCTFail("Different feed merged: \(different)")
            }
            model.removePendingSourceAdd(id: id)
        }
        XCTAssertTrue(model.pendingSourceAdds.isEmpty)
    }

    @MainActor
    func testEmptyPathAndSlashReferToTheSameFeedButDoNotRewriteTheSubscriptionID() throws {
        let probe = FeedRequests()
        let model = probe.model(count: 0)
        let raw = "https://Feed.example:443"
        let parsed = try UniversalSourceParser.parse(data: FeedRequests.data, sourceURL: XCTUnwrap(URL(string: raw)))
        model.subscribe(to: parsed)
        XCTAssertEqual(try model.addSource(rawURL: "https://feed.example/"), .duplicate(existingID: raw))
        XCTAssertEqual(model.sources.map(\.id), [raw])
        XCTAssertTrue(model.pendingSourceAdds.isEmpty)
    }

    @MainActor
    func testAddingAFailedPendingURLRetriesTheSameRowOnlyOnce() async throws {
        let probe = FeedRequests()
        let model = probe.model(count: 0)
        let url = probe.source(0).feedURL
        let offline = URLError(.notConnectedToInternet)
        probe.reply = .failure(offline)
        let original = try model.addSource(rawURL: url.absoluteString)
        let failed = XCTestExpectation(description: "pending row failed offline")
        _ = withObservationTracking { model.pendingSourceAdds } onChange: { failed.fulfill() }
        let failure = await XCTWaiter.fulfillment(of: [failed], timeout: 3)
        XCTAssertEqual(failure, .completed)
        let pending = try XCTUnwrap(model.pendingSourceAdds.first)
        XCTAssertEqual(pending.status, .failed(offline.localizedDescription))
        XCTAssertEqual(original, .started(pendingID: pending.id))
        XCTAssertTrue(model.sources.isEmpty)
        probe.reply = .success(FeedRequests.data)
        let retry = try model.addSource(rawURL: url.absoluteString)
        XCTAssertEqual(retry, .started(pendingID: pending.id))
        XCTAssertEqual(model.pendingSourceAdds.first?.status, .adding)
        XCTAssertEqual(try model.addSource(rawURL: url.absoluteString), retry)
        let completed = XCTestExpectation(description: "pending row resolved")
        _ = withObservationTracking { model.pendingSourceAdds } onChange: { completed.fulfill() }
        let result = await XCTWaiter.fulfillment(of: [completed], timeout: 3)
        XCTAssertEqual(result, .completed)
        XCTAssertEqual(probe.requests, [url, url])
        XCTAssertEqual(model.sources.map(\.feedURL), [url])
        XCTAssertTrue(model.pendingSourceAdds.isEmpty)
    }

    @MainActor
    func testUpdateDetectionUsesNumericSourceVersionAndFallsBackToPackageVersion() async throws {
        let probe = FeedRequests()
        let model = probe.model()
        await model.refreshAllSources()
        let entry = try XCTUnwrap(model.sources[0].feed?.apps.first)
        let url = entry.sourceURL
        var local = ImportedAppItem(
            displayName: "Reader", bundleIdentifier: "ORG.EXAMPLE.READER", version: "9.0", fileSizeBytes: 1,
            ipaURL: URL(fileURLWithPath: "/fixtures/Reader.ipa"), sourceURL: url, sourceVersion: "1.9"
        )
        XCTAssertEqual(model.libraryMatch(for: entry), .notDownloaded)
        model.apps = [local]
        XCTAssertEqual(model.libraryMatch(for: entry), .updateAvailable(existing: local))
        XCTAssertEqual(model.availableUpdates.map(\.existing.id), [local.id])
        local.sourceVersion = nil
        model.apps = [local]
        XCTAssertEqual(model.libraryMatch(for: entry), .inLibrary(local))
        XCTAssertTrue(model.availableUpdates.isEmpty)
        local.version = "1.9"
        model.apps = [local]
        XCTAssertEqual(model.libraryMatch(for: entry), .updateAvailable(existing: local))
        local.sourceVersion = "1.10"
        model.apps = [local]
        XCTAssertEqual(model.libraryMatch(for: entry), .inLibrary(local))
        local.sourceURL = URL(string: "https://feed.example/other")
        model.apps = [local]
        XCTAssertEqual(model.libraryMatch(for: entry), .notDownloaded)
        XCTAssertTrue(model.availableUpdates.isEmpty)
    }
}
