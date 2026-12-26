import CryptoKit
import Foundation
import XCTest
@testable import SignaCore

final class AppexAndIntegrityVerifierTests: XCTestCase {
    private func appendLE32(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func makeMinimalMachO64(includeCodeSignature: Bool, payload: Data = Data(count: 128)) -> Data {
        var data = Data()
        appendLE32(0xFEEDFACF, to: &data) // MH_MAGIC_64
        appendLE32(0x0100000C, to: &data) // CPU_TYPE_ARM64
        appendLE32(0, to: &data)          // cpusubtype
        appendLE32(2, to: &data)          // MH_EXECUTE
        appendLE32(includeCodeSignature ? 1 : 0, to: &data) // ncmds
        appendLE32(includeCodeSignature ? 16 : 0, to: &data) // sizeofcmds
        appendLE32(0, to: &data)          // flags
        appendLE32(0, to: &data)          // reserved
        if includeCodeSignature {
            appendLE32(0x0000001D, to: &data) // LC_CODE_SIGNATURE
            appendLE32(16, to: &data)         // cmdsize
            appendLE32(48, to: &data)         // dataoff
            appendLE32(UInt32(payload.count), to: &data)
            data.append(payload)
        }
        return data
    }

    /// Structural fixture only. The macOS integration tests use actual ad hoc signatures.
    private func metadataFixture(identifier: String, team: String?, info: Data, resources: Data) -> Data {
        var name = Data(identifier.utf8) + Data([0])
        let teamOffset = team == nil ? 0 : UInt32(52 + name.count)
        if let team {
            name.append(contentsOf: team.utf8)
            name.append(0)
        }
        let hashes = Data(SHA256.hash(data: resources)) + Data(count: 32) + Data(SHA256.hash(data: info))
        let hashOffset = UInt32(52 + name.count + hashes.count)
        let directoryLength = hashOffset + 32
        let words: [UInt32] = [
            0xFADE_0CC0, 20 + directoryLength, 1, 0, 20, // Embedded signature with one directory
            0xFADE_0C02, directoryLength, 0x20200, 2, hashOffset, 52, 3, 1, 48, 0x2002_000C, 0,
            0, teamOffset,
        ]
        return words.map(\.bigEndian).withUnsafeBytes { Data($0) } + name + hashes + Data(count: 32)
    }

    private func createMockApp(
        bundleID: String = "app.demo.ridge",
        execName: String = "Ridge",
        profileCMS: Data?,
        signingTeam: String? = nil,
        includeCodeResources: Bool = true,
        includeMachOCodeSig: Bool = true,
        extensions: [(name: String, bundleID: String, pointID: String, profileCMS: Data?)] = []
    ) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("Ridge.app", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let info: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": execName,
            "CFBundleName": execName,
        ]
        let infoData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try infoData.write(to: dir.appendingPathComponent("Info.plist"))

        let files = ["Info.plist": Data(Insecure.SHA1.hash(data: infoData))]
        let resources: [String: Any] = ["files": files, "files2": [String: Any]()]
        let seal = try PropertyListSerialization.data(fromPropertyList: resources, format: .xml, options: 0)
        let payload = metadataFixture(identifier: bundleID, team: signingTeam, info: infoData, resources: seal)
        try makeMinimalMachO64(includeCodeSignature: includeMachOCodeSig, payload: payload)
            .write(to: dir.appendingPathComponent(execName))

        if includeCodeResources {
            let csDir = dir.appendingPathComponent("_CodeSignature", isDirectory: true)
            try FileManager.default.createDirectory(at: csDir, withIntermediateDirectories: true)
            try seal.write(to: csDir.appendingPathComponent("CodeResources"))
        }

        if let profileCMS {
            try profileCMS.write(to: dir.appendingPathComponent("embedded.mobileprovision"))
        }

        if !extensions.isEmpty {
            let plugins = dir.appendingPathComponent("PlugIns", isDirectory: true)
            try FileManager.default.createDirectory(at: plugins, withIntermediateDirectories: true)
            for ext in extensions {
                let extDir = plugins.appendingPathComponent("\(ext.name).appex", isDirectory: true)
                try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
                let extInfo: [String: Any] = [
                    "CFBundleIdentifier": ext.bundleID,
                    "CFBundleDisplayName": ext.name,
                    "NSExtension": ["NSExtensionPointIdentifier": ext.pointID],
                ]
                let extData = try PropertyListSerialization.data(fromPropertyList: extInfo, format: .xml, options: 0)
                try extData.write(to: extDir.appendingPathComponent("Info.plist"))
                if let extProf = ext.profileCMS {
                    try extProf.write(to: extDir.appendingPathComponent("embedded.mobileprovision"))
                }
            }
        }
        return dir
    }

    func testPreflightAdvisorDetectsAppexConflictWithAndWithoutWildcard() throws {
        let certDER = TestFixtures.makeSyntheticCertDER()
        let full = try MobileProvisionParser.parse(data: TestFixtures.wrapCMS(plist: TestFixtures.makeProfilePlist(
            uuid: "full-1",
            appID: "DEMO7K2Q9X.app.demo.ridge",
            certs: [certDER],
            entitlements: [
                "com.apple.security.application-groups": ["group.demo"],
                "aps-environment": "production",
            ]
        )))
        let wild = try MobileProvisionParser.parse(data: TestFixtures.wrapCMS(plist: TestFixtures.makeProfilePlist(
            uuid: "wild-1",
            appID: "DEMO7K2Q9X.*",
            certs: [certDER],
            entitlements: [:]
        )))

        let appURL = try createMockApp(
            profileCMS: nil,
            extensions: [
                ("Widget", "app.demo.ridge.widget", "com.apple.widgetkit-extension", nil),
                ("ShareExt", "app.demo.ridge.share", "com.apple.share-services", nil),
            ]
        )
        defer { try? FileManager.default.removeItem(at: appURL.deletingLastPathComponent()) }

        let exts = try AppexInspector.inspectAppBundle(at: appURL)
        XCTAssertEqual(exts.count, 2)
        XCTAssertEqual(exts.map(\.kind), [.share, .widget])

        let withWild = SigningPreflightAdvisor.evaluate(extensions: exts, selectedProfile: full, availableProfiles: [full, wild])
        guard case .explicitProfileConflict(_, let caps, let matched, let delta) = withWild else {
            return XCTFail("Expected explicitProfileConflict")
        }
        XCTAssertEqual(Set(caps), [.appGroups, .pushNotifications])
        XCTAssertEqual(matched?.uuid, "wild-1")
        XCTAssertEqual(Set(delta?.lostWhenSwitchingToWildcard ?? []), [.appGroups, .pushNotifications])

        let withoutWild = SigningPreflightAdvisor.evaluate(extensions: exts, selectedProfile: full, availableProfiles: [full])
        guard case .explicitProfileConflict(_, _, let matchedNone, _) = withoutWild else {
            return XCTFail("Expected explicitProfileConflict")
        }
        XCTAssertNil(matchedNone)

        XCTAssertEqual(
            SigningPreflightAdvisor.evaluate(extensions: exts, selectedProfile: wild, availableProfiles: [full, wild]),
            .noConflict
        )
    }

    func testInspectionErrorIsNotEvidenceThatAllExtensionsWereRemoved() throws {
        let cert = TestFixtures.makeSyntheticCertDER()
        let profile = try TestFixtures.wrapCMS(plist: TestFixtures.makeProfilePlist(
            appID: "DEMO7K2Q9X.*", certs: [cert], entitlements: [:]
        ))
        let app = try createMockApp(profileCMS: profile)
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(
            at: app.appendingPathComponent("PlugIns/Incomplete.appex"), withIntermediateDirectories: true
        )
        let report = SignatureIntegrityVerifier.verify(
            appBundleURL: app, signingCertSHA1: nil,
            signingCertSHA256: HexEncoding.lowercaseHex(SHA256.hash(data: cert)), expectedTeamID: nil
        )
        XCTAssertFalse(report.isVerified)
        guard case .failed = report.check(for: .extensionsIntegrity)?.outcome else {
            return XCTFail("Inspection failed; this bundle is not extension-free")
        }
    }

    func testIntegrityVerifierValidAndFailureModes() throws {
        let certDER = TestFixtures.makeSyntheticCertDER()
        let certSHA256 = HexEncoding.lowercaseHex(SHA256.hash(data: certDER))
        let deviceUDID = "00000000-0000000000000000"

        let validCMS = try TestFixtures.wrapCMS(plist: TestFixtures.makeProfilePlist(
            appID: "DEMO7K2Q9X.app.demo.ridge",
            devices: [deviceUDID],
            certs: [certDER],
            entitlements: ["aps-environment": "production"]
        ))

        // 1. Fully valid bundle
        let validApp = try createMockApp(profileCMS: validCMS)
        defer { try? FileManager.default.removeItem(at: validApp.deletingLastPathComponent()) }

        let okReport = SignatureIntegrityVerifier.verify(
            appBundleURL: validApp,
            signingCertSHA1: nil,
            signingCertSHA256: certSHA256,
            expectedTeamID: "DEMO7K2Q9X",
            ocspStatus: .active,
            deviceUDID: deviceUDID
        )
        XCTAssertTrue(okReport.isVerified)
        XCTAssertEqual(okReport.passedCount, 7)

        // 2. Missing embedded.mobileprovision (0xe8008015 prevention!)
        let missingProfApp = try createMockApp(profileCMS: nil)
        defer { try? FileManager.default.removeItem(at: missingProfApp.deletingLastPathComponent()) }

        let missingReport = SignatureIntegrityVerifier.verify(
            appBundleURL: missingProfApp,
            signingCertSHA1: nil,
            signingCertSHA256: certSHA256,
            expectedTeamID: "DEMO7K2Q9X"
        )
        XCTAssertFalse(missingReport.isVerified)
        guard case .failed(let reason, _) = missingReport.check(for: .embeddedProfile)?.outcome else {
            return XCTFail("Expected embeddedProfile failure")
        }
        XCTAssertTrue(reason.contains("0xe8008015"))

        // 3. Mismatched Team ID & missing LC_CODE_SIGNATURE
        let badSigApp = try createMockApp(profileCMS: validCMS, includeMachOCodeSig: false)
        defer { try? FileManager.default.removeItem(at: badSigApp.deletingLastPathComponent()) }

        let badSigReport = SignatureIntegrityVerifier.verify(
            appBundleURL: badSigApp,
            signingCertSHA1: nil,
            signingCertSHA256: certSHA256,
            expectedTeamID: "OTHERTEAM1"
        )
        XCTAssertFalse(badSigReport.isVerified)
        if case .failed = badSigReport.check(for: .teamAndCertificate)?.outcome {} else {
            XCTFail("Expected teamAndCertificate failure")
        }
        if case .failed = badSigReport.check(for: .codeSignature)?.outcome {} else {
            XCTFail("Expected codeSignature failure")
        }

        // 4. Unauthorized device UDID
        let wrongUDIDReport = SignatureIntegrityVerifier.verify(
            appBundleURL: validApp,
            signingCertSHA1: nil,
            signingCertSHA256: certSHA256,
            expectedTeamID: "DEMO7K2Q9X",
            deviceUDID: "DEADBEEF-0000000000000000"
        )
        XCTAssertFalse(wrongUDIDReport.isVerified)
        if case .failed = wrongUDIDReport.check(for: .deviceEligibility)?.outcome {} else {
            XCTFail("Expected deviceEligibility failure")
        }

        // 5. Unknown device UDID (not supplied) stays .unknown without failing mandatory checks
        let unknownUDIDReport = SignatureIntegrityVerifier.verify(
            appBundleURL: validApp,
            signingCertSHA1: nil,
            signingCertSHA256: certSHA256,
            expectedTeamID: "DEMO7K2Q9X",
            deviceUDID: nil
        )
        XCTAssertTrue(unknownUDIDReport.isVerified)
        if case .unknown = unknownUDIDReport.check(for: .deviceEligibility)?.outcome {} else {
            XCTFail("Expected deviceEligibility unknown")
        }

        // 6. Expired profile
        let expiredCMS = try TestFixtures.wrapCMS(plist: TestFixtures.makeProfilePlist(
            appID: "DEMO7K2Q9X.app.demo.ridge",
            expirationDate: Date().addingTimeInterval(-3600),
            certs: [certDER],
            entitlements: [:]
        ))
        let expiredApp = try createMockApp(profileCMS: expiredCMS)
        defer { try? FileManager.default.removeItem(at: expiredApp.deletingLastPathComponent()) }

        let expiredReport = SignatureIntegrityVerifier.verify(
            appBundleURL: expiredApp,
            signingCertSHA1: nil,
            signingCertSHA256: certSHA256,
            expectedTeamID: "DEMO7K2Q9X"
        )
        XCTAssertFalse(expiredReport.isVerified)

        // 7. Wildcard app with missing extension profile
        let wildCMS = try TestFixtures.wrapCMS(plist: TestFixtures.makeProfilePlist(
            appID: "DEMO7K2Q9X.*",
            certs: [certDER],
            entitlements: [:]
        ))
        let brokenExtApp = try createMockApp(
            profileCMS: wildCMS,
            extensions: [("Widget", "app.demo.ridge.widget", "com.apple.widgetkit-extension", nil)]
        )
        defer { try? FileManager.default.removeItem(at: brokenExtApp.deletingLastPathComponent()) }

        let extReport = SignatureIntegrityVerifier.verify(
            appBundleURL: brokenExtApp,
            signingCertSHA1: nil,
            signingCertSHA256: certSHA256,
            expectedTeamID: "DEMO7K2Q9X"
        )
        XCTAssertFalse(extReport.isVerified)
        if case .failed = extReport.check(for: .extensionsIntegrity)?.outcome {} else {
            XCTFail("Expected extensionsIntegrity failure")
        }
    }

    func testDualModeExplicitBundleIDWatchAppAndWildcardPrefixRules() throws {
        let certDER = TestFixtures.makeSyntheticCertDER()
        let certSHA256 = HexEncoding.lowercaseHex(SHA256.hash(data: certDER))

        // 1. Explicit Full-Entitlement allows a completely different Info.plist CFBundleIdentifier
        let explicitCMS = try TestFixtures.wrapCMS(plist: TestFixtures.makeProfilePlist(
            uuid: "exp-custom-id",
            appID: "DEMO7K2Q9X.com.udidsign.explicit",
            certs: [certDER],
            entitlements: ["aps-environment": "production"]
        ))
        let clonedApp = try createMockApp(bundleID: "org.thirdparty.clone", profileCMS: explicitCMS)
        defer { try? FileManager.default.removeItem(at: clonedApp.deletingLastPathComponent()) }

        let explicitReport = SignatureIntegrityVerifier.verify(
            appBundleURL: clonedApp,
            signingCertSHA1: nil,
            signingCertSHA256: certSHA256,
            expectedTeamID: "DEMO7K2Q9X"
        )
        XCTAssertTrue(explicitReport.isVerified, "Explicit profile must allow cloned/different CFBundleIdentifier")
        if case .passed = explicitReport.check(for: .bundleIdentifierMatch)?.outcome {} else {
            XCTFail("Expected bundleIdentifierMatch .passed for explicit profile")
        }

        // 2. Wildcard com.* MUST reject org.thirdparty.clone
        let comWildCMS = try TestFixtures.wrapCMS(plist: TestFixtures.makeProfilePlist(
            uuid: "wild-com",
            appID: "DEMO7K2Q9X.com.*",
            certs: [certDER],
            entitlements: [:]
        ))
        let orgApp = try createMockApp(bundleID: "org.thirdparty.clone", profileCMS: comWildCMS)
        defer { try? FileManager.default.removeItem(at: orgApp.deletingLastPathComponent()) }

        let wildMismatch = SignatureIntegrityVerifier.verify(
            appBundleURL: orgApp,
            signingCertSHA1: nil,
            signingCertSHA256: certSHA256,
            expectedTeamID: "DEMO7K2Q9X"
        )
        XCTAssertFalse(wildMismatch.isVerified)
        if case .failed = wildMismatch.check(for: .bundleIdentifierMatch)?.outcome {} else {
            XCTFail("Expected bundleIdentifierMatch .failed when org.* app uses com.* wildcard")
        }

        // 3. Wildcard extension Bundle ID must start with "<mainBundleID>."
        let badPrefixExtApp = try createMockApp(
            bundleID: "com.demo.main",
            profileCMS: comWildCMS,
            extensions: [("Widget", "com.other.widget", "com.apple.widgetkit-extension", comWildCMS)]
        )
        defer { try? FileManager.default.removeItem(at: badPrefixExtApp.deletingLastPathComponent()) }

        let badPrefixReport = SignatureIntegrityVerifier.verify(
            appBundleURL: badPrefixExtApp,
            signingCertSHA1: nil,
            signingCertSHA256: certSHA256,
            expectedTeamID: "DEMO7K2Q9X"
        )
        XCTAssertFalse(badPrefixReport.isVerified)
        if case .failed = badPrefixReport.check(for: .extensionsIntegrity)?.outcome {} else {
            XCTFail("Expected extensionsIntegrity .failed when extension lacks main bundle ID prefix")
        }

        // 4. Watch/*.app detected by AppexInspector and fails explicit integrity verification if left inside
        let watchApp = try createMockApp(bundleID: "org.thirdparty.clone", profileCMS: explicitCMS)
        defer { try? FileManager.default.removeItem(at: watchApp.deletingLastPathComponent()) }
        let watchBundle = watchApp.appendingPathComponent("Watch/Companion.app", isDirectory: true)
        try FileManager.default.createDirectory(at: watchBundle, withIntermediateDirectories: true)
        let watchPlist = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "org.thirdparty.clone.watchkitapp",
                "CFBundleDisplayName": "Companion",
            ],
            format: .xml,
            options: 0
        )
        try watchPlist.write(to: watchBundle.appendingPathComponent("Info.plist"))

        let detected = try AppexInspector.inspectAppBundle(at: watchApp)
        XCTAssertEqual(detected.count, 1)
        XCTAssertEqual(detected.first?.kind, .watchApp)
        let watchReport = SignatureIntegrityVerifier.verify(
            appBundleURL: watchApp,
            signingCertSHA1: nil,
            signingCertSHA256: certSHA256,
            expectedTeamID: "DEMO7K2Q9X"
        )
        XCTAssertFalse(watchReport.isVerified)
        if case .failed = watchReport.check(for: .extensionsIntegrity)?.outcome {} else {
            XCTFail("Expected Watch app to fail explicit profile extensionsIntegrity check")
        }
    }

    func testSignedTeamMustAgreeWithTheEmbeddedProfileWhenPresent() throws {
        let cms = try TestFixtures.wrapCMS(plist: TestFixtures.makeProfilePlist(
            teamID: "TEST", appID: "TEST.*", allDevices: true, entitlements: [:]
        ))
        for team in ["TEST", "OTHER", "TEST2"] {
            let app = try createMockApp(profileCMS: cms, signingTeam: team)
            defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
            let report = SignatureIntegrityVerifier.verify(
                appBundleURL: app, signingCertSHA1: nil, signingCertSHA256: nil, expectedTeamID: nil
            )
            if team == "TEST" {
                XCTAssertTrue(report.isVerified)
            } else {
                XCTAssertFalse(report.isVerified)
                guard case .failed = report.check(for: .codeSignature)?.outcome else {
                    return XCTFail("The signed directory names a different team")
                }
            }
        }
    }

    func testSignatureCommandMustFitEntirelyInItsOwnSlice() throws {
        let thin = makeMinimalMachO64(includeCodeSignature: true)
        XCTAssertTrue(try MachOSignatureInspector.hasCodeSignatureLoadCommand(in: thin))
        var overlap = thin
        overlap[40] = 16
        var repeated = thin
        repeated[16] = 2
        for data in [overlap, repeated, Data(thin.dropLast())] {
            XCTAssertNotEqual(try? MachOSignatureInspector.hasCodeSignatureLoadCommand(in: data), true)
        }

        func fat(_ size: UInt32) -> Data {
            let words: [UInt32] = [0xCAFE_BABE, 1, 0x0100_000C, 0, 28, size, 0]
            return words.map(\.bigEndian).withUnsafeBytes { Data($0) } + thin
        }
        XCTAssertTrue(try MachOSignatureInspector.hasCodeSignatureLoadCommand(in: fat(UInt32(thin.count))))
        XCTAssertNotEqual(try? MachOSignatureInspector.hasCodeSignatureLoadCommand(in: fat(48)), true)
        XCTAssertNotEqual(try? MachOSignatureInspector.hasCodeSignatureLoadCommand(in: fat(.max)), true)

        let entry: [UInt32] = [0x0100_000C, 0, 48, UInt32(thin.count), 0]
        let table: [UInt32] = [0xCAFE_BABE, 2] + entry + entry
        let overlapping = table.map(\.bigEndian).withUnsafeBytes { Data($0) } + thin
        XCTAssertThrowsError(try MachOSignatureInspector.hasCodeSignatureLoadCommand(in: overlapping))
    }

    func testFat64SignatureRangesAreCheckedBeforeConvertingToInt() throws {
        let thin = makeMinimalMachO64(includeCodeSignature: true)
        func image(offset: UInt64 = 40, size: UInt64 = UInt64(thin.count)) -> Data {
            let words: [UInt32] = [0xCAFE_BABF, 1, 0x0100_000C, 0,
                                   UInt32(offset >> 32), UInt32(truncatingIfNeeded: offset),
                                   UInt32(size >> 32), UInt32(truncatingIfNeeded: size), 0, 0]
            return words.map(\.bigEndian).withUnsafeBytes { Data($0) } + thin
        }
        let valid = image()
        XCTAssertTrue(try MachOSignatureInspector.hasCodeSignatureLoadCommand(in: valid))
        let shifted = (Data([0]) + valid).dropFirst()
        XCTAssertTrue(try MachOSignatureInspector.hasCodeSignatureLoadCommand(in: shifted))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        for bytes in [image(offset: .max), image(offset: UInt64(Int.max)), image(size: .max),
                      image(size: 48), Data(valid.prefix(39))] {
            XCTAssertNotEqual(try? MachOSignatureInspector.hasCodeSignatureLoadCommand(in: bytes), true)
            try bytes.write(to: file)
            XCTAssertNil(MachOSignatureInspector.embeddedEntitlementsPlist(at: file))
        }
    }
}
