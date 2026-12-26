import Foundation
import SignaCore
import XCTest
@testable import SignaEngine

extension SignaEngineTests {
    // Continues the pipeline in its original workspace, after the identity rotation.
    func assertSigningOptionsAndPreflight(
        fm: FileManager,
        root: URL,
        mainC: URL,
        engine: SignaSigningEngine,
        identity: CertificateIdentity,
        profile: ProvisioningProfile,
        wildProfile: ProvisioningProfile
    ) async throws {
        // 11. Scenario G: SigningOptions patching (all 6 ON vs factory defaults) + 7/7 post-sign verification
        let optsStage = root.appendingPathComponent("opts-unsigned", isDirectory: true)
        let optsAppDir = optsStage.appendingPathComponent("Payload/OptsDemo.app", isDirectory: true)
        try fm.createDirectory(at: optsAppDir, withIntermediateDirectories: true)

        let optsExecURL = optsAppDir.appendingPathComponent("OptsDemo")
        try runTool("/usr/bin/clang", args: ["-arch", "arm64", "-o", optsExecURL.path, mainC.path])
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: optsExecURL.path)

        let optsInfo: [String: Any] = [
            "CFBundleDisplayName": "OptsDemo",
            "CFBundleName": "OptsDemo",
            "CFBundleExecutable": "OptsDemo",
            "CFBundleIdentifier": "org.signa.optsdemo",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "1",
            "UIDeviceFamily": [1],
            "CFBundleURLTypes": [
                ["CFBundleURLSchemes": ["optsdemo"]],
            ],
        ]
        try PropertyListSerialization.data(fromPropertyList: optsInfo, format: .xml, options: 0)
            .write(to: optsAppDir.appendingPathComponent("Info.plist"))

        let optsUnsignedIPA = root.appendingPathComponent("OptsDemo.ipa")
        try FastIPAArchive.archive(directory: optsStage, to: optsUnsignedIPA, compression: .store)

        let optsAppItem = ImportedAppItem(
            displayName: "OptsDemo",
            bundleIdentifier: "org.signa.optsdemo",
            version: "1.0.0",
            fileSizeBytes: 1024,
            ipaURL: optsUnsignedIPA
        )

        // G1: Factory defaults leave Info.plist untouched (URL schemes kept, new keys absent)
        let defaultOptsReq = SigningRequest(
            app: optsAppItem,
            displayName: "OptsDemo Default",
            bundleIdentifier: "org.signa.optsdemo",
            version: "1.0.0",
            identity: identity,
            profile: profile,
            extensionPolicy: .removeAll,
            compressionMode: .fastLocalOTA,
            signingOptions: .factoryDefaults
        )
        let defaultOptsRes = try await engine.sign(defaultOptsReq) { _ in }
        XCTAssertEqual(defaultOptsRes.verificationReport?.isVerified, true)
        XCTAssertEqual(defaultOptsRes.verificationReport?.passedCount, 7)
        let defaultExtract = root.appendingPathComponent("opts-default-extract", isDirectory: true)
        try FastIPAArchive.extract(zipURL: try XCTUnwrap(defaultOptsRes.signedIPAURL), to: defaultExtract)
        let defaultPlist = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: Data(contentsOf: defaultExtract.appendingPathComponent("Payload/OptsDemo.app/Info.plist")),
                options: [],
                format: nil
            ) as? [String: Any]
        )
        XCTAssertNotNil(defaultPlist["CFBundleURLTypes"])
        XCTAssertNil(defaultPlist["UIFileSharingEnabled"])
        XCTAssertNil(defaultPlist["LSSupportsOpeningDocumentsInPlace"])
        XCTAssertNil(defaultPlist["CADisableMinimumFrameDurationOnPhone"])
        XCTAssertNil(defaultPlist["UIDesignRequiresCompatibility"])
        XCTAssertNil(defaultPlist["LSSupportsGameMode"])
        XCTAssertNil(defaultPlist["GCSupportsGameMode"])
        XCTAssertNil(defaultPlist["UIRequiresFullScreen"])
        XCTAssertEqual(defaultPlist["UIDeviceFamily"] as? [Int], [1])

        // G2: All 6 options enabled patch Info.plist and ensure Mach-O SDK >= 26.0.0
        let allOn = SigningOptions(
            enableFileSharing: true,
            removeURLSchemes: true,
            allowProMotion: true,
            enableGameMode: true,
            enableIPadFullscreen: true,
            enableLiquidGlass: true
        )
        let allOnReq = SigningRequest(
            app: optsAppItem,
            displayName: "OptsDemo AllOn",
            bundleIdentifier: "org.signa.optsdemo",
            version: "1.0.0",
            identity: identity,
            profile: profile,
            extensionPolicy: .removeAll,
            compressionMode: .fastLocalOTA,
            signingOptions: allOn
        )
        let allOnRes = try await engine.sign(allOnReq) { _ in }
        XCTAssertEqual(allOnRes.verificationReport?.isVerified, true)
        XCTAssertEqual(allOnRes.verificationReport?.passedCount, 7)
        let allOnExtract = root.appendingPathComponent("opts-allon-extract", isDirectory: true)
        try FastIPAArchive.extract(zipURL: try XCTUnwrap(allOnRes.signedIPAURL), to: allOnExtract)
        let allOnPlist = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: Data(contentsOf: allOnExtract.appendingPathComponent("Payload/OptsDemo.app/Info.plist")),
                options: [],
                format: nil
            ) as? [String: Any]
        )
        XCTAssertEqual(allOnPlist["UIFileSharingEnabled"] as? Bool, true)
        XCTAssertEqual(allOnPlist["LSSupportsOpeningDocumentsInPlace"] as? Bool, true)
        XCTAssertNil(allOnPlist["CFBundleURLTypes"])
        XCTAssertEqual(allOnPlist["CADisableMinimumFrameDurationOnPhone"] as? Bool, true)
        XCTAssertEqual(allOnPlist["LSSupportsGameMode"] as? Bool, true)
        XCTAssertEqual(allOnPlist["GCSupportsGameMode"] as? Bool, true)
        XCTAssertEqual(allOnPlist["UIDeviceFamily"] as? [Int], [1, 2])
        XCTAssertEqual(allOnPlist["UIRequiresFullScreen"] as? Bool, true)
        XCTAssertEqual(allOnPlist["UIDesignRequiresCompatibility"] as? Bool, false)

        let signedExecData = try Data(contentsOf: allOnExtract.appendingPathComponent("Payload/OptsDemo.app/OptsDemo"))
        if let sdk = readLCBuildVersionSDK(fromThinMachO64: signedExecData) {
            XCTAssertGreaterThanOrEqual(sdk, SigningOptionsPatcher.sdkVersion26_0_0)
        }

        // 12. Scenario H: Pre-sign validation blocks encrypted main Mach-O & retained encrypted .appex
        func injectEncryptionInfo64(into machOURL: URL, cryptID: UInt32) throws {
            var data = try Data(contentsOf: machOURL)
            guard data.count >= 32 else { return }
            func readU32(_ i: Int) -> UInt32 {
                UInt32(data[i]) | (UInt32(data[i + 1]) << 8) | (UInt32(data[i + 2]) << 16) | (UInt32(data[i + 3]) << 24)
            }
            func writeU32(_ val: UInt32, at i: Int) {
                var le = val.littleEndian
                withUnsafeBytes(of: &le) { bytes in
                    for b in 0..<4 { data[i + b] = bytes[b] }
                }
            }
            let ncmds = readU32(16)
            let sizeofcmds = readU32(20)
            let insertAt = Int(32 + sizeofcmds)
            guard insertAt + 24 <= data.count else {
                XCTFail("No header padding space to insert LC_ENCRYPTION_INFO_64")
                return
            }
            writeU32(0x2C, at: insertAt)
            writeU32(24, at: insertAt + 4)
            writeU32(0x4000, at: insertAt + 8)
            writeU32(0x4000, at: insertAt + 12)
            writeU32(cryptID, at: insertAt + 16)
            writeU32(0, at: insertAt + 20)
            writeU32(ncmds + 1, at: 16)
            writeU32(sizeofcmds + 24, at: 20)
            try data.write(to: machOURL)
        }

        // H1: Encrypted main executable -> fails before .sign / .verify / .package
        let encStage = root.appendingPathComponent("enc-main", isDirectory: true)
        let encAppDir = encStage.appendingPathComponent("Payload/EncApp.app", isDirectory: true)
        try fm.createDirectory(at: encAppDir, withIntermediateDirectories: true)
        let encExecURL = encAppDir.appendingPathComponent("EncApp")
        try runTool("/usr/bin/clang", args: ["-arch", "arm64", "-o", encExecURL.path, mainC.path])
        try injectEncryptionInfo64(into: encExecURL, cryptID: 1)
        let encInfo: [String: Any] = [
            "CFBundleDisplayName": "EncApp",
            "CFBundleName": "EncApp",
            "CFBundleExecutable": "EncApp",
            "CFBundleIdentifier": "org.signa.encapp",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "1",
        ]
        try PropertyListSerialization.data(fromPropertyList: encInfo, format: .xml, options: 0)
            .write(to: encAppDir.appendingPathComponent("Info.plist"))
        let encIPA = root.appendingPathComponent("EncApp.ipa")
        try FastIPAArchive.archive(directory: encStage, to: encIPA, compression: .store)
        let encItem = ImportedAppItem(
            displayName: "EncApp",
            bundleIdentifier: "org.signa.encapp",
            version: "1.0.0",
            fileSizeBytes: 1024,
            ipaURL: encIPA
        )
        let encReq = SigningRequest(
            app: encItem,
            displayName: "EncApp",
            bundleIdentifier: "org.signa.encapp",
            version: "1.0.0",
            identity: identity,
            profile: profile,
            extensionPolicy: .removeAll
        )
        final class PhaseRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [SigningPhase] = []
            func append(_ phase: SigningPhase) { lock.lock(); items.append(phase); lock.unlock() }
            func all() -> [SigningPhase] { lock.lock(); defer { lock.unlock() }; return items }
        }
        let recorder = PhaseRecorder()
        do {
            _ = try await engine.sign(encReq) { snap in recorder.append(snap.phase) }
            XCTFail("Expected preSignValidationFailed(.encryptedBinary)")
        } catch let error as SigningEngineError {
            XCTAssertEqual(error, .preSignValidationFailed(.encryptedBinary(binaryPaths: ["EncApp"])))
        }
        let seenPhases = recorder.all()
        XCTAssertFalse(seenPhases.contains(.sign))
        XCTAssertFalse(seenPhases.contains(.verify))
        XCTAssertFalse(seenPhases.contains(.package))

        // H2: Decrypted main + encrypted .appex -> .removeAll succeeds, .keepAll fails
        let encExtStage = root.appendingPathComponent("enc-ext", isDirectory: true)
        let encExtAppDir = encExtStage.appendingPathComponent("Payload/EncExtHost.app", isDirectory: true)
        let encExtPluginDir = encExtAppDir.appendingPathComponent("PlugIns/EncWidget.appex", isDirectory: true)
        try fm.createDirectory(at: encExtPluginDir, withIntermediateDirectories: true)
        let encExtMainURL = encExtAppDir.appendingPathComponent("EncExtHost")
        try runTool("/usr/bin/clang", args: ["-arch", "arm64", "-o", encExtMainURL.path, mainC.path])
        let encExtMainInfo: [String: Any] = [
            "CFBundleDisplayName": "EncExtHost",
            "CFBundleName": "EncExtHost",
            "CFBundleExecutable": "EncExtHost",
            "CFBundleIdentifier": "org.signa.encexthost",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "1",
        ]
        try PropertyListSerialization.data(fromPropertyList: encExtMainInfo, format: .xml, options: 0)
            .write(to: encExtAppDir.appendingPathComponent("Info.plist"))
        let encWidgetExecURL = encExtPluginDir.appendingPathComponent("EncWidget")
        try runTool("/usr/bin/clang", args: ["-arch", "arm64", "-o", encWidgetExecURL.path, mainC.path])
        try injectEncryptionInfo64(into: encWidgetExecURL, cryptID: 1)
        let encWidgetInfo: [String: Any] = [
            "CFBundleDisplayName": "EncWidget",
            "CFBundleExecutable": "EncWidget",
            "CFBundleIdentifier": "org.signa.encexthost.widget",
            "CFBundleShortVersionString": "1.0.0",
            "CFBundleVersion": "1",
            "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"],
        ]
        try PropertyListSerialization.data(fromPropertyList: encWidgetInfo, format: .xml, options: 0)
            .write(to: encExtPluginDir.appendingPathComponent("Info.plist"))
        let encExtIPA = root.appendingPathComponent("EncExtHost.ipa")
        try FastIPAArchive.archive(directory: encExtStage, to: encExtIPA, compression: .store)
        let encExtItem = ImportedAppItem(
            displayName: "EncExtHost",
            bundleIdentifier: "org.signa.encexthost",
            version: "1.0.0",
            fileSizeBytes: 1024,
            ipaURL: encExtIPA
        )

        // Remove extensions -> succeeds cleanly
        let stripExtReq = SigningRequest(
            app: encExtItem,
            displayName: "EncExtHost Stripped",
            bundleIdentifier: "org.signa.encexthost",
            version: "1.0.0",
            identity: identity,
            profile: profile,
            extensionPolicy: .removeAll
        )
        let stripExtRes = try await engine.sign(stripExtReq) { _ in }
        XCTAssertEqual(stripExtRes.verificationReport?.isVerified, true)
        XCTAssertEqual(stripExtRes.verificationReport?.passedCount, 7)

        // Keep extensions -> blocked by pre-sign validator
        let keepExtReq = SigningRequest(
            app: encExtItem,
            displayName: "EncExtHost Kept",
            bundleIdentifier: "org.signa.encexthost",
            version: "1.0.0",
            identity: identity,
            profile: wildProfile,
            extensionPolicy: .keepAll
        )
        do {
            _ = try await engine.sign(keepExtReq) { _ in }
            XCTFail("Expected preSignValidationFailed for encrypted retained .appex")
        } catch let error as SigningEngineError {
            XCTAssertEqual(error, .preSignValidationFailed(.encryptedBinary(binaryPaths: ["PlugIns/EncWidget.appex/EncWidget"])))
        }
    }

    func testSigningOptionsPatcherMachOSDK26() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("SignaSDK26Test-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        func appendU32LE(_ val: UInt32, to data: inout Data) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendU32BE(_ val: UInt32, to data: inout Data) {
            var be = val.bigEndian
            withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
        }
        func makeThinMachO64(sdk: UInt32) -> Data {
            var d = Data()
            // mach_header_64 (32 bytes)
            appendU32LE(0xFEED_FACF, to: &d) // MH_MAGIC_64
            appendU32LE(0x0100_000C, to: &d) // CPU_TYPE_ARM64
            appendU32LE(0, to: &d)           // cpusubtype
            appendU32LE(2, to: &d)           // MH_EXECUTE
            appendU32LE(1, to: &d)           // ncmds
            appendU32LE(24, to: &d)          // sizeofcmds
            appendU32LE(0, to: &d)           // flags
            appendU32LE(0, to: &d)           // reserved
            // LC_BUILD_VERSION (24 bytes)
            appendU32LE(0x32, to: &d)        // LC_BUILD_VERSION
            appendU32LE(24, to: &d)          // cmdsize
            appendU32LE(2, to: &d)           // PLATFORM_IOS
            appendU32LE(0x0011_0000, to: &d) // minos 17.0
            appendU32LE(sdk, to: &d)         // sdk
            appendU32LE(0, to: &d)           // ntools
            return d
        }

        // 1. Thin Mach-O with SDK 18.0 -> patched to 26.0
        let oldURL = root.appendingPathComponent("thin-old")
        try makeThinMachO64(sdk: 0x0012_0000).write(to: oldURL)
        let patchedOld = try SigningOptionsPatcher.patchMachOForSDK26(at: oldURL)
        XCTAssertEqual(patchedOld, 1)
        XCTAssertEqual(readLCBuildVersionSDK(fromThinMachO64: try Data(contentsOf: oldURL)), SigningOptionsPatcher.sdkVersion26_0_0)

        // 2. Thin Mach-O with SDK 27.0 -> never downgraded
        let newerURL = root.appendingPathComponent("thin-new")
        try makeThinMachO64(sdk: 0x001B_0000).write(to: newerURL)
        let patchedNew = try SigningOptionsPatcher.patchMachOForSDK26(at: newerURL)
        XCTAssertEqual(patchedNew, 0)
        XCTAssertEqual(readLCBuildVersionSDK(fromThinMachO64: try Data(contentsOf: newerURL)), 0x001B_0000)

        // 3. Fat Mach-O with two slices (SDK 18.0 + SDK 27.0) -> only slice 0 upgraded
        let slice0 = makeThinMachO64(sdk: 0x0012_0000)
        let slice1 = makeThinMachO64(sdk: 0x001B_0000)
        let slice0Offset: UInt32 = 64
        let slice1Offset: UInt32 = 128
        var fat = Data()
        appendU32BE(0xCAFE_BABE, to: &fat) // FAT_MAGIC
        appendU32BE(2, to: &fat)           // nfat_arch
        // fat_arch 0 (20 bytes)
        appendU32BE(0x0100_000C, to: &fat)
        appendU32BE(0, to: &fat)
        appendU32BE(slice0Offset, to: &fat)
        appendU32BE(UInt32(slice0.count), to: &fat)
        appendU32BE(0, to: &fat)
        // fat_arch 1 (20 bytes)
        appendU32BE(0x0100_000C, to: &fat)
        appendU32BE(2, to: &fat)
        appendU32BE(slice1Offset, to: &fat)
        appendU32BE(UInt32(slice1.count), to: &fat)
        appendU32BE(0, to: &fat)
        fat.append(Data(count: Int(slice0Offset) - fat.count))
        fat.append(slice0)
        fat.append(Data(count: Int(slice1Offset) - fat.count))
        fat.append(slice1)

        let fatURL = root.appendingPathComponent("fat-bin")
        try fat.write(to: fatURL)
        let patchedFat = try SigningOptionsPatcher.patchMachOForSDK26(at: fatURL)
        XCTAssertEqual(patchedFat, 1)
        let afterFat = try Data(contentsOf: fatURL)
        XCTAssertEqual(
            readLCBuildVersionSDK(fromThinMachO64: afterFat.subdata(in: Int(slice0Offset)..<Int(slice0Offset) + slice0.count)),
            SigningOptionsPatcher.sdkVersion26_0_0
        )
        XCTAssertEqual(
            readLCBuildVersionSDK(fromThinMachO64: afterFat.subdata(in: Int(slice1Offset)..<Int(slice1Offset) + slice1.count)),
            0x001B_0000
        )
    }

    private func readLCBuildVersionSDK(fromThinMachO64 data: Data) -> UInt32? {
        let bytes = Array(data)
        guard bytes.count >= 32 else { return nil }
        func u32(_ i: Int) -> UInt32 {
            UInt32(bytes[i]) | (UInt32(bytes[i + 1]) << 8) | (UInt32(bytes[i + 2]) << 16) | (UInt32(bytes[i + 3]) << 24)
        }
        guard u32(0) == 0xFEED_FACF else { return nil }
        let ncmds = Int(u32(16))
        var cursor = 32
        for _ in 0..<ncmds {
            guard cursor + 8 <= bytes.count else { break }
            let cmd = u32(cursor)
            let cmdsize = Int(u32(cursor + 4))
            guard cmdsize >= 8, cursor + cmdsize <= bytes.count else { break }
            if cmd == 0x32 && cmdsize >= 24 {
                return u32(cursor + 16)
            }
            cursor += cmdsize
        }
        return nil
    }
}
