import Foundation
import XCTest
@testable import SignaCore

final class PreSignIPAValidatorTests: XCTestCase {
    private func appendU32LE(_ val: UInt32, to data: inout Data) {
        var le = val.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendU32BE(_ val: UInt32, to data: inout Data) {
        var be = val.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private func makeMachO(
        is64: Bool = true,
        cpuType: UInt32 = 0x0100_000C,
        cpuSubtype: UInt32 = 0,
        platform: UInt32? = 2,
        cryptID: UInt32? = nil
    ) -> Data {
        var cmds = Data()
        var ncmds: UInt32 = 0

        if let platform {
            // LC_BUILD_VERSION (24 bytes)
            appendU32LE(0x32, to: &cmds)
            appendU32LE(24, to: &cmds)
            appendU32LE(platform, to: &cmds)
            appendU32LE(0x0011_0000, to: &cmds)
            appendU32LE(0x0012_0000, to: &cmds)
            appendU32LE(0, to: &cmds)
            ncmds += 1
        }

        if let cryptID {
            if is64 {
                // LC_ENCRYPTION_INFO_64 (24 bytes)
                appendU32LE(0x2C, to: &cmds)
                appendU32LE(24, to: &cmds)
                appendU32LE(0x4000, to: &cmds)
                appendU32LE(0x8000, to: &cmds)
                appendU32LE(cryptID, to: &cmds)
                appendU32LE(0, to: &cmds)
            } else {
                // LC_ENCRYPTION_INFO (20 bytes)
                appendU32LE(0x21, to: &cmds)
                appendU32LE(20, to: &cmds)
                appendU32LE(0x4000, to: &cmds)
                appendU32LE(0x8000, to: &cmds)
                appendU32LE(cryptID, to: &cmds)
            }
            ncmds += 1
        }

        var d = Data()
        appendU32LE(is64 ? 0xFEED_FACF : 0xFEED_FACE, to: &d)
        appendU32LE(cpuType, to: &d)
        appendU32LE(cpuSubtype, to: &d)
        appendU32LE(2, to: &d)
        appendU32LE(ncmds, to: &d)
        appendU32LE(UInt32(cmds.count), to: &d)
        appendU32LE(0, to: &d)
        if is64 {
            appendU32LE(0, to: &d)
        }
        d.append(cmds)
        return d
    }

    private func makeFatMachO(slices: [(cpuType: UInt32, data: Data)]) -> Data {
        let headerSize = 8 + slices.count * 20
        var offset = UInt32((headerSize + 15) & ~15)
        var fat = Data()
        appendU32BE(0xCAFE_BABE, to: &fat)
        appendU32BE(UInt32(slices.count), to: &fat)
        var body = Data()
        for slice in slices {
            appendU32BE(slice.cpuType, to: &fat)
            appendU32BE(0, to: &fat)
            appendU32BE(offset, to: &fat)
            appendU32BE(UInt32(slice.data.count), to: &fat)
            appendU32BE(0, to: &fat)
            body.append(slice.data)
            let pad = ((16 - (slice.data.count % 16)) % 16)
            if pad > 0 { body.append(Data(count: pad)) }
            offset += UInt32(slice.data.count + pad)
        }
        let headerPad = Int((headerSize + 15) & ~15) - headerSize
        if headerPad > 0 { fat.append(Data(count: headerPad)) }
        fat.append(body)
        return fat
    }

    private func makeBundle(
        at root: URL,
        name: String = "Demo",
        execData: Data? = nil,
        includeInfoPlist: Bool = true
    ) throws -> URL {
        let appURL = root.appendingPathComponent("\(name).app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        if includeInfoPlist {
            let plist: [String: Any] = [
                "CFBundleIdentifier": "com.example.\(name.lowercased())",
                "CFBundleExecutable": name,
            ]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: appURL.appendingPathComponent("Info.plist"))
        }
        if let execData {
            try execData.write(to: appURL.appendingPathComponent(name))
        }
        return appURL
    }

    private func assertThrowsIssue(
        _ expected: PreSignValidationIssue,
        _ block: () throws -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try block(), file: file, line: line) { err in
            XCTAssertEqual(err as? PreSignValidationIssue, expected, file: file, line: line)
        }
    }

    func testAllPreSignValidationCases() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PreSignVal-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // 1. Encrypted thin 64-bit Mach-O -> encryptedBinary
        let encApp = try makeBundle(at: root, name: "EncThin", execData: makeMachO(cryptID: 1))
        assertThrowsIssue(.encryptedBinary(binaryPaths: ["EncThin"])) {
            try PreSignIPAValidator.validate(appBundleURL: encApp)
        }

        // 2. Decrypted thin 64-bit Mach-O -> PASS
        let decApp = try makeBundle(at: root, name: "DecThin", execData: makeMachO(cryptID: 0))
        XCTAssertNoThrow(try PreSignIPAValidator.validate(appBundleURL: decApp))

        // 3. Encrypted FAT Mach-O (arm64 cryptid=1) -> encryptedBinary
        let encFat = makeFatMachO(slices: [
            (0x0000_000C, makeMachO(is64: false, cpuType: 0x0000_000C, cryptID: 0)),
            (0x0100_000C, makeMachO(is64: true, cpuType: 0x0100_000C, cryptID: 1)),
        ])
        let encFatApp = try makeBundle(at: root, name: "EncFat", execData: encFat)
        assertThrowsIssue(.encryptedBinary(binaryPaths: ["EncFat"])) {
            try PreSignIPAValidator.validate(appBundleURL: encFatApp)
        }

        // 4. Legacy FAT Mach-O (armv7 cryptid=1, arm64 cryptid=0) -> PASS
        let legacyFat = makeFatMachO(slices: [
            (0x0000_000C, makeMachO(is64: false, cpuType: 0x0000_000C, cryptID: 1)),
            (0x0100_000C, makeMachO(is64: true, cpuType: 0x0100_000C, cryptID: 0)),
        ])
        let legacyFatApp = try makeBundle(at: root, name: "LegacyFat", execData: legacyFat)
        XCTAssertNoThrow(try PreSignIPAValidator.validate(appBundleURL: legacyFatApp))

        // 5. Decrypted main + encrypted embedded framework -> encryptedBinary
        let fwApp = try makeBundle(at: root, name: "FWHost", execData: makeMachO(cryptID: 0))
        let fwDir = fwApp.appendingPathComponent("Frameworks/Secret.framework", isDirectory: true)
        try fm.createDirectory(at: fwDir, withIntermediateDirectories: true)
        try makeMachO(cryptID: 1).write(to: fwDir.appendingPathComponent("Secret"))
        assertThrowsIssue(.encryptedBinary(binaryPaths: ["Frameworks/Secret.framework/Secret"])) {
            try PreSignIPAValidator.validate(appBundleURL: fwApp)
        }

        // 6. Decrypted main + encrypted retained .appex -> encryptedBinary
        let extApp = try makeBundle(at: root, name: "ExtHost", execData: makeMachO(cryptID: 0))
        let extDir = extApp.appendingPathComponent("PlugIns/Widget.appex", isDirectory: true)
        try fm.createDirectory(at: extDir, withIntermediateDirectories: true)
        let extPlist: [String: Any] = ["CFBundleIdentifier": "com.example.ext.widget", "CFBundleExecutable": "Widget"]
        try PropertyListSerialization.data(fromPropertyList: extPlist, format: .xml, options: 0)
            .write(to: extDir.appendingPathComponent("Info.plist"))
        try makeMachO(cryptID: 1).write(to: extDir.appendingPathComponent("Widget"))
        assertThrowsIssue(.encryptedBinary(binaryPaths: ["PlugIns/Widget.appex/Widget"])) {
            try PreSignIPAValidator.validate(appBundleURL: extApp)
        }

        // 7. x86_64-only & armv7-only -> unsupportedArchitecture
        let x86App = try makeBundle(at: root, name: "X86Only", execData: makeMachO(cpuType: 0x0100_0007, cryptID: 0))
        assertThrowsIssue(.unsupportedArchitecture(found: ["x86_64"])) {
            try PreSignIPAValidator.validate(appBundleURL: x86App)
        }
        let arm32App = try makeBundle(at: root, name: "Arm32", execData: makeMachO(is64: false, cpuType: 0x0000_000C, cryptID: 0))
        assertThrowsIssue(.unsupportedArchitecture(found: ["armv7"])) {
            try PreSignIPAValidator.validate(appBundleURL: arm32App)
        }

        // 8. arm64 iOS Simulator -> simulatorBinary
        let simApp = try makeBundle(at: root, name: "SimOnly", execData: makeMachO(platform: 7, cryptID: 0))
        assertThrowsIssue(.simulatorBinary) {
            try PreSignIPAValidator.validate(appBundleURL: simApp)
        }

        // 9. Non-Mach-O executable -> invalidExecutable
        let badApp = try makeBundle(at: root, name: "NotMachO", execData: Data("hello-world".utf8))
        assertThrowsIssue(.invalidExecutable(fileName: "NotMachO")) {
            try PreSignIPAValidator.validate(appBundleURL: badApp)
        }

        // 10. Missing Info.plist / missing executable
        let noPlistApp = try makeBundle(at: root, name: "NoPlist", execData: makeMachO(cryptID: 0), includeInfoPlist: false)
        assertThrowsIssue(.missingInfoPlist) {
            try PreSignIPAValidator.validate(appBundleURL: noPlistApp)
        }
        let noExecApp = try makeBundle(at: root, name: "NoExec", execData: nil)
        assertThrowsIssue(.missingExecutable(expectedName: "NoExec")) {
            try PreSignIPAValidator.validate(appBundleURL: noExecApp)
        }

        // 11. Injected dylib validation (missing, encrypted, x86_64)
        let missingDylib = root.appendingPathComponent("Missing.dylib")
        assertThrowsIssue(.invalidInjectedDylib(fileName: "Missing.dylib", detail: .unreadable)) {
            try PreSignIPAValidator.validate(appBundleURL: decApp, injectedDylibURLs: [missingDylib])
        }
        let encDylib = root.appendingPathComponent("Enc.dylib")
        try makeMachO(cryptID: 1).write(to: encDylib)
        assertThrowsIssue(.invalidInjectedDylib(fileName: "Enc.dylib", detail: .encrypted)) {
            try PreSignIPAValidator.validate(appBundleURL: decApp, injectedDylibURLs: [encDylib])
        }
        let x86Dylib = root.appendingPathComponent("X86.dylib")
        try makeMachO(cpuType: 0x0100_0007, cryptID: 0).write(to: x86Dylib)
        assertThrowsIssue(.invalidInjectedDylib(fileName: "X86.dylib", detail: .unsupportedArchitecture)) {
            try PreSignIPAValidator.validate(appBundleURL: decApp, injectedDylibURLs: [x86Dylib])
        }
    }

    private func fixtureRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func mixedArchitectureBinary() -> Data {
        makeFatMachO(slices: [
            (0x0100_0007, makeMachO(cpuType: 0x0100_0007, platform: 7, cryptID: 0)),
            (0x0100_000C, makeMachO(cryptID: 1)),
        ])
    }

    func testDeviceSliceCannotBeReplacedByAPlainIntelOrSimulatorSlice() throws {
        let root = try fixtureRoot()
        let app = try makeBundle(at: root, execData: mixedArchitectureBinary())
        let file = app.appendingPathComponent("Demo")
        let slices = try PreSignIPAValidator.inspectMachOSlices(at: file)
        XCTAssertEqual(slices.map(\.isArm64), [false, true])
        XCTAssertEqual(slices.map(\.isEncrypted), [false, true])
        assertThrowsIssue(.encryptedBinary(binaryPaths: ["Demo"])) {
            try PreSignIPAValidator.validate(appBundleURL: app)
        }

        try makeMachO(platform: 7).write(to: file)
        assertThrowsIssue(.simulatorBinary) { try PreSignIPAValidator.validate(appBundleURL: app) }
    }

    func testEncryptedEmbeddedSlicesReportedInStableOrder() throws {
        let root = try fixtureRoot()
        let app = try makeBundle(at: root, execData: makeMachO())
        let paths = ["Frameworks/Kit.framework/Actual", "Frameworks/Other.dylib",
                     "PlugIns/One.appex/One", "Extensions/Two.appex/Two"]
        for path in paths.reversed() {
            let url = app.appendingPathComponent(path)
            let folder = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if url.pathExtension != "dylib" {
                let info = ["CFBundleIdentifier": "example.demo." + url.lastPathComponent,
                            "CFBundleExecutable": url.lastPathComponent]
                try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
                    .write(to: folder.appendingPathComponent("Info.plist"))
            }
            try mixedArchitectureBinary().write(to: url)
        }
        assertThrowsIssue(.encryptedBinary(binaryPaths: paths)) {
            try PreSignIPAValidator.validate(appBundleURL: app)
        }
        let entries = try AppexInspector.inspectAppBundle(at: app)
        XCTAssertEqual(entries.map(\.relativePath), ["Extensions/Two.appex", "PlugIns/One.appex"])
        XCTAssertEqual(entries.map(\.displayName), ["Two", "One"])
        XCTAssertEqual(entries.map(\.kind), [.other, .other])
    }

    func testMalformedMachOHeadersAndCommandTablesFailBeforeSigning() throws {
        let root = try fixtureRoot()
        let app = try makeBundle(at: root)
        let url = app.appendingPathComponent("Demo")
        let valid = makeMachO(cryptID: 1)
        func replacing(_ position: Int, with value: UInt32) -> Data {
            var data = valid
            var word = Data()
            appendU32LE(value, to: &word)
            data.replaceSubrange(position..<(position + 4), with: word)
            return data
        }
        var shortBuild = Data(replacing(36, with: 8).prefix(40))
        shortBuild[16] = 1
        shortBuild[20] = 8
        var shortEncryption = Data(replacing(60, with: 8).prefix(64))
        shortEncryption[20] = 32
        let invalid = [Data(), Data(valid.prefix(7)), Data(valid.prefix(31)), Data(valid.dropLast()),
                       replacing(16, with: .max), replacing(20, with: .max),
                       replacing(36, with: 0), replacing(36, with: .max),
                       replacing(16, with: 1), replacing(52, with: .max), shortBuild, shortEncryption]
        for (index, data) in invalid.enumerated() {
            try data.write(to: url)
            XCTAssertThrowsError(try PreSignIPAValidator.inspectMachOSlices(at: url), "Malformed case \(index)") {
                XCTAssertEqual($0 as? MachOError, .truncated)
            }
            assertThrowsIssue(.invalidExecutable(fileName: "Demo")) {
                try PreSignIPAValidator.validate(appBundleURL: app)
            }
        }
    }

    func testExecutableAndInfoMustStayInsideTheBundle() throws {
        let root = try fixtureRoot()
        let app = try makeBundle(at: root, execData: makeMachO())
        for (name, issue) in [("Demo", PreSignValidationIssue.missingExecutable(expectedName: "Demo")),
                              ("Info.plist", .missingInfoPlist)] {
            let file = app.appendingPathComponent(name)
            let outside = root.appendingPathComponent(name)
            try FileManager.default.moveItem(at: file, to: outside)
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
            assertThrowsIssue(issue) { try PreSignIPAValidator.validate(appBundleURL: app) }
            try FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: outside, to: file)
        }
        XCTAssertNoThrow(try PreSignIPAValidator.validate(appBundleURL: app))
    }

    func testEmbeddedContainersCannotRedirectPreflightOutsideTheApp() throws {
        let root = try fixtureRoot()
        let app = try makeBundle(at: root, execData: makeMachO())
        let external = root.appendingPathComponent("External", isDirectory: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        for folder in ["Frameworks", "PlugIns", "Extensions"] {
            let link = app.appendingPathComponent(folder)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: external)
            assertThrowsIssue(.invalidAppBundle) { try PreSignIPAValidator.validate(appBundleURL: app) }
            try FileManager.default.removeItem(at: link)
        }
    }

    func testFrameworkCanLinkToAnExecutableInsideItsOwnVersionsDirectory() throws {
        let root = try fixtureRoot()
        let app = try makeBundle(at: root, execData: makeMachO())
        let framework = app.appendingPathComponent("Frameworks/Kit.framework", isDirectory: true)
        let file = framework.appendingPathComponent("Versions/A/Kit")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: framework.appendingPathComponent("Kit").path, withDestinationPath: "Versions/A/Kit"
        )
        try makeMachO().write(to: file)
        XCTAssertNoThrow(try PreSignIPAValidator.validate(appBundleURL: app))
        try mixedArchitectureBinary().write(to: file)
        assertThrowsIssue(.encryptedBinary(binaryPaths: ["Frameworks/Kit.framework/Kit"])) {
            try PreSignIPAValidator.validate(appBundleURL: app)
        }
    }

    func testEmbeddedExecutableMustNotResolveOutsideItsBundle() throws {
        let root = try fixtureRoot()
        let app = try makeBundle(at: root, execData: makeMachO())
        let external = root.appendingPathComponent("Other")
        try makeMachO().write(to: external)
        for path in ["Frameworks/Code.framework", "PlugIns/Widget.appex"] {
            let folder = app.appendingPathComponent(path, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": "example.demo.code", "CFBundleExecutable": "Code"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: folder.appendingPathComponent("Info.plist"))
            try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("Code"), withDestinationURL: external)
            assertThrowsIssue(.invalidAppBundle) { try PreSignIPAValidator.validate(appBundleURL: app) }
            try FileManager.default.removeItem(at: folder)
        }
    }

    func testInjectedLibraryErrorsAreSpecificToTheRejectedInput() throws {
        let root = try fixtureRoot()
        let app = try makeBundle(at: root, execData: makeMachO())
        let url = root.appendingPathComponent("Candidate.dylib")
        let cases: [(Data?, PreSignValidationIssue.DylibIssue)] = [
            (nil, .unreadable), (Data("plain text".utf8), .invalidMachO),
            (Data(), .invalidMachO), (makeMachO(platform: 7), .simulatorBinary),
            (mixedArchitectureBinary(), .encrypted),
        ]
        for (data, reason) in cases {
            try data?.write(to: url)
            assertThrowsIssue(.invalidInjectedDylib(fileName: url.lastPathComponent, detail: reason)) {
                try PreSignIPAValidator.validate(appBundleURL: app, injectedDylibURLs: [url])
            }
        }
    }

    func testUnreadableInjectedLibraryIsNotTreatedAsAnInvalidMachO() throws {
        let root = try fixtureRoot()
        let app = try makeBundle(at: root, execData: makeMachO())
        let file = root.appendingPathComponent("Unreadable.dylib")
        let fm = FileManager.default
        try makeMachO().write(to: file)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        if fm.isReadableFile(atPath: file.path) {
            // Privileged runners can still open mode-000 files. A dangling link is unreadable there too.
            try fm.removeItem(at: file)
            try fm.createSymbolicLink(atPath: file.path, withDestinationPath: "not-installed")
        }
        assertThrowsIssue(.invalidInjectedDylib(fileName: file.lastPathComponent, detail: .unreadable)) {
            try PreSignIPAValidator.validate(appBundleURL: app, injectedDylibURLs: [file])
        }
    }

    func testInjectedLibraryBasenamesMustBeUniqueIgnoringCase() throws {
        let root = try fixtureRoot()
        let app = try makeBundle(at: root, execData: makeMachO())
        let urls = try ["one/Example.dylib", "two/EXAMPLE.DYLIB", "two/Other.dylib"].map { path in
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try makeMachO().write(to: url)
            return url
        }
        XCTAssertNoThrow(try PreSignIPAValidator.validate(appBundleURL: app, injectedDylibURLs: [urls[0], urls[2]]))
        for pair in [[urls[0], urls[1]], [urls[1], urls[0]], [urls[0], urls[0]]] {
            assertThrowsIssue(.invalidInjectedDylib(fileName: pair[1].lastPathComponent, detail: .duplicateFilename)) {
                try PreSignIPAValidator.validate(appBundleURL: app, injectedDylibURLs: pair)
            }
        }
    }

    func testArm64eOnlyInjectedDylibIsRejectedWhileFatArm64AndArm64ePasses() throws {
        let root = try fixtureRoot()
        let app = try makeBundle(at: root, execData: makeMachO())

        let arm64eDylib = root.appendingPathComponent("RootlessOnly.dylib")
        try makeMachO(cpuSubtype: 2, cryptID: 0).write(to: arm64eDylib)
        assertThrowsIssue(.invalidInjectedDylib(fileName: "RootlessOnly.dylib", detail: .unsupportedArchitecture)) {
            try PreSignIPAValidator.validate(appBundleURL: app, injectedDylibURLs: [arm64eDylib])
        }

        let arm64ePtrAuthDylib = root.appendingPathComponent("RootlessPtrAuth.dylib")
        try makeMachO(cpuSubtype: 0x8000_0002, cryptID: 0).write(to: arm64ePtrAuthDylib)
        let ptrAuthSlices = try PreSignIPAValidator.inspectMachOSlices(at: arm64ePtrAuthDylib)
        XCTAssertEqual(ptrAuthSlices.map(\.isArm64e), [true])
        XCTAssertEqual(ptrAuthSlices.map(\.isStandardArm64), [false])
        assertThrowsIssue(.invalidInjectedDylib(fileName: "RootlessPtrAuth.dylib", detail: .unsupportedArchitecture)) {
            try PreSignIPAValidator.validate(appBundleURL: app, injectedDylibURLs: [arm64ePtrAuthDylib])
        }

        let universalDylib = root.appendingPathComponent("Universal.dylib")
        let fatData = makeFatMachO(slices: [
            (0x0100_000C, makeMachO(cpuSubtype: 0, cryptID: 0)),
            (0x0100_000C, makeMachO(cpuSubtype: 2, cryptID: 0)),
        ])
        try fatData.write(to: universalDylib)
        let slices = try PreSignIPAValidator.inspectMachOSlices(at: universalDylib)
        XCTAssertEqual(slices.map(\.isStandardArm64), [true, false])
        XCTAssertEqual(slices.map(\.isArm64e), [false, true])
        XCTAssertNoThrow(try PreSignIPAValidator.validate(appBundleURL: app, injectedDylibURLs: [universalDylib]))
    }
}
