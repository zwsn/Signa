import Foundation
import XCTest
import zlib
@testable import SignaEngine

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}

/// Build entries in memory so even invalid names and link payloads never touch
/// the fixture filesystem. Both headers carry the same metadata.
private struct ZIPFixture {
    private var files = Data()
    private var directory = Data()
    private var count: UInt16 = 0

    mutating func add(_ path: String, bytes: Data = Data(), mode: UInt16 = 0o100644) {
        let name = Data(path.utf8)
        let crc = bytes.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(bytes.count)) }
        var common = Data()
        common.appendLE(UInt16(20))
        common.appendLE(UInt16(0x0800)) // UTF-8
        common.appendLE(UInt16(0)) // stored
        common.appendLE(UInt32(0)) // timestamp
        common.appendLE(UInt32(crc))
        common.appendLE(UInt32(bytes.count))
        common.appendLE(UInt32(bytes.count))
        common.appendLE(UInt16(name.count))
        common.appendLE(UInt16(0)) // extra field

        directory.appendLE(UInt32(0x02014B50))
        directory.appendLE(UInt16(0x0314)) // Unix
        directory.append(common)
        directory.append(Data(count: 6)) // comment, disk, internal attributes
        directory.appendLE(UInt32(mode) << 16)
        directory.appendLE(UInt32(files.count))
        directory.append(name)

        files.appendLE(UInt32(0x04034B50))
        files.append(common)
        files.append(name)
        files.append(bytes)
        count += 1
    }

    mutating func link(_ path: String, to target: String) {
        add(path, bytes: Data(target.utf8), mode: 0o120777)
    }

    var archive: Data {
        var end = Data()
        end.appendLE(UInt32(0x06054B50))
        end.appendLE(UInt32(0))
        end.appendLE(count)
        end.appendLE(count)
        end.appendLE(UInt32(directory.count))
        end.appendLE(UInt32(files.count))
        end.appendLE(UInt16(0))
        return files + directory + end
    }
}

final class FastIPAArchiveBoundaryTests: XCTestCase {
    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var zip: URL { root.appendingPathComponent("fixture.zip") }
    private let original = Data("untouched".utf8)
    private let replacement = Data("new".utf8)

    override func setUpWithError() throws {
        try super.setUpWithError()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        defer { try? fm.removeItem(at: root) }
        try super.tearDownWithError()
    }

    private func freshOutput() throws -> URL {
        let output = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: output, withIntermediateDirectories: false)
        return output
    }

    private func assertBlocked(
        _ bytes: Data, in output: URL, completed: Int = 0, _ message: String = "", line: UInt = #line
    ) throws {
        try bytes.write(to: zip)
        var events: [UInt64] = []
        XCTAssertThrowsError(try FastIPAArchive.extract(zipURL: zip, to: output, writableForSigning: true) { n, _ in
            events.append(n)
        }, message, line: line) {
            XCTAssertTrue($0 is FastArchiveError, message, line: line)
        }
        XCTAssertEqual(events, (0..<completed).map { UInt64($0 + 1) }, message, line: line)
    }

    func testRejectsAmbiguousAndEscapingNamesBeforeMetadataFiltering() throws {
        let sibling = root.appendingPathComponent("escape")
        try original.write(to: sibling)
        for path in [
            "../escape", "Payload/../../escape", sibling.path, "C:/escape",
            "\\escape", "Payload/a\\b", "Payload/..\\escape", "Payload/\0suffix",
            "prefix\0suffix", "", ".", "./a", "Payload/.", "Payload//a", "__MACOSX/../a",
            String(repeating: "a", count: 4096)
        ] {
            let output = try freshOutput()
            var fixture = ZIPFixture()
            fixture.add(path, bytes: replacement)
            let label = String(path.prefix(40)).debugDescription
            try assertBlocked(fixture.archive, in: output, label)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: output.path), [], label)
            XCTAssertEqual(try Data(contentsOf: sibling), original, label)
        }
    }

    func testRejectsInvalidLinkPayloadsIncludingEmbeddedNULAndOverlongTargets() throws {
        for target in [
            "../../escape", root.path, "C:/escape", "mixed\\path",
            "", "safe\0suffix", String(repeating: "a", count: 4096)
        ] {
            let output = try freshOutput()
            var fixture = ZIPFixture()
            fixture.link("Payload/link", to: target)
            try assertBlocked(fixture.archive, in: output, String(target.prefix(40)).debugDescription)
            XCTAssertThrowsError(try fm.destinationOfSymbolicLink(atPath: output.appendingPathComponent("Payload/link").path))
        }
    }

    func testEscapingDirectoryLinkStopsBeforeItsChild() throws {
        let output = try freshOutput()
        let sibling = root.appendingPathComponent("untouched", isDirectory: true)
        try fm.createDirectory(at: sibling, withIntermediateDirectories: false)
        var fixture = ZIPFixture()
        fixture.link("alias", to: "../untouched")
        fixture.add("alias/child", bytes: replacement)
        try assertBlocked(fixture.archive, in: output)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: output.path), [])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: sibling.path), [])
    }

    func testEvenInTreeLinksCannotBecomeParentsForFilesDirectoriesOrLinks() throws {
        for child in ["alias/file", "alias/new/subdir/file", "alias/", "alias/new/", "alias/link"] {
            let output = try freshOutput()
            var fixture = ZIPFixture()
            fixture.add("real/")
            fixture.link("alias", to: "real")
            if child == "alias/link" {
                fixture.link(child, to: "other")
            } else {
                fixture.add(child)
            }
            try assertBlocked(fixture.archive, in: output, completed: 2, child)
            XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: output.appendingPathComponent("alias").path), "real")
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: output.appendingPathComponent("real").path), [], child)
        }
    }

    func testLinkTargetCannotTraverseBackThroughAnAliasInEitherOrder() throws {
        for aliasFirst in [true, false] {
            let output = try freshOutput()
            var fixture = ZIPFixture()
            if aliasFirst { fixture.link("folder/up", to: "..") }
            fixture.link("reference", to: "folder/up/../escape")
            if !aliasFirst { fixture.link("folder/up", to: "..") }
            try assertBlocked(fixture.archive, in: output, completed: aliasFirst ? 1 : 0)
            XCTAssertThrowsError(try fm.destinationOfSymbolicLink(atPath: output.appendingPathComponent("reference").path))
        }
    }

    func testExistingDirectoryLinksCannotRedirectExtractionIncludingDestinationItself() throws {
        let sibling = root.appendingPathComponent("sibling", isDirectory: true)
        try fm.createDirectory(at: sibling, withIntermediateDirectories: false)
        for atRoot in [true, false] {
            let output = try freshOutput()
            let link = output.appendingPathComponent("alias", isDirectory: true)
            try fm.createSymbolicLink(at: link, withDestinationURL: sibling)
            var fixture = ZIPFixture()
            fixture.add(atRoot ? "nested/file" : "alias/nested/file", bytes: replacement)
            try assertBlocked(fixture.archive, in: atRoot ? link : output)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: sibling.path), [])
        }
    }

    func testFileAndLinkCollisionsNeverReplaceTheFirstEntryOrItsTarget() throws {
        for firstIsLink in [true, false] {
            for secondIsLink in [true, false] {
                let output = try freshOutput()
                var fixture = ZIPFixture()
                fixture.add("target", bytes: original, mode: 0o100555)
                if firstIsLink { fixture.link("item", to: "target") }
                else { fixture.add("item", bytes: original) }
                if secondIsLink { fixture.link("item", to: "other") }
                else { fixture.add("item", bytes: replacement) }
                try assertBlocked(fixture.archive, in: output, completed: 2)
                let item = output.appendingPathComponent("item")
                if firstIsLink {
                    XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: item.path), "target")
                } else {
                    XCTAssertEqual(try Data(contentsOf: item), original)
                }
                XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("target")), original)
            }
        }
    }

    func testPreexistingLinksCannotBeOverwrittenOrChmodTheirTargets() throws {
        let sibling = root.appendingPathComponent("sibling")
        try original.write(to: sibling)
        try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: sibling.path)
        for symbolic in [true, false] {
            let output = try freshOutput()
            let leaf = output.appendingPathComponent("existing")
            if symbolic { try fm.createSymbolicLink(at: leaf, withDestinationURL: sibling) }
            else { try fm.linkItem(at: sibling, to: leaf) }
            var fixture = ZIPFixture()
            fixture.add("existing", bytes: replacement, mode: 0o100755)
            try assertBlocked(fixture.archive, in: output)
            XCTAssertEqual(try Data(contentsOf: sibling), original)
            let attributes = try fm.attributesOfItem(atPath: sibling.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o640)
        }
    }

    func testFrameworkChainsRelativeLinksAndWritableModesStillRoundTrip() throws {
        var fixture = ZIPFixture()
        fixture.add("__MACOSX/._ignored")
        fixture.link("Foo.framework/Foo", to: "Versions/Current/Foo")
        fixture.link("Foo.framework/Versions/Current", to: "A")
        fixture.add("Foo.framework/Versions/A/Foo", bytes: original, mode: 0o107111)
        fixture.link("Foo.framework/Resources/Binary", to: "../Foo")
        fixture.add("Foo.framework/Versions/A/")
        fixture.add("nested/zero")
        for signing in [false, true] {
            let output = try freshOutput()
            try fixture.archive.write(to: zip)
            try FastIPAArchive.extract(zipURL: zip, to: output, writableForSigning: signing)
            let binary = output.appendingPathComponent("Foo.framework/Versions/A/Foo")
            let mode = try fm.attributesOfItem(atPath: binary.path)[.posixPermissions] as? Int
            XCTAssertEqual(mode, signing ? 0o711 : 0o111)
            if signing {
                XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("Foo.framework/Resources/Binary")), original)
            }
            XCTAssertTrue(try Data(contentsOf: output.appendingPathComponent("nested/zero")).isEmpty)
            XCTAssertFalse(fm.fileExists(atPath: output.appendingPathComponent("__MACOSX").path))
        }
    }

    func testRejectsCorruptHeaderAndTruncatedDeflateStream() throws {
        let output = try freshOutput()
        try assertBlocked(Data("not-a-zip-archive".utf8), in: output)

        var truncated = Data()
        let name = Data("Payload/app.bin".utf8)
        let payload = Data(repeating: 0x41, count: 64)
        var common = Data()
        common.appendLE(UInt16(20))
        common.appendLE(UInt16(0x0800))
        common.appendLE(UInt16(8)) // deflate
        common.appendLE(UInt32(0))
        common.appendLE(UInt32(0x12345678))
        common.appendLE(UInt32(2))
        common.appendLE(UInt32(payload.count))
        common.appendLE(UInt16(name.count))
        common.appendLE(UInt16(0))

        var directory = Data()
        directory.appendLE(UInt32(0x02014B50))
        directory.appendLE(UInt16(0x0314))
        directory.append(common)
        directory.append(Data(count: 6))
        directory.appendLE(UInt32(0o100644) << 16)
        directory.appendLE(UInt32(0))
        directory.append(name)

        truncated.appendLE(UInt32(0x04034B50))
        truncated.append(common)
        truncated.append(name)
        truncated.append(contentsOf: [0x78, 0x9C]) // incomplete deflate stream
        let dirOffset = truncated.count
        truncated.append(directory)
        truncated.appendLE(UInt32(0x06054B50))
        truncated.appendLE(UInt32(0))
        truncated.appendLE(UInt16(1))
        truncated.appendLE(UInt16(1))
        truncated.appendLE(UInt32(directory.count))
        truncated.appendLE(UInt32(dirOffset))
        truncated.appendLE(UInt16(0))

        try assertBlocked(truncated, in: output)
        XCTAssertFalse(fm.fileExists(atPath: output.appendingPathComponent("Payload/app.bin").path))
    }
}
