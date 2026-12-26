#if os(macOS)
import CryptoKit
import Foundation
import XCTest
@testable import SignaCore

/// Only locally compiled fixtures are signed. No developer identity or device is used.
final class SignedBundleBoundaryTests: XCTestCase {
    private let fm = FileManager.default
    private let certificate = TestFixtures.makeSyntheticCertDER()
    private let bundleID = "example.reader"

    private func run(_ tool: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private func profile(teamID: String = "TEST", certificate: Data? = nil,
                         pattern: String = "example.*", expiration: Date = .distantFuture) throws -> Data {
        try TestFixtures.wrapCMS(plist: TestFixtures.makeProfilePlist(
            teamID: teamID, appID: "\(teamID).\(pattern)", expirationDate: expiration,
            allDevices: true, certs: [certificate ?? self.certificate], entitlements: [:]
        ))
    }

    private func makeBundle(withExtension: Bool = false) throws -> URL {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("sample.c")
        let binary = root.appendingPathComponent("sample")
        try Data("""
        const char sample[] = "test-only payload";
        int main(void) { return 0; }
        """.utf8).write(to: source)
        let compiled = try run("/usr/bin/clang", ["-arch", "arm64", source.path, "-o", binary.path])
        XCTAssertEqual(compiled, 0)

        let app = root.appendingPathComponent("Reader.app", isDirectory: true)
        func create(_ url: URL, identifier: String) throws {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "Reader",
                        "CFBundlePackageType": url == app ? "APPL" : "XPC!", "CFBundleName": "Reader"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: url.appendingPathComponent("Info.plist"))
            try fm.copyItem(at: binary, to: url.appendingPathComponent("Reader"))
            try profile().write(to: url.appendingPathComponent("embedded.mobileprovision"))
            try Data("original".utf8).write(to: url.appendingPathComponent("example.txt"))
            XCTAssertEqual(try run("/usr/bin/codesign", ["--force", "--sign", "-", "--timestamp=none", url.path]), 0)
        }
        if withExtension {
            try create(app.appendingPathComponent("PlugIns/Today.appex"), identifier: bundleID + ".today")
        }
        try create(app, identifier: bundleID)
        XCTAssertEqual(try run("/usr/bin/codesign", ["--verify", app.path]), 0)
        XCTAssertTrue(verify(app).isVerified, "\(verify(app))")
        return app
    }

    private func verify(_ app: URL, expectedTeam: String? = "TEST", device: String? = nil) -> VerificationReport {
        SignatureIntegrityVerifier.verify(
            appBundleURL: app, signingCertSHA1: nil,
            signingCertSHA256: HexEncoding.lowercaseHex(SHA256.hash(data: certificate)),
            expectedTeamID: expectedTeam, deviceUDID: device
        )
    }

    private func expectFailure(_ kind: VerificationCheckKind, at app: URL,
                               file: StaticString = #filePath, line: UInt = #line) {
        let report = verify(app)
        XCTAssertFalse(report.isVerified, file: file, line: line)
        guard case .failed = report.check(for: kind)?.outcome else {
            return XCTFail("Missing failure for \(kind)", file: file, line: line)
        }
    }

    private func replace(_ file: URL, with data: Data, check: () throws -> Void) throws {
        let original = try Data(contentsOf: file)
        try data.write(to: file)
        defer { try? original.write(to: file) }
        try check()
    }

    func testChangedBundleIDAndOtherPlistEditsAreDistinguished() throws {
        let app = try makeBundle()
        let file = app.appendingPathComponent("Info.plist")
        let data = try Data(contentsOf: file)
        var info = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        info["CFBundleIdentifier"] = "other.reader"
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: file)
        expectFailure(.bundleIdentifierMatch, at: app)
        info["CFBundleIdentifier"] = bundleID
        info["CFBundleName"] = "Changed"
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: file)
        expectFailure(.codeSignature, at: app)
    }

    func testMissingAndMalformedResourceSealsAreRejected() throws {
        let app = try makeBundle()
        let file = app.appendingPathComponent("_CodeSignature/CodeResources")
        let empty = try PropertyListSerialization.data(fromPropertyList: [:], format: .xml, options: 0)
        for bytes in [Data(), Data("not a plist".utf8), empty] {
            try replace(file, with: bytes) { expectFailure(.codeSignature, at: app) }
        }
        try fm.removeItem(at: file)
        expectFailure(.codeSignature, at: app)
    }

    func testMainExecutableTruncationAndInvalidHeaderAreRejected() throws {
        let app = try makeBundle()
        let file = app.appendingPathComponent("Reader")
        let original = try Data(contentsOf: file)
        try replace(file, with: Data(original.dropLast())) { expectFailure(.codeSignature, at: app) }
        try replace(file, with: Data(repeating: 0, count: 32)) { expectFailure(.codeSignature, at: app) }
    }

    func testDamagedSignatureMetadataIsRejectedEvenWhenTheLoadCommandIsIntact() throws {
        let app = try makeBundle()
        let file = app.appendingPathComponent("Reader")
        let original = try Data(contentsOf: file)
        let signature = try XCTUnwrap(original.range(of: Data([0xFA, 0xDE, 0x0C, 0xC0]))).lowerBound
        let directory = try XCTUnwrap(original.range(of: Data([0xFA, 0xDE, 0x0C, 0x02]))).lowerBound
        for field in [signature, signature + 4, signature + 8, signature + 16,
                      directory, directory + 4, directory + 16, directory + 20, directory + 24,
                      directory + 28, directory + 36] {
            var damaged = original
            damaged.replaceSubrange(field..<(field + 4), with: [0xff, 0xff, 0xff, 0xff])
            XCTAssertTrue(try MachOSignatureInspector.hasCodeSignatureLoadCommand(in: damaged))
            try replace(file, with: damaged) { expectFailure(.codeSignature, at: app) }
        }
    }

    func testUnchangedMetadataWithADifferentSignatureIdentifierIsRejected() throws {
        let app = try makeBundle()
        let info = app.appendingPathComponent("Info.plist")
        let original = try Data(contentsOf: info)
        XCTAssertEqual(try run("/usr/bin/codesign", [
            "--force", "--sign", "-", "--identifier", "example.different", "--timestamp=none", app.path
        ]), 0)
        XCTAssertEqual(try Data(contentsOf: info), original)
        expectFailure(.codeSignature, at: app)
    }

    /// Keep content verification independent of the app's metadata-only checks.
    /// Do not make acceptance of changed bytes a requirement for future verifiers.
    private func assertContentEditRejectedByPlatform(at app: URL, pristine: VerificationReport) throws {
        let report = verify(app)
        let signature = try XCTUnwrap(report.check(for: .codeSignature))
        XCTAssertEqual(report.checks.filter { $0.kind != .codeSignature },
                       pristine.checks.filter { $0.kind != .codeSignature })
        XCTAssertNotEqual(try run("/usr/bin/codesign", ["--verify", app.path]), 0,
                          "Expected byte-level damage; local metadata result: \(signature.outcome)")
    }

    func testResourceChangeAndReplacementSealAreDistinct() throws {
        let app = try makeBundle()
        let file = app.appendingPathComponent("example.txt")
        let executable = app.appendingPathComponent("Reader")
        let original = try Data(contentsOf: executable)
        let seal = app.appendingPathComponent("_CodeSignature/CodeResources")
        let originalSeal = try Data(contentsOf: seal)
        let pristine = verify(app)
        try Data("modified".utf8).write(to: file)

        XCTAssertEqual(try Data(contentsOf: seal), originalSeal)
        try assertContentEditRejectedByPlatform(at: app, pristine: pristine)

        // Even a valid replacement resource envelope must match this executable.
        XCTAssertEqual(try run("/usr/bin/codesign", ["--force", "--sign", "-", "--timestamp=none", app.path]), 0)
        XCTAssertNotEqual(try Data(contentsOf: seal), originalSeal)
        XCTAssertTrue(verify(app).isVerified)
        try original.write(to: executable)
        expectFailure(.codeSignature, at: app)
    }

    func testExecutablePayloadChangeIsDetectedByPlatformPageVerification() throws {
        let app = try makeBundle()
        let file = app.appendingPathComponent("Reader")
        let pristine = verify(app)
        var bytes = try Data(contentsOf: file)
        let marker = try XCTUnwrap(bytes.range(of: Data("test-only payload".utf8)))
        bytes[marker.lowerBound] ^= 1
        try bytes.write(to: file)
        XCTAssertTrue(try MachOSignatureInspector.hasCodeSignatureLoadCommand(at: file))
        try assertContentEditRejectedByPlatform(at: app, pristine: pristine)
    }

    func testProfileAndSignerFailuresRemainSpecific() throws {
        let app = try makeBundle()
        let file = app.appendingPathComponent("embedded.mobileprovision")
        for data in [try profile(teamID: "OTHER"), try profile(certificate: TestFixtures.makeSyntheticCertDER(serial: [2]))] {
            try replace(file, with: data) { expectFailure(.teamAndCertificate, at: app) }
        }
        try replace(file, with: profile(pattern: "different.*")) { expectFailure(.bundleIdentifierMatch, at: app) }
        try replace(file, with: Data("invalid".utf8)) { expectFailure(.embeddedProfile, at: app) }
        try fm.removeItem(at: file)
        expectFailure(.embeddedProfile, at: app)
    }

    func testNestedSignatureProfileAndExecutableAreCheckedIndependently() throws {
        let app = try makeBundle(withExtension: true)
        let child = app.appendingPathComponent("PlugIns/Today.appex")
        let file = child.appendingPathComponent("embedded.mobileprovision")
        for data in [try profile(teamID: "OTHER"), try profile(certificate: TestFixtures.makeSyntheticCertDER(serial: [3])),
                     try profile(pattern: "different.*"), try profile(expiration: .distantPast)] {
            try replace(file, with: data) { expectFailure(.extensionsIntegrity, at: app) }
        }
        for path in ["Reader", "Info.plist", "_CodeSignature/CodeResources", "embedded.mobileprovision"] {
            try replace(child.appendingPathComponent(path), with: Data()) { expectFailure(.extensionsIntegrity, at: app) }
        }
        let otherExecutable = try Data(contentsOf: app.appendingPathComponent("Reader"))
        try replace(child.appendingPathComponent("Reader"), with: otherExecutable) {
            expectFailure(.extensionsIntegrity, at: app)
        }
        try fm.removeItem(at: child.appendingPathComponent("_CodeSignature"))
        expectFailure(.extensionsIntegrity, at: app)
    }

    func testExtensionTeamAndDeviceMustAgreeEvenWithoutAnExplicitTeam() throws {
        let app = try makeBundle(withExtension: true)
        let file = app.appendingPathComponent("PlugIns/Today.appex/embedded.mobileprovision")
        XCTAssertTrue(verify(app, expectedTeam: nil).isVerified)
        try replace(file, with: profile(teamID: "OTHER")) {
            let report = verify(app, expectedTeam: nil)
            guard case .failed = report.check(for: .extensionsIntegrity)?.outcome else {
                return XCTFail("A retained extension must use the main app's team")
            }
        }
        let restricted = try TestFixtures.wrapCMS(plist: TestFixtures.makeProfilePlist(
            teamID: "TEST", appID: "TEST.example.*", devices: ["device-a"], certs: [certificate], entitlements: [:]
        ))
        try replace(file, with: restricted) {
            XCTAssertTrue(verify(app, device: "device-a").isVerified)
            let report = verify(app, device: "device-b")
            guard case .failed = report.check(for: .extensionsIntegrity)?.outcome else {
                return XCTFail("An extension may not exclude the selected device")
            }
        }
        try fm.removeItem(at: file)
        expectFailure(.extensionsIntegrity, at: app)
    }

    func testNestedInputsCannotLinkBackToTheHostApp() throws {
        let app = try makeBundle(withExtension: true)
        let child = app.appendingPathComponent("PlugIns/Today.appex")
        for name in ["embedded.mobileprovision", "Reader", "_CodeSignature"] {
            let item = child.appendingPathComponent(name)
            let copy = app.appendingPathComponent("outside-extension")
            try fm.moveItem(at: item, to: copy)
            try fm.createSymbolicLink(at: item, withDestinationURL: copy)
            expectFailure(.extensionsIntegrity, at: app)
            try fm.removeItem(at: item)
            try fm.moveItem(at: copy, to: item)
            XCTAssertTrue(verify(app).isVerified)
        }
    }

    func testCriticalBundleInputsCannotBeRedirectedOutsideTheApp() throws {
        let app = try makeBundle()
        let alias = app.deletingLastPathComponent().appendingPathComponent("Alias.app")
        try fm.createSymbolicLink(at: alias, withDestinationURL: app)
        expectFailure(.codeSignature, at: alias)
        for (path, kind) in [("Reader", VerificationCheckKind.codeSignature), ("Info.plist", .bundleIdentifierMatch),
                             ("embedded.mobileprovision", .embeddedProfile), ("_CodeSignature", .codeSignature),
                             ("_CodeSignature/CodeResources", .codeSignature)] {
            let file = app.appendingPathComponent(path)
            let outside = app.deletingLastPathComponent().appendingPathComponent("outside")
            try fm.moveItem(at: file, to: outside)
            try fm.createSymbolicLink(at: file, withDestinationURL: outside)
            expectFailure(kind, at: app)
            try fm.removeItem(at: file)
            try fm.moveItem(at: outside, to: file)
            XCTAssertTrue(verify(app).isVerified)
        }
    }
}
#endif
