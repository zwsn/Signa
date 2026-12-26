import Foundation
import os
import SignaCore
import SignaEngine
import XCTest

/// The ephemeral test session routes every request to this in-memory protocol.
/// There is no DNS, remote service, app launch, or real background daemon in this test.
private final class OfflineIPAProtocol: URLProtocol, @unchecked Sendable {
    static let payload = OSAllocatedUnfairLock(initialState: Data())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        // Keep the task in the real session inventory until the test cancels it.
        if request.url?.path == "/hold.ipa" { return }
        let data = Self.payload.withLock { $0 }
        guard let url = request.url, url.host == "fixture.invalid",
              let response = HTTPURLResponse(
                url: url, statusCode: url.path == "/missing.ipa" ? 404 : 200,
                httpVersion: "HTTP/1.1", headerFields: ["Content-Length": String(data.count)]
              ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension SignaAppTests {
    struct DownloadFixture {
        let root: URL
        let source: SubscribedSource
        let context: SourceDownloadContext
        let request = URL(string: "https://cdn.example/file.ipa?test-only=private-link")!
        var store: SignaStateStore {
            SignaStateStore(
                baseDirectory: root.appendingPathComponent("Support"),
                documentsDirectory: root.appendingPathComponent("Documents")
            )
        }
        var staging: URL { store.baseDirectory.appendingPathComponent("Downloads") }

        @MainActor
        func launch() -> (SignaAppViewModel, BackgroundIPADownloadManager) {
            let model = SignaAppViewModel(
                signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore(), stateStore: store
            )
            let manager = BackgroundIPADownloadManager(stagingRoot: staging)
            model.wireBackgroundDownloadCallbacks(manager)
            return (model, manager)
        }

        func makeIPA(at file: URL) throws {
            let archive = root.appendingPathComponent("fixture")
            let app = archive.appendingPathComponent("Payload/Demo.app")
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": context.bundleIdentifier, "CFBundleShortVersionString": "1.0"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
                .write(to: app.appendingPathComponent("Info.plist"))
            try FastIPAArchive.archive(directory: archive, to: file)
        }

        func staged() throws -> PendingIPADownload {
            let ticket = PendingIPADownload(in: staging, context: context, request: request)
            try ticket.save()
            try makeIPA(at: ticket.stagedURL)
            return ticket
        }
    }

    @MainActor
    func downloadFixture() throws -> DownloadFixture {
        let source = try subscription("private-feed")
        let context = SourceDownloadContext(entry: try XCTUnwrap(source.feed?.apps.first), version: "1")
        let fixture = DownloadFixture(root: try temporaryDirectory(), source: source, context: context)
        try FileManager.default.createDirectory(at: fixture.staging, withIntermediateDirectories: true)
        let (model, _) = fixture.launch()
        model.sources = [source]
        model.flushPersistence()
        return fixture
    }

    @MainActor
    func testLocalPickerAndFilesCopiesPublishOnlyAfterInspection() async throws {
        let fixture = try downloadFixture()
        let (model, _) = fixture.launch()
        let fm = FileManager.default
        let input = fixture.root.appendingPathComponent("Demo App.ipa")
        try fixture.makeIPA(at: input)
        let bytes = try Data(contentsOf: input)
        for move in [false, true] {
            let app = try await model.importIPA(from: input, moveStagedFile: move)
            XCTAssertEqual(app.ipaURL.lastPathComponent, "Demo_App.ipa")
            XCTAssertNil(app.sourceHostname)
            XCTAssertNil(app.sourceURL)
            XCTAssertEqual(try Data(contentsOf: app.ipaURL), bytes)
            XCTAssertEqual(fm.fileExists(atPath: input.path), !move)
            model.flushPersistence()
            XCTAssertTrue(try fm.contentsOfDirectory(atPath: fixture.staging.path).isEmpty)
        }
        try Data([1, 2]).write(to: input)
        do {
            _ = try await model.importIPA(from: input)
            XCTFail("An incomplete local copy was accepted")
        } catch is IPAInspectorError {}
        XCTAssertEqual(try Data(contentsOf: input), Data([1, 2]))
        XCTAssertEqual(model.apps.count, 2)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: fixture.staging.path).isEmpty)
        let restored = try XCTUnwrap(fixture.store.load(keychainStore: InMemoryKeychainStore()))
        XCTAssertEqual(restored.apps, model.apps)
    }

    @MainActor
    func testPartialCopyCleanupDistinguishesUnfinishedAndVerifiedLocalFiles() async throws {
        let fixture = try downloadFixture()
        let fm = FileManager.default
        let storage = try ManagedIPAStorage(store: fixture.store, temporary: temporaryDirectory())
        let incomplete = PendingIPADownload(localFile: "Partial.ipa", id: UUID(), in: fixture.staging)
        try Data([0]).write(to: incomplete.stagedURL)
        let verified = PendingIPADownload(localFile: "Ready.ipa", id: UUID(), in: fixture.staging)
        try fixture.makeIPA(at: verified.stagedURL)
        let app = try await verified.prepareForLibrary(in: storage, context: nil)
        // Reproduce the durable state just before the exclusive rename.
        try fm.moveItem(at: app.ipaURL, to: verified.stagedURL)
        XCTAssertEqual(storage.removeAbandonedFiles(
            before: Date().addingTimeInterval(10), activeJobID: nil, includeStalePicks: true
        ), 1)
        XCTAssertFalse(fm.fileExists(atPath: incomplete.stagedURL.path))
        XCTAssertTrue(fm.fileExists(atPath: verified.stagedURL.path))
        let (model, manager) = fixture.launch()
        await manager.reconnect { [] }.value
        model.flushPersistence()
        XCTAssertEqual(model.apps, [app])
        XCTAssertTrue(fm.fileExists(atPath: app.ipaURL.path))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: fixture.staging.path).isEmpty)
    }

    @MainActor
    func testSourceTapBeforeSessionSnapshotAdoptsOldTaskAndRespectsCancellation() async throws {
        for cancel in [false, true] {
            let fixture = try downloadFixture()
            let (model, manager) = fixture.launch()
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [OfflineIPAProtocol.self]
            let session = URLSession(configuration: config, delegate: manager, delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let (_, old) = fixture.launch()
            let url = URL(string: "https://fixture.invalid/hold.ipa")!
            let task = session.downloadTask(with: url)
            try old.register(task, context: .source(fixture.context))
            let ticket = try XCTUnwrap(PendingIPADownload.registered(in: fixture.staging, for: task))
            task.resume()
            let snapshot = manager.attach(session)
            // The user taps Download before the session has returned its existing tasks.
            let owner = IPADownloadContext.source(fixture.context)
            XCTAssertTrue(try manager.startDownload(context: owner, from: url))
            XCTAssertFalse(try manager.startDownload(context: owner, from: url))
            let tickets = try FileManager.default.contentsOfDirectory(atPath: fixture.staging.path)
            XCTAssertEqual(tickets, [ticket.ticketURL.lastPathComponent])
            if cancel { model.cancelSourceDownload(key: owner.key) }
            await snapshot.value
            XCTAssertEqual(model.activeDownloads[owner.key] == nil, cancel)
            XCTAssertEqual(FileManager.default.fileExists(atPath: ticket.ticketURL.path), !cancel)
            XCTAssertEqual(task.state == .running, !cancel)
            if !cancel { model.cancelSourceDownload(key: owner.key) }
        }
    }

    @MainActor
    func testNewSourceTapDuringLookupStartsOnceAfterAnEmptySnapshot() async throws {
        let fixture = try downloadFixture()
        let file = fixture.root.appendingPathComponent("payload")
        try fixture.makeIPA(at: file)
        let data = try Data(contentsOf: file)
        OfflineIPAProtocol.payload.withLock { $0 = data }
        defer { OfflineIPAProtocol.payload.withLock { $0 = Data() } }
        let (model, manager) = fixture.launch()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineIPAProtocol.self]
        let session = URLSession(configuration: config, delegate: manager, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let snapshot = manager.attach(session)
        let finished = expectation(description: "one new user request")
        let complete = try XCTUnwrap(manager.onComplete)
        manager.onComplete = { owner, transfer in
            await complete(owner, transfer)
            finished.fulfill()
        }
        let url = URL(string: "https://fixture.invalid/package.ipa")!
        let owner = IPADownloadContext.source(fixture.context)
        XCTAssertTrue(try manager.startDownload(context: owner, from: url))
        XCTAssertFalse(try manager.startDownload(context: owner, from: url))
        await snapshot.value
        await fulfillment(of: [finished], timeout: 3)
        model.flushPersistence()
        XCTAssertEqual(model.apps.count, 1)
        XCTAssertEqual(model.apps.first?.sourceURL, fixture.source.feedURL)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.staging.path).isEmpty)
    }

    @MainActor
    func testPastedURLUsesTheManagedTransferAndRejectsHTTPFailureBeforeImport() async throws {
        let fixture = try downloadFixture()
        let input = fixture.root.appendingPathComponent("test.ipa")
        try fixture.makeIPA(at: input)
        let data = try Data(contentsOf: input)
        OfflineIPAProtocol.payload.withLock { $0 = data }
        defer { OfflineIPAProtocol.payload.withLock { $0 = Data() } }
        let (model, manager) = fixture.launch()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineIPAProtocol.self]
        let session = URLSession(configuration: config, delegate: manager, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        await manager.attach(session).value
        let finished = expectation(description: "manual background callback")
        let complete = try XCTUnwrap(manager.onComplete)
        manager.onComplete = { owner, download in
            XCTAssertNotNil(owner?.direct)
            await complete(owner, download)
            finished.fulfill()
        }
        let failed = expectation(description: "HTTP error callback")
        let fail = try XCTUnwrap(manager.onFailure)
        manager.onFailure = { owner, error in
            XCTAssertEqual(error as? SignaNetworkError, .httpStatus(404))
            fail(owner, error)
            failed.fulfill()
        }
        model.startBackgroundIPAImport(from: URL(string: "https://fixture.invalid/My%20Demo.ipa?temporary=private-link")!)
        let id = try XCTUnwrap(model.activeIPAImport?.id)
        XCTAssertTrue(model.activeDownloads.isEmpty)
        await fulfillment(of: [finished], timeout: 3)
        model.flushPersistence()
        let app = try XCTUnwrap(model.apps.first)
        XCTAssertEqual(app.id, id)
        XCTAssertEqual(app.ipaURL.lastPathComponent, "My_Demo.ipa")
        XCTAssertEqual(try Data(contentsOf: app.ipaURL), data)
        XCTAssertEqual(app.sourceHostname, "fixture.invalid")
        XCTAssertNil(app.sourceURL)
        XCTAssertNil(app.sourceVersion)
        XCTAssertNil(model.activeIPAImport)
        XCTAssertNil(model.lastIPAImportFailure)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.staging.path).isEmpty)
        model.startBackgroundIPAImport(from: URL(string: "https://fixture.invalid/missing.ipa")!)
        await fulfillment(of: [failed], timeout: 3)
        XCTAssertEqual(model.lastIPAImportFailure, .downloadFailed)
        XCTAssertNil(model.activeIPAImport)
        XCTAssertEqual(model.apps, [app])
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.staging.path).isEmpty)
    }

    @MainActor
    func testPastedURLReconnectRestoresCardAndCancellationInvalidatesTicket() async throws {
        let fixture = try downloadFixture()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.downloadTask(with: fixture.request)
        let (_, old) = fixture.launch()
        let direct = DirectIPAContext(id: UUID(), name: "file.ipa", hostname: "cdn.example")
        try old.register(task, context: .direct(direct))
        let pending = try XCTUnwrap(PendingIPADownload.registered(in: fixture.staging, for: task))
        let encoded = try String(contentsOf: pending.ticketURL, encoding: .utf8)
        XCTAssertFalse(encoded.contains("private-link"))
        let (model, manager) = fixture.launch()
        await manager.reconnect { [task] }.value
        XCTAssertEqual(model.activeIPAImport?.id, direct.id)
        XCTAssertTrue(model.activeDownloads.isEmpty)
        manager.urlSession(session, downloadTask: task, didWriteData: 1, totalBytesWritten: 2, totalBytesExpectedToWrite: 4)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(model.activeIPAImport?.fractionCompleted, 0.5)
        model.cancelActiveIPAImport()
        XCTAssertNil(model.activeIPAImport)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pending.ticketURL.path))
        manager.urlSession(session, task: task, didCompleteWithError: URLError(.cancelled))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertNil(model.lastIPAImportFailure)
        XCTAssertTrue(model.apps.isEmpty)
    }

    @MainActor
    func testRecoveredManualFileKeepsFilenameAndNeverGainsAFeed() async throws {
        let fixture = try downloadFixture()
        let direct = DirectIPAContext(id: UUID(), name: "Demo 2.ipa", hostname: "cdn.example")
        let ticket = PendingIPADownload(in: fixture.staging, request: fixture.request, direct: direct)
        try ticket.save()
        try fixture.makeIPA(at: ticket.stagedURL)
        let (model, manager) = fixture.launch()
        await manager.reconnect { [] }.value
        model.flushPersistence()
        let item = try XCTUnwrap(fixture.store.load(keychainStore: InMemoryKeychainStore())?.apps.first)
        XCTAssertEqual(item.ipaURL.lastPathComponent, "Demo_2.ipa")
        XCTAssertEqual(item.id, direct.id)
        XCTAssertEqual(item.sourceHostname, "cdn.example")
        XCTAssertNil(item.sourceURL)
        XCTAssertNil(item.sourceVersion)
        XCTAssertTrue(model.availableUpdates.isEmpty)
        XCTAssertNil(model.activeIPAImport)
    }

    @MainActor
    func testPrivateDownloadRestoresFromTicketEvenWhenFeedChanged() async throws {
        let fixture = try downloadFixture()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.downloadTask(with: fixture.request)
        let (_, original) = fixture.launch()
        try original.register(task, context: .source(fixture.context))
        let ticket = try XCTUnwrap(PendingIPADownload.registered(in: fixture.staging, for: task))
        let encoded = try String(contentsOf: ticket.ticketURL, encoding: .utf8)
        for text in [encoded, try XCTUnwrap(task.taskDescription)] {
            XCTAssertFalse(text.contains("private-feed"))
            XCTAssertFalse(text.contains("private-link"))
            XCTAssertFalse(text.contains("https:"))
        }
        let wrong = session.downloadTask(with: URL(string: "https://cdn.example/other.ipa")!)
        wrong.taskDescription = task.taskDescription
        XCTAssertThrowsError(try PendingIPADownload.registered(in: fixture.staging, for: wrong))

        let (model, manager) = fixture.launch()
        var source = fixture.source
        source.feed = nil
        model.sources = [try subscription("another-channel"), source]
        model.flushPersistence()
        await manager.reconnect { [task] }.value
        XCTAssertEqual(model.activeDownloads.keys.first, fixture.context.key)
        XCTAssertEqual(model.activeDownloads.count, 1)
        XCTAssertEqual(task.state, .suspended)
        XCTAssertNil(ticket.origin?.resolve(in: [try subscription("another-channel")]))
        manager.cancelDownload(key: fixture.context.key)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ticket.ticketURL.path))
    }
}
