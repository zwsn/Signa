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
        store.save(.init(
            customManifestWorkerURLString: "", defaultCompression: .fastLocalOTA,
            defaultSigningOptions: SigningOptions(), languagePreference: .system,
            knownDeviceUDID: nil, boundOrderUDID: nil, hasCompletedOnboarding: true, didSeedOfficialSource: true,
            selectedIdentityID: identities.first?.id, selectedProfileUUID: nil,
            apps: apps, identities: identities, sources: []
        ))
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

    func testCertificateCommitSupersedesDebounceOnlyAfterDurableWrite() throws {
        let root = try temporaryDirectory()
        let store = SignaStateStore(baseDirectory: root, documentsDirectory: root)
        let keys = InMemoryKeychainStore()
        saveSnapshot(to: store)
        let original = try XCTUnwrap(store.load(keychainStore: keys))
        var changed = original
        changed.selectedIdentityID = "changed"
        store.save(original)
        try store.commitCertificateChange(changed)
        store.flushSync()
        XCTAssertEqual(try store.load(keychainStore: keys)?.selectedIdentityID, "changed")

        let url = root.appendingPathComponent("state-v1.json")
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        store.save(changed)
        XCTAssertThrowsError(try store.commitCertificateChange(original))
        try FileManager.default.removeItem(at: url)
        store.flushSync()
        XCTAssertEqual(try store.load(keychainStore: keys)?.selectedIdentityID, "changed")
    }

    func testMixedStorageRootsKeepPrivateIconsAcrossRepeatedSavesAndMigration() throws {
        let root = try temporaryDirectory()
        let docs = root.appendingPathComponent("Documents", isDirectory: true)
        let support = root.appendingPathComponent("Support", isDirectory: true)
        let store = SignaStateStore(baseDirectory: support, documentsDirectory: docs)
        let fm = FileManager.default
        var items = [ImportedAppItem]()
        for (index, dir) in [docs, support, docs].enumerated() {
            let url = dir.appendingPathComponent("Library/\(index)/demo.ipa")
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([2]).write(to: url)
            items.append(ImportedAppItem(
                displayName: "Demo", bundleIdentifier: "demo.app", version: "\(index)", fileSizeBytes: 1,
                ipaURL: url, iconPNGData: Data([UInt8(index)])
            ))
        }
        saveSnapshot(to: store, apps: items)
        saveSnapshot(to: store, apps: items)
        let keys = InMemoryKeychainStore()
        XCTAssertEqual(try store.load(keychainStore: keys)?.apps, items)
        let moved = docs.appendingPathComponent("Library/1/demo.ipa")
        try fm.moveItem(at: items[1].ipaURL.deletingLastPathComponent(), to: moved.deletingLastPathComponent())
        items[1].ipaURL = moved
        // Only the IPA folders participate in migration, never private icons.
        try fm.createDirectory(at: docs.appendingPathComponent("Icons"), withIntermediateDirectories: true)
        try Data([9]).write(to: docs.appendingPathComponent("Icons/\(items[1].id.uuidString).png"))
        XCTAssertEqual(try store.load(keychainStore: keys)?.apps, items)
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
    func testCancelledRefreshPreservesActiveIdentity() async throws {
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        var identity = SigningFixture.identity([])
        identity.ocspCheckedAt = .distantPast
        model.identities = [identity]
        let task = Task { @MainActor in await model.refreshAllOCSPStatuses() }
        task.cancel()
        await task.value
        XCTAssertEqual(model.identities, [identity])

        struct CancelledTransport: OCSPHTTPTransport {
            func sendOCSPRequest(_ body: Data, to url: URL) async throws -> Data {
                throw URLError(.cancelled)
            }
        }
        let hash = Data(repeating: 1, count: 20)
        let certificate = X509CertificateInfo(
            rawDER: Data(), serialNumber: Data([1]), commonName: "Fixture", teamID: nil,
            issuerRawDER: Data(), issuerNameSHA1: hash, subjectPublicKeyBytes: Data(), subjectPublicKeySHA1: hash,
            notBefore: nil, notAfter: nil, ocspResponderURLs: [try XCTUnwrap(URL(string: "https://ocsp.example/"))],
            sha1Fingerprint: identity.sha1Fingerprint, sha256Fingerprint: identity.id, subjectNameSHA1: hash
        )
        await model.refreshOCSPStatus(using: (certificate, [certificate]), transport: CancelledTransport())
        XCTAssertEqual(model.identities, [identity])
    }

    @MainActor
    func testRefreshAllUpdatesEachIdentityWithoutNetwork() async {
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        model.identities = [
            SigningFixture.identity([], fingerprint256: "missing"),
            SigningFixture.identity([], end: .distantPast, fingerprint256: "expired"),
        ]
        await model.refreshAllOCSPStatuses()
        XCTAssertEqual(model.identities.map(\.ocspStatus), [.unknown(reason: "Certificate data unavailable."), .expired])
        XCTAssertTrue(model.identities.allSatisfy { $0.ocspCheckedAt != nil })
    }

    @MainActor
    func testMissingCertificateDataUpdatesOnlyRequestedIdentityWithoutNetwork() async throws {
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        let identity = try XCTUnwrap(SignaAppViewModel.preview.selectedIdentity)
        model.identities = [identity]
        await model.refreshOCSPStatus(forIdentityID: "other")
        XCTAssertEqual(model.identities, [identity])
        await model.refreshOCSPStatus(forIdentityID: identity.id)
        XCTAssertEqual(model.identities.first?.ocspStatus, .unknown(reason: "Certificate data unavailable."))
        XCTAssertNotNil(model.identities.first?.ocspCheckedAt)
    }

    @MainActor
    func testReimportedProfileReplacesSameUUIDInMemoryAndOnDisk() throws {
        let root = try temporaryDirectory()
        let store = SignaStateStore(baseDirectory: root, documentsDirectory: root)
        let keys = InMemoryKeychainStore()
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: keys, stateStore: store)
        let identity = try XCTUnwrap(SignaAppViewModel.preview.selectedIdentity)
        let original = try XCTUnwrap(identity.profiles.first)
        model.identities = [identity]
        try keys.saveSecret(Data([1]), account: "\(identity.id).p12")
        let plist: [String: Any] = [
            "UUID": original.uuid, "Name": "Updated", "TeamIdentifier": [identity.teamID],
            "DeveloperCertificates": original.developerCertificates, "ExpirationDate": original.expirationDate,
            "Entitlements": ["application-identifier": original.applicationIdentifier]
        ]
        let xml = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let content = DERParser.encodeSequence([
            DERParser.encodeOID("1.2.840.113549.1.7.1"),
            DERParser.encodeExplicitContext(tagNumber: 0, content: DERParser.encodeOctetString(xml))
        ])
        let envelope = DERParser.encodeSequence([
            DERParser.encodeInteger(Data([1])), DERParser.encodeTLV(tag: 0x31, content: Data()), content
        ])
        let data = DERParser.encodeSequence([
            DERParser.encodeOID(CMSUnwrapper.signedDataOID),
            DERParser.encodeExplicitContext(tagNumber: 0, content: envelope)
        ])
        let emptyModel = SignaAppViewModel(
            signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore(), stateStore: store
        )
        XCTAssertThrowsError(try emptyModel.importProvisioningProfile(data: data)) { error in
            XCTAssertEqual(error as? CertificateImportError, .profileDoesNotMatchCertificate(profileName: "Updated"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Profiles").path))
        let updated = try model.importProvisioningProfile(data: data)
        XCTAssertEqual(model.identities.first?.profiles.count, identity.profiles.count)
        XCTAssertEqual(model.identities.first?.profiles.first, updated)
        model.flushPersistence()
        XCTAssertEqual(try store.load(keychainStore: keys)?.identities.first?.profiles.first, updated)
    }

    @MainActor
    func testVersionedCertificateUsesOnlyItsCommittedKeyForRestoreAndRemoval() throws {
        let root = try temporaryDirectory()
        let store = SignaStateStore(baseDirectory: root, documentsDirectory: root)
        let keys = InMemoryKeychainStore()
        var identity = try XCTUnwrap(SignaAppViewModel.preview.selectedIdentity)
        let legacy = identity.materialKey
        XCTAssertEqual(legacy, identity.id)
        identity.materialGeneration = UUID()
        XCTAssertNotEqual(identity.materialKey, identity.id)
        try keys.saveSecret(Data([1]), account: "\(legacy).p12")
        saveSnapshot(to: store, identities: [identity])
        XCTAssertTrue(try XCTUnwrap(store.load(keychainStore: keys)).identities.isEmpty)
        try keys.storeCertificateMaterial(fingerprint: identity.materialKey, p12: Data([2]), password: "test") {}
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: keys, stateStore: store)
        XCTAssertEqual(model.selectedIdentity?.id, legacy)
        XCTAssertEqual(model.selectedIdentity?.materialKey, identity.materialKey)
        let dir = root.appendingPathComponent("Profiles/\(identity.materialKey)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertTrue(model.removeIdentity(id: legacy))
        model.flushPersistence()
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
        XCTAssertNil(try keys.loadSecret(account: "\(identity.materialKey).p12"))
        XCTAssertNil(try keys.loadSecret(account: "\(identity.materialKey).password"))
        XCTAssertTrue(try keys.loadSecret(account: "\(legacy).p12") == Data([1]))
        XCTAssertTrue(try XCTUnwrap(store.load(keychainStore: keys)).identities.isEmpty)
    }

    @MainActor
    func testFailedCertificateDeletionCanBeRetriedWithoutLosingSelection() throws {
        struct FailOnce: KeychainStoreProtocol {
            let store = InMemoryKeychainStore()
            func loadSecret(account: String) throws -> Data? { try store.loadSecret(account: account) }
            func saveSecret(_ data: Data, account: String) throws { try store.saveSecret(data, account: account) }
            func deleteSecret(account: String) throws {
                if account.hasSuffix(".password"), try store.loadSecret(account: "busy") != nil {
                    try store.deleteSecret(account: "busy")
                    throw CocoaError(.fileWriteNoPermission)
                }
                try store.deleteSecret(account: account)
            }
        }
        let root = try temporaryDirectory()
        let keys = FailOnce()
        let store = SignaStateStore(baseDirectory: root, documentsDirectory: root)
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: keys, stateStore: store)
        let identity = try XCTUnwrap(SignaAppViewModel.preview.selectedIdentity)
        let dir = root.appendingPathComponent("Profiles/\(identity.id)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try keys.saveSecret(Data([1]), account: "\(identity.id).p12")
        try keys.saveSecret(Data([2]), account: "\(identity.id).password")
        try keys.saveSecret(Data([3]), account: "busy")
        model.identities = [identity]
        model.selectedIdentityID = identity.id
        XCTAssertFalse(model.removeIdentity(id: identity.id))
        XCTAssertNotNil(model.lastBannerError)
        XCTAssertEqual(model.selectedIdentityID, identity.id)
        XCTAssertEqual(model.identities, [identity])
        XCTAssertNotNil(try keys.loadSecret(account: "\(identity.id).p12"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path))
        XCTAssertTrue(model.removeIdentity(id: identity.id))
        XCTAssertNil(model.lastBannerError)
        XCTAssertNil(model.selectedIdentityID)
        XCTAssertTrue(model.identities.isEmpty)
        XCTAssertNil(try keys.loadSecret(account: "\(identity.id).p12"))
        XCTAssertNil(try keys.loadSecret(account: "\(identity.id).password"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
        model.identities = [identity]
        XCTAssertTrue(model.removeIdentity(id: identity.id), "Already absent items should not prevent retry")
        model.flushPersistence()
    }

    @MainActor
    func testInterruptedCertificateDeletionCanResumeAfterRelaunch() throws {
        struct BusyKey: KeychainStoreProtocol {
            let store = InMemoryKeychainStore()
            func loadSecret(account: String) throws -> Data? { try store.loadSecret(account: account) }
            func saveSecret(_ data: Data, account: String) throws { try store.saveSecret(data, account: account) }
            func deleteSecret(account: String) throws {
                if account.hasSuffix(".p12") { throw CocoaError(.fileWriteNoPermission) }
                try store.deleteSecret(account: account)
            }
        }
        let root = try temporaryDirectory()
        let keys = BusyKey()
        let store = SignaStateStore(baseDirectory: root, documentsDirectory: root)
        let identity = try XCTUnwrap(SignaAppViewModel.preview.selectedIdentity)
        let profileDirectory = root.appendingPathComponent("Profiles/\(identity.id)")
        try FileManager.default.createDirectory(at: profileDirectory, withIntermediateDirectories: true)
        try keys.saveSecret(Data([1]), account: "\(identity.id).p12")
        try keys.saveSecret(Data([2]), account: "\(identity.id).password")
        saveSnapshot(to: store, identities: [identity])
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: keys, stateStore: store)
        XCTAssertFalse(model.removeIdentity(id: identity.id))
        XCTAssertNil(try keys.loadSecret(account: "\(identity.id).password"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: profileDirectory.path))
        model.flushPersistence()
        let retry = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: keys.store, stateStore: store)
        XCTAssertEqual(retry.selectedIdentityID, identity.id)
        XCTAssertTrue(retry.removeIdentity(id: identity.id))
        retry.flushPersistence()
        XCTAssertNil(try keys.loadSecret(account: "\(identity.id).p12"))
        XCTAssertTrue(try XCTUnwrap(store.load(keychainStore: keys)).identities.isEmpty)
    }
}
