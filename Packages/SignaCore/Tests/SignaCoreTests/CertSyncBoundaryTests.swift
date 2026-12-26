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
}
