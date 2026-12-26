import Foundation
import SignaCore
import XCTest

final class SignaStateStoreTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let keys = InMemoryKeychainStore()
    private var documents: URL { root.appendingPathComponent("Documents", isDirectory: true) }
    private var file: URL { root.appendingPathComponent("state-v1.json") }

    override func setUpWithError() throws {
        try super.setUpWithError()
        try FileManager.default.createDirectory(at: documents.appendingPathComponent("Library"), withIntermediateDirectories: true)
        addTeardownBlock { [root] in try FileManager.default.removeItem(at: root) }
    }

    private func makeStore() -> SignaStateStore {
        SignaStateStore(baseDirectory: root, documentsDirectory: documents)
    }

    private func snapshot(_ marker: String = "initial", apps: [ImportedAppItem] = []) -> SignaStateStore.Snapshot {
        .init(
            customManifestWorkerURLString: "", defaultCompression: .fastLocalOTA,
            defaultSigningOptions: .factoryDefaults, languagePreference: .system,
            hasCompletedOnboarding: true, didSeedOfficialSource: true,
            selectedIdentityID: marker, selectedProfileUUID: "profile-\(marker)",
            apps: apps, identities: [], sources: []
        )
    }

    private func readJSON() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }

    private func app(icon: Data?) throws -> ImportedAppItem {
        let url = documents.appendingPathComponent("Library/\(UUID().uuidString).ipa")
        try Data([1]).write(to: url)
        return ImportedAppItem(
            displayName: "Reader", bundleIdentifier: "org.example.reader", version: "1",
            fileSizeBytes: 1, ipaURL: url, iconPNGData: icon
        )
    }

    private func icon(_ item: ImportedAppItem) -> URL {
        root.appendingPathComponent("Icons/\(item.id.uuidString).png")
    }

    @MainActor
    func testCorruptAndTruncatedSnapshotsDisableWritesUntilAValidRelaunch() throws {
        let item = try app(icon: Data([7]))
        let store = makeStore()
        store.save(snapshot(apps: [item]))
        store.flushSync()
        let good = try Data(contentsOf: file)
        var wrongType = try readJSON()
        wrongType["apps"] = "not an array"
        let corrupt = try JSONSerialization.data(withJSONObject: wrongType)
        for damaged in [Data(), Data([0xFF, 0]), good.prefix(good.count / 2), good.dropLast(), corrupt] {
            try damaged.write(to: file)
            XCTAssertThrowsError(try store.load(keychainStore: keys)) { XCTAssertTrue($0 is DecodingError) }
            let blocked = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: keys, stateStore: store)
            XCTAssertTrue(blocked.apps.isEmpty)
            blocked.completeOnboarding()
            blocked.languagePreference = .arabic
            blocked.apps = [item]
            blocked.flushPersistence()
            store.flushSync()
            XCTAssertEqual(try Data(contentsOf: file), damaged)
            XCTAssertEqual(try Data(contentsOf: icon(item)), item.iconPNGData)
        }

        // Recovery means reading a repaired snapshot on a new launch, not silently resetting it.
        try good.write(to: file, options: .atomic)
        let relaunched = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: keys, stateStore: makeStore())
        XCTAssertEqual(relaunched.apps, [item])
        relaunched.languagePreference = .english
        relaunched.flushPersistence()
        XCTAssertEqual(try makeStore().load(keychainStore: keys)?.languagePreference, .english)
    }

    // Hand-authored legacy payloads must not inherit today's encoder defaults.
    private func legacyState(version: Int) -> [String: Any] {
        var json: [String: Any] = [
            "schemaVersion": version, "manifestWorkerURLString": " https://legacy.example/ota ",
            "defaultCompression": "standardExport", "languagePreference": "simplifiedChinese",
            "boundOrderUDID": "fixture-bound", "selectedIdentityID": "fixture-cert",
            "apps": [[
                "id": UUID().uuidString, "displayName": "Reader", "bundleIdentifier": "org.example.reader",
                "version": "1", "fileSizeBytes": 1, "relativeIPAPath": "Library/reader.ipa",
                "extensions": [], "isSigned": false,
            ] as [String: Any]],
            "identities": [[
                "commonName": "Fixture", "teamID": "fixture-team", "sha1Fingerprint": "fixture-short",
                "sha256Fingerprint": "fixture-cert", "ocspResponderURLs": [], "profileUUIDs": [],
            ] as [String: Any]],
            "sources": [[
                "feedURL": "https://feed.example/apps", "hostname": "feed.example", "name": "Saved feed",
                "lastRefreshedAt": "2025-01-01T00:00:00Z",
            ]],
        ]
        if version == 2 {
            json["customManifestWorkerURLString"] = "\nhttps://custom.example/ota "
            json["knownDeviceUDID"] = "fixture-known"
            json["hasCompletedOnboarding"] = false
            json["didSeedOfficialSource"] = true
            json["defaultSigningOptions"] = [
                "enableFileSharing": true, "removeURLSchemes": false, "allowProMotion": false, "enableGameMode": true,
            ]
        }
        return json
    }

    func testLegacyV1AndV2UpgradeToV3OnlyWithVersionedCredentialsAndRoundTrip() throws {
        let migrated = documents.appendingPathComponent("Library/reader.ipa")
        try Data([1]).write(to: migrated)
        for version in [1, 2] {
            let store = makeStore()
            let original = try JSONSerialization.data(withJSONObject: legacyState(version: version))
            try original.write(to: file)
            try keys.saveSecret(Data([1]), account: "fixture-cert.p12")
            var state = try XCTUnwrap(store.load(keychainStore: keys))
            XCTAssertEqual(try Data(contentsOf: file), original, "Loading must not rewrite the legacy file")
            XCTAssertEqual(state.defaultCompression, .standardExport)
            XCTAssertEqual(state.languagePreference, .simplifiedChinese)
            XCTAssertEqual(state.knownDeviceUDID, version == 1 ? "fixture-bound" : "fixture-known")
            XCTAssertEqual(state.boundOrderUDID, "fixture-bound")
            XCTAssertEqual(state.hasCompletedOnboarding, version == 1)
            XCTAssertEqual(state.didSeedOfficialSource, version == 2)
            XCTAssertEqual(state.customManifestWorkerURLString, version == 1 ? "https://legacy.example/ota" : "https://custom.example/ota")
            let options = SigningOptions(enableFileSharing: true, enableGameMode: true)
            XCTAssertEqual(state.defaultSigningOptions, version == 1 ? .factoryDefaults : options)
            XCTAssertEqual(state.apps.map(\.ipaURL), [migrated])
            XCTAssertEqual(state.sources.map(\.name), ["Saved feed"])
            XCTAssertNotNil(state.sources.first?.lastRefreshedAt)
            var identity = try XCTUnwrap(state.identities.first)
            XCTAssertNil(identity.materialGeneration)
            XCTAssertEqual(identity.materialKey, "fixture-cert")

            store.save(state)
            store.flushSync()
            XCTAssertEqual(try readJSON()["schemaVersion"] as? Int, 2)
            XCTAssertNil(try readJSON()["manifestWorkerURLString"])

            let generation = UUID()
            identity.materialGeneration = generation
            state.identities = [identity]
            try keys.saveSecret(Data([2]), account: "\(identity.materialKey).p12")
            try store.commitCertificateChange(state)
            try keys.deleteSecret(account: "fixture-cert.p12")
            XCTAssertEqual(try readJSON()["schemaVersion"] as? Int, 3)
            let committed = try XCTUnwrap(makeStore().load(keychainStore: keys))
            store.save(committed)
            store.flushSync()
            XCTAssertEqual(try readJSON()["schemaVersion"] as? Int, 3)
            let reloaded = try XCTUnwrap(makeStore().load(keychainStore: keys))
            for restored in [committed, reloaded] {
                XCTAssertEqual(restored.identities, [identity])
                XCTAssertEqual(restored.apps, state.apps)
                XCTAssertEqual(restored.defaultCompression, state.defaultCompression)
                XCTAssertEqual(restored.languagePreference, state.languagePreference)
                XCTAssertEqual(restored.selectedIdentityID, identity.id)
                XCTAssertEqual(restored.knownDeviceUDID, state.knownDeviceUDID)
                XCTAssertEqual(restored.boundOrderUDID, state.boundOrderUDID)
                XCTAssertEqual(restored.defaultSigningOptions, state.defaultSigningOptions)
                XCTAssertEqual(restored.customManifestWorkerURLString, state.customManifestWorkerURLString)
                XCTAssertEqual(restored.sources, state.sources)
                XCTAssertEqual(restored.hasCompletedOnboarding, state.hasCompletedOnboarding)
                XCTAssertEqual(restored.didSeedOfficialSource, state.didSeedOfficialSource)
            }
        }
    }

    @MainActor
    func testOfflineRelaunchPreservesCachedFeedAndSignedVerificationDetailsInV3() async throws {
        let feedURL = try XCTUnwrap(URL(string: "https://feed.example/apps"))
        let data = Data("""
        {"name":"Saved","apps":[
            {"name":"Reader","bundleIdentifier":"org.example.reader","version":"2","downloadURL":"https://cdn.example/r.ipa"}
        ],"dylibs":[{"name":"Helper","downloadURL":"https://cdn.example/helper.dylib"},{"name":"Incomplete"}],
        "featuredApps":["org.example.reader"],"news":[{"title":"Update","identifier":"update"}]}
        """.utf8)
        let feed = try UniversalSourceParser.parse(data: data, sourceURL: feedURL)
        guard case .partial(1, _) = feed.compatibility else { return XCTFail("Expected a partially usable feed") }
        XCTAssertEqual(feed.dylibs.count, 1)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let source = SubscribedSource(
            feedURL: feedURL, hostname: feed.sourceHostname, name: feed.name, lastRefreshedAt: date, feed: feed
        )
        let outcomes: [VerificationCheckOutcome] = [
            .passed(detail: "OK"), .failed(reason: "Mismatch", repair: "Retry"), .unknown(reason: "Offline"), .notRun,
        ]
        let report = VerificationReport(checks: VerificationCheckKind.allCases.enumerated().map { index, kind in
            VerificationCheck(kind: kind, outcome: outcomes[index % outcomes.count])
        })
        let signed = documents.appendingPathComponent("Signed/Reader.ipa")
        try FileManager.default.createDirectory(at: signed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: signed)
        let item = ImportedAppItem(
            displayName: "Reader", bundleIdentifier: SigningFixture.bundle, version: "1", fileSizeBytes: 1,
            ipaURL: signed, extensions: SigningFixture.app(extensions: [SigningFixture.bundle + ".widget"]).extensions,
            isSigned: true, signedDate: date, sourceHostname: feed.sourceHostname, sourceURL: feedURL,
            sourceVersion: "2", lastVerificationReport: report
        )
        var identity = SigningFixture.identity([])
        identity.materialGeneration = UUID()
        try keys.saveSecret(Data([1]), account: "\(identity.materialKey).p12")
        let writer = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: keys, stateStore: makeStore())
        writer.identities = [identity]
        writer.apps = [item]
        writer.sources = [source]
        writer.flushPersistence()
        XCTAssertEqual(try readJSON()["schemaVersion"] as? Int, 3)

        let offline = SignaAppViewModel(
            signingEngine: PendingSigningEngine(), keychainStore: keys, stateStore: makeStore(),
            sourceDataLoader: { _ in throw URLError(.notConnectedToInternet) }
        )
        await offline.refreshSourcesOnLaunchIfNeeded()
        XCTAssertEqual(offline.sources, [source])
        XCTAssertEqual(offline.apps, [item])
        XCTAssertEqual(offline.apps.first?.lastVerificationReport?.isVerified, false)
        offline.languagePreference = .arabic
        offline.flushPersistence()
        let after = try XCTUnwrap(makeStore().load(keychainStore: keys))
        XCTAssertEqual(after.sources, [source])
        XCTAssertEqual(after.apps, [item])
        XCTAssertEqual(after.identities.first?.materialGeneration, identity.materialGeneration)
    }

    func testLegacyDefaultWorkerIsNotRestoredAsAnOverrideAndEmptyStateDoesNotSkipOnboarding() throws {
        var legacy = legacyState(version: 1)
        legacy["manifestWorkerURLString"] = " \(SignaDefaults.manifestWorkerURL)\n"
        legacy["apps"] = []
        legacy["identities"] = []
        legacy["sources"] = []
        try JSONSerialization.data(withJSONObject: legacy).write(to: file)
        let restored = try XCTUnwrap(makeStore().load(keychainStore: keys))
        XCTAssertEqual(restored.customManifestWorkerURLString, "")
        XCTAssertFalse(restored.hasCompletedOnboarding)
    }

    func testAtomicReplacementKeepsAnOpenReaderOnThePreviousCompleteSnapshot() throws {
        let store = makeStore()
        store.save(snapshot("old"))
        store.flushSync()
        let original = try Data(contentsOf: file)
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        store.save(snapshot("superseded"))
        store.save(snapshot("latest"))
        store.flushSync()
        XCTAssertEqual(try reader.readToEnd(), original)
        let current = try XCTUnwrap(makeStore().load(keychainStore: keys))
        XCTAssertEqual(current.selectedIdentityID, "latest")
        XCTAssertEqual(current.selectedProfileUUID, "profile-latest")
    }

    @MainActor
    func testConcurrentFlushesPublishWholeSnapshotsAndCompleteOnceBeforeTheFinalBarrier() async throws {
        let store = makeStore()
        let url = file
        let count = 24
        let finished = expectation(description: "all concurrent callbacks")
        finished.expectedFulfillmentCount = count
        finished.assertForOverFulfill = true
        @MainActor final class Callbacks { var received = Set<Int>() }
        let callbacks = Callbacks()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<count {
                let candidate = snapshot("value-\(index)")
                group.addTask {
                    store.save(candidate)
                    if index.isMultiple(of: 2) { store.flushSync() }
                    store.flush {
                        XCTAssertTrue(Thread.isMainThread)
                        XCTAssertTrue(callbacks.received.insert(index).inserted)
                        // Another writer may already have won, but the fields must come from a single save.
                        do {
                            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
                            let id = try XCTUnwrap(json["selectedIdentityID"] as? String)
                            XCTAssertEqual(json["selectedProfileUUID"] as? String, "profile-\(id)")
                        } catch { XCTFail("Incomplete snapshot: \(error)") }
                        finished.fulfill()
                    }
                }
            }
        }
        let barrier = expectation(description: "final flush")
        store.save(snapshot("final"))
        store.flush { barrier.fulfill() }
        let result = await XCTWaiter.fulfillment(of: [finished, barrier], timeout: 5, enforceOrder: true)
        XCTAssertEqual(result, .completed)
        XCTAssertEqual(callbacks.received, Set(0..<count))
        XCTAssertEqual(try makeStore().load(keychainStore: keys)?.selectedIdentityID, "final")
    }

    func testIconsRoundTripIndependentlyAndMissingOrEmptyIconsDoNotDropApps() throws {
        let items = try [app(icon: Data([7, 9])), app(icon: Data()), app(icon: nil)]
        let store = makeStore()
        store.save(snapshot(apps: items))
        store.flushSync()
        XCTAssertEqual(try Data(contentsOf: icon(items[0])), items[0].iconPNGData)
        for item in items.dropFirst() { XCTAssertFalse(FileManager.default.fileExists(atPath: icon(item).path)) }
        let restored = try XCTUnwrap(makeStore().load(keychainStore: keys))
        XCTAssertEqual(restored.apps.map(\.iconPNGData), [items[0].iconPNGData, nil, nil])
        try FileManager.default.removeItem(at: icon(items[0]))
        let missing = try XCTUnwrap(makeStore().load(keychainStore: keys))
        XCTAssertEqual(missing.apps.map(\.id), items.map(\.id))
        XCTAssertTrue(missing.apps.allSatisfy { $0.iconPNGData == nil })
    }

    @MainActor
    func testRemovingAnAppDeletesOnlyItsOwnIconAndLibraryFile() throws {
        let deleted = try app(icon: Data([1]))
        let kept = try app(icon: Data([2]))
        let store = makeStore()
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: keys, stateStore: store)
        model.apps = [deleted, kept]
        model.flushPersistence()
        XCTAssertTrue(FileManager.default.fileExists(atPath: icon(deleted).path))
        model.removeApp(id: deleted.id)
        model.flushPersistence()
        XCTAssertNil(model.lastBannerError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: icon(deleted).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: deleted.ipaURL.path))
        XCTAssertEqual(try makeStore().load(keychainStore: keys)?.apps, [kept])
    }

    func testKnownOrphanCleanupIsIdempotentAndLeavesUnrelatedIconsAlone() throws {
        let lost = try app(icon: Data([1]))
        let kept = try app(icon: Data([2]))
        let store = makeStore()
        store.save(snapshot(apps: [lost, kept]))
        store.flushSync()
        try FileManager.default.removeItem(at: lost.ipaURL)
        let restored = try XCTUnwrap(makeStore().load(keychainStore: keys))
        XCTAssertEqual(restored.apps, [kept])
        store.save(restored)
        store.flushSync()
        let other = root.appendingPathComponent("Icons/custom.png")
        try Data([3]).write(to: other)
        store.removeAppArtifacts(for: lost.id)
        store.removeAppArtifacts(for: lost.id)
        store.flushSync()
        XCTAssertFalse(FileManager.default.fileExists(atPath: icon(lost).path))
        XCTAssertEqual(try Data(contentsOf: icon(kept)), kept.iconPNGData)
        XCTAssertEqual(try Data(contentsOf: other), Data([3]))
    }
}
