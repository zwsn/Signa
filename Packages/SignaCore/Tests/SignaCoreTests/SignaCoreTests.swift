import XCTest
@testable import SignaCore

final class SignaCoreTests: XCTestCase {
    func testAppPackageMetadataIdentity() {
        let pkg = AppPackageMetadata(
            displayName: "Ridge",
            bundleIdentifier: "app.demo.ridge",
            version: "2.4.1",
            fileSizeBytes: 12_345_678
        )
        XCTAssertEqual(pkg.id, "app.demo.ridge@2.4.1")
        XCTAssertEqual(SignaVersion.current, "0.1.0-alpha")
    }

    func testProvisioningProfileSafeStorageUUID() {
        let valid = [
            "550e8400-e29b-41d4-a716-446655440000",
            "preview-full-001",
            "e2e_01",
            "A",
            String(repeating: "a", count: 128),
        ]
        for uuid in valid {
            XCTAssertTrue(ProvisioningProfile.isSafeStorageUUID(uuid), "Expected valid UUID: \(uuid)")
        }

        let invalid = [
            "",
            "../evil",
            "a/b",
            "a\\b",
            ".hidden",
            "-leading-dash",
            "_leading_underscore",
            "a..b",
            "a.b",
            "with space",
            "bad\0null",
            "üñîçødé",
            String(repeating: "a", count: 129),
        ]
        for uuid in invalid {
            XCTAssertFalse(ProvisioningProfile.isSafeStorageUUID(uuid), "Expected invalid UUID: \(uuid)")
        }
    }

    func testLiveActivityStateAndVerificationFailedError() {
        let report = VerificationReport(checks: [
            VerificationCheck(kind: .embeddedProfile, outcome: .failed(reason: "Missing embedded.mobileprovision", repair: "Re-sign with profile")),
            VerificationCheck(kind: .teamAndCertificate, outcome: .passed(detail: "Team OK")),
        ])
        let snapshot = SigningJobSnapshot(
            appName: "Ridge",
            bundleIdentifier: "app.demo.ridge",
            version: "2.4.1",
            fileSizeBytes: 1024,
            phase: .verify,
            fractionCompleted: 1.4,
            verificationReport: report,
            transportUsed: .localZeroUpload,
            sentToiOS: true,
            errorMessage: "Failed"
        )
        let state = SignaLiveActivityState(from: snapshot)
        XCTAssertEqual(state.appName, "Ridge")
        XCTAssertEqual(state.phase, .verify)
        XCTAssertEqual(state.fractionCompleted, 1.0)
        XCTAssertEqual(state.transportUsed, .localZeroUpload)
        XCTAssertFalse(state.isVerified)
        XCTAssertFalse(state.hasSignedPackage)
        XCTAssertTrue(state.sentToiOS)
        XCTAssertTrue(state.hasFailed)

        let verifiedWithoutPackage = SigningJobSnapshot(
            appName: "Ridge",
            bundleIdentifier: "app.demo.ridge",
            version: "2.4.1",
            fileSizeBytes: 1024,
            phase: .package,
            fractionCompleted: 1.0,
            verificationReport: VerificationReport(checks: [
                VerificationCheck(kind: .embeddedProfile, outcome: .passed(detail: "OK")),
                VerificationCheck(kind: .teamAndCertificate, outcome: .passed(detail: "OK")),
                VerificationCheck(kind: .codeSignature, outcome: .passed(detail: "OK")),
                VerificationCheck(kind: .profileValidity, outcome: .passed(detail: "OK")),
                VerificationCheck(kind: .bundleIdentifierMatch, outcome: .passed(detail: "OK")),
                VerificationCheck(kind: .extensionsIntegrity, outcome: .passed(detail: "OK")),
                VerificationCheck(kind: .deviceEligibility, outcome: .passed(detail: "OK")),
            ]),
            signedIPAURL: nil
        )
        let unreadyState = SignaLiveActivityState(from: verifiedWithoutPackage)
        XCTAssertTrue(unreadyState.isVerified)
        XCTAssertFalse(unreadyState.hasSignedPackage)

        var readySnapshot = verifiedWithoutPackage
        readySnapshot.signedIPAURL = URL(fileURLWithPath: "/tmp/Ridge.ipa")
        XCTAssertTrue(SignaLiveActivityState(from: readySnapshot).hasSignedPackage)

        let negative = SignaLiveActivityState(appName: "Ridge", phase: .unpack, fractionCompleted: -0.5)
        XCTAssertEqual(negative.fractionCompleted, 0.0)
        XCTAssertFalse(negative.hasSignedPackage)

        let err = SigningEngineError.verificationFailed(report)
        XCTAssertEqual(err.errorDescription, "Missing embedded.mobileprovision")
    }
}
