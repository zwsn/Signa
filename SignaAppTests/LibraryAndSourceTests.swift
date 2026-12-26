import Foundation
import SignaCore
import XCTest

extension SignaAppTests {
    @MainActor
    func testRemovedSourceCannotReappearOrConsumeNewAttempt() throws {
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        let url = URL(string: "https://demo.example/feed")!
        let data = Data(#"{"apps":[]}"#.utf8)
        let first = PendingSourceAdd(feedURL: url, hostname: "demo.example")
        let retry = PendingSourceAdd(feedURL: url, hostname: "demo.example")
        model.pendingSourceAdds = [first]
        model.removePendingSourceAdd(id: first.id)
        model.pendingSourceAdds = [retry]
        try model.finishPendingSourceAdd(id: first.id, data: data)
        try model.finishPendingSourceAdd(id: first.id, data: Data()) // No parsing after removal.
        XCTAssertTrue(model.sources.isEmpty)
        XCTAssertEqual(model.pendingSourceAdds, [retry])
        try model.finishPendingSourceAdd(id: retry.id, data: data)
        try model.finishPendingSourceAdd(id: retry.id, data: data)
        XCTAssertEqual(model.sources.map(\.feedURL), [url])
        XCTAssertTrue(model.pendingSourceAdds.isEmpty)
    }

    @MainActor
    func testCancelledImportCannotMoveStagedFileOrReportAnOldError() async throws {
        let root = try temporaryDirectory()
        let source = root.appendingPathComponent("input.ipa")
        let destination = root.appendingPathComponent("output.ipa")
        try Data([1, 2]).write(to: source)
        let task = Task { @MainActor in
            try await IPATransfer.transferLocalIPA(from: source, to: destination, move: true) { _, _ in }
        }
        task.cancel()
        do {
            try await task.value
            XCTFail("A cancelled transfer must not touch the source")
        } catch is CancellationError {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))

        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        model.startBackgroundIPAImport(from: source, moveStagedFile: true)
        model.cancelActiveIPAImport()
        model.lastBannerError = "Current request"
        await Task.yield()
        XCTAssertNil(model.activeIPAImport)
        XCTAssertNil(model.lastIPAImportFailure)
        XCTAssertEqual(model.lastBannerError, "Current request")
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testLocalTransferCopiesOrMovesWithoutChangingBytes() async throws {
        let root = try temporaryDirectory()
        let source = root.appendingPathComponent("input.ipa")
        let data = Data(repeating: 23, count: 512 * 1024 + 1)
        try data.write(to: source)
        for move in [false, true] {
            let destination = root.appendingPathComponent(move ? "moved.ipa" : "copied.ipa")
            try await IPATransfer.transferLocalIPA(from: source, to: destination, move: move) { _, _ in }
            XCTAssertEqual(try Data(contentsOf: destination), data)
            XCTAssertEqual(FileManager.default.fileExists(atPath: source.path), !move)
        }
    }

    @MainActor
    func testRefreshCannotReplaceANewerSubscriptionAtTheSameEndpoint() throws {
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        let url = URL(string: "https://feed.example/apps")!
        let feed = try UniversalSourceParser.parse(data: Data(#"{"name":"Replacement","apps":[]}"#.utf8), sourceURL: url)
        let oldDate = Date(timeIntervalSince1970: 100)
        let freshDate = Date(timeIntervalSince1970: 200)
        let replacement = SubscribedSource(feedURL: url, hostname: "feed.example", name: "New", lastRefreshedAt: freshDate)
        model.sources = [replacement]
        model.finishSourceRefresh(id: replacement.id, previousRefresh: oldDate, result: .success(feed))
        model.finishSourceRefresh(id: replacement.id, previousRefresh: oldDate, result: .failure(URLError(.timedOut)))
        XCTAssertEqual(model.sources, [replacement])
        model.finishSourceRefresh(id: replacement.id, previousRefresh: freshDate, result: .failure(URLError(.timedOut)))
        XCTAssertNotNil(model.sources.first?.lastError)
        model.finishSourceRefresh(id: replacement.id, previousRefresh: freshDate, result: .success(feed))
        XCTAssertNil(model.sources.first?.lastError)
        XCTAssertEqual(model.sources.first?.name, feed.name)
        XCTAssertEqual(model.sources.first?.feed, feed)
        XCTAssertNotEqual(model.sources.first?.lastRefreshedAt, freshDate)
    }

    @MainActor
    func testSourceSearchPreservesFeedOrderAndMatchesWholeHosts() throws {
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        let data = Data("""
        {"apps":[
          {"name":"One","bundleIdentifier":"tools.first","version":"1","downloadURL":"https://cdn.example/a.ipa"},
          {"name":"Two","bundleIdentifier":"other.second","version":"2","downloadURL":"https://cdn.example/b.ipa"}
        ]}
        """.utf8)
        for host in ["stable.example", "canary.example"] {
            let feed = try UniversalSourceParser.parse(data: data, sourceURL: URL(string: "https://\(host)/feed")!)
            model.subscribe(to: feed)
            if model.sources.count == 1 { XCTAssertTrue(model.sourceConflicts.isEmpty) }
        }
        XCTAssertEqual(model.sourceConflicts.count, 2)
        XCTAssertEqual(model.searchableSourceApps.map(\.name), ["One", "Two", "One", "Two"])
        model.sourceSearchQuery = "  CANARY  "
        XCTAssertEqual(model.searchableSourceApps.map(\.sourceHostname), ["canary.example", "canary.example"])
        for query in ["Tools", "one"] {
            model.sourceSearchQuery = query
            XCTAssertEqual(model.searchableSourceApps.map(\.sourceHostname), ["stable.example", "canary.example"])
        }
        model.sourceSearchQuery = "absent"
        XCTAssertTrue(model.searchableSourceApps.isEmpty)
    }

    @MainActor
    func testUpdatesMatchTheExactFeedAndIgnoreSignedOrUnrelatedCopies() throws {
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        let data = Data(#"{"apps":[{"name":"Demo","bundleIdentifier":"demo.app","version":"10","downloadURL":"https://cdn.example/demo.ipa"}]}"#.utf8)
        model.sources = try ["a", "b"].map { name in
            let url = URL(string: "https://demo.example/\(name)")!
            return SubscribedSource(
                feedURL: url, hostname: "demo.example", name: name,
                feed: try UniversalSourceParser.parse(data: data, sourceURL: url)
            )
        }
        let first = try XCTUnwrap(model.sources[0].feed?.apps.first)
        let second = try XCTUnwrap(model.sources[1].feed?.apps.first)
        func local(_ source: SourceAppEntry, _ version: String, signed: Bool = false) -> ImportedAppItem {
            ImportedAppItem(
                displayName: "Demo", bundleIdentifier: "DEMO.app", version: version, fileSizeBytes: 1,
                ipaURL: URL(fileURLWithPath: "/demo.ipa"), isSigned: signed, sourceHostname: source.sourceHostname,
                sourceURL: source.sourceURL, sourceVersion: version
            )
        }
        let a = local(first, "9")
        let b = local(second, "8")
        model.apps = [local(second, "10", signed: true), a]
        XCTAssertEqual(model.libraryMatch(for: first), .updateAvailable(existing: a))
        XCTAssertEqual(model.libraryMatch(for: second), .notDownloaded)
        model.apps.insert(b, at: 0)
        XCTAssertEqual(model.availableUpdates.map(\.existing.id), [a.id, b.id])
        let current = local(first, "10")
        model.apps.append(current)
        XCTAssertEqual(model.libraryMatch(for: first), .inLibrary(current))
        XCTAssertEqual(model.availableUpdates.map(\.existing.id), [b.id])
        var manual = a
        manual.sourceURL = nil
        manual.sourceHostname = nil
        manual.sourceVersion = nil
        model.apps = [manual]
        XCTAssertEqual(model.libraryMatch(for: first), .inLibrary(manual))
        XCTAssertTrue(model.availableUpdates.isEmpty)
    }

    @MainActor
    func testInjectedModelDoesNotSeedOrRefreshRealSources() {
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        XCTAssertTrue(model.sources.isEmpty)
        XCTAssertTrue(model.refreshingSourceIDs.isEmpty)
        XCTAssertFalse(model.isSigningInProgress)
    }
}
