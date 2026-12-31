import Foundation
import SignaCore
import XCTest

final class LiveActivityPresentationTests: XCTestCase {
    private func item(
        _ phase: SigningPhase,
        verified: Bool = false,
        package: Bool = false,
        sent: Bool = false,
        transferred: Bool = false,
        failed: Bool = false,
        indeterminate: Bool = false,
        transport: OTAInstallMode = .localZeroUpload,
        isSourceDownload: Bool = false
    ) -> ActivityPresentation {
        ActivityPresentation(SignaLiveActivityState(
            appName: "Example", phase: phase, fractionCompleted: 0.62, transportUsed: transport,
            isVerified: verified, hasSignedPackage: package, sentToiOS: sent, hasFailed: failed,
            isIndeterminate: indeterminate, transferCompleted: transferred,
            isSourceDownload: isSourceDownload
        ))
    }

    func testDownloadProgressAndSavedTone() {
        for indeterminate in [false, true] {
            let download = item(.download, indeterminate: indeterminate)
            XCTAssertEqual(download.stage, .downloading)
            XCTAssertEqual(download.accentTone, .cobalt)
            XCTAssertEqual(download.showsProgress, !indeterminate)
            XCTAssertEqual(download.subtitle.key, indeterminate ? "Downloading package…" : "Saving to Library")
            XCTAssertEqual(download.title.key, "Downloading")
        }
        let saved = item(.download, verified: true)
        XCTAssertEqual(saved.stage, .downloadReady)
        XCTAssertEqual(saved.accentTone, .mint)
        XCTAssertFalse(saved.showsProgress)
        XCTAssertEqual(saved.title.key, "Added to Library")
        XCTAssertEqual(saved.compactLabel.key, "Saved")
    }

    func testEachSigningPhaseUsesItsOwnTitleAndMeasuredProgress() {
        let phases: [(SigningPhase, String)] = [
            (.unpack, "Unpacking"), (.prepare, "Preparing"), (.sign, "Signing"),
            (.verify, "Verifying"), (.package, "Packaging")
        ]
        for (phase, title) in phases {
            let signing = item(phase)
            XCTAssertEqual(signing.stage, .working(phase))
            XCTAssertEqual(signing.accentTone, .cobalt)
            XCTAssertTrue(signing.showsProgress)
            XCTAssertEqual(signing.progress, 0.62)
            XCTAssertEqual(signing.title.key, title)
            XCTAssertEqual(signing.compactLabel.key, "Working")
        }
    }

    func testReadyRequiresBothVerifiedAndPackaged() {
        XCTAssertEqual(item(.package, verified: true).stage, .working(.package))
        XCTAssertEqual(item(.package, package: true).stage, .working(.package))
        let ready = item(.package, verified: true, package: true)
        XCTAssertEqual(ready.stage, .ready)
        XCTAssertEqual(ready.accentTone, .mint)
        XCTAssertFalse(ready.showsProgress)
        XCTAssertEqual(ready.title.key, "Ready to install")
    }

    func testLocalTransferSeparatesLaunchFromCompletedTransfer() {
        let serving = item(.install, verified: true, package: true)
        let sent = item(.install, verified: true, package: true, sent: true)
        let completed = item(.install, verified: true, package: true, sent: true, transferred: true)
        XCTAssertEqual(serving.stage, .serving)
        XCTAssertEqual(serving.accentTone, .mint)
        XCTAssertEqual(sent.stage, .sent)
        XCTAssertEqual(sent.accentTone, .cobalt)
        XCTAssertEqual(sent.title.key, "Sent to iOS")
        XCTAssertEqual(completed.stage, .transferred)
        XCTAssertEqual(completed.accentTone, .mint)
        XCTAssertEqual(completed.title.key, "Sent to Home Screen")
        XCTAssertEqual(completed.compactLabel.key, "Done")
        for value in [serving, sent, completed] { XCTAssertFalse(value.showsProgress) }
    }

    func testInvalidInstallFailsEvenWithCompletionFlags() {
        for value in [
            item(.install, package: true, sent: true, transferred: true),
            item(.install, verified: true, sent: true, transferred: true),
            item(.install, verified: true, package: true, sent: true, transferred: true, transport: .relayWithConsent)
        ] {
            XCTAssertEqual(value.stage, .failed)
            XCTAssertEqual(value.accentTone, .block)
            XCTAssertFalse(value.showsProgress)
        }
    }

    func testFailureOverridesEveryPhaseAndCompletionFlag() {
        for phase in SigningPhase.allCases {
            let value = item(phase, verified: true, package: true, sent: true, transferred: true, failed: true)
            XCTAssertEqual(value.stage, .failed)
            XCTAssertEqual(value.accentTone, .block)
            XCTAssertFalse(value.showsProgress)
            XCTAssertEqual(value.title.key, phase == .download ? "Download failed" : "Verification failed")
            XCTAssertEqual(value.subtitle.key, phase == .download ? "Open Signa to retry" : "Open Signa to review")
        }
    }

    func testClampsDecodedProgressEvenWhenStateInitializerWasBypassed() throws {
        // Codable input from the activity extension can bypass the memberwise initializer's clamp.
        let state = SignaLiveActivityState(appName: "Example", phase: .sign, fractionCompleted: 0)
        let encoded = try JSONEncoder().encode(state)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "Inf", negativeInfinity: "-Inf", nan: "NaN"
        )
        let cases: [(Any, Double)] = [("NaN", 0), ("Inf", 0), ("-Inf", 0), (-0.2, 0), (0.73, 0.73), (1.2, 1)]
        for (input, expected) in cases {
            fields["fractionCompleted"] = input
            let data = try JSONSerialization.data(withJSONObject: fields)
            let decoded = try decoder.decode(SignaLiveActivityState.self, from: data)
            XCTAssertEqual(ActivityPresentation(decoded).progress, expected)
        }
    }

    func testReturnURLCoversAllActivityRoutes() {
        XCTAssertEqual(
            item(.download, isSourceDownload: true).returnURL?.absoluteString,
            "signa://signing-activity?route=source-download"
        )
        XCTAssertEqual(
            item(.download, isSourceDownload: false).returnURL?.absoluteString,
            "signa://signing-activity?route=direct-download"
        )
        XCTAssertEqual(
            item(.download, verified: true, isSourceDownload: true).returnURL?.absoluteString,
            "signa://signing-activity?route=download-ready"
        )
        XCTAssertEqual(
            item(.download, verified: true, isSourceDownload: false).returnURL?.absoluteString,
            "signa://signing-activity?route=download-ready"
        )
        XCTAssertEqual(
            item(.download, failed: true, isSourceDownload: true).returnURL?.absoluteString,
            "signa://signing-activity?route=source-download-failed"
        )
        XCTAssertEqual(
            item(.download, failed: true, isSourceDownload: false).returnURL?.absoluteString,
            "signa://signing-activity?route=direct-download-failed"
        )

        let signingRoutes = [
            item(.unpack),
            item(.sign),
            item(.package, verified: true, package: true),
            item(.install, verified: true, package: true),
            item(.install, verified: true, package: true, sent: true),
            item(.install, verified: true, package: true, sent: true, transferred: true),
            item(.sign, failed: true),
            item(.verify, failed: true),
            item(.install, failed: true),
        ]
        for presentation in signingRoutes {
            XCTAssertEqual(
                presentation.returnURL?.absoluteString,
                "signa://signing-activity?route=signing"
            )
        }
    }

    func testBackwardCompatibleDecodingDefaultsIsSourceDownloadToFalse() throws {
        let state = SignaLiveActivityState(appName: "Example", phase: .download, fractionCompleted: 0.4, isSourceDownload: true)
        let encoded = try JSONEncoder().encode(state)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(fields["isSourceDownload"] as? Bool, true)

        let decodedTrue = try JSONDecoder().decode(SignaLiveActivityState.self, from: encoded)
        XCTAssertTrue(decodedTrue.isSourceDownload)

        fields.removeValue(forKey: "isSourceDownload")
        let legacyData = try JSONSerialization.data(withJSONObject: fields)
        let decodedLegacy = try JSONDecoder().decode(SignaLiveActivityState.self, from: legacyData)
        XCTAssertFalse(decodedLegacy.isSourceDownload)
    }

    @MainActor
    func testIncomingSigningActivityURLRoutesByLiveStateAndFallback() {
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore())
        let sourceDownload = SourceDownloadState(
            key: "source|org.example.app|1.0",
            bundleIdentifier: "org.example.app",
            version: "1.0",
            sourceHostname: "example.org"
        )

        // 1. Active source download on .sources stays on .sources for routed and bare legacy URLs.
        model.selectedTab = .sources
        model.libraryFilter = .signed
        model.activeDownloads[sourceDownload.key] = sourceDownload
        model.lastBannerError = "stale error"
        model.handleIncomingURL(URL(string: "signa://signing-activity?route=source-download")!)
        XCTAssertEqual(model.selectedTab, .sources)
        XCTAssertEqual(model.libraryFilter, .signed)
        XCTAssertNil(model.lastBannerError)

        model.handleIncomingURL(URL(string: "signa://signing-activity")!)
        XCTAssertEqual(model.selectedTab, .sources)
        XCTAssertEqual(model.libraryFilter, .signed)

        // 2. Active source download while on .settings switches back to .sources.
        model.selectedTab = .settings
        model.handleIncomingURL(URL(string: "signa://signing-activity?route=source-download")!)
        XCTAssertEqual(model.selectedTab, .sources)

        // 3. Cold-relaunch / terminal source routes navigate to .sources; failure preserves banner error.
        model.activeDownloads.removeAll()
        model.selectedTab = .apps
        model.lastBannerError = "Source download failed"
        model.handleIncomingURL(URL(string: "signa://signing-activity?route=source-download-failed")!)
        XCTAssertEqual(model.selectedTab, .sources)
        XCTAssertEqual(model.lastBannerError, "Source download failed")

        model.selectedTab = .settings
        model.handleIncomingURL(URL(string: "signa://signing-activity?route=source-download")!)
        XCTAssertEqual(model.selectedTab, .sources)
        XCTAssertNil(model.lastBannerError)

        // 4. Completed download routes to Apps -> Library.
        model.selectedTab = .sources
        model.libraryFilter = .signed
        model.handleIncomingURL(URL(string: "signa://signing-activity?route=download-ready")!)
        XCTAssertEqual(model.selectedTab, .apps)
        XCTAssertEqual(model.libraryFilter, .library)

        // 5. Active direct IPA import while on .sources routes to Apps -> Library.
        model.selectedTab = .sources
        model.libraryFilter = .signed
        model.activeIPAImport = IPAImportProgress(id: UUID(), fileName: "Demo.ipa", stage: .transferring)
        model.handleIncomingURL(URL(string: "signa://signing-activity?route=direct-download")!)
        XCTAssertEqual(model.selectedTab, .apps)
        XCTAssertEqual(model.libraryFilter, .library)
        model.activeIPAImport = nil

        // 6. Active non-install signing job preserves .signed filter when returning to Apps.
        model.selectedTab = .sources
        model.libraryFilter = .signed
        model.activeSigningJob = SigningJobSnapshot(
            appName: "Demo",
            bundleIdentifier: "org.example.demo",
            version: "1.0",
            fileSizeBytes: 1024,
            phase: .package,
            fractionCompleted: 1.0,
            canCancel: false
        )
        model.handleIncomingURL(URL(string: "signa://signing-activity?route=signing")!)
        XCTAssertEqual(model.selectedTab, .apps)
        XCTAssertEqual(model.libraryFilter, .signed)
    }
}
