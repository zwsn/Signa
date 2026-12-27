import Foundation
import SignaCore
import XCTest

extension SignaAppTests {
    @MainActor
    func testInstallManifestOnlyAdvertisesSessionScopedPNG() async throws {
        let url = try temporaryDirectory().appendingPathComponent("signed.ipa")
        try Data([1, 2, 3]).write(to: url)
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        model.customManifestWorkerURLString = "https://worker.example"
        defer { model.stopLocalServer() }
        let checks: [VerificationCheckKind] = [
            .embeddedProfile, .teamAndCertificate, .codeSignature, .profileValidity,
            .bundleIdentifierMatch, .extensionsIntegrity
        ]
        var item = ImportedAppItem(
            displayName: "Demo", bundleIdentifier: "demo.app", version: "1", fileSizeBytes: 3,
            ipaURL: url, isSigned: true, signedDate: Date(),
            lastVerificationReport: VerificationReport(checks: checks.map { VerificationCheck(kind: $0, outcome: .passed(detail: "test")) })
        )
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        for icon: Data? in [png, Data(), Data([0x89, 0x50, 0x4e, 0x47, 0, 0, 0, 0]), nil] {
            item.iconPNGData = icon
            let install = try await model.prepareLocalOTAInstall(for: item)
            let outer = try XCTUnwrap(URLComponents(url: install, resolvingAgainstBaseURL: false)?.queryItems)
            let manifest = try XCTUnwrap(outer.first { $0.name == "url" }?.value)
            let items = try XCTUnwrap(URLComponents(string: manifest)?.queryItems)
            let package = try XCTUnwrap(items.first { $0.name == "url" }?.value)
            let iconURL = items.first { $0.name == "iconUrl" }?.value
            let token = try XCTUnwrap(model.otaSessionToken).uuidString.lowercased()
            let port = try XCTUnwrap(model.loopbackServer?.boundPort)
            let base = "http://127.0.0.1:\(port)/\(token)"
            XCTAssertEqual(package, base + "/app.ipa")
            XCTAssertEqual(iconURL, icon == png ? base + "/icon.png" : nil)
            let endpoint = try XCTUnwrap(URL(string: base + "/icon.png"))
            let (body, response) = try await URLSession.shared.data(from: endpoint)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, icon == png ? 200 : 404)
            if icon == png { XCTAssertEqual(body, png) }
            XCTAssertEqual(model.activeSigningJob?.bytesTransferred, 0)
        }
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
}
