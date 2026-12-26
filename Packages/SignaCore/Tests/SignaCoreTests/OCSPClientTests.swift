import Foundation
import XCTest
@testable import SignaCore

private struct MockOCSPTransport: OCSPHTTPTransport {
    let result: Result<Data, Error>
    func sendOCSPRequest(_ body: Data, to url: URL) async throws -> Data {
        try result.get()
    }
}

final class OCSPClientTests: XCTestCase {
    private func generalizedTime(_ value: String) -> Data {
        DERParser.encodeTLV(tag: 0x18, content: Data(value.utf8))
    }

    private func certID(
        _ cert: X509CertificateInfo, issuer: X509CertificateInfo? = nil,
        algorithm: String = OCSPClient.sha1OID, name: Data? = nil, key: Data? = nil, serial: Data? = nil
    ) -> Data {
        let issuer = issuer ?? cert
        return DERParser.encodeSequence([
            DERParser.encodeSequence([DERParser.encodeOID(algorithm), DERParser.encodeNull()]),
            DERParser.encodeOctetString(name ?? issuer.subjectNameSHA1),
            DERParser.encodeOctetString(key ?? issuer.subjectPublicKeySHA1),
            DERParser.encodeInteger(serial ?? cert.serialNumber),
        ])
    }

    private func single(
        _ id: Data, status: Data = Data([0x80, 0]), thisUpdate: String = "20250101000000Z",
        nextUpdate: String? = nil, extra: [Data] = []
    ) -> Data {
        var fields = [id, status, generalizedTime(thisUpdate)]
        if let nextUpdate {
            fields.append(DERParser.encodeExplicitContext(tagNumber: 0, content: generalizedTime(nextUpdate)))
        }
        return DERParser.encodeSequence(fields + extra)
    }

    // These fixtures exercise DER decoding and request binding, not signature trust.
    private func response(
        _ singles: [Data], type: String = OCSPClient.basicOCSPResponseOID,
        version: Bool = false, includeSignature: Bool = true
    ) -> Data {
        let versionField = DERParser.encodeExplicitContext(tagNumber: 0, content: DERParser.encodeInteger(Data([0])))
        let responseData = DERParser.encodeSequence((version ? [versionField] : []) + [
            DERParser.encodeExplicitContext(tagNumber: 2, content: DERParser.encodeOctetString(Data(repeating: 1, count: 20))),
            generalizedTime("20250101000000Z"),
            DERParser.encodeSequence(singles),
        ])
        let signature = [
            DERParser.encodeSequence([DERParser.encodeOID("1.2.840.113549.1.1.11"), DERParser.encodeNull()]),
            DERParser.encodeTLV(tag: 0x03, content: Data([0x00, 0x01])),
        ]
        let basicResponse = DERParser.encodeSequence([responseData] + (includeSignature ? signature : []))
        return envelope(type: type, basic: basicResponse)
    }

    private func envelope(type: String = OCSPClient.basicOCSPResponseOID, basic: Data) -> Data {
        let bytes = DERParser.encodeSequence([DERParser.encodeOID(type), DERParser.encodeOctetString(basic)])
        return DERParser.encodeSequence([
            DERParser.encodeTLV(tag: 0x0A, content: Data([0])),
            DERParser.encodeExplicitContext(tagNumber: 0, content: bytes),
        ])
    }
    func testBuildsValidDERRequestAndParsesActiveRevokedUnknown() async throws {
        let cert = try X509CertificateParser.parse(der: TestFixtures.makeSyntheticCertDER(serial: [0x11, 0x22]))
        let reqDER = OCSPClient.buildRequestDER(cert: cert, issuer: cert)
        let root = try DERParser.parseRoot(reqDER)
        XCTAssertEqual(root.tag, 0x30)

        let id = certID(cert)
        let goodResp = response([single(id)])
        let active = await OCSPClient.checkStatus(cert: cert, issuer: cert, transport: MockOCSPTransport(result: .success(goodResp)))
        XCTAssertEqual(active, .active)

        let revokedTLV = DERParser.encodeTLV(
            tag: 0xA1,
            content: generalizedTime("20240101000000Z")
                + DERParser.encodeExplicitContext(tagNumber: 0, content: DERParser.encodeTLV(tag: 0x0A, content: Data([0x01])))
        )
        let revokedResp = response([single(id, status: revokedTLV)])
        let revoked = await OCSPClient.checkStatus(cert: cert, issuer: cert, transport: MockOCSPTransport(result: .success(revokedResp)))
        guard case .revoked(let date, let reason) = revoked else {
            return XCTFail("Expected revoked status")
        }
        XCTAssertEqual(date, Date(timeIntervalSince1970: 1_704_067_200))
        XCTAssertEqual(reason, "keyCompromise")

        let unknownResp = response([single(id, status: Data([0x82, 0]))])
        let unknown = await OCSPClient.checkStatus(cert: cert, issuer: cert, transport: MockOCSPTransport(result: .success(unknownResp)))
        if case .unknown = unknown {} else { XCTFail("Expected unknown") }

        let offline = await OCSPClient.checkStatus(cert: cert, issuer: cert, transport: MockOCSPTransport(result: .failure(URLError(.notConnectedToInternet))))
        if case .offline = offline {} else { XCTFail("Expected offline status, got \(offline)") }
    }

    func testResponderErrorsRemainDistinctFromCertificateStatuses() async throws {
        let cert = try X509CertificateParser.parse(der: TestFixtures.makeSyntheticCertDER())
        // malformedRequest, internalError, tryLater, sigRequired and unauthorized.
        for code: UInt8 in [1, 2, 3, 5, 6] {
            let bytes = DERParser.encodeSequence([DERParser.encodeTLV(tag: 0x0A, content: Data([code]))])
            XCTAssertThrowsError(try OCSPClient.parseResponseDER(bytes)) {
                XCTAssertEqual($0 as? OCSPError, .responseStatusNotSuccessful(Int(code)))
            }
            let result = await OCSPClient.checkStatus(cert: cert, issuer: cert, transport: MockOCSPTransport(result: .success(bytes)))
            guard case .unknown = result else { return XCTFail("Responder error \(code) became \(result)") }
        }
    }

    func testMissingUnsupportedAndTruncatedResponseBodiesAreRejected() {
        let successOnly = DERParser.encodeSequence([Data([0x0A, 1, 0])])
        XCTAssertThrowsError(try OCSPClient.parseResponseDER(successOnly)) {
            XCTAssertEqual($0 as? OCSPError, .missingBasicResponse)
        }
        XCTAssertThrowsError(try OCSPClient.parseResponseDER(response([], type: "1.2.3"))) {
            XCTAssertEqual($0 as? OCSPError, .unexpectedResponseType)
        }
        for bytes in [Data(), Data([0x30, 0]), response([]), envelope(basic: Data([0x30, 4, 0x30])),
                      response([]).dropLast(), response([]) + Data([0])] {
            XCTAssertThrowsError(try OCSPClient.parseResponseDER(bytes))
        }
    }

    func testBuildRequestUsesIssuerSubjectNameSHA1AndFindsIssuer() throws {
        let issuer = try X509CertificateParser.parse(der: TestFixtures.makeSyntheticCertDER(serial: [0x01], commonName: "Apple WWDR G3", teamID: nil, issuerCN: "Apple Root CA"))
        let leaf = try X509CertificateParser.parse(der: TestFixtures.makeSyntheticCertDER(serial: [0x22], commonName: "Leaf Dev", teamID: "TEAM1", issuerCN: "Apple WWDR G3"))

        // Verify distinct hashes on leaf vs issuer
        XCTAssertNotEqual(issuer.subjectNameSHA1, issuer.issuerNameSHA1)
        let found = OCSPClient.findIssuer(for: leaf, in: [leaf, issuer])
        XCTAssertEqual(found?.sha256Fingerprint, issuer.sha256Fingerprint)

        let reqDER = OCSPClient.buildRequestDER(cert: leaf, issuer: issuer)
        let root = try DERParser.parseRoot(reqDER)
        let tbs = try root.children()[0]
        let reqList = try tbs.children()[0]
        let single = try reqList.children()[0]
        let certID = try single.children()[0]
        let certIDFields = try certID.children()
        XCTAssertEqual(certIDFields[1].value, issuer.subjectNameSHA1, "RFC 6960 issuerNameHash must hash issuer subject DN")
        XCTAssertEqual(certIDFields[2].value, issuer.subjectPublicKeySHA1)
    }
}
