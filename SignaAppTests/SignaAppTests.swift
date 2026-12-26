import Foundation
import SignaCore
import XCTest

// The hostless target builds the app's logic without linking its UIKit views.
@MainActor
enum SignaHaptics {
    static func downloadStarted() {}
    static func downloadCompleted() {}
    static func downloadCancelled() {}
    static func downloadFailed() {}
}

final class SignaAppTests: XCTestCase {
    func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    func saveSnapshot(to store: SignaStateStore, identities: [CertificateIdentity] = [], apps: [ImportedAppItem] = []) {
        store.save(
            customManifestWorkerURLString: "", defaultCompression: .fastLocalOTA, languagePreference: .system,
            knownDeviceUDID: nil, boundOrderUDID: nil, hasCompletedOnboarding: true, didSeedOfficialSource: true,
            selectedIdentityID: identities.first?.id, selectedProfileUUID: nil,
            apps: apps, identities: identities, sources: []
        )
        store.flushSync()
    }

    func testStateRoundTripUsesRelativeDocumentPaths() throws {
        let root = try temporaryDirectory()
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let store = SignaStateStore(baseDirectory: root, documentsDirectory: documents)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let url = documents.appendingPathComponent("demo.ipa")
        try Data([1, 2]).write(to: url)
        let item = ImportedAppItem(displayName: "Demo", bundleIdentifier: "demo.app", version: "1", fileSizeBytes: 2, ipaURL: url)
        saveSnapshot(to: store, apps: [item])
        let data = try Data(contentsOf: root.appendingPathComponent("state-v1.json"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(root.path))
        let restored = try XCTUnwrap(store.load(keychainStore: InMemoryKeychainStore()))
        XCTAssertTrue(restored.hasCompletedOnboarding)
        XCTAssertEqual(restored.apps.first?.id, item.id)
        XCTAssertEqual(restored.apps.first?.ipaURL, url)
    }

    @MainActor
    func testOnlyMissingStateAllowsFirstLaunchWrites() throws {
        let root = try temporaryDirectory()
        let store = SignaStateStore(baseDirectory: root, documentsDirectory: root)
        let url = root.appendingPathComponent("state-v1.json")
        let keys = InMemoryKeychainStore()
        XCTAssertNil(try store.load(keychainStore: keys))
        let first = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: keys, stateStore: store)
        first.completeOnboarding()
        first.flushPersistence()
        XCTAssertTrue(try XCTUnwrap(store.load(keychainStore: keys)).hasCompletedOnboarding)

        let initial = try Data(contentsOf: url)
        var future = try XCTUnwrap(JSONSerialization.jsonObject(with: initial) as? [String: Any])
        future["schemaVersion"] = 999
        for bytes in [Data("{".utf8), try JSONSerialization.data(withJSONObject: future)] {
            try bytes.write(to: url)
            XCTAssertThrowsError(try store.load(keychainStore: keys))
            let blocked = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: keys, stateStore: store)
            blocked.completeOnboarding()
            blocked.languagePreference = .english
            blocked.flushPersistence()
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        XCTAssertThrowsError(try store.load(keychainStore: keys))
    }

    func testTemporaryKeychainFailureDoesNotEraseCertificateMetadata() throws {
        struct UnavailableStore: KeychainStoreProtocol {
            func loadSecret(account: String) throws -> Data? { throw CocoaError(.fileReadNoPermission) }
            func saveSecret(_ data: Data, account: String) throws { XCTFail("Unexpected write") }
            func deleteSecret(account: String) throws { XCTFail("Unexpected delete") }
        }
        let root = try temporaryDirectory()
        let store = SignaStateStore(baseDirectory: root, documentsDirectory: root)
        let identity = CertificateIdentity(
            commonName: "Demo", teamID: "Test", sha1Fingerprint: "abcd", sha256Fingerprint: "abc123",
            notBefore: nil, notAfter: nil, ocspResponderURLs: []
        )
        saveSnapshot(to: store, identities: [identity])
        let restored = try XCTUnwrap(store.load(keychainStore: UnavailableStore()))
        XCTAssertEqual(restored.identities.map(\.id), [identity.id])
        saveSnapshot(to: store, identities: restored.identities)
        let keys = InMemoryKeychainStore()
        XCTAssertTrue(try XCTUnwrap(store.load(keychainStore: keys)).identities.isEmpty)
        try keys.saveSecret(Data([1]), account: "\(identity.id).p12")
        XCTAssertEqual(try store.load(keychainStore: keys)?.identities.first?.id, identity.id)
    }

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
    func testInjectedModelDoesNotSeedOrRefreshRealSources() {
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        XCTAssertTrue(model.sources.isEmpty)
        XCTAssertTrue(model.refreshingSourceIDs.isEmpty)
        XCTAssertFalse(model.isSigningInProgress)
    }
}
