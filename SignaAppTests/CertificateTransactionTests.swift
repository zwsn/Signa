import Foundation
import SignaCore
import XCTest

extension SignaAppTests {
    private struct CertificateFixture {
        let store: SignaStateStore
        let keys: InMemoryKeychainStore
        let original: CertificateIdentity
        let next: CertificateIdentity
        let payloads: [String: Data]
        var markers: URL { store.baseDirectory.appendingPathComponent("CertificateChanges") }
        var snapshot: URL { store.baseDirectory.appendingPathComponent("state-v1.json") }
        func folder(_ item: CertificateIdentity) -> URL {
            store.baseDirectory.appendingPathComponent("Profiles/\(item.materialKey)")
        }
        func file(_ item: CertificateIdentity, _ index: Int) -> URL {
            folder(item).appendingPathComponent("\(item.profiles[index].uuid).mobileprovision")
        }
        func transaction(using override: KeychainStoreProtocol? = nil) throws -> CertificateMaterialTransaction {
            try CertificateMaterialTransaction(store: store, keys: override ?? keys, replacing: original, with: next)
        }
        func checkOriginalSurvived() throws {
            XCTAssertTrue(try keys.loadSecret(account: "\(original.materialKey).p12") == Data([1]))
            XCTAssertTrue(try keys.loadSecret(account: "\(original.materialKey).password") == Data("original".utf8))
            XCTAssertTrue(try Data(contentsOf: file(original, 0)) == Data([3]))
            XCTAssertNil(try keys.loadSecret(account: "\(next.materialKey).p12"))
            XCTAssertNil(try keys.loadSecret(account: "\(next.materialKey).password"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder(next).path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: markers.path))
        }
    }

    @MainActor
    private func certificateFixture(legacy: Bool = false) throws -> CertificateFixture {
        let root = try temporaryDirectory()
        let store = SignaStateStore(baseDirectory: root, documentsDirectory: root)
        let keys = InMemoryKeychainStore()
        var original = try XCTUnwrap(SignaAppViewModel.preview.selectedIdentity)
        if !legacy { original.materialGeneration = UUID() }
        var candidate = original
        candidate.materialGeneration = UUID()
        let f = CertificateFixture(
            store: store, keys: keys, original: original, next: candidate,
            payloads: [candidate.profiles[0].uuid: Data([4])]
        )
        try keys.storeCertificateMaterial(fingerprint: original.materialKey, p12: Data([1]), password: "original") {}
        try FileManager.default.createDirectory(at: f.folder(original), withIntermediateDirectories: true)
        try Data([3]).write(to: f.file(original, 0))
        try Data([5]).write(to: f.file(original, 1))
        saveSnapshot(to: store, identities: [original])
        return f
    }

    @MainActor
    func testFailedSecondProfileAndFailedSnapshotLeaveAllExistingMaterialIntact() throws {
        let f = try certificateFixture()
        let fm = FileManager.default
        let saved = try Data(contentsOf: f.snapshot)
        let retained = f.file(f.original, 1)
        try fm.removeItem(at: retained)
        try fm.createSymbolicLink(at: retained, withDestinationURL: f.file(f.original, 0))
        XCTAssertThrowsError(try f.transaction().publish(p12: Data([2]), password: "new", payloads: f.payloads) {
            XCTFail("A linked or missing profile cannot be carried into a new generation")
        })
        try f.checkOriginalSurvived()
        XCTAssertTrue(try Data(contentsOf: f.snapshot) == saved)
        try fm.removeItem(at: retained)
        try Data([5]).write(to: retained)
        var proposal = try XCTUnwrap(f.store.load(keychainStore: f.keys))
        proposal.identities = [f.next]
        try fm.removeItem(at: f.snapshot)
        try fm.createDirectory(at: f.snapshot, withIntermediateDirectories: false)
        XCTAssertThrowsError(try f.transaction().publish(p12: Data([2]), password: "new", payloads: f.payloads) {
            XCTAssertTrue(try f.keys.loadSecret(account: "\(f.next.materialKey).p12") == Data([2]))
            XCTAssertTrue(try Data(contentsOf: f.file(f.next, 0)) == Data([4]))
            XCTAssertTrue(try Data(contentsOf: f.file(f.next, 1)) == Data([5]))
            try f.store.commitCertificateChange(proposal)
        })
        try f.checkOriginalSurvived()
        XCTAssertTrue(try Data(contentsOf: retained) == Data([5]))
    }

    @MainActor
    func testRecoveryChoosesTheCommittedGenerationBeforeAndAfterSnapshotRename() throws {
        for committed in [false, true] {
            let f = try certificateFixture(legacy: committed)
            let fm = FileManager.default
            let neighbor = f.folder(f.original).appendingPathComponent("unrelated.txt")
            try Data([8]).write(to: neighbor)
            var snapshot = try XCTUnwrap(f.store.load(keychainStore: f.keys))
            snapshot.identities = [f.next]
            try f.transaction().publish(p12: Data([2]), password: "private-fixture", payloads: f.payloads) {
                if committed { try f.store.commitCertificateChange(snapshot) }
            }
            // No retirement: simulate exit just before or after the atomic state rename.
            let file = try XCTUnwrap(fm.contentsOfDirectory(at: f.markers, includingPropertiesForKeys: nil).first)
            XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("private-fixture"))
            let saved = try Data(contentsOf: f.snapshot)
            try Data([0]).write(to: f.snapshot)
            XCTAssertThrowsError(try f.store.load(keychainStore: f.keys))
            for identity in [f.original, f.next] {
                XCTAssertNotNil(try f.keys.loadSecret(account: "\(identity.materialKey).p12"))
                XCTAssertTrue(fm.fileExists(atPath: f.file(identity, 0).path))
            }
            try saved.write(to: f.snapshot)
            for _ in 0..<2 {
                let restored = try XCTUnwrap(f.store.load(keychainStore: f.keys))
                let winner = committed ? f.next : f.original
                let retired = committed ? f.original : f.next
                XCTAssertEqual(restored.identities.map(\.materialKey), [winner.materialKey])
                XCTAssertEqual(restored.selectedIdentityID, f.original.id)
                XCTAssertTrue(try f.keys.loadSecret(account: "\(winner.materialKey).p12") == Data([committed ? 2 : 1]))
                XCTAssertTrue(try f.keys.loadSecret(account: "\(winner.materialKey).password")
                    == Data((committed ? "private-fixture" : "original").utf8))
                XCTAssertTrue(try Data(contentsOf: f.file(winner, 0)) == Data([committed ? 4 : 3]))
                XCTAssertTrue(try Data(contentsOf: f.file(winner, 1)) == Data([5]))
                XCTAssertNil(try f.keys.loadSecret(account: "\(retired.materialKey).p12"))
                XCTAssertNil(try f.keys.loadSecret(account: "\(retired.materialKey).password"))
                XCTAssertFalse(fm.fileExists(atPath: f.file(retired, 0).path))
                XCTAssertFalse(fm.fileExists(atPath: f.markers.path))
                XCTAssertTrue(try Data(contentsOf: neighbor) == Data([8]))
            }
        }
    }

    @MainActor
    func testUnavailableKeychainDefersRetirementWithoutLosingTheCommittedCertificate() throws {
        struct Locked: KeychainStoreProtocol {
            func loadSecret(account: String) throws -> Data? { throw CocoaError(.fileReadNoPermission) }
            func saveSecret(_ data: Data, account: String) throws { XCTFail("Unexpected write") }
            func deleteSecret(account: String) throws { throw CocoaError(.fileWriteNoPermission) }
        }
        let f = try certificateFixture()
        var snapshot = try XCTUnwrap(f.store.load(keychainStore: f.keys))
        snapshot.identities = [f.next]
        try f.transaction().publish(p12: Data([2]), password: "new", payloads: f.payloads) {
            try f.store.commitCertificateChange(snapshot)
        }
        let protected = try XCTUnwrap(f.store.load(keychainStore: Locked()))
        XCTAssertEqual(protected.identities.first?.materialKey, f.next.materialKey)
        XCTAssertTrue(FileManager.default.fileExists(atPath: f.markers.path))
        let restored = try XCTUnwrap(f.store.load(keychainStore: f.keys))
        XCTAssertEqual(restored.identities.first?.materialKey, f.next.materialKey)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.markers.path))
        XCTAssertNil(try f.keys.loadSecret(account: "\(f.original.materialKey).p12"))
        XCTAssertNotNil(try f.keys.loadSecret(account: "\(f.next.materialKey).p12"))
    }

    @MainActor
    func testInterruptedFirstImportBeforeAnyStateFileOnlyDiscardsUnpublishedGeneration() throws {
        let f = try certificateFixture()
        try FileManager.default.removeItem(at: f.snapshot)
        let change = try CertificateMaterialTransaction(store: f.store, keys: f.keys, replacing: nil, with: f.next)
        var payloads = f.payloads
        payloads[f.next.profiles[1].uuid] = Data([6])
        try change.publish(p12: Data([2]), password: "new", payloads: payloads) {}
        XCTAssertNil(try f.store.load(keychainStore: f.keys))
        try f.checkOriginalSurvived()
    }

    #if os(macOS) && compiler(>=6.0)
    @MainActor
    private func makeImportFixture() throws -> (
        root: URL, store: SignaStateStore, keys: InMemoryKeychainStore, old: URL, replacement: URL, retained: URL
    ) {
        guard #available(macOS 15, *) else { throw XCTSkip("PKCS#12 inspection must remain in memory") }
        let root = try temporaryDirectory()
        let store = SignaStateStore(baseDirectory: root.appendingPathComponent("Support"), documentsDirectory: root)
        let keys = InMemoryKeychainStore()
        func generate(_ args: [String]) throws {
            let tool = Process()
            tool.currentDirectoryURL = root
            tool.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            tool.arguments = args
            tool.standardOutput = FileHandle.nullDevice
            tool.standardError = FileHandle.nullDevice
            try tool.run()
            tool.waitUntilExit()
            guard tool.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
        try generate([
            "req", "-new", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "fixture.key",
            "-out", "fixture.pem", "-days", "1", "-subj", "/CN=Signa Offline Fixture/OU=TESTTEAM99/O=Signa"
        ])
        try generate(["x509", "-in", "fixture.pem", "-outform", "DER", "-out", "fixture.der"])
        for label in ["old", "replacement"] {
            try generate([
                "pkcs12", "-export", "-inkey", "fixture.key", "-in", "fixture.pem",
                "-out", "\(label).p12", "-passout", "pass:\(label)"
            ])
        }
        let der = try Data(contentsOf: root.appendingPathComponent("fixture.der"))
        func profile(_ id: String, name: String) throws -> URL {
            let xml = try PropertyListSerialization.data(fromPropertyList: [
                "UUID": id, "Name": name, "TeamIdentifier": ["TESTTEAM99"],
                "DeveloperCertificates": [der], "ExpirationDate": Date().addingTimeInterval(3600),
                "Entitlements": ["application-identifier": "TESTTEAM99.demo.app"]
            ], format: .xml, options: 0)
            let content = DERParser.encodeSequence([
                DERParser.encodeOID("1.2.840.113549.1.7.1"),
                DERParser.encodeExplicitContext(tagNumber: 0, content: DERParser.encodeOctetString(xml))
            ])
            let payload = DERParser.encodeSequence([
                DERParser.encodeInteger(Data([1])), DERParser.encodeTLV(tag: 0x31, content: Data()), content
            ])
            let data = DERParser.encodeSequence([
                DERParser.encodeOID(CMSUnwrapper.signedDataOID),
                DERParser.encodeExplicitContext(tagNumber: 0, content: payload)
            ])
            let file = root.appendingPathComponent("\(name).mobileprovision")
            try data.write(to: file)
            return file
        }
        let old = try profile("profile-a", name: "old")
        let replacement = try profile("profile-a", name: "updated")
        let retained = try profile("profile-b", name: "retained")
        return (root, store, keys, old, replacement, retained)
    }

    @MainActor
    func testImportReplacesOneProfileRetainsAnotherAndRollsBackPasswordFailure() async throws {
        let (root, store, keys, old, replacement, retained) = try makeImportFixture()
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: keys, stateStore: store)
        let original = try await model.importCertificateFiles(
            p12URL: root.appendingPathComponent("old.p12"), password: "old", profileURLs: [old, retained]
        )
        await Task.yield()
        model.flushPersistence()
        struct PasswordFailure: KeychainStoreProtocol {
            let keys: InMemoryKeychainStore
            func saveSecret(_ data: Data, account: String) throws {
                if account.hasSuffix(".password") { throw CocoaError(.fileWriteNoPermission) }
                try keys.saveSecret(data, account: account)
            }
            func loadSecret(account: String) throws -> Data? { try keys.loadSecret(account: account) }
            func deleteSecret(account: String) throws { try keys.deleteSecret(account: account) }
        }
        let retry = SignaAppViewModel(
            signingEngine: PendingSigningEngine(), keychainStore: PasswordFailure(keys: keys), stateStore: store
        )
        do {
            _ = try await retry.importCertificateFiles(
                p12URL: root.appendingPathComponent("replacement.p12"), password: "replacement", profileURLs: [replacement]
            )
            XCTFail("An interrupted overwrite must not be reported as successful")
        } catch {
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteNoPermission)
        }
        XCTAssertEqual(retry.selectedIdentity?.materialKey, original.materialKey)
        XCTAssertEqual(retry.selectedProfileUUID, original.defaultProfileUUID)
        XCTAssertEqual(retry.selectedIdentity?.profiles.map(\.name), ["old", "retained"])
        let before = try XCTUnwrap(store.load(keychainStore: keys)?.identities.first)
        XCTAssertEqual(before.materialKey, original.materialKey)
        XCTAssertEqual(before.profiles.map(\.name), ["old", "retained"])
        let oldBytes = try XCTUnwrap(keys.loadSecret(account: "\(before.materialKey).p12"))
        XCTAssertTrue(try keys.loadSecret(account: "\(before.materialKey).password") == Data("old".utf8))
        XCTAssertEqual(try PKCS12Inspector.inspect(p12Data: oldBytes, password: "old").sha256Fingerprint, original.id)

        let updated = try await model.importCertificateFiles(
            p12URL: root.appendingPathComponent("replacement.p12"), password: "replacement", profileURLs: [replacement]
        )
        XCTAssertEqual(updated.id, original.id)
        XCTAssertNotEqual(updated.materialKey, original.materialKey)
        let durable = try XCTUnwrap(store.load(keychainStore: keys))
        XCTAssertEqual(durable.identities.map(\.materialKey), [updated.materialKey])
        XCTAssertEqual(durable.identities.first?.profiles.map(\.name), ["updated", "retained"])
        XCTAssertNil(try keys.loadSecret(account: "\(original.materialKey).p12"))
        XCTAssertNil(try keys.loadSecret(account: "\(original.materialKey).password"))
        let bytes = try XCTUnwrap(keys.loadSecret(account: "\(updated.materialKey).p12"))
        XCTAssertEqual(try PKCS12Inspector.inspect(p12Data: bytes, password: "replacement").sha256Fingerprint, updated.id)
        await Task.yield()
        model.flushPersistence()
    }

    @MainActor
    func testOnlyTheGenerationInUseBySigningSurvivesRepeatedReplacements() async throws {
        struct SuspendedEngine: SignaSigningEngineProtocol {
            let entered: XCTestExpectation
            func sign(
                _ request: SigningRequest, onProgress: @escaping @Sendable (SigningJobSnapshot) -> Void
            ) async throws -> SigningJobSnapshot {
                entered.fulfill()
                try await Task.sleep(for: .seconds(5))
                throw SigningEngineError.engineUnavailable
            }
            func cancel(jobID: UUID) async {}
        }

        let (root, store, keys, old, replacement, _) = try makeImportFixture()
        let entered = expectation(description: "Sign has retained its request")
        let model = SignaAppViewModel(
            signingEngine: SuspendedEngine(entered: entered), keychainStore: keys, stateStore: store
        )
        let original = try await model.importCertificateFiles(
            p12URL: root.appendingPathComponent("old.p12"), password: "old", profileURLs: [old]
        )
        let app = try XCTUnwrap(SignaAppViewModel.preview.apps.first)
        let request = SigningRequest(
            app: app, displayName: app.displayName, bundleIdentifier: app.bundleIdentifier,
            version: app.version, identity: original, profile: try XCTUnwrap(original.profiles.first)
        )
        let signing = Task { await model.startSigning(request) }
        defer { signing.cancel() }
        await fulfillment(of: [entered], timeout: 2)
        let middle = try await model.importCertificateFiles(
            p12URL: root.appendingPathComponent("replacement.p12"), password: "replacement", profileURLs: [replacement]
        )
        let current = try await model.importCertificateFiles(
            p12URL: root.appendingPathComponent("old.p12"), password: "old", profileURLs: [old]
        )

        func assertPresent(_ identity: CertificateIdentity, _ expected: Bool) throws {
            for suffix in ["p12", "password"] {
                let account = "\(identity.materialKey).\(suffix)"
                XCTAssertEqual(try keys.loadSecret(account: account) != nil, expected)
            }
            let folder = store.baseDirectory.appendingPathComponent("Profiles/\(identity.materialKey)")
            XCTAssertEqual(FileManager.default.fileExists(atPath: folder.path), expected)
        }
        XCTAssertTrue(model.isSigningInProgress)
        try assertPresent(original, true)
        try assertPresent(middle, false)
        try assertPresent(current, true)
        await model.cancelActiveJob()
        await signing.value
        try assertPresent(original, false)
        try assertPresent(current, true)
        XCTAssertEqual(model.selectedIdentity?.materialKey, current.materialKey)
        let markers = store.baseDirectory.appendingPathComponent("CertificateChanges")
        XCTAssertFalse(FileManager.default.fileExists(atPath: markers.path))
        model.flushPersistence()
        XCTAssertEqual(try store.load(keychainStore: keys)?.identities.map(\.materialKey), [current.materialKey])
    }
    #endif
}
