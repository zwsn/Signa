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

    func write(to url: URL) throws {
        var end = Data()
        end.appendLE(UInt32(0x06054B50))
        end.appendLE(UInt32(0))
        end.appendLE(count)
        end.appendLE(count)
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
