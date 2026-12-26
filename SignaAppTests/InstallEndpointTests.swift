import Foundation
import XCTest

final class InstallEndpointTests: XCTestCase {
    func testHTTPSBaseAllowsTrimmedPathsAndPortBoundaries() {
        for base in [
            "https://manifest.example", "HTTPS://manifest.example/worker/",
            "https://manifest.example:1", "https://manifest.example:443/ota",
            "https://manifest.example:65535/a%3Fb%23c"
        ] {
            XCTAssertEqual(InstallEndpoint.validated(" \t\(base)\n")?.absoluteString, base)
        }
    }

    func testRejectsMissingHostInsecureSchemeCredentialsAndInvalidPorts() {
        for invalid in [
            " ", "/worker", "manifest.example", "https:///worker", "http://manifest.example",
            "file:///worker", "https://reader@manifest.example", "https://manifest.example:0",
            "https://manifest.example:65536", "https://manifest.example:abc"
        ] {
            XCTAssertNil(InstallEndpoint.validated(invalid), invalid)
        }
    }

    func testQueryAndFragmentAreNotBaseEndpointsEvenWhenEmpty() {
        for suffix in ["?", "?source=fixture", "#", "#install", "/worker?x=1#install"] {
            XCTAssertNil(InstallEndpoint.validated("https://manifest.example" + suffix), suffix)
        }
    }
}
