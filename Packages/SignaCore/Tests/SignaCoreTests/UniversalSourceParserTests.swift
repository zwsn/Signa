import Foundation
import XCTest
@testable import SignaCore

final class UniversalSourceParserTests: XCTestCase {
    func testFeedIdentityIncludesTheEndpointNotJustTheHostname() throws {
        let data = Data(#"{"apps":[{"name":"Demo","bundleIdentifier":"demo.app","version":"2","downloadURL":"https://cdn.example/demo.ipa"}]}"#.utf8)
        let feeds = try ["stable", "beta"].map {
            try UniversalSourceParser.parse(data: data, sourceURL: URL(string: "https://demo.example/list?channel=\($0)")!)
        }
        let entries = try feeds.map { try XCTUnwrap($0.apps.first) }
        XCTAssertNotEqual(entries[0].id, entries[1].id)
        XCTAssertTrue(SourceConflictDetector.findConflicts(in: [feeds[0], feeds[0]]).isEmpty)
        XCTAssertEqual(SourceConflictDetector.findConflicts(in: feeds)["demo.app"]?.map(\.entry), entries)
    }

    func testDefaultVersionUsesFirstUsableDownloadAndItsMetadata() throws {
        let json = """
        {"apps":[
          {"name":"Demo","bundleIdentifier":"demo.app","versions":[
            {"version":"4","downloadURL":"http://demo.example/4.ipa"},
            {"version":"3"},
            {"version":"2","buildVersion":"28","date":"2026-12-10","size":123,
             "minOSVersion":"17","localizedDescription":"<b>Stable</b>","down":"https://demo.example/2.ipa"},
            {"version":"1","downloadURL":"https://demo.example/1.ipa"}]},
          {"name":"Unavailable","bundleIdentifier":"other.app","versions":[{"version":"1"}]}
        ]}
        """
        let feed = try UniversalSourceParser.parse(
            data: Data(json.utf8), sourceURL: URL(string: "https://demo.example/feed")!
        )
        let entry = try XCTUnwrap(feed.apps.first)
        XCTAssertEqual(feed.apps.count, 1)
        XCTAssertEqual(entry.versions.map(\.version), ["2", "1"])
        XCTAssertEqual(entry.downloadURL, entry.versions.first?.downloadURL)
        XCTAssertEqual(entry.version, "2")
        XCTAssertEqual(entry.versionDate, "2026-12-10")
        XCTAssertEqual(entry.sizeBytes, 123)
        XCTAssertEqual(entry.minOSVersion, "17")
        XCTAssertEqual(entry.versionDescription, "Stable")
        guard case .partial(let skipped, _) = feed.compatibility else {
            return XCTFail("The entry without a usable version must still be skipped")
        }
        XCTAssertEqual(skipped, 1)
    }

    func testParsesAltStoreV2FeedAndStripsHTML() throws {
        let json = """
        {
          "name": "<b>North Studio</b>",
          "subtitle": "Clean &amp; verified tools",
          "apps": [
            {
              "name": "Ridge",
              "bundleIdentifier": "app.demo.ridge",
              "developerName": "North Studio",
              "localizedDescription": "<script>alert(1)</script>Open source app.",
              "iconURL": "https://ridge.example/icon.png",
              "versions": [
                {
                  "version": "2.5.0",
                  "date": "2026-12-20",
                  "size": 24000000,
                  "downloadURL": "https://cdn.ridge.example/ridge-2.5.0.ipa"
                }
              ]
            }
          ]
        }
        """
        let feed = try UniversalSourceParser.parse(
            data: Data(json.utf8),
            sourceURL: URL(string: "https://ridge.example/apps.json")!
        )
        XCTAssertEqual(feed.detectedFormat, .altStoreV2)
        XCTAssertEqual(feed.name, "North Studio")
        XCTAssertEqual(feed.subtitle, "Clean & verified tools")
        XCTAssertEqual(feed.compatibility, .full)
        XCTAssertEqual(feed.apps.count, 1)
        XCTAssertEqual(feed.apps[0].version, "2.5.0")
        XCTAssertEqual(feed.apps[0].localizedDescription, "alert(1)Open source app.")
        XCTAssertTrue(feed.dylibs.isEmpty)
    }

    func testParsesCommunityCompatSeparatesDylibsAndMarksPartialForHTTPItem() throws {
        let json = """
        {
          "name": "Orbit Lab",
          "apps": [
            {
              "name": "Ridge",
              "identifier": "app.demo.ridge",
              "version": "2.6.0",
              "down": "https://orbit.example/ridge.ipa"
            },
            {
              "name": "InsecureApp",
              "identifier": "app.demo.http",
              "version": "1.0",
              "down": "http://orbit.example/insecure.ipa"
            },
            {
              "name": "SampleTweak",
              "identifier": "app.demo.tweak",
              "version": "0.9",
              "down": "https://orbit.example/sample.dylib"
            }
          ]
        }
        """
        let feed = try UniversalSourceParser.parse(
            data: Data(json.utf8),
            sourceURL: URL(string: "https://orbit.example/feed.json")!
        )
        XCTAssertEqual(feed.detectedFormat, .communityCompat)
        XCTAssertEqual(feed.apps.count, 1)
        XCTAssertEqual(feed.apps[0].bundleIdentifier, "app.demo.ridge")
        XCTAssertEqual(feed.dylibs.count, 1)
        XCTAssertEqual(feed.dylibs[0].name, "SampleTweak")
        guard case .partial(let skipped, _) = feed.compatibility else {
            return XCTFail("Expected partial compatibility")
        }
        XCTAssertEqual(skipped, 1)

        let feedA = try UniversalSourceParser.parse(
            data: Data("""
            {"name":"North","apps":[{"name":"Ridge","bundleIdentifier":"app.demo.ridge","version":"2.5.0","downloadURL":"https://ridge.example/a.ipa"}]}
            """.utf8),
            sourceURL: URL(string: "https://ridge.example/apps.json")!
        )
        let conflicts = SourceConflictDetector.findConflicts(in: [feedA, feed])
        XCTAssertEqual(conflicts["app.demo.ridge"]?.count, 2)
    }

    func testBlocksHTTPSourceURL() {
        XCTAssertThrowsError(
            try UniversalSourceParser.parse(
                data: Data(#"{"name":"Bad","apps":[]}"#.utf8),
                sourceURL: URL(string: "http://orbit.example/feed.json")!
            )
        ) { error in
            XCTAssertEqual(error as? SourceParserError, .insecureSchemeBlocked("http://orbit.example/feed.json"))
        }
    }

    func testParsesFullAltStoreV2SpecAndRejectsInsecureMedia() throws {
        let json = """
        {
          "name": "Northline",
          "identifier": "io.northline.source",
          "subtitle": "Independent tools",
          "description": "<b>Editorial</b> catalog for iPhone.",
          "iconURL": "https://northline.example/icon.png",
          "headerURL": "https://northline.example/header.jpg",
          "tintColor": "#2447c5",
          "website": "https://northline.example",
          "nsfw": true,
          "featuredApps": ["io.northline.ridge"],
          "news": [
            {
              "title": "Spring Build",
              "identifier": "news-1",
              "caption": "Faster local export",
              "date": "2026-12-22",
              "tintColor": "#086854",
              "imageURL": "http://insecure.example/bad.png",
              "url": "https://northline.example/spring",
              "appID": "io.northline.ridge",
              "notify": true
            }
          ],
          "apps": [
            {
              "name": "Ridge",
              "bundleIdentifier": "io.northline.ridge",
              "developerName": "Northline Studio",
              "category": "utilities",
              "tintColor": "#264AD2",
              "subtitle": "Field maps",
              "localizedDescription": "Offline maps and notes.",
              "iconURL": "https://northline.example/ridge.png",
              "screenshots": {
                "iphone": [
                  { "imageURL": "https://northline.example/shot1.png", "width": 1179, "height": 2556 },
                  { "imageURL": "http://insecure.example/shot2.png", "width": 1179, "height": 2556 }
                ]
              },
              "screenshotURLs": ["https://northline.example/legacy.png"],
              "versions": [
                {
                  "version": "2.5.0",
                  "buildVersion": "250",
                  "date": "2026-12-20",
                  "downloadURL": "https://cdn.northline.example/ridge-2.5.0.ipa",
                  "size": 24000000,
                  "sha256": "ABCDEF012345",
                  "minOSVersion": "17.0",
                  "localizedDescription": "Offline tiles."
                },
                {
                  "version": "2.4.0",
                  "buildVersion": "240",
                  "date": "2026-11-10",
                  "downloadURL": "https://cdn.northline.example/ridge-2.4.0.ipa",
                  "size": 23000000,
                  "minOSVersion": "16.0"
                }
              ],
              "appPermissions": {
                "entitlements": ["com.apple.security.application-groups"],
                "privacy": {
                  "NSCameraUsageDescription": "Scan trail markers."
                }
              }
            }
          ]
        }
        """
        let feed = try UniversalSourceParser.parse(
            data: Data(json.utf8),
            sourceURL: URL(string: "https://northline.example/apps.json")!
        )
        XCTAssertEqual(feed.identifier, "io.northline.source")
        XCTAssertEqual(feed.descriptionText, "Editorial catalog for iPhone.")
        XCTAssertEqual(feed.headerURL?.absoluteString, "https://northline.example/header.jpg")
        XCTAssertEqual(feed.tintColorHex, "#2447C5")
        XCTAssertEqual(feed.websiteURL?.absoluteString, "https://northline.example")
        XCTAssertTrue(feed.isNSFW)
        XCTAssertEqual(feed.featuredAppIDs, ["io.northline.ridge"])
        XCTAssertEqual(feed.news.count, 1)
        XCTAssertNil(feed.news[0].imageURL, "HTTP news image must be dropped")
        XCTAssertEqual(feed.news[0].url?.absoluteString, "https://northline.example/spring")
        XCTAssertEqual(feed.news[0].appID, "io.northline.ridge")
        XCTAssertTrue(feed.news[0].notify)

        let app = feed.apps[0]
        XCTAssertEqual(app.category, "utilities")
        XCTAssertEqual(app.tintColorHex, "#264AD2")
        XCTAssertEqual(app.minOSVersion, "17.0")
        XCTAssertEqual(app.screenshotURLs.count, 2, "Should keep HTTPS legacy + object shot and drop HTTP")
        XCTAssertEqual(app.versions.count, 2)
        XCTAssertEqual(app.versions[0].buildVersion, "250")
        XCTAssertEqual(app.versions[0].sha256, "abcdef012345")
        XCTAssertEqual(app.permissions?.entitlements, ["com.apple.security.application-groups"])
        XCTAssertEqual(app.permissions?.privacy["NSCameraUsageDescription"], "Scan trail markers.")
    }
}
