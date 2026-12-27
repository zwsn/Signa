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
        transport: OTAInstallMode = .localZeroUpload
    ) -> ActivityPresentation {
        ActivityPresentation(SignaLiveActivityState(
            appName: "Example", phase: phase, fractionCompleted: 0.62, transportUsed: transport,
            isVerified: verified, hasSignedPackage: package, sentToiOS: sent, hasFailed: failed,
            isIndeterminate: indeterminate, transferCompleted: transferred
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
}
