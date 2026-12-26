import CryptoKit
import Foundation
import XCTest
@testable import SignaCore

final class CertSyncBoundaryTests: XCTestCase {
    private let origin = URL(string: "https://provider.example")!

    private struct Reply: CertSyncHTTPTransport {
        let status: Int
        let headers: [String: String]
        let body: Data
        let finalURL: URL?

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let response = try XCTUnwrap(HTTPURLResponse(
                url: XCTUnwrap(finalURL ?? request.url), statusCode: status,
                httpVersion: "HTTP/1.1", headerFields: headers
            ))
            return (body, response)
        }
    }

    private func client(
        _ body: Data, status: Int = 200, headers: [String: String] = [:], finalURL: URL? = nil
    ) -> CertSyncProviderClient {
        CertSyncProviderClient(transport: Reply(status: status, headers: headers, body: body, finalURL: finalURL))
    }

    private func requestError(
        _ instance: CertSyncProviderClient, order: Bool = false,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws -> CertSyncError {
        do {
            if order {
                _ = try await instance.importByOrder(providerOrigin: origin, orderNo: "P12-SAMPLE")
            } else {
                _ = try await instance.exchangeToken(providerOrigin: origin, token: "sample")
            }
            XCTFail("Should not receive a partial payload", file: file, line: line)
            return .invalidResponse
        } catch let error as CertSyncError {
            return error
        }
    }

    func testRemoteOriginsRejectLoopbackInvalidHostsAndPorts() throws {
        for host in ["localhost", "LOCALHOST.", "sub.localhost", "%6cocalhost",
                     "127.0.0.1", "127.1", "127.0.0.2", "[::1]", "[::ffff:127.0.0.1]",
                     "0.0.0.0", "[::]", "bad..example", "-bad.example", "bad-.example", "bad_.example",
                     "192.0.2.1%20bad", String(repeating: "a", count: 64) + ".example",
                     "provider.example%2Fother", "provider.example:", "provider.example:0",
                     "provider.example:65536", "provider.example:999999999999999999999"] {
            let raw = "https://" + host
            XCTAssertThrowsError(try CertSyncProviderClient.validateProviderOrigin(raw), host) {
                XCTAssertEqual($0 as? CertSyncError, .invalidProviderOrigin)
            }
            XCTAssertThrowsError(try UniversalSourceParser.validateHTTPSURL(raw + "/feed"), host)
        }
        for host in ["provider.example:1", "provider.example:65535", "192.0.2.1", "[2001:db8::1]", "münich.example"] {
            let raw = "https://" + host
            XCTAssertNoThrow(try CertSyncProviderClient.validateProviderOrigin(raw), host)
            XCTAssertNoThrow(try UniversalSourceParser.validateHTTPSURL(raw + "/feed"), host)
        }
    }

    func testDeepLinkHasOneUnambiguousOriginAndToken() throws {
        let target = "signa://import-provider"
        let query = "?provider=https%3A%2F%2Fprovider.example&token=abc%2B123"
        let valid = try CertSyncProviderClient.parseDeepLink(XCTUnwrap(URL(string: target + query)))
        XCTAssertEqual(valid.providerOrigin, origin)
        XCTAssertEqual(valid.token, "abc+123")
        for raw in [
            "https://import-provider" + query, "signa://other" + query,
            "signa://user@import-provider" + query, target + ":443" + query,
            target + ":" + query, target + ":999999999999999999999" + query,
            target + "/unexpected" + query, target + query + "#fragment",
            target + query + "&provider=https%3A%2F%2Fother.example",
            target + query + "&token=other", target + query + "&%74oken",
            target + query + "%00", target + query + "%0Atail", target + "?token=x",
            target + "?provider=https%3A%2F%2Flocalhost&token=abc",
            target + "?provider=http%3A%2F%2Fprovider.example&token=abc",
            target + "?provider=https%3A%2F%2Fprovider.example&token=%20",
        ] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertThrowsError(try CertSyncProviderClient.parseDeepLink(url))
        }
    }

    func testFinalResponseMustStillBeFromTheSelectedHTTPSOrigin() async throws {
        for url in ["http://provider.example", "https://other.example", "https://provider.example:8443",
                    "https://user@provider.example"] {
            let reply = client(Data(), finalURL: try XCTUnwrap(URL(string: url)))
            let error = try await requestError(reply)
            XCTAssertEqual(error, .crossOriginRedirectBlocked, url)
        }
        let redirect = try await requestError(client(Data(), status: 307), order: true)
        XCTAssertEqual(redirect, .crossOriginRedirectBlocked)
    }

    func testRedirectDelegateRejectsDowngradesAndKeepsTheOriginalPort() throws {
        let delegate = NoCrossOriginRedirectDelegate(allowedOrigin: origin)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: origin)
        defer { task.cancel() }
        let response = try XCTUnwrap(HTTPURLResponse(url: origin, statusCode: 307, httpVersion: nil, headerFields: nil))
        for (url, allowed) in [("https://provider.example/path", true), ("https://provider.example:443/path", true),
                               ("http://provider.example/path", false), ("https://elsewhere.example", false),
                               ("https://provider.example:444", false), ("https://user@provider.example", false)] {
            let next = URLRequest(url: try XCTUnwrap(URL(string: url)))
            var calls = 0
            delegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: next) { request in
                calls += 1
                XCTAssertEqual(request?.url, allowed ? next.url : nil, url)
            }
            XCTAssertEqual(calls, 1)
        }
    }

    private func credential(_ label: String, data: Data) -> [String: Any] {
        ["filename": label, "contentBase64": data.base64EncodedString(),
         "sha256": HexEncoding.lowercaseHex(SHA256.hash(data: data))]
    }

    private func envelope(profiles: [[String: Any]], key: Data = Data("fixture".utf8)) throws -> Data {
        var material = credential("fixture.p12", data: key)
        material["password"] = ""
        return try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1, "provider": ["id": "test", "name": "Example"],
            "bundle": ["p12": material, "profiles": profiles] as [String: Any],
        ])
    }

    func testDamagedSecondProfileRejectsTheWholeResponseOnBothPaths() async throws {
        var first = credential("first", data: Data("first".utf8))
        first["role"] = "full_entitlement"
        var second = credential("second", data: Data("second".utf8))
        second["role"] = "wildcard"
        let onlyOne = try client(envelope(profiles: [first]))
        let received = try await onlyOne.exchangeToken(providerOrigin: origin, token: "sample")
        XCTAssertEqual(received.profiles.map(\.role), [.fullEntitlement])

        var incomplete = second
        incomplete.removeValue(forKey: "sha256")
        var badEncoding = second
        badEncoding["contentBase64"] = "!"
        var wrongDigest = second
        wrongDigest["sha256"] = first["sha256"]
        var empty = credential("second", data: Data())
        empty["role"] = "wildcard"
        let cases: [(Data, CertSyncError)] = try [
            (Data("{".utf8), .invalidResponse),
            (envelope(profiles: []), .emptyProfiles),
            (envelope(profiles: [first, incomplete]), .invalidResponse),
            (envelope(profiles: [first, badEncoding]), .invalidBase64("second")),
            (envelope(profiles: [first, wrongDigest]), .digestMismatch(filename: "second")),
            (envelope(profiles: [first, empty]), .invalidResponse),
            (envelope(profiles: [first, second], key: Data()), .invalidResponse),
        ]
        for (body, expected) in cases {
            for order in [false, true] {
                let error = try await requestError(client(body), order: order)
                XCTAssertEqual(error, expected)
            }
        }
    }

    func testHTTPFailuresPreserveStatusAndDetailsOrUseAFallback() async throws {
        let errorBody = Data(#"{"error":{"code":"REJECTED","message":"Unavailable"}}"#.utf8)
        for code in [400, 404, 409, 429, 500] {
            for order in [false, true] {
                let decoded = try await requestError(client(errorBody, status: code), order: order)
                let fallback = try await requestError(client(Data("not JSON".utf8), status: code), order: order)
                XCTAssertEqual(decoded, .apiError(statusCode: code, detail: CertSyncErrorDetail(
                    code: "REJECTED", retryAfterSeconds: nil, message: "Unavailable"
                )))
                XCTAssertEqual(fallback, .apiError(statusCode: code, detail: CertSyncErrorDetail(
                    code: "HTTP_\(code)", retryAfterSeconds: nil, message: nil
                )))
            }
        }
    }

    func testHTTPDateDelayRoundsUpAgainstTheLocalClock() {
        let now = Date(timeIntervalSince1970: 784_111_767.25)
        for date in ["Sun, 06 Nov 1994 08:49:37 GMT", "Sunday, 06-Nov-94 08:49:37 GMT", "Sun Nov  6 08:49:37 1994"] {
            XCTAssertEqual(CertSyncProviderClient.retryDelay(date, now: now), 10)
        }
        XCTAssertNil(CertSyncProviderClient.retryDelay("tomorrow", now: now))
    }

    func testRateLimitUsesBoundedRetryAfterOrTheStructuredFallback() async throws {
        let cases: [(String?, Int?, Int?)] = [
            (nil, nil, nil), ("0", nil, 1), ("  12 ", nil, 12), ("43", 37, 43),
            ("-2", 18, 18), ("1.5", nil, nil), ("50 seconds", 9, 9), ("4000", nil, 3600),
            (String(repeating: "9", count: 80), nil, 3600), ("+20", nil, nil),
            (nil, -2, 1), (nil, 0, 1), (nil, Int.max, 3600),
            ("Sun, 06 Nov 1994 08:49:37 GMT", nil, 1),
            ("Fri, 01 Jan 2100 00:00:00 GMT", nil, 3600),
        ]
        for (header, seconds, expected) in cases {
            var detail: [String: Any] = ["code": "RATE_LIMITED"]
            detail["retryAfterSeconds"] = seconds
            let body = try JSONSerialization.data(withJSONObject: ["error": detail])
            let headers = header.map { ["rEtRy-AfTeR": $0] } ?? [:]
            let reply = client(body, status: 429, headers: headers)
            for order in [true, false] {
                let value = try await requestError(reply, order: order)
                guard case .apiError(429, let error) = value else { return XCTFail("Expected 429") }
                XCTAssertEqual(error.code, "RATE_LIMITED")
                XCTAssertEqual(error.retryAfterSeconds, expected)
            }
        }
        let empty = client(Data(), status: 429, headers: ["Retry-After": "14"])
        let result = try await requestError(empty)
        XCTAssertEqual(result, .apiError(statusCode: 429, detail: CertSyncErrorDetail(
            code: "HTTP_429", retryAfterSeconds: 14, message: nil
        )))
    }
}
