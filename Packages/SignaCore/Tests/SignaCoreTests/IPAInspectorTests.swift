import Foundation
import XCTest
@testable import SignaCore

final class IPAInspectorTests: XCTestCase {
    private func createSampleIPA(storeOnly: Bool) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let appDir = root.appendingPathComponent("Payload/Ridge.app", isDirectory: true)
        let widgetDir = appDir.appendingPathComponent("PlugIns/RidgeWidget.appex", isDirectory: true)
        let shareDir = appDir.appendingPathComponent("PlugIns/RidgeShare.appex", isDirectory: true)
        try FileManager.default.createDirectory(at: widgetDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shareDir, withIntermediateDirectories: true)

        let info: [String: Any] = [
            "CFBundleDisplayName": "Ridge",
            "CFBundleIdentifier": "app.demo.ridge",
            "CFBundleShortVersionString": "2.4.1",
            "CFBundleVersion": "42",
            "CFBundleIcons": [
                "CFBundlePrimaryIcon": [
                    "CFBundleIconFiles": ["AppIcon60x60"],
                ],
            ],
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: appDir.appendingPathComponent("Info.plist"))

        // A complete one-pixel PNG, not just a magic prefix.
        let pngBytes = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try pngBytes.write(to: appDir.appendingPathComponent("AppIcon60x60@2x.PnG"))
        // Larger images must not displace the declared, top-level primary icon.
        let larger = pngBytes + Data(repeating: 0x99, count: 1024)
        try larger.write(to: appDir.appendingPathComponent("OtherAppIcon.png"))
        try larger.write(to: widgetDir.appendingPathComponent("AppIcon60x60@3x.png"))

        let widgetInfo: [String: Any] = [
            "CFBundleDisplayName": "Ridge Widget",
            "CFBundleIdentifier": "app.demo.ridge.widget",
            "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"],
        ]
        try PropertyListSerialization.data(fromPropertyList: widgetInfo, format: .xml, options: 0)
            .write(to: widgetDir.appendingPathComponent("Info.plist"))

        let shareInfo: [String: Any] = [
            "CFBundleDisplayName": "Share to Ridge",
            "CFBundleIdentifier": "app.demo.ridge.share",
            "NSExtension": ["NSExtensionPointIdentifier": "com.apple.share-services"],
        ]
        try PropertyListSerialization.data(fromPropertyList: shareInfo, format: .xml, options: 0)
            .write(to: shareDir.appendingPathComponent("Info.plist"))

        let ipaURL = root.appendingPathComponent(storeOnly ? "ridge-store.ipa" : "ridge-deflate.ipa")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = root
        proc.arguments = storeOnly ? ["-0", "-q", "-r", ipaURL.lastPathComponent, "Payload"] : ["-q", "-r", ipaURL.lastPathComponent, "Payload"]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)
        return ipaURL
    }

    func testInspectsDeflateAndStoreIPAs() throws {
        for storeOnly in [false, true] {
            let ipaURL = try createSampleIPA(storeOnly: storeOnly)
            defer { try? FileManager.default.removeItem(at: ipaURL.deletingLastPathComponent()) }

            let meta = try IPAInspector.inspect(ipaURL: ipaURL)
            XCTAssertEqual(meta.displayName, "Ridge")
            XCTAssertEqual(meta.bundleIdentifier, "app.demo.ridge")
            XCTAssertEqual(meta.version, "2.4.1")
            XCTAssertEqual(meta.buildVersion, "42")
            XCTAssertEqual(meta.appBundleFolderName, "Ridge.app")
            XCTAssertGreaterThan(meta.fileSizeBytes, 0)
            XCTAssertNotNil(meta.iconPNGData)
            XCTAssertEqual(meta.iconPNGData?.count, 68)
            XCTAssertTrue(meta.iconPNGData?.starts(with: [0x89, 0x50, 0x4E, 0x47]) == true)
            XCTAssertEqual(meta.extensions.count, 2)
            XCTAssertEqual(meta.extensions.map(\.kind), [.share, .widget])
        }
    }

    func testCancelledMetadataScanStopsBeforeInspectionCompletes() async throws {
        let ipaURL = try createSampleIPA(storeOnly: true)
        defer { try? FileManager.default.removeItem(at: ipaURL.deletingLastPathComponent()) }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try IPAInspector.inspect(ipaURL: ipaURL)
        }
        do {
            _ = try await task.value
            XCTFail("Ignored metadata scan cancellation")
        } catch is CancellationError {}
    }

    func testRejectsInvalidZipAndMissingAppBundle() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let badFile = dir.appendingPathComponent("not-an-ipa.ipa")
        try Data("not a zip archive at all".utf8).write(to: badFile)
        XCTAssertThrowsError(try IPAInspector.inspect(ipaURL: badFile)) { err in
            XCTAssertEqual(err as? IPAInspectorError, .invalidZipArchive)
        }

        let dummyTXT = dir.appendingPathComponent("hello.txt")
        try Data("hi".utf8).write(to: dummyTXT)
        let emptyIPA = dir.appendingPathComponent("no-payload.ipa")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = dir
        proc.arguments = ["-q", emptyIPA.lastPathComponent, "hello.txt"]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)

        XCTAssertThrowsError(try IPAInspector.inspect(ipaURL: emptyIPA)) { err in
            XCTAssertEqual(err as? IPAInspectorError, .missingAppBundle)
        }
    }

    func testExtractsCertificateAndDualProfilesFromZIP() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bundleDir = dir.appendingPathComponent("cert-pack", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let p12Bytes = Data("synthetic-p12-payload".utf8)
        let fullBytes = Data("synthetic-full-profile".utf8)
        let wildBytes = Data("synthetic-wild-profile".utf8)
        try p12Bytes.write(to: bundleDir.appendingPathComponent("cert.p12"))
        try fullBytes.write(to: bundleDir.appendingPathComponent("full.mobileprovision"))
        try wildBytes.write(to: bundleDir.appendingPathComponent("wildcard.mobileprovision"))

        let zipURL = dir.appendingPathComponent("cert-pack.zip")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = dir
        proc.arguments = ["-q", "-r", zipURL.lastPathComponent, "cert-pack"]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)

        let extracted = try CertificateArchiveExtractor.extract(from: zipURL)
        XCTAssertEqual(extracted.p12Filename, "cert.p12")
        XCTAssertEqual(extracted.p12Data, p12Bytes)
        XCTAssertEqual(extracted.profiles.count, 2)
        XCTAssertEqual(extracted.profiles[0].filename, "full.mobileprovision")
        XCTAssertEqual(extracted.profiles[0].data, fullBytes)
        XCTAssertEqual(extracted.profiles[1].filename, "wildcard.mobileprovision")
        XCTAssertEqual(extracted.profiles[1].data, wildBytes)
    }
}
