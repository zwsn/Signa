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

    @MainActor
    func testSignedInstallRejectsChangedSizeAndNewerModificationDate() async throws {
        let root = try temporaryDirectory()
        let url = root.appendingPathComponent("signed.ipa")
        try Data([1, 2, 3]).write(to: url)
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        model.customManifestWorkerURLString = "https://worker.example"
        defer { model.stopLocalServer() }
        let checks: [VerificationCheckKind] = [
            .embeddedProfile, .teamAndCertificate, .codeSignature, .profileValidity,
            .bundleIdentifierMatch, .extensionsIntegrity
        ]
        var item = ImportedAppItem(
            displayName: "Demo", bundleIdentifier: "demo.app", version: "1", fileSizeBytes: 4,
            ipaURL: url, isSigned: true, signedDate: Date(),
            lastVerificationReport: VerificationReport(checks: checks.map { VerificationCheck(kind: $0, outcome: .passed(detail: "test")) })
        )
        for (size, date) in [(Int64(4), Date()), (3, Date().addingTimeInterval(-60))] {
            item.fileSizeBytes = size
            item.signedDate = date
            do {
                _ = try await model.prepareLocalOTAInstall(for: item)
                XCTFail("Changed file accepted")
            } catch {
                XCTAssertEqual(error as? LocalOTAInstallError, .unverifiedPackage)
            }
            XCTAssertFalse(model.isServingLocalOTA)
            XCTAssertNil(model.lastOTAInstallURL)
        }
        item.signedDate = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        _ = try await model.prepareLocalOTAInstall(for: item)
        XCTAssertTrue(model.isServingLocalOTA)
    }

    @MainActor
    func testReusingSigningJobTracksPublishedSizeForBothLargerAndSmallerOutputs() async throws {
        struct RepackingEngine: SignaSigningEngineProtocol {
            let output: URL
            func sign(
                _ request: SigningRequest,
                onProgress: @escaping @Sendable (SigningJobSnapshot) -> Void
            ) async throws -> SigningJobSnapshot {
                let kinds: [VerificationCheckKind] = [
                    .embeddedProfile, .teamAndCertificate, .codeSignature, .profileValidity,
                    .bundleIdentifierMatch, .extensionsIntegrity
                ]
                let report = VerificationReport(checks: kinds.map { VerificationCheck(kind: $0, outcome: .passed(detail: "test")) })
                return SigningJobSnapshot(
                    appName: request.displayName, bundleIdentifier: request.bundleIdentifier, version: request.version,
                    fileSizeBytes: request.app.fileSizeBytes, phase: .package, fractionCompleted: 1, canCancel: false,
                    verificationReport: report, signedIPAURL: output
                )
            }
            func cancel(jobID: UUID) async {}
        }
        let sample = SignaAppViewModel.preview
        for originalSize: Int64 in [1, 5] {
            let root = try temporaryDirectory()
            let url = root.appendingPathComponent("output.ipa")
            try Data([1, 2, 3]).write(to: url)
            let store = SignaStateStore(baseDirectory: root, documentsDirectory: root)
            let model = SignaAppViewModel(
                signingEngine: RepackingEngine(output: url), keychainStore: InMemoryKeychainStore(), stateStore: store
            )
            defer { model.stopLocalServer(); store.flushSync() }
            model.customManifestWorkerURLString = "https://worker.example"
            var app = try XCTUnwrap(sample.apps.first)
            app.fileSizeBytes = originalSize
            await model.startSigning(SigningRequest(
                app: app, displayName: app.displayName, bundleIdentifier: app.bundleIdentifier, version: app.version,
                identity: try XCTUnwrap(sample.selectedIdentity), profile: try XCTUnwrap(sample.selectedProfile)
            ))
            let signed = try XCTUnwrap(model.apps.first)
            let jobID = try XCTUnwrap(model.activeSigningJob?.jobID)
            XCTAssertEqual(signed.fileSizeBytes, 3)
            let installURL = try await model.prepareLocalOTAInstall(for: signed)
            XCTAssertTrue(model.handleInstallOpenResult(for: installURL, accepted: true))
            var job = try XCTUnwrap(model.activeSigningJob)
            XCTAssertEqual(job.jobID, jobID)
            XCTAssertEqual(job.fileSizeBytes, signed.fileSizeBytes)
            job.bytesTransferred = 2
            XCTAssertFalse(SignaLiveActivityState(from: job).transferCompleted)
            job.bytesTransferred = 3
            XCTAssertTrue(SignaLiveActivityState(from: job).transferCompleted)
        }
    }

    @MainActor
    func testInstallOpenResultAffectsOnlyItsSessionEvenWhenResendingTheSameIPA() async throws {
        let url = try temporaryDirectory().appendingPathComponent("same.ipa")
        try Data([1, 2, 3]).write(to: url)
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        model.customManifestWorkerURLString = "https://worker.example"
        defer { model.stopLocalServer() }
        let checks: [VerificationCheckKind] = [
            .embeddedProfile, .teamAndCertificate, .codeSignature, .profileValidity,
            .bundleIdentifierMatch, .extensionsIntegrity
        ]
        let item = ImportedAppItem(
            displayName: "Demo", bundleIdentifier: "demo.app", version: "1", fileSizeBytes: 3,
            ipaURL: url, isSigned: true, signedDate: Date(),
            lastVerificationReport: VerificationReport(checks: checks.map { VerificationCheck(kind: $0, outcome: .passed(detail: "test")) })
        )
        let original = try await model.prepareLocalOTAInstall(for: item)
        let jobID = try XCTUnwrap(model.activeSigningJob?.jobID)
        let retry = try await model.prepareLocalOTAInstall(for: item)
        XCTAssertEqual(model.activeSigningJob?.jobID, jobID)
        XCTAssertNotEqual(original, retry)
        XCTAssertFalse(model.handleInstallOpenResult(for: original, accepted: true))
        XCTAssertEqual(model.activeSigningJob?.sentToiOS, false)
        XCTAssertFalse(model.handleInstallOpenResult(for: original, accepted: false))
        XCTAssertTrue(model.isServingLocalOTA)
        XCTAssertEqual(model.lastOTAInstallURL, retry)

        XCTAssertTrue(model.handleInstallOpenResult(for: retry, accepted: true))
        XCTAssertEqual(model.activeSigningJob?.sentToiOS, true)
        XCTAssertFalse(model.handleInstallOpenResult(for: retry, accepted: false))
        XCTAssertTrue(model.isServingLocalOTA)
        let rejected = try await model.prepareLocalOTAInstall(for: item)
        XCTAssertTrue(model.handleInstallOpenResult(for: rejected, accepted: false))
        XCTAssertFalse(model.isServingLocalOTA)
        XCTAssertNil(model.lastOTAInstallURL)
        XCTAssertFalse(model.handleInstallOpenResult(for: rejected, accepted: true))
        XCTAssertEqual(model.activeSigningJob?.sentToiOS, false)
    }

    @MainActor
    func testReplacingLocalInstallKeepsOnlyLastSession() async throws {
        let root = try temporaryDirectory()
        let url = root.appendingPathComponent("sample.ipa")
        try Data([1, 2, 3]).write(to: url)
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        model.customManifestWorkerURLString = "https://worker.example"
        defer { model.stopLocalServer() }
        let first = Task { @MainActor in
            try await model.prepareLocalOTAInstall(ipaURL: url, bundleIdentifier: "demo.first", version: "1", title: "First")
        }
        let second = Task { @MainActor in
            try await model.prepareLocalOTAInstall(ipaURL: url, bundleIdentifier: "demo.second", version: "1", title: "Second")
        }
        _ = await first.result
        let installed = try await second.value
        XCTAssertEqual(model.lastOTAInstallURL, installed)
        XCTAssertTrue(model.isServingLocalOTA)
        model.stopLocalServer()
        model.stopLocalServer()
        XCTAssertNil(model.lastOTAInstallURL)
        XCTAssertFalse(model.isServingLocalOTA)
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
    func testSigningCancellationReachesWorkAndUsesOneJobID() async throws {
        actor WaitingEngine: SignaSigningEngineProtocol {
            let started: XCTestExpectation
            var startedID: UUID?
            var cancelledID: UUID?
            init(_ started: XCTestExpectation) { self.started = started }
            func sign(
                _ request: SigningRequest,
                onProgress: @escaping @Sendable (SigningJobSnapshot) -> Void
            ) async throws -> SigningJobSnapshot {
                XCTFail("The model should supply a job ID")
                throw SigningEngineError.engineUnavailable
            }
            func sign(
                _ request: SigningRequest, jobID: UUID,
                onProgress: @escaping @Sendable (SigningJobSnapshot) -> Void
            ) async throws -> SigningJobSnapshot {
                startedID = jobID
                started.fulfill()
                try await Task.sleep(for: .seconds(3))
                XCTFail("Work continued after cancellation")
                throw SigningEngineError.engineUnavailable
            }
            func cancel(jobID: UUID) async { cancelledID = jobID }
        }
        let started = expectation(description: "sign started")
        let engine = WaitingEngine(started)
        let model = SignaAppViewModel(signingEngine: engine, keychainStore: InMemoryKeychainStore())
        let sample = SignaAppViewModel.preview
        let app = try XCTUnwrap(sample.apps.first)
        let request = SigningRequest(
            app: app, displayName: app.displayName, bundleIdentifier: app.bundleIdentifier, version: app.version,
            identity: try XCTUnwrap(sample.selectedIdentity), profile: try XCTUnwrap(sample.selectedProfile)
        )
        let signing = Task { await model.startSigning(request) }
        await fulfillment(of: [started], timeout: 2)
        let jobID = try XCTUnwrap(model.activeSigningJob?.jobID)
        let engineID = await engine.startedID
        XCTAssertEqual(engineID, jobID)
        await model.startSigning(request) // An overlapping start must not replace the running job.
        await model.cancelActiveJob()
        await signing.value
        let cancelledID = await engine.cancelledID
        XCTAssertEqual(cancelledID, jobID)
        XCTAssertFalse(model.isSigningInProgress)
        XCTAssertNil(model.activeSigningJob)
        XCTAssertNil(model.lastBannerError)
        XCTAssertTrue(model.apps.isEmpty)
    }

    @MainActor
    func testOriginalSigningProtocolCanSupplyAnEngineOwnedIDWithoutLosingCancellation() async throws {
        actor LegacyEngine: SignaSigningEngineProtocol {
            let id = UUID()
            var cancelledID: UUID?
            func sign(
                _ request: SigningRequest,
                onProgress: @escaping @Sendable (SigningJobSnapshot) -> Void
            ) async throws -> SigningJobSnapshot {
                var progress = SigningJobSnapshot(
                    jobID: id, appName: request.displayName, bundleIdentifier: request.bundleIdentifier,
                    version: request.version, fileSizeBytes: 0, phase: .unpack, fractionCompleted: 0.05
                )
                onProgress(progress)
                progress.phase = .prepare
                progress.fractionCompleted = 0.34
                onProgress(progress)
                progress.phase = .sign
                progress.fractionCompleted = 0.48
                onProgress(progress)
                try await Task.sleep(for: .seconds(3))
                throw SigningEngineError.engineUnavailable
            }
            func cancel(jobID: UUID) async { cancelledID = jobID }
        }
        let engine = LegacyEngine()
        let model = SignaAppViewModel(signingEngine: engine, keychainStore: InMemoryKeychainStore())
        let sample = SignaAppViewModel.preview
        let app = try XCTUnwrap(sample.apps.first)
        let request = SigningRequest(
            app: app, displayName: app.displayName, bundleIdentifier: app.bundleIdentifier, version: app.version,
            identity: try XCTUnwrap(sample.selectedIdentity), profile: try XCTUnwrap(sample.selectedProfile)
        )
        let task = Task { await model.startSigning(request) }
        let limit = ContinuousClock.now + .seconds(1)
        while model.activeSigningJob?.phase != .sign && ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertEqual(model.activeSigningJob?.phase, .sign)
        XCTAssertEqual(model.activeSigningJob?.jobID, engine.id)
        await model.cancelActiveJob()
        await task.value
        let cancelled = await engine.cancelledID
        XCTAssertEqual(cancelled, engine.id)
        XCTAssertNil(model.activeSigningJob)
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
