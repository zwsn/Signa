import CryptoKit
import Foundation
import XCTest
@testable import SignaCore

private final class MockCertSyncTransport: CertSyncHTTPTransport, @unchecked Sendable {
    var lastRequest: URLRequest?
    var nextStatusCode: Int = 200
    var nextBody: Data = Data()

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lastRequest = request
        let resp = HTTPURLResponse(
            url: request.url!,
            statusCode: nextStatusCode,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        return (nextBody, resp)
    }
}

final class CertSyncProviderClientTests: XCTestCase {
    private func makeBundleJSON(
        schemaVersion: Int = 1,
        p12Bytes: Data = Data("dummy-p12".utf8),
        p12SHAOverride: String? = nil,
        extraProfileRole: String? = "wildcard"
    ) -> Data {
        let p12SHA = p12SHAOverride ?? HexEncoding.lowercaseHex(SHA256.hash(data: p12Bytes))
        let prof1 = Data("profile-full".utf8)
        let prof1SHA = HexEncoding.lowercaseHex(SHA256.hash(data: prof1))
        var profiles: [[String: Any]] = [
            [
                "role": "full_entitlement",
                "isDefault": true,
                "filename": "full.mobileprovision",
                "contentBase64": prof1.base64EncodedString(),
                "sha256": prof1SHA,
            ],
        ]
        if let extraProfileRole {
            let prof2 = Data("profile-extra".utf8)
            let prof2SHA = HexEncoding.lowercaseHex(SHA256.hash(data: prof2))
            profiles.append([
                "role": extraProfileRole,
                "isDefault": false,
                "filename": "extra.mobileprovision",
                "contentBase64": prof2.base64EncodedString(),
                "sha256": prof2SHA,
            ])
        }

        let payload: [String: Any] = [
            "schemaVersion": schemaVersion,
            "provider": [
                "id": "demo",
                "name": "Demo Provider",
                "supportUrl": "https://provider.example/contact",
                "ordersUrl": "https://provider.example/orders",
            ],
            "bundle": [
                "id": "P12-9F4K2M8X7Q",
                "orderNo": "P12-9F4K2M8X7Q",
                "deviceUdid": "00000000-0000000000000000",
                "generation": 1,
                "p12": [
                    "filename": "cert.p12",
                    "contentBase64": p12Bytes.base64EncodedString(),
                    "password": "1",
                    "sha256": p12SHA,
                ],
                "profiles": profiles,
            ],
        ]
        return try! JSONSerialization.data(withJSONObject: payload)
    }

    func testDeepLinkValidationRejectsInsecureOrNonOriginProviders() throws {
        let valid = try CertSyncProviderClient.parseDeepLink(
            URL(string: "signa://import-provider?provider=https%3A%2F%2Fprovider.example&token=abc123")!
        )
        XCTAssertEqual(valid.providerOrigin.absoluteString, "https://provider.example")
        XCTAssertEqual(valid.token, "abc123")

        let invalidLinks = [
            "signa://import-provider?provider=http%3A%2F%2Fprovider.example&token=abc",
            "signa://import-provider?provider=https%3A%2F%2Fprovider.example%2Fextra&token=abc",
            "signa://import-provider?provider=https%3A%2F%2Fuser%3Apass%40provider.example&token=abc",
            "signa://import-provider?provider=https%3A%2F%2Fprovider.example&token=",
        ]
        for raw in invalidLinks {
            XCTAssertThrowsError(try CertSyncProviderClient.parseDeepLink(URL(string: raw)!))
        }
    }

    func testFlowAExchangeVerifiesDualProfilesAndDetectsTampering() async throws {
        let transport = MockCertSyncTransport()
        let client = CertSyncProviderClient(transport: transport)
        let origin = URL(string: "https://provider.example")!

        // Valid dual-profile response + forward-compatible unknown role
        transport.nextStatusCode = 200
        transport.nextBody = makeBundleJSON(extraProfileRole: "future_enterprise")
        let payload = try await client.exchangeToken(providerOrigin: origin, token: "tok_once")
        XCTAssertEqual(payload.bundleID, "P12-9F4K2M8X7Q")
        XCTAssertEqual(payload.profiles.count, 2)
        XCTAssertEqual(payload.profiles[0].role, .fullEntitlement)
        XCTAssertEqual(payload.profiles[1].role, .other("future_enterprise"))

        // Tampered SHA-256 rejected
        transport.nextBody = makeBundleJSON(p12SHAOverride: String(repeating: "0", count: 64))
        do {
            _ = try await client.exchangeToken(providerOrigin: origin, token: "tok_bad")
            XCTFail("Expected digest mismatch")
        } catch let error as CertSyncError {
            XCTAssertEqual(error, .digestMismatch(filename: "cert.p12"))
        }

        // Unsupported schemaVersion > 1 rejected
        transport.nextBody = makeBundleJSON(schemaVersion: 2)
        do {
            _ = try await client.exchangeToken(providerOrigin: origin, token: "tok_v2")
            XCTFail("Expected unsupported schema")
        } catch let error as CertSyncError {
            XCTAssertEqual(error, .unsupportedSchema(2))
        }

        // Structured error envelope
        transport.nextStatusCode = 429
        transport.nextBody = Data(#"{"ok":false,"error":{"code":"RATE_LIMITED","retryAfterSeconds":30,"message":"Slow down"}}"#.utf8)
        do {
            _ = try await client.exchangeToken(providerOrigin: origin, token: "tok_rl")
            XCTFail("Expected apiError")
        } catch let error as CertSyncError {
            XCTAssertEqual(
                error,
                .apiError(statusCode: 429, detail: CertSyncErrorDetail(code: "RATE_LIMITED", retryAfterSeconds: 30, message: "Slow down"))
            )
        }
    }

    func testFlowBOrderImportNormalizesAndVerifiesDualProfiles() async throws {
        let transport = MockCertSyncTransport()
        let client = CertSyncProviderClient(transport: transport)
        let origin = URL(string: "https://provider.example")!

        transport.nextStatusCode = 200
        transport.nextBody = makeBundleJSON()
        let verified = try await client.importByOrder(
            providerOrigin: origin,
            orderNo: "\u{2066} p12-9f4k2m8x7q \n"
        )
        XCTAssertEqual(verified.profiles.count, 2)
        XCTAssertEqual(transport.lastRequest?.url?.absoluteString, "https://provider.example/api/cert-sync/v1/order")
        XCTAssertEqual(transport.lastRequest?.httpMethod, "POST")
        let sentBody = try XCTUnwrap(transport.lastRequest?.httpBody)
        let sentJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: sentBody) as? [String: String])
        XCTAssertEqual(sentJSON["orderNo"], "P12-9F4K2M8X7Q")

        // Tampered SHA-256 rejected on Flow B as well
        transport.nextBody = makeBundleJSON(p12SHAOverride: String(repeating: "0", count: 64))
        do {
            _ = try await client.importByOrder(providerOrigin: origin, orderNo: "P12-9F4K2M8X7Q")
            XCTFail("Expected digest mismatch")
        } catch let error as CertSyncError {
            XCTAssertEqual(error, .digestMismatch(filename: "cert.p12"))
        }
    }

    func testFlowBOrderImportRefusesBareUDIDAndMalformedIDsLocally() async throws {
        let transport = MockCertSyncTransport()
        let client = CertSyncProviderClient(transport: transport)
        let origin = URL(string: "https://provider.example")!

        let invalidInputs = [
            "",
            "UDID",
            "00000000-0000000000000000",
            "0123456789abcdef0123456789abcdef01234567",
            "P12-123",
            "P12-XXXXXXXXXX",
            "user@example.com",
        ]
        for input in invalidInputs {
            do {
                _ = try await client.importByOrder(providerOrigin: origin, orderNo: input)
                XCTFail("Expected invalidOrderNumber for \(input)")
            } catch let error as CertSyncError {
                XCTAssertEqual(error, .invalidOrderNumber)
            }
            XCTAssertNil(transport.lastRequest, "Must block \(input) before sending network request")
        }
    }

    func testFlowBOrderImportDecodesStructuredErrors() async throws {
        let transport = MockCertSyncTransport()
        let client = CertSyncProviderClient(transport: transport)
        let origin = URL(string: "https://provider.example")!

        let cases: [(Int, String, Int?, String)] = [
            (400, "ORDER_INVALID", nil, "Invalid order"),
            (404, "ORDER_NOT_FOUND", nil, "Not found"),
            (409, "ORDER_NOT_READY", nil, "Processing"),
            (429, "RATE_LIMITED", 60, "Too many requests"),
        ]

        for (status, code, retryAfter, message) in cases {
            var errorDict: [String: Any] = ["code": code, "message": message]
            if let retryAfter { errorDict["retryAfterSeconds"] = retryAfter }
            transport.nextStatusCode = status
            transport.nextBody = try JSONSerialization.data(withJSONObject: ["ok": false, "error": errorDict])
            do {
                _ = try await client.importByOrder(providerOrigin: origin, orderNo: "P12-9F4K2M8X7Q")
                XCTFail("Expected apiError for \(code)")
            } catch let error as CertSyncError {
                XCTAssertEqual(
                    error,
                    .apiError(
                        statusCode: status,
                        detail: CertSyncErrorDetail(code: code, retryAfterSeconds: retryAfter, message: message)
                    )
                )
            }
        }
    }
}
