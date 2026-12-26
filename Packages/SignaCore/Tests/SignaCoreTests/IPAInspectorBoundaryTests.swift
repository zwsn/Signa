import Foundation
import XCTest
import zlib
@testable import SignaCore

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}

/// Minimal stored ZIP fixture. Names exist only in the archive; no fixture is extracted.
private struct StoredIPA {
    private var files = Data()
    private var directory = Data()
    private var count: UInt16 = 0

    mutating func add(_ path: String, bytes: Data = Data()) {
        let name = Data(path.utf8)
        let crc = bytes.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(bytes.count)) }
        var common = Data()
        common.appendLE(UInt16(20)) // version needed
        common.appendLE(UInt16(0x0800)) // UTF-8
        common.append(Data(count: 6)) // stored, no timestamp
        common.appendLE(UInt32(crc))
        common.appendLE(UInt32(bytes.count))
        common.appendLE(UInt32(bytes.count))
        common.appendLE(UInt16(name.count))
        common.appendLE(UInt16(0)) // extra length

        directory.appendLE(UInt32(0x02014B50))
        directory.appendLE(UInt16(20))
        directory.append(common)
        directory.append(Data(count: 10)) // comment, disk, attributes
        directory.appendLE(UInt32(files.count))
        directory.append(name)
        files.appendLE(UInt32(0x04034B50))
        files.append(common)
        files.append(name)
        files.append(bytes)
        count += 1
    }

    func write(to url: URL, declaredCount: UInt16? = nil) throws {
        var end = Data()
        end.appendLE(UInt32(0x06054B50))
        end.appendLE(UInt32(0))
        end.appendLE(declaredCount ?? count)
        end.appendLE(declaredCount ?? count)
        end.appendLE(UInt32(directory.count))
        end.appendLE(UInt32(files.count))
        end.appendLE(UInt16(0))
        try (files + directory + end).write(to: url)
    }
}

final class IPAInspectorBoundaryTests: XCTestCase {
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).ipa")
    private let bundle = "Payload/Reader.app/"

    override func tearDownWithError() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        try super.tearDownWithError()
    }

    private func info(format: PropertyListSerialization.PropertyListFormat = .xml) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "org.example.reader", "CFBundleExecutable": "Reader",
            "CFBundleIconFiles": ["ReaderIcon"], "CFBundleVersion": "17",
        ], format: format, options: 0)
    }

    private func sample() throws -> StoredIPA {
        var archive = StoredIPA()
        archive.add(bundle + "Info.plist", bytes: try info())
        return archive
    }

    private func assertRejected(_ expected: IPAInspectorError, line: UInt = #line) {
        XCTAssertThrowsError(try IPAInspector.inspect(ipaURL: url), line: line) {
            XCTAssertEqual($0 as? IPAInspectorError, expected, line: line)
        }
        XCTAssertThrowsError(try IPAInspector.inspectEmbeddedDylibs(ipaURL: url), line: line) {
            XCTAssertEqual($0 as? IPAInspectorError, expected, line: line)
        }
    }

    func testUnsafeEntriesAreRejectedBeforeMetadataFiltering() throws {
        for path in ["../sample.txt", "/absolute.txt", bundle + "Assets/../sample.txt",
                     bundle + "Assets\\..\\sample.txt", "C:/sample.txt", bundle + ".", bundle + "Assets/..",
                     bundle + "//duplicate", bundle + "bad\0name.txt"] {
            var archive = try sample()
            archive.add(path)
            try archive.write(to: url)
            assertRejected(.unsafeArchivePath(path))
        }
        var safe = try sample()
        safe.add(bundle + "Assets/photo..backup")
        try safe.write(to: url)
        XCTAssertEqual(try IPAInspector.inspect(ipaURL: url).displayName, "Reader")
    }

    func testInconsistentCentralDirectoryEntryCountsAreRejected() throws {
        let archive = try sample()
        for declaredCount: UInt16 in [0, 2] {
            try archive.write(to: url, declaredCount: declaredCount)
            assertRejected(.invalidZipArchive)
        }
    }

    func testAppWithoutMainPlistIsDistinctFromAnArchiveWithoutPayload() throws {
        var archive = StoredIPA()
        archive.add("README")
        try archive.write(to: url)
        assertRejected(.missingAppBundle)
        archive.add(bundle + "Reader")
        archive.add(bundle + "PlugIns/Widget.appex/Info.plist", bytes: try info())
        try archive.write(to: url)
        assertRejected(.missingInfoPlist)
    }

    func testAmbiguousTopLevelBundlesAndDuplicateMainPlistsDoNotDependOnZIPOrder() throws {
        for other in ["Payload/Other.app/Info.plist", "Payload/Other.app/Other", "Payload/Other.APP/Other", bundle + "Info.plist"] {
            for first in [true, false] {
                var archive = StoredIPA()
                if first { archive.add(other, bytes: try info()) }
                archive.add(bundle + "Info.plist", bytes: try info())
                if !first { archive.add(other, bytes: try info()) }
                try archive.write(to: url)
                assertRejected(.invalidZipArchive)
            }
        }
    }

    func testCancellationDuringALargeDirectoryScanStopsBeforeTheFinalEntry() async throws {
        var archive = try sample()
        for index in 0..<10_000 { archive.add(bundle + "Assets/\(index).dat") }
        archive.add("../last.txt")
        try archive.write(to: url)
        let file = url
        let task = Task.detached {
            var checkpoints = 0
            do {
                _ = try IPAInspector.inspect(ipaURL: file) {
                    checkpoints += 1
                    if checkpoints == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                    try Task.checkCancellation()
                }
                XCTFail("Scan continued after cancellation")
            } catch is CancellationError {}
            return checkpoints
        }
        let count = try await task.value
        XCTAssertEqual(count, 2)
        XCTAssertThrowsError(try IPAInspector.inspect(ipaURL: file)) {
            XCTAssertEqual($0 as? IPAInspectorError, .unsafeArchivePath("../last.txt"))
        }
    }

    func testMalformedXMLBinaryAndNonDictionaryPlistsAreRejected() throws {
        let binary = try info(format: .binary)
        for data in [
            Data("<plist><dict><key>CFBundleIdentifier</key>".utf8), Data(binary.dropLast(12)),
            try PropertyListSerialization.data(fromPropertyList: ["array"], format: .binary, options: 0),
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": " "], format: .xml, options: 0),
        ] {
            var archive = StoredIPA()
            archive.add(bundle + "Info.plist", bytes: data)
            try archive.write(to: url)
            XCTAssertThrowsError(try IPAInspector.inspect(ipaURL: url)) {
                XCTAssertEqual($0 as? IPAInspectorError, .invalidInfoPlist)
            }
        }
    }

    // Header and string-table bytes only. No executable code or actual libraries.
    private func loadCommand(
        _ path: String, weak: Bool = false, nameOffset: UInt32 = 24, terminated: Bool = true
    ) -> Data {
        var name = Data(path.utf8)
        if terminated { name.append(0) }
        let size = (24 + name.count + 7) & ~7
        var command = Data()
        for field: UInt32 in [weak ? 0x80000018 : 0x0c, UInt32(size), nameOffset, 0, 0, 0] {
            command.appendLE(field)
        }
        command.append(name)
        command.append(Data(repeating: terminated ? 0 : 0xff, count: size - command.count))
        return command
    }

    private func inspectCommands(_ commands: [Data]) throws -> [EmbeddedDylibInfo] {
        var header = Data()
        let size = commands.reduce(0) { $0 + $1.count }
        for field: UInt32 in [0xFEEDFACF, 0x0100000C, 0, 2, UInt32(commands.count), UInt32(size), 0, 0] {
            header.appendLE(field)
        }
        for command in commands { header.append(command) }
        var archive = try sample()
        archive.add(bundle + "Reader", bytes: header)
        try archive.write(to: url)
        return try IPAInspector.inspectEmbeddedDylibs(ipaURL: url)
    }

    func testNestedDylibsKeepExactLoadPathsAndWeakFlagsAndDeduplicateByPath() throws {
        let first = "@rpath/Nested/Reader.dylib"
        let second = "@loader_path/Extras/Subfolder/Reader.dylib"
        let third = "@executable_path/Frameworks/Extra Library/Alpha.v2.DYLIB"
        let found = try inspectCommands([
            loadCommand(first), loadCommand(second, weak: true), loadCommand(third), loadCommand(first),
            loadCommand("/usr/lib/libSystem.B.dylib"), loadCommand("@rpath/Extras/libswiftCore.dylib"),
            loadCommand("@rpath/Widget.framework/Widget"), loadCommand("Local/Dependency.dylib"),
        ])
        XCTAssertEqual(found.map(\.fileName), ["Alpha.v2.DYLIB", "Reader.dylib", "Reader.dylib"])
        XCTAssertEqual(Set(found), [
            EmbeddedDylibInfo(loadPath: first, fileName: "Reader.dylib", isWeak: false),
            EmbeddedDylibInfo(loadPath: second, fileName: "Reader.dylib", isWeak: true),
            EmbeddedDylibInfo(loadPath: third, fileName: "Alpha.v2.DYLIB", isWeak: false),
        ])
    }

    func testNoncanonicalLoadPathsAreNotOfferedForRemoval() throws {
        let invalid = [
            "@rpath/", "@rpath/.dylib", "@loader_path/../Outside.dylib", "@rpath//Root.dylib",
            "@executable_path/Frameworks/./Alias.dylib", "@rpath/Bad\\Name.dylib",
            "@RPATH/Case.dylib", "@rpathBackup/NotRelative.dylib",
        ]
        XCTAssertTrue(try inspectCommands(invalid.map { loadCommand($0) }).isEmpty)
    }

    func testDylibNamesMustBeTerminatedAndContainedWithinTheirOwnLoadCommand() throws {
        let valid = "@rpath/Modules/Valid.dylib"
        let found = try inspectCommands([
            loadCommand("@rpath/Header.dylib", nameOffset: 8),
            loadCommand("@rpath/Outside.dylib", nameOffset: .max),
            loadCommand("@rpath/Bad.dylib", terminated: false), // Exactly 16 bytes, no NUL or padding.
            loadCommand(valid),
        ])
        XCTAssertEqual(found.map(\.loadPath), [valid])
        XCTAssertTrue(try inspectCommands([Data(loadCommand(valid).dropLast())]).isEmpty)
    }

    private func pixelPNG() throws -> Data {
        try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        ))
    }

    func testCorruptPrimaryIconsFallBackToAppIconInEitherArchiveOrder() throws {
        let png = try pixelPNG()
        var damaged = png
        damaged[43] ^= 1 // IDAT payload; signature, lengths and end marker remain intact.
        for bad in [Data("not a PNG".utf8), png.prefix(4), png.prefix(8), png.dropLast(1), damaged] {
            for fallbackFirst in [true, false] {
                var archive = try sample()
                if fallbackFirst { archive.add(bundle + "OtherAppIcon.png", bytes: png) }
                archive.add(bundle + "ReaderIcon@3x.png", bytes: bad)
                if !fallbackFirst { archive.add(bundle + "OtherAppIcon.png", bytes: png) }
                try archive.write(to: url)
                XCTAssertEqual(try IPAInspector.inspect(ipaURL: url).iconPNGData, png)
            }
        }
    }

    func testSmallerIconSurvivesCorruptLargerVariantWithOrWithoutDeclaredPrefix() throws {
        let png = try pixelPNG()
        for prefix in ["ReaderIcon", "OtherAppIcon"] {
            var archive = try sample()
            archive.add(bundle + prefix + "@2x.png", bytes: png)
            archive.add(bundle + prefix + "@3x.png", bytes: Data(repeating: 0x61, count: 128))
            try archive.write(to: url)
            XCTAssertEqual(try IPAInspector.inspect(ipaURL: url).iconPNGData, png)
        }
    }

    func testOptimizedPNGIsValidButCannotDisplaceADeclaredSmallerIcon() throws {
        // Transparent 1x1 BGRA, CgBI followed by IHDR and a raw-deflate IDAT.
        let optimized = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAAEQ2dCSUCgYIK/dXWlAAAADUlIRFIAAAABAAAAAQgGAAAAHxXEiQAAAAVJREFUY2AAAgCbDsHVAAAAAElFTkSuQmCC"
        ))
        var archive = try sample()
        archive.add(bundle + "OtherAppIcon.png", bytes: optimized)
        try archive.write(to: url)
        XCTAssertEqual(try IPAInspector.inspect(ipaURL: url).iconPNGData, optimized)

        let png = try pixelPNG()
        archive.add(bundle + "ReaderIcon@2x.png", bytes: png)
        archive.add(bundle + "ReaderIcon@3x.png", bytes: Data(repeating: 0, count: 128))
        try archive.write(to: url)
        XCTAssertEqual(try IPAInspector.inspect(ipaURL: url).iconPNGData, png)
    }

    func testInvalidIconsNeverEscapeAsPNGDataOrBorrowNestedIcons() throws {
        let png = try pixelPNG()
        var invalidLength = png
        invalidLength.replaceSubrange(8..<12, with: [0xff, 0xff, 0xff, 0xff])
        for bad in [Data(), Data([0xff, 0xd8, 0xff]), png.prefix(33), png.dropLast(12), invalidLength] {
            var archive = try sample()
            archive.add(bundle + "ReaderIcon.png", bytes: bad)
            archive.add(bundle + "Watch/ReaderWatch.app/ReaderIcon.png", bytes: png)
            archive.add(bundle + "Unrelated.png", bytes: png)
            try archive.write(to: url)
            let metadata = try IPAInspector.inspect(ipaURL: url)
            XCTAssertNil(metadata.iconPNGData)
            XCTAssertEqual(metadata.bundleIdentifier, "org.example.reader")
        }
    }

    func testNestedWatchAndMetadataDirectoriesDoNotCompeteWithTheMainBinaryPlist() throws {
        var archive = StoredIPA()
        archive.add("__MACOSX/Payload/Other.app/Info.plist", bytes: try info())
        archive.add(bundle + "Watch/ReaderWatch.app/Info.plist", bytes: try info())
        archive.add(bundle + "Info.plist", bytes: try info(format: .binary))
        try archive.write(to: url)
        let metadata = try IPAInspector.inspect(ipaURL: url)
        XCTAssertEqual(metadata.appBundleFolderName, "Reader.app")
        XCTAssertEqual(metadata.displayName, "Reader")
        XCTAssertEqual(metadata.version, "17")
        XCTAssertEqual(metadata.extensions.map(\.relativePath), ["Watch/ReaderWatch.app"])
        XCTAssertTrue(try IPAInspector.inspectEmbeddedDylibs(ipaURL: url).isEmpty)
    }
}
