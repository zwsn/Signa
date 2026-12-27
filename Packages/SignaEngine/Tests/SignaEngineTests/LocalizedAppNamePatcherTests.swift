import Foundation
import SignaCore
import XCTest
@testable import SignaEngine

final class LocalizedAppNamePatcherTests: XCTestCase {
    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var app: URL { root.appendingPathComponent("Reader.app") }

    override func setUpWithError() throws {
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try fm.removeItem(at: root)
    }

    private func write(_ data: Data, in directory: String) throws -> URL {
        let dir = app.appendingPathComponent(directory)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("InfoPlist.strings")
        try data.write(to: file)
        return file
    }

    func testExistingKeysAndFormatsAcrossAllDirectLocalizations() throws {
        let camera = "NSCameraUsageDescription"
        let xml = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleDisplayName": "Book", camera: "Scan", "Extra": ["A", "B"]],
            format: .xml, options: 0
        )
        let binary = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleName": "كتاب", camera: "مسح"], format: .binary, options: 0
        )
        let table = #""CFBundleName" = "書"; "CFBundleDisplayName" = "書本"; "NSCameraUsageDescription" = "掃描";"#
        let fixtures: [(URL, PropertyListSerialization.PropertyListFormat, String, Bool)] = [
            (try write(xml, in: "en.lproj"), .xml, "Scan", false),
            (try write(binary, in: "ar.lproj"), .binary, "مسح", true),
            (try write(Data(table.utf8), in: "zh-Hant.lproj"), .xml, "掃描", true),
            (try write(XCTUnwrap(table.data(using: .utf16)), in: "Base.lproj"), .xml, "掃描", true),
            (try write(xml, in: "fr.LProj"), .xml, "Scan", false),
        ]
        let name = "New & \"新\""
        try LocalizedAppNamePatcher.apply(name, toAppBundleAt: app)
        for (url, expectedFormat, permission, hasBundleName) in fixtures {
            var format = PropertyListSerialization.PropertyListFormat.openStep
            let values = try XCTUnwrap(PropertyListSerialization.propertyList(
                from: Data(contentsOf: url), format: &format
            ) as? [String: Any])
            XCTAssertEqual(format, expectedFormat)
            XCTAssertEqual(values["CFBundleDisplayName"] as? String, name)
            XCTAssertEqual(values["CFBundleName"] as? String, hasBundleName ? name : nil)
            XCTAssertEqual(values[camera] as? String, permission)
            if !hasBundleName { XCTAssertEqual(values["Extra"] as? [String], ["A", "B"]) }
        }
    }

    func testPermissionsOnlyAndNestedResourcesAreByteIdentical() throws {
        let data = Data(#"/* Original */ "NSCameraUsageDescription" = "Scan";"#.utf8)
        let permission = try write(data, in: "zh-Hans.lproj")
        let override = Data(#""CFBundleName" = "Widget";"#.utf8)
        let nested = try write(override, in: "PlugIns/Widget.appex/en.lproj")
        let unrelated = try write(override, in: "en.lproj.old")
        let empty = app.appendingPathComponent("empty.lproj")
        try fm.createDirectory(at: empty, withIntermediateDirectories: false)
        try LocalizedAppNamePatcher.apply("Reader", toAppBundleAt: app)
        XCTAssertEqual(try Data(contentsOf: permission), data)
        XCTAssertEqual(try Data(contentsOf: nested), override)
        XCTAssertEqual(try Data(contentsOf: unrelated), override)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: empty.path).isEmpty)
    }

    func testRejectsLinkedDirectoriesFilesAndBundleWithoutFollowingThem() throws {
        let outside = root.appendingPathComponent("Reader.app.backup")
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        let original = Data(#""CFBundleName" = "Untouched";"#.utf8)
        let target = outside.appendingPathComponent("InfoPlist.strings")
        try original.write(to: target)
        let dir = app.appendingPathComponent("en.lproj")
        let strings = dir.appendingPathComponent("InfoPlist.strings")
        let alias = root.appendingPathComponent("Alias.app")
        func reject(_ link: URL, to destination: URL, bundle: URL) throws {
            try fm.createSymbolicLink(at: link, withDestinationURL: destination)
            defer { try? fm.removeItem(at: link) }
            XCTAssertThrowsError(try LocalizedAppNamePatcher.apply("New", toAppBundleAt: bundle)) {
                XCTAssertEqual($0 as? SigningEngineError, .preSignValidationFailed(.invalidAppBundle))
            }
            XCTAssertEqual(try Data(contentsOf: target), original)
        }
        try reject(alias, to: app, bundle: alias)
        try reject(dir, to: outside, bundle: app)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        try reject(strings, to: target, bundle: app)
        try reject(strings, to: app.appendingPathComponent("missing"), bundle: app)
        let internalFile = app.appendingPathComponent("other.strings")
        try original.write(to: internalFile)
        try reject(strings, to: internalFile, bundle: app)
        XCTAssertEqual(try Data(contentsOf: internalFile), original)
    }
}
