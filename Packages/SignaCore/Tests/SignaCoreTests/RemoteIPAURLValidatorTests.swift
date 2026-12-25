import Foundation
import XCTest
@testable import SignaCore

final class RemoteIPAURLValidatorTests: XCTestCase {
    func testValidateCandidateURL() throws {
        let rejected = [
            "http://example.com/app.ipa",
            "https://example.com",
            "https://example.com/",
            "https://example.com/index.html",
            "https://example.com/page.htm?dl=1",
            "https://example.com/icon.png",
            "https://example.com/archive.zip",
            "https://example.com/data.json",
            "https://example.com/manual.pdf",
            "https://example.com/app.apk",
        ]
        for raw in rejected {
            XCTAssertThrowsError(try RemoteIPAURLValidator.validateCandidateURL(raw), "Expected rejection for \(raw)")
        }

        let validIPA = try RemoteIPAURLValidator.validateCandidateURL("https://example.com/releases/App.ipa")
        XCTAssertEqual(validIPA.pathExtension.lowercased(), "ipa")

        let validIPAWithQuery = try RemoteIPAURLValidator.validateCandidateURL("https://example.com/releases/App.ipa?token=abc")
        XCTAssertEqual(validIPAWithQuery.pathExtension.lowercased(), "ipa")

        let validRedirect = try RemoteIPAURLValidator.validateCandidateURL("https://example.com/downloads/latest")
        XCTAssertTrue(validRedirect.pathExtension.isEmpty)
    }

    func testIsValidResponseMetadata() throws {
        let ipaURL = try XCTUnwrap(URL(string: "https://example.com/App.ipa"))
        let redirectURL = try XCTUnwrap(URL(string: "https://example.com/download/123"))

        // Rejected MIME types even if URL ends with .ipa
        XCTAssertFalse(RemoteIPAURLValidator.isValidResponseMetadata(
            requestURL: ipaURL,
            finalURL: ipaURL,
            suggestedFilename: "App.ipa",
            mimeType: "text/html; charset=utf-8"
        ))
        XCTAssertFalse(RemoteIPAURLValidator.isValidResponseMetadata(
            requestURL: ipaURL,
            finalURL: ipaURL,
            suggestedFilename: "App.ipa",
            mimeType: "image/png"
        ))
        XCTAssertFalse(RemoteIPAURLValidator.isValidResponseMetadata(
            requestURL: ipaURL,
            finalURL: ipaURL,
            suggestedFilename: "App.ipa",
            mimeType: "application/json"
        ))
        XCTAssertFalse(RemoteIPAURLValidator.isValidResponseMetadata(
            requestURL: ipaURL,
            finalURL: ipaURL,
            suggestedFilename: "App.ipa",
            mimeType: "application/pdf"
        ))

        // Extensionless endpoint with no .ipa confirmation
        XCTAssertFalse(RemoteIPAURLValidator.isValidResponseMetadata(
            requestURL: redirectURL,
            finalURL: redirectURL,
            suggestedFilename: "archive.zip",
            mimeType: "application/octet-stream"
        ))

        // Valid .ipa URL with octet-stream
        XCTAssertTrue(RemoteIPAURLValidator.isValidResponseMetadata(
            requestURL: ipaURL,
            finalURL: ipaURL,
            suggestedFilename: "App.ipa",
            mimeType: "application/octet-stream"
        ))

        // Redirect resolving to .ipa URL
        XCTAssertTrue(RemoteIPAURLValidator.isValidResponseMetadata(
            requestURL: redirectURL,
            finalURL: ipaURL,
            suggestedFilename: nil,
            mimeType: "application/octet-stream"
        ))

        // Content-Disposition suggestedFilename ending with .ipa
        XCTAssertTrue(RemoteIPAURLValidator.isValidResponseMetadata(
            requestURL: redirectURL,
            finalURL: redirectURL,
            suggestedFilename: "MyApp-1.0.ipa",
            mimeType: "application/octet-stream"
        ))
    }

    func testHasZIPMagicHeader() {
        XCTAssertTrue(RemoteIPAURLValidator.hasZIPMagicHeader([0x50, 0x4B, 0x03, 0x04]))
        XCTAssertTrue(RemoteIPAURLValidator.hasZIPMagicHeader([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00]))
        XCTAssertFalse(RemoteIPAURLValidator.hasZIPMagicHeader(Array("<!DO".utf8)))
        XCTAssertFalse(RemoteIPAURLValidator.hasZIPMagicHeader([0xFF, 0xD8, 0xFF, 0xE0])) // JPEG
        XCTAssertFalse(RemoteIPAURLValidator.hasZIPMagicHeader([0x89, 0x50, 0x4E, 0x47])) // PNG
        XCTAssertFalse(RemoteIPAURLValidator.hasZIPMagicHeader([0x50, 0x4B, 0x03]))
        XCTAssertFalse(RemoteIPAURLValidator.hasZIPMagicHeader([]))
    }
}
