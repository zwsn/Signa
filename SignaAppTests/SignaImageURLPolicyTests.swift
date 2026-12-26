import Foundation
import XCTest

final class SignaImageURLPolicyTests: XCTestCase {
    func testAllowsValidHTTPSImageURLAndRedirect() throws {
        let url = try XCTUnwrap(URL(string: "https://cdn.example.com/images/icon.png"))
        let validated = try SignaImageURLPolicy.validatedImageURL(url)
        XCTAssertEqual(validated, url)

        let redirect = URLRequest(url: url)
        XCTAssertEqual(SignaImageURLPolicy.validatedRedirectRequest(redirect)?.url, url)
    }

    func testBlocksHTTPDowngradeAndNonHTTPSchemes() throws {
        for raw in [
            "http://cdn.example.com/icon.png",
            "file:///etc/passwd",
            "javascript:alert(1)",
            "data:image/png;base64,AAAA"
        ] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertThrowsError(try SignaImageURLPolicy.validatedImageURL(url), raw)
            XCTAssertNil(SignaImageURLPolicy.validatedRedirectRequest(URLRequest(url: url)), raw)
        }
    }

    func testBlocksLoopbackUnspecifiedAndMalformedHTTPSRedirectHosts() throws {
        for raw in [
            "https://127.0.0.1/icon.png",
            "https://127.1/icon.png",
            "https://[::1]/icon.png",
            "https://localhost/icon.png",
            "https://sub.localhost/icon.png",
            "https://0.0.0.0/icon.png",
            "https://user:pass@cdn.example.com/icon.png",
            "https://cdn.example.com:99999/icon.png"
        ] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertThrowsError(try SignaImageURLPolicy.validatedImageURL(url), raw)
            XCTAssertNil(SignaImageURLPolicy.validatedRedirectRequest(URLRequest(url: url)), raw)
        }
    }
}
