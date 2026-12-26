import Foundation
import SignaCore
import SignaEngine
import XCTest

final class SigningOptionsPatcherTests: XCTestCase {
    private let app = FileManager.default.temporaryDirectory
        .appendingPathComponent("SignaOptions-\(UUID().uuidString).app", isDirectory: true)
    private var info: URL { app.appendingPathComponent("Info.plist") }
    private var executable: URL { app.appendingPathComponent("Reader") }

    override func setUpWithError() throws {
        try super.setUpWithError()
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        addTeardownBlock { [app] in try FileManager.default.removeItem(at: app) }
    }

    private func writePlist(_ value: Any, format: PropertyListSerialization.PropertyListFormat = .xml) throws {
        try PropertyListSerialization.data(fromPropertyList: value, format: format, options: 0).write(to: info)
    }

    private func readPlist(format: PropertyListSerialization.PropertyListFormat = .xml) throws -> [String: Any] {
        var actualFormat = PropertyListSerialization.PropertyListFormat.openStep
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: info), format: &actualFormat)
        XCTAssertEqual(actualFormat, format)
        return try XCTUnwrap(plist as? [String: Any])
    }

    // A thin 32-bit header followed by LC_VERSION_MIN_IPHONEOS. Only the SDK may change.
    private func legacyExecutable(sdk: UInt32) -> Data {
        let words: [UInt32] = [
            0xFEED_FACE, 12, 0, 2, 1, 16, 0,
            0x25, 16, 0x0011_0000, sdk,
        ]
        return words.map(\.littleEndian).withUnsafeBytes { Data($0) }
    }

    func testFactoryDefaultsDoNotReadOrRewriteBundleFiles() throws {
        XCTAssertNoThrow(try SigningOptionsPatcher.apply(.factoryDefaults, toAppBundleAt: app))
        XCTAssertFalse(FileManager.default.fileExists(atPath: info.path))

        let unreadablePlist = Data("not a property list".utf8)
        try unreadablePlist.write(to: info)
        let binary = legacyExecutable(sdk: 0x0012_0000)
        try binary.write(to: executable)
        try SigningOptionsPatcher.apply(.factoryDefaults, toAppBundleAt: app)
        XCTAssertEqual(try Data(contentsOf: info), unreadablePlist)
        XCTAssertEqual(try Data(contentsOf: executable), binary)
    }

    func testEachOptionAloneAndInEveryCombinationIsIndependentAndIdempotent() throws {
        let original: [String: Any] = [
            "CFBundleExecutable": "Reader",
            "CFBundleURLTypes": [["CFBundleURLSchemes": ["reader", "books"]]],
            "LSApplicationQueriesSchemes": ["partner"],
            "UIDeviceFamily": [1],
            "UIDesignRequiresCompatibility": true,
            "Custom": ["preserve": ["nested", "values"]],
        ]
        // nil denotes removal. Compare the entire dictionary to catch collateral edits.
        let effects: [(flag: WritableKeyPath<SigningOptions, Bool>, changes: [String: Any?])] = [
            (\.enableFileSharing, ["UIFileSharingEnabled": true, "LSSupportsOpeningDocumentsInPlace": true]),
            (\.removeURLSchemes, ["CFBundleURLTypes": nil]),
            (\.allowProMotion, ["CADisableMinimumFrameDurationOnPhone": true]),
            (\.enableGameMode, ["LSSupportsGameMode": true, "GCSupportsGameMode": true]),
            (\.enableIPadFullscreen, ["UIDeviceFamily": [1, 2], "UIRequiresFullScreen": true]),
            (\.enableLiquidGlass, ["UIDesignRequiresCompatibility": false]),
        ]
        let originalBinary = legacyExecutable(sdk: 0x0012_0000)
        let upgradedBinary = legacyExecutable(sdk: 0x001A_0000)
        for mask in 0..<(1 << effects.count) {
            var options = SigningOptions()
            var expected = original
            for (bit, effect) in effects.enumerated() where mask & (1 << bit) != 0 {
                options[keyPath: effect.flag] = true
                for (key, value) in effect.changes { expected[key] = value }
            }
            let expectedBinary = options.enableLiquidGlass ? upgradedBinary : originalBinary
            for format in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
                try writePlist(original, format: format)
                try originalBinary.write(to: executable)
                for pass in 1...2 {
                    try SigningOptionsPatcher.apply(options, toAppBundleAt: app)
                    let context = "\(options), \(format), pass \(pass)"
                    let actual = try readPlist(format: format)
                    XCTAssertEqual(actual as NSDictionary, expected as NSDictionary, context)
                    XCTAssertEqual(try Data(contentsOf: executable), expectedBinary, context)
                }
            }
        }
    }

    func testFileSharingProMotionAndGameModeOverrideExplicitOptOuts() throws {
        let keys = [
            "UIFileSharingEnabled", "LSSupportsOpeningDocumentsInPlace",
            "CADisableMinimumFrameDurationOnPhone", "LSSupportsGameMode", "GCSupportsGameMode",
        ]
        try writePlist(Dictionary(uniqueKeysWithValues: keys.map { ($0, false) }))
        let options = SigningOptions(enableFileSharing: true, allowProMotion: true, enableGameMode: true)
        try SigningOptionsPatcher.apply(options, toAppBundleAt: app)
        let plist = try readPlist()
        for key in keys { XCTAssertEqual(plist[key] as? Bool, true, key) }
    }

    func testRemovingAbsentURLTypesDoesNotReserializeOrStripQuerySchemes() throws {
        try writePlist(["LSApplicationQueriesSchemes": ["partner"]])
        // An XML comment would be lost in any plist round trip.
        let bytes = try Data(contentsOf: info) + Data("<!-- preserve -->\n".utf8)
        try bytes.write(to: info)
        try SigningOptionsPatcher.apply(SigningOptions(removeURLSchemes: true), toAppBundleAt: app)
        XCTAssertEqual(try Data(contentsOf: info), bytes)
    }

    func testIPadFullscreenOnlyAppendsMissingFamiliesAndPreservesOrder() throws {
        let cases: [([Int]?, [Int])] = [
            (nil, [1, 2]), ([2], [2, 1]), ([6], [6, 1, 2]), ([2, 6, 1], [2, 6, 1]),
        ]
        for (families, expected) in cases {
            var plist: [String: Any] = ["UIRequiresFullScreen": false]
            plist["UIDeviceFamily"] = families
            try writePlist(plist)
            try SigningOptionsPatcher.apply(SigningOptions(enableIPadFullscreen: true), toAppBundleAt: app)
            let result = try readPlist()
            XCTAssertEqual(result["UIDeviceFamily"] as? [Int], expected)
            XCTAssertEqual(result["UIRequiresFullScreen"] as? Bool, true)
        }
    }

    func testLiquidGlassPreservesNewerSDKAndWorksWithoutAnExecutable() throws {
        let options = SigningOptions(enableLiquidGlass: true)
        try writePlist(["CFBundleExecutable": "Reader"])
        let newer = legacyExecutable(sdk: 0x001B_0000)
        try newer.write(to: executable)
        try SigningOptionsPatcher.apply(options, toAppBundleAt: app)
        XCTAssertEqual(try Data(contentsOf: executable), newer)
        XCTAssertEqual(try readPlist()["UIDesignRequiresCompatibility"] as? Bool, false)

        try FileManager.default.removeItem(at: executable)
        try writePlist(["CFBundleExecutable": "Reader"])
        try SigningOptionsPatcher.apply(options, toAppBundleAt: app)
        XCTAssertEqual(try readPlist()["UIDesignRequiresCompatibility"] as? Bool, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: executable.path))
    }

    func testLiquidGlassLeavesFilesLinkedFromOutsideTheBundleUntouched() throws {
        let sibling = app.appendingPathExtension("backup")
        let original = legacyExecutable(sdk: 0x0012_0000)
        try original.write(to: sibling)
        defer { try? FileManager.default.removeItem(at: sibling) }
        try FileManager.default.createSymbolicLink(at: executable, withDestinationURL: sibling)
        try writePlist(["CFBundleExecutable": "Reader"])
        XCTAssertThrowsError(try SigningOptionsPatcher.apply(SigningOptions(enableLiquidGlass: true), toAppBundleAt: app)) {
            guard case SigningEngineError.failed = $0 else { return XCTFail("Unexpected error: \($0)") }
        }
        XCTAssertEqual(try Data(contentsOf: sibling), original)
    }

    func testSDKUpgradeSupportsFat64AndLeavesTheHeaderAndPaddingIntact() throws {
        // One fat_arch_64 entry: 64-bit offset 64 and 64-bit size of the legacy slice.
        let old = legacyExecutable(sdk: 0x0012_0000)
        let words: [UInt32] = [0xCAFE_BABF, 1, 12, 0, 0, 64, 0, UInt32(old.count), 6, 0]
        var header = words.map(\.bigEndian).withUnsafeBytes { Data($0) }
        header.append(Data(count: 64 - header.count))
        try (header + old).write(to: executable)
        XCTAssertEqual(try SigningOptionsPatcher.patchMachOForSDK26(at: executable), 1)
        XCTAssertEqual(try SigningOptionsPatcher.patchMachOForSDK26(at: executable), 0)
        XCTAssertEqual(try Data(contentsOf: executable), header + legacyExecutable(sdk: 0x001A_0000))
    }

    func testSDKUpgradeIgnoresNonMachOAndIncompleteFiles() throws {
        let truncated = legacyExecutable(sdk: 0x0012_0000).dropLast()
        for data in [Data(), Data(repeating: 0, count: 32), Data(truncated)] {
            try data.write(to: executable)
            XCTAssertEqual(try SigningOptionsPatcher.patchMachOForSDK26(at: executable), 0)
            XCTAssertEqual(try Data(contentsOf: executable), data)
        }
    }

    func testActiveOptionsRejectNonDictionaryPlistWithoutReplacingIt() throws {
        try writePlist(["not", "a", "dictionary"], format: .binary)
        let original = try Data(contentsOf: info)
        XCTAssertThrowsError(try SigningOptionsPatcher.apply(SigningOptions(enableFileSharing: true), toAppBundleAt: app)) {
            guard case SigningEngineError.failed = $0 else { return XCTFail("Unexpected error: \($0)") }
        }
        XCTAssertEqual(try Data(contentsOf: info), original)
    }
}
