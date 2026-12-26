import Foundation
import SignaCore
import SignaEngine
import XCTest

extension SignaEngineTests {
    func testMixedSigningOptionsSurviveExportAndReverification() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("SignaExport-\(UUID().uuidString)")
        let stage = root.appendingPathComponent("input")
        let app = stage.appendingPathComponent("Payload/Reader.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let material = try makeSigningFixture(in: root)
        let certificate = try X509CertificateParser.parse(der: material.certificate)
        let profile = try MobileProvisionParser.parse(data: material.provision)
        let device = try XCTUnwrap(profile.provisionedDevices.first)
        let identity = CertificateIdentity(
            commonName: certificate.commonName,
            teamID: try XCTUnwrap(profile.primaryTeamID),
            sha1Fingerprint: certificate.sha1Fingerprint,
            sha256Fingerprint: certificate.sha256Fingerprint,
            notBefore: certificate.notBefore,
            notAfter: certificate.notAfter,
            ocspResponderURLs: [],
            ocspStatus: .active,
            profiles: [profile],
            defaultProfileUUID: profile.uuid
        )
        let keys = InMemoryKeychainStore()
        try keys.storeCertificateMaterial(
            fingerprint: identity.materialKey, p12: Data(contentsOf: material.p12URL), password: "testpass"
        ) {}
        let engine = SignaSigningEngine(
            keychainStore: keys,
            signedOutputDirectory: root.appendingPathComponent("signed"),
            deviceUDIDProvider: { device },
            profileDataLoader: { _, _ in material.provision }
        )

        let main = root.appendingPathComponent("main.c")
        try Data("int main(void) { return 0; }\n".utf8).write(to: main)
        try runTool("/usr/bin/clang", args: ["-arch", "arm64", "-o", app.appendingPathComponent("Reader").path, main.path])
        let urlTypes = [["CFBundleURLSchemes": ["reader"]]]
        let input: [String: Any] = [
            "CFBundleName": "Reader", "CFBundleExecutable": "Reader",
            "CFBundleIdentifier": "org.example.reader",
            "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1",
            "CFBundleURLTypes": urlTypes, "UIDeviceFamily": [1],
        ]
        try PropertyListSerialization.data(fromPropertyList: input, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))
        let ipa = root.appendingPathComponent("Reader.ipa")
        try FastIPAArchive.archive(directory: stage, to: ipa)
        let original = try Data(contentsOf: ipa)
        let item = ImportedAppItem(
            displayName: "Reader", bundleIdentifier: "org.example.reader", version: "1.0",
            fileSizeBytes: Int64(original.count), ipaURL: ipa
        )
        let request = SigningRequest(
            app: item, displayName: item.displayName, bundleIdentifier: profile.bundleIdentifierPattern,
            version: item.version, identity: identity, profile: profile, compressionMode: .standardExport,
            signingOptions: SigningOptions(enableFileSharing: true, allowProMotion: true, enableGameMode: true)
        )
        let result = try await engine.sign(request) { _ in }
        XCTAssertEqual(result.verificationReport?.isVerified, true)
        XCTAssertEqual(result.verificationReport?.passedCount, 7)
        XCTAssertEqual(try Data(contentsOf: ipa), original)

        // Inspect the exported archive, not just the engine's pre-packaging verification.
        let output = root.appendingPathComponent("export")
        try FastIPAArchive.extract(zipURL: XCTUnwrap(result.signedIPAURL), to: output)
        let signed = output.appendingPathComponent("Payload/Reader.app")
        let data = try Data(contentsOf: signed.appendingPathComponent("Info.plist"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["CFBundleIdentifier"] as? String, profile.bundleIdentifierPattern)
        XCTAssertEqual(plist["UIFileSharingEnabled"] as? Bool, true)
        XCTAssertEqual(plist["LSSupportsOpeningDocumentsInPlace"] as? Bool, true)
        XCTAssertEqual(plist["CADisableMinimumFrameDurationOnPhone"] as? Bool, true)
        XCTAssertEqual(plist["LSSupportsGameMode"] as? Bool, true)
        XCTAssertEqual(plist["GCSupportsGameMode"] as? Bool, true)
        XCTAssertEqual(plist["CFBundleURLTypes"] as? [[String: [String]]], urlTypes)
        XCTAssertEqual(plist["UIDeviceFamily"] as? [Int], [1])
        XCTAssertNil(plist["UIRequiresFullScreen"])
        XCTAssertNil(plist["UIDesignRequiresCompatibility"])

        let report = SignatureIntegrityVerifier.verify(
            appBundleURL: signed, signingCertSHA1: identity.sha1Fingerprint,
            signingCertSHA256: identity.sha256Fingerprint, expectedTeamID: identity.teamID,
            ocspStatus: identity.ocspStatus, deviceUDID: device
        )
        XCTAssertTrue(report.isVerified)
        XCTAssertEqual(report.passedCount, 7)
    }
}
