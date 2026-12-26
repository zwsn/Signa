import Foundation
import SignaCore
import SignaEngine
import XCTest

extension SignaAppTests {
    func subscription(_ channel: String, oldIPA: String = "old") throws -> SubscribedSource {
        let url = URL(string: "https://feed.example/index?channel=\(channel)")!
        let data = Data("""
        {"apps":[{"name":"Demo","bundleIdentifier":"example.demo","versions":[
            {"version":"2","downloadURL":"https://cdn.example/latest.ipa"},
            {"version":"1","downloadURL":"https://cdn.example/\(oldIPA).ipa"}
        ]}]}
        """.utf8)
        let feed = try UniversalSourceParser.parse(data: data, sourceURL: url)
        return SubscribedSource(feedURL: url, hostname: feed.sourceHostname, name: channel, feed: feed)
    }

    @MainActor
    func testRelaunchedDownloadRestoresOnlyUnambiguousVersionAndURL() throws {
        let a = try subscription("stable")
        let b = try subscription("beta", oldIPA: "beta")
        let entry = try XCTUnwrap(a.feed?.apps.first)
        let context = SourceDownloadContext(entry: entry, version: "1")
        let other = SourceDownloadContext(entry: try XCTUnwrap(b.feed?.apps.first), version: "1")
        let url = try XCTUnwrap(entry.versions.last?.downloadURL)
        XCTAssertNotEqual(context.key, other.key)
        XCTAssertFalse(context.taskDescription.contains("channel"))
        func restore(_ url: URL, _ sources: [SubscribedSource]) -> SourceDownloadContext? {
            SourceDownloadContext.restore(description: context.taskDescription, originalURL: url, sources: sources)
        }
        let restored = try XCTUnwrap(restore(url, [b, a]))
        XCTAssertEqual(restored.sourceURL, a.feedURL)
        XCTAssertEqual(restored.version, "1")
        XCTAssertEqual(restored.key, context.key)
        XCTAssertNil(restore(url, [b]))
        XCTAssertNil(restore(entry.downloadURL, [a]))
        XCTAssertNil(restore(url, [a, try subscription("same-asset")]))
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        model.activeDownloads[context.key] = context.initialState
        XCTAssertNil(model.activeDownload(for: try XCTUnwrap(b.feed?.apps.first), version: "1"))
        XCTAssertEqual(model.activeDownload(for: entry, version: "1")?.key, context.key)
    }

    @MainActor
    func testBackgroundCompletionWaitsForStagedImportAndStateWrite() async throws {
        let root = try temporaryDirectory()
        let staging = root.appendingPathComponent("Downloads", isDirectory: true)
        let keys = InMemoryKeychainStore()
        let store = SignaStateStore(baseDirectory: root, documentsDirectory: root)
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: keys, stateStore: store)
        let manager = BackgroundIPADownloadManager(stagingRoot: staging)
        model.wireBackgroundDownloadCallbacks(manager)
        model.sources = [try subscription("stable")]
        let entry = try XCTUnwrap(model.sources[0].feed?.apps.first)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        // Never resume a real request. Deliver the system callbacks ourselves.
        let task = session.downloadTask(with: entry.downloadURL)
        task.taskDescription = SourceDownloadContext(entry: entry, version: "2").taskDescription
        let location = root.appendingPathComponent("temporary-download")
        try Data([1, 2, 3]).write(to: location)
        let importing = expectation(description: "import started")
        let finished = expectation(description: "background callback after save")
        var resume: CheckedContinuation<Void, Never>?
        var completionCount = 0
        manager.onComplete = { context, file in
            XCTAssertEqual(context?.source?.sourceURL, entry.sourceURL)
            await withCheckedContinuation { continuation in
                resume = continuation
                importing.fulfill()
            }
            let saved = root.appendingPathComponent("saved.ipa")
            do {
                try FileManager.default.moveItem(at: file.stagedURL, to: saved)
            } catch {
                XCTFail("Staged file disappeared during import: \(error)")
            }
            model.apps = [ImportedAppItem(
                displayName: entry.name, bundleIdentifier: entry.bundleIdentifier, version: entry.version,
                fileSizeBytes: 3, ipaURL: saved, sourceURL: context?.source?.sourceURL
            )]
        }
        manager.registerBackgroundCompletionHandler(identifier: BackgroundIPADownloadManager.identifier) {
            completionCount += 1
            finished.fulfill()
        }
        manager.urlSession(session, downloadTask: task, didFinishDownloadingTo: location)
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.path))
        manager.urlSession(session, task: task, didCompleteWithError: nil)
        manager.urlSessionDidFinishEvents(forBackgroundURLSession: session)
        await fulfillment(of: [importing], timeout: 2)
        try ManagedIPAStorage(store: store, temporary: root).clearDisposableCache(
            before: Date(), activeJobID: nil, includeStalePicks: true
        )
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path).count, 1)
        XCTAssertEqual(completionCount, 0)
        resume?.resume()
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(completionCount, 1)
        XCTAssertEqual(try store.load(keychainStore: keys)?.apps.first?.sourceURL, entry.sourceURL)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
    }

    @MainActor
    func testCancelledRestoredTaskCannotConsumeReplacementAndLateHandlerIsDelivered() async throws {
        let staging = try temporaryDirectory()
        let manager = BackgroundIPADownloadManager(stagingRoot: staging)
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        model.wireBackgroundDownloadCallbacks(manager)
        model.sources = [try subscription("stable")]
        let entry = try XCTUnwrap(model.sources[0].feed?.apps.first)
        let context = SourceDownloadContext(entry: entry, version: entry.version)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let first = session.downloadTask(with: entry.downloadURL)
        let second = session.downloadTask(with: entry.downloadURL)
        first.taskDescription = context.taskDescription
        second.taskDescription = context.taskDescription
        manager.onComplete = { _, _ in XCTFail("Cancelled import") }
        manager.urlSession(session, downloadTask: first, didWriteData: 1, totalBytesWritten: 1, totalBytesExpectedToWrite: 4)
        await drainMainQueue()
        XCTAssertEqual(model.activeDownload(for: entry)?.fractionCompleted, 0.25)
        manager.cancelDownload(key: context.key)
        model.activeDownloads.removeAll()
        manager.urlSession(session, downloadTask: second, didWriteData: 2, totalBytesWritten: 2, totalBytesExpectedToWrite: 4)
        let location = staging.appendingPathComponent("old-download")
        try Data([3]).write(to: location)
        manager.urlSession(session, downloadTask: first, didFinishDownloadingTo: location)
        manager.urlSession(session, task: first, didCompleteWithError: nil)
        await drainMainQueue()
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
        XCTAssertEqual(model.activeDownload(for: entry)?.fractionCompleted, 0.5)
        XCTAssertTrue(model.downloadErrors.isEmpty)
        manager.urlSession(session, task: second, didCompleteWithError: URLError(.timedOut))
        manager.urlSessionDidFinishEvents(forBackgroundURLSession: session)
        await drainMainQueue()
        XCTAssertNil(model.activeDownload(for: entry))
        XCTAssertNotNil(model.downloadErrors[context.key])
        var calls = 0
        manager.registerBackgroundCompletionHandler(identifier: BackgroundIPADownloadManager.identifier) { calls += 1 }
        XCTAssertEqual(calls, 1)
        manager.registerBackgroundCompletionHandler(identifier: BackgroundIPADownloadManager.identifier) { calls += 1 }
        XCTAssertEqual(calls, 1, "A previous event cannot satisfy the next batch")
        manager.urlSessionDidFinishEvents(forBackgroundURLSession: session)
        await drainMainQueue()
        XCTAssertEqual(calls, 2)
    }

    @MainActor
    func testRestoredIPAIsInspectedAndIndexedBeforeReportingCompletion() async throws {
        let root = try temporaryDirectory()
        let store = SignaStateStore(baseDirectory: root.appendingPathComponent("Support"), documentsDirectory: root.appendingPathComponent("Documents"))
        let keys = InMemoryKeychainStore()
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: keys, stateStore: store)
        let manager = BackgroundIPADownloadManager(stagingRoot: try temporaryDirectory())
        model.wireBackgroundDownloadCallbacks(manager)
        model.sources = [try subscription("stable")]
        let entry = try XCTUnwrap(model.sources[0].feed?.apps.first)
        let archive = root.appendingPathComponent("fixture")
        let app = archive.appendingPathComponent("Payload/Demo.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": entry.bundleIdentifier, "CFBundleShortVersionString": "1.0"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))
        let location = root.appendingPathComponent("incoming")
        try FastIPAArchive.archive(directory: archive, to: location)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.downloadTask(with: try XCTUnwrap(entry.versions.last?.downloadURL))
        task.taskDescription = SourceDownloadContext(entry: entry, version: "1").taskDescription
        let finished = expectation(description: "saved before system callback")
        manager.registerBackgroundCompletionHandler(identifier: BackgroundIPADownloadManager.identifier) { finished.fulfill() }
        manager.urlSession(session, downloadTask: task, didFinishDownloadingTo: location)
        manager.urlSession(session, task: task, didCompleteWithError: nil)
        manager.urlSessionDidFinishEvents(forBackgroundURLSession: session)
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertNil(model.lastBannerError)
        let item = try XCTUnwrap(store.load(keychainStore: keys)?.apps.first)
        XCTAssertEqual(item.sourceURL, entry.sourceURL)
        XCTAssertEqual(item.sourceVersion, "1")
        XCTAssertEqual(item.version, "1.0")
        XCTAssertTrue(item.ipaURL.path.hasPrefix(store.documentsDirectory.path + "/Library/"))
        XCTAssertEqual(model.libraryMatch(for: entry), .updateAvailable(existing: item))
        model.removeApp(id: item.id)
        model.flushPersistence()
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.ipaURL.deletingLastPathComponent().path))
    }

    @MainActor
    func testFailedTerminalEventReclaimsTheStagedFileWithoutImport() async throws {
        let directory = try temporaryDirectory()
        let manager = BackgroundIPADownloadManager(stagingRoot: directory)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.downloadTask(with: URL(string: "https://cdn.example/demo.ipa")!)
        let location = directory.appendingPathComponent("unfinished")
        try Data([0]).write(to: location)
        var errors = [URLError.Code]()
        manager.onComplete = { _, _ in XCTFail("Network error reported as success") }
        manager.onFailure = { _, error in
            if let error = error as? URLError { errors.append(error.code) }
        }
        manager.urlSession(session, downloadTask: task, didFinishDownloadingTo: location)
        manager.urlSession(session, task: task, didCompleteWithError: URLError(.networkConnectionLost))
        await drainMainQueue()
        XCTAssertEqual(errors, [.networkConnectionLost])
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @MainActor
    func testStartupReattachesExistingDownloadsWithoutAProgressCallbackOrNetworkRequest() async throws {
        let manager = BackgroundIPADownloadManager(stagingRoot: try temporaryDirectory())
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        model.wireBackgroundDownloadCallbacks(manager)
        model.sources = [try subscription("stable")]
        let entry = try XCTUnwrap(model.sources[0].feed?.apps.first)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let first = session.downloadTask(with: entry.downloadURL)
        let second = session.downloadTask(with: try XCTUnwrap(entry.versions.last?.downloadURL))
        first.taskDescription = SourceDownloadContext(entry: entry, version: "2").taskDescription
        second.taskDescription = SourceDownloadContext(entry: entry, version: "1").taskDescription

        await manager.reconnect { [first, second, session.dataTask(with: entry.downloadURL)] }.value
        let recovered = try XCTUnwrap(model.activeDownload(for: entry))
        XCTAssertNil(recovered.fractionCompleted)
        XCTAssertNotNil(model.activeDownload(for: entry, version: "1"))
        XCTAssertEqual(first.state, .suspended, "Restoration must not start a replacement transfer")
        XCTAssertFalse(try manager.startDownload(context: .source(SourceDownloadContext(entry: entry, version: "2")), from: entry.downloadURL))
        manager.cancelDownload(key: recovered.key)
        XCTAssertNotEqual(first.state, .suspended)
        XCTAssertEqual(second.state, .suspended)
    }

    @MainActor
    func testTaskSnapshotCannotRewindProgressOrResurrectFinishedDownloads() async throws {
        let manager = BackgroundIPADownloadManager(stagingRoot: try temporaryDirectory())
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        model.wireBackgroundDownloadCallbacks(manager)
        model.sources = [try subscription("stable")]
        let entry = try XCTUnwrap(model.sources[0].feed?.apps.first)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let active = session.downloadTask(with: entry.downloadURL)
        let ended = session.downloadTask(with: try XCTUnwrap(entry.versions.last?.downloadURL))
        active.taskDescription = SourceDownloadContext(entry: entry, version: "2").taskDescription
        ended.taskDescription = SourceDownloadContext(entry: entry, version: "1").taskDescription
        var finished = false
        manager.registerBackgroundCompletionHandler(identifier: BackgroundIPADownloadManager.identifier) { finished = true }
        await manager.reconnect {
            manager.urlSession(session, downloadTask: active, didWriteData: 1, totalBytesWritten: 3, totalBytesExpectedToWrite: 4)
            manager.urlSession(session, task: ended, didCompleteWithError: URLError(.timedOut))
            manager.urlSessionDidFinishEvents(forBackgroundURLSession: session)
            await self.drainMainQueue()
            XCTAssertFalse(finished)
            return [active, ended]
        }.value
        XCTAssertTrue(finished)
        XCTAssertEqual(model.activeDownload(for: entry)?.fractionCompleted, 0.75)
        XCTAssertNil(model.activeDownload(for: entry, version: "1"))
        XCTAssertNotNil(model.downloadErrors[model.downloadKey(for: entry, version: "1")])
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
