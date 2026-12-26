import Foundation
import XCTest
@testable import SignaCore

final class AppexInspectorBoundaryTests: XCTestCase {
    private let fm = FileManager.default

    private func makeApp() throws -> URL {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let app = root.appendingPathComponent("Parent.app", isDirectory: true)
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return app
    }

    private func addBundle(in app: URL, at path: String) throws -> URL {
        let child = app.appendingPathComponent(path, isDirectory: true)
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": "example.parent.child",
            "CFBundleName": "Child",
            "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"],
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            .write(to: child.appendingPathComponent("Info.plist"))
        return child
    }

    func testOnlyVisibleBundleEntriesAtExpectedDepthAreReturnedInPathOrder() throws {
        let app = try makeApp()
        for path in ["Watch/Companion.app", "PlugIns/Today.appex", "Extensions/Other.APPEX",
                     "PlugIns/.Hidden.appex", "Extensions/Assets/Inner.appex", "Watch/Style.bundle"] {
            _ = try addBundle(in: app, at: path)
        }
        let entries = try AppexInspector.inspectAppBundle(at: app)
        XCTAssertEqual(entries.map(\.relativePath), ["Extensions/Other.APPEX", "PlugIns/Today.appex", "Watch/Companion.app"])
        XCTAssertEqual(entries.map(\.kind), [.widget, .widget, .watchApp])
        XCTAssertEqual(entries.map(\.displayName), ["Child", "Child", "Child"])
        XCTAssertNil(entries.last?.extensionPointIdentifier)
    }

    func testLinkedContainerBundleAndInfoAreNeverFollowedOutsideTheApp() throws {
        for path in ["PlugIns/Widget.appex", "Extensions/Widget.appex", "Watch/Companion.app"] {
            let app = try makeApp()
            let bundle = try addBundle(in: app, at: path)
            for entry in [bundle.deletingLastPathComponent(), bundle, bundle.appendingPathComponent("Info.plist")] {
                let outside = app.deletingLastPathComponent().appendingPathComponent(entry.lastPathComponent)
                try fm.moveItem(at: entry, to: outside)
                try fm.createSymbolicLink(at: entry, withDestinationURL: outside)
                XCTAssertThrowsError(try AppexInspector.inspectAppBundle(at: app), entry.lastPathComponent)
                try fm.removeItem(at: entry)
                try fm.moveItem(at: outside, to: entry)
                XCTAssertEqual(try AppexInspector.inspectAppBundle(at: app).map(\.relativePath), [path])
            }
        }
    }

    func testMissingOrInvalidExtensionMetadataCannotDisappearFromInspection() throws {
        let app = try makeApp()
        let bundle = try addBundle(in: app, at: "PlugIns/Widget.appex")
        let info = bundle.appendingPathComponent("Info.plist")
        try fm.removeItem(at: info)
        XCTAssertThrowsError(try AppexInspector.inspectAppBundle(at: app))
        try Data("invalid".utf8).write(to: info)
        XCTAssertThrowsError(try AppexInspector.inspectAppBundle(at: app))
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleName": "Child"], format: .xml, options: 0)
            .write(to: info)
        XCTAssertThrowsError(try AppexInspector.inspectAppBundle(at: app))
        try fm.removeItem(at: bundle)
        XCTAssertEqual(try AppexInspector.inspectAppBundle(at: app), [])
    }
}
