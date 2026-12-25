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

    func testSigningOptionsCountsDifferencesAndCodable() throws {
        // 1. Factory defaults: 0 on, 0 differences
        let factory = SigningOptions.factoryDefaults
        XCTAssertTrue(factory.isFactoryDefault)
        XCTAssertEqual(factory.enabledCount, 0)
        XCTAssertEqual(factory.differenceCount(from: factory), 0)
        XCTAssertFalse(factory.differs(from: factory))

        // 2. Saved -> inherited (File Sharing + Game Mode): 2 on, 0 differences
        let saved = SigningOptions(enableFileSharing: true, enableGameMode: true)
        XCTAssertFalse(saved.isFactoryDefault)
        XCTAssertEqual(saved.enabledCount, 2)
        XCTAssertEqual(saved.differenceCount(from: saved), 0)
        XCTAssertFalse(saved.differs(from: saved))

        // 3. Turn off Game Mode, turn on Liquid Glass: 2 on, 2 differences
        var overrideTwo = saved
        overrideTwo.enableGameMode = false
        overrideTwo.enableLiquidGlass = true
        XCTAssertEqual(overrideTwo.enabledCount, 2)
        XCTAssertEqual(overrideTwo.differenceCount(from: saved), 2)
        XCTAssertTrue(overrideTwo.differs(from: saved))

        // 4. Temporarily turn everything off: 0 on, 2 differences vs saved
        let tempAllOff = SigningOptions.factoryDefaults
        XCTAssertEqual(tempAllOff.enabledCount, 0)
        XCTAssertEqual(tempAllOff.differenceCount(from: saved), 2)
        XCTAssertTrue(tempAllOff.differs(from: saved))

        // 5. Invert all 6 starting values: 4 on, 6 differences
        let inverted = SigningOptions(
            enableFileSharing: !saved.enableFileSharing,
            removeURLSchemes: !saved.removeURLSchemes,
            allowProMotion: !saved.allowProMotion,
            enableGameMode: !saved.enableGameMode,
            enableIPadFullscreen: !saved.enableIPadFullscreen,
            enableLiquidGlass: !saved.enableLiquidGlass
        )
        XCTAssertEqual(inverted.enabledCount, 4)
        XCTAssertEqual(inverted.differenceCount(from: saved), 6)

        // 6. All 6 enabled
        let allSix = SigningOptions(
            enableFileSharing: true,
            removeURLSchemes: true,
            allowProMotion: true,
            enableGameMode: true,
            enableIPadFullscreen: true,
            enableLiquidGlass: true
        )
        XCTAssertEqual(allSix.enabledCount, 6)

        // 7. Restore the starting snapshot: 2 on, 0 differences
        let restored = saved
        XCTAssertEqual(restored.enabledCount, 2)
        XCTAssertEqual(restored.differenceCount(from: saved), 0)
        XCTAssertFalse(restored.differs(from: saved))

        // Codable round-trip
        let data = try JSONEncoder().encode(overrideTwo)
        let decoded = try JSONDecoder().decode(SigningOptions.self, from: data)
        XCTAssertEqual(decoded, overrideTwo)

        // Legacy v0.3.0 4-key JSON migration check
        let legacyJSON = Data(#"{"enableFileSharing":true,"removeURLSchemes":false,"enableLiquidGlass":false,"enableGameMode":true}"#.utf8)
        let migrated = try JSONDecoder().decode(SigningOptions.self, from: legacyJSON)
        XCTAssertTrue(migrated.enableFileSharing)
        XCTAssertTrue(migrated.enableGameMode)
        XCTAssertFalse(migrated.allowProMotion)
        XCTAssertFalse(migrated.enableIPadFullscreen)
        XCTAssertEqual(migrated.enabledCount, 2)
    }
}
