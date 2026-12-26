import Foundation
import XCTest
@testable import SignaCore

final class SourceParserBoundaryTests: XCTestCase {
    private func parse(_ json: String, from url: String = "https://feed.example/list") throws -> ParsedSourceFeed {
        try UniversalSourceParser.parse(data: Data(json.utf8), sourceURL: XCTUnwrap(URL(string: url)))
    }

    func testBrokenJSONUnsupportedStructureAndEmptyFeedAreDistinct() throws {
        for input in ["", "{", #"{"apps":["#, "not JSON"] {
            XCTAssertThrowsError(try parse(input)) { XCTAssertEqual($0 as? SourceParserError, .invalidJSON) }
        }
        for input in ["{}", "[]", #"{"apps":{}}"#, #"{"news":[{"date":"today"}]}"#] {
            XCTAssertThrowsError(try parse(input)) { XCTAssertEqual($0 as? SourceParserError, .unsupportedFeedStructure) }
        }
        XCTAssertEqual(try parse(#"{"apps":[]}"#).compatibility, .empty)
    }

    func testUnsafeLinksNeverSurviveInFeedMediaNewsOrDownloads() throws {
        let valid = "https://cdn.example/valid.png"
        for unsafe in ["http://cdn.example/a", "file:///sample", "javascript:invalid", "https://localhost/a"] {
            let feed = try parse("""
            {
              "iconURL":"\(unsafe)", "headerURL":"\(unsafe)", "website":"\(unsafe)",
              "news":[{"title":"News", "imageURL":"\(unsafe)", "url":"\(unsafe)"}],
              "apps":[
                {"identifier":"demo.legacy", "down":"\(unsafe)"},
                {"bundleIdentifier":"demo.modern", "versions":[{"downloadURL":"\(unsafe)"}]},
                {"bundleID":"demo.valid", "icon":"\(unsafe)", "downloadURL":"https://cdn.example/valid.ipa",
                 "screenshotURLs":["\(unsafe)","\(valid)"],
                 "screenshots":{"iphone":["\(unsafe)",{"imageURL":"\(unsafe)"},"\(valid)"]}}
              ],
              "tweaks":[{"name":"Bad", "down":"\(unsafe)"}]
            }
            """)
            XCTAssertNil(feed.iconURL)
            XCTAssertNil(feed.headerURL)
            XCTAssertNil(feed.websiteURL)
            let news = try XCTUnwrap(feed.news.first)
            XCTAssertNil(news.imageURL)
            XCTAssertNil(news.url)
            XCTAssertEqual(feed.apps.map(\.bundleIdentifier), ["demo.valid"])
            XCTAssertNil(feed.apps.first?.iconURL)
            XCTAssertEqual(feed.apps.first?.screenshotURLs.map(\.absoluteString), [valid])
            XCTAssertTrue(feed.dylibs.isEmpty)
            guard case .partial(3, let reasons) = feed.compatibility else { return XCTFail("Expected three rejections") }
            XCTAssertEqual(reasons.count, 3)
        }
    }

    func testMixedFormatsKeepVersionMetadataAndDoNotFallBackFromUnsafeVersions() throws {
        let feed = try parse("""
        {"apps":[
          {"name":"Modern", "bundleIdentifier":"demo.modern", "down":"https://cdn.example/stale.ipa",
           "versions":[{"version":"4", "downloadURL":"javascript:invalid"},
                       {"version":"3", "size":"42", "down":"https://cdn.example/new.ipa"},
                       {"version":"2", "downloadURL":"https://cdn.example/old.ipa"}]},
          {"name":"Compat", "identifier":"demo.legacy", "version":"7", "down":"https://cdn.example/direct.ipa"},
          {"name":"Hybrid", "bundleID":"demo.hybrid", "versions":[], "downloadURL":"https://cdn.example/h.ipa"},
          {"name":"Unavailable", "bundleID":"demo.hidden", "version":"8", "down":"https://cdn.example/fallback.ipa",
           "versions":[{"version":"9", "downloadURL":"file:///sample"}]},
          {"name":"Package", "down":"https://cdn.example/sample.DEB?channel=beta"}
        ],"dylibs":[{"name":"Library", "downloadURL":"https://cdn.example/sample.dylib"}]}
        """)
        XCTAssertEqual(feed.detectedFormat, .altStoreV2)
        XCTAssertEqual(feed.apps.map(\.bundleIdentifier), ["demo.modern", "demo.legacy", "demo.hybrid"])
        XCTAssertEqual(feed.apps.map(\.version), ["3", "7", "1.0"])
        XCTAssertEqual(feed.apps.first?.versions.map(\.version), ["3", "2"])
        XCTAssertEqual(feed.apps.first?.downloadURL.lastPathComponent, "new.ipa")
        XCTAssertEqual(feed.apps.first?.sizeBytes, 42)
        XCTAssertEqual(feed.dylibs.map(\.name), ["Package", "Library"])
        guard case .partial(1, _) = feed.compatibility else { return XCTFail("Expected one skipped app") }
    }

    func testMalformedSiblingsDoNotDiscardUsableEntriesOrSelectTheFlatFallback() throws {
        let feed = try parse("""
        {"apps":[null, {"identifier":"demo.reader","down":"https://cdn.example/stale.ipa",
            "versions":[false,{"version":"2","downloadURL":"https://cdn.example/current.ipa"}]}],
         "tweaks":[42,{"name":"Library","down":"https://cdn.example/valid.dylib"}],
         "news":[null,{"title":"Announcement"}]}
        """)
        XCTAssertEqual(feed.detectedFormat, .altStoreV2)
        XCTAssertEqual(feed.apps.map(\.version), ["2"])
        XCTAssertEqual(feed.apps.first?.downloadURL.lastPathComponent, "current.ipa")
        XCTAssertEqual(feed.dylibs.map(\.name), ["Library"])
        XCTAssertEqual(feed.news.map(\.title), ["Announcement"])
        guard case .partial(2, _) = feed.compatibility else { return XCTFail("Expected two skipped entries") }
    }

    func testConflictCandidatesFollowInputOrderAndRequireDistinctEndpoints() throws {
        let json = """
        {"apps":[{"identifier":"demo.shared","down":"https://cdn.example/one.ipa"},
                 {"identifier":"demo.bad","down":"http://cdn.example/two.ipa"}]}
        """
        let feeds = try ["https://feed.example/list?channel=stable", "https://elsewhere.example/list",
                         "https://feed.example/list?channel=beta"].map { try parse(json, from: $0) }
        XCTAssertTrue(SourceConflictDetector.findConflicts(in: [feeds[0], feeds[0]]).isEmpty)
        for order in [feeds, Array(feeds.reversed()), [feeds[1], feeds[2], feeds[0]]] {
            let conflicts = SourceConflictDetector.findConflicts(in: order)
            XCTAssertEqual(Set(conflicts.keys), ["demo.shared"])
            XCTAssertEqual(conflicts["demo.shared"]?.map(\.entry.sourceURL), order.map(\.sourceURL))
            XCTAssertEqual(SourceConflictDetector.findConflicts(in: order), conflicts)
        }
    }

    func testNonemptyMixedVersionListCannotSilentlySelectAnOlderTopLevelURL() throws {
        let feed = try parse("""
        {"apps":[{"identifier":"demo.a","down":"https://cdn.example/flat.ipa",
                  "versions":[null,{"version":"3","down":"https://cdn.example/wanted.ipa"}]},
                 {"identifier":"demo.b","down":"https://cdn.example/flat.ipa","versions":[42]}]}
        """)
        XCTAssertEqual(feed.apps.map(\.downloadURL.lastPathComponent), ["wanted.ipa"])
        guard case .partial(1, _) = feed.compatibility else { return XCTFail("Expected a skipped version list") }
    }

    func testSizeMetadataCannotWrapRoundOrTurnBooleansIntoBytes() throws {
        let feed = try parse("""
        {"apps":[{"identifier":"demo.app","versions":[
          {"downloadURL":"https://cdn.example/1.ipa","size":true},
          {"downloadURL":"https://cdn.example/2.ipa","size":1.5},
          {"downloadURL":"https://cdn.example/3.ipa","size":-10},
          {"downloadURL":"https://cdn.example/4.ipa","size":"-20"},
          {"downloadURL":"https://cdn.example/5.ipa","size":9223372036854775808},
          {"downloadURL":"https://cdn.example/6.ipa","size":"42"},
          {"downloadURL":"https://cdn.example/7.ipa","size":0},
          {"downloadURL":"https://cdn.example/8.ipa","size":1}
        ]}]}
        """)
        let versions = try XCTUnwrap(feed.apps.first?.versions)
        XCTAssertEqual(versions.map(\.sizeBytes), [nil, nil, nil, nil, nil, 42, 0, 1])
    }
}
