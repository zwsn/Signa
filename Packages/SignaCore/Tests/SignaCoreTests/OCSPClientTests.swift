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
    private func buildOCSPResponse(certStatusTLV: Data) -> Data {
        let singleResponse = DERParser.encodeSequence([
            DERParser.encodeSequence([]), // certID placeholder
            certStatusTLV,
            DERParser.encodeTLV(tag: 0x18, content: Data("20261222100000Z".utf8)), // thisUpdate
        ])
        let tbsResponseData = DERParser.encodeSequence([
            DERParser.encodeExplicitContext(tagNumber: 1, content: DERParser.encodeSequence([])), // responderID
            DERParser.encodeTLV(tag: 0x18, content: Data("20261222100000Z".utf8)), // producedAt
            DERParser.encodeSequence([singleResponse]),
        ])
        let basicResponse = DERParser.encodeSequence([
            tbsResponseData,
            DERParser.encodeSequence([DERParser.encodeOID("1.2.840.113549.1.1.11"), DERParser.encodeNull()]),
            DERParser.encodeTLV(tag: 0x03, content: Data([0x00, 0x01])),
        ])
        let responseBytes = DERParser.encodeSequence([
            DERParser.encodeOID(OCSPClient.basicOCSPResponseOID),
            DERParser.encodeOctetString(basicResponse),
        ])
        return DERParser.encodeSequence([
            DERParser.encodeTLV(tag: 0x0A, content: Data([0x00])), // successful
            DERParser.encodeExplicitContext(tagNumber: 0, content: responseBytes),
        ])
    }

    func testBuildsValidDERRequestAndParsesActiveRevokedUnknown() async throws {
        let cert = try X509CertificateParser.parse(der: TestFixtures.makeSyntheticCertDER(serial: [0x11, 0x22]))
        let reqDER = OCSPClient.buildRequestDER(cert: cert, issuer: cert)
        let root = try DERParser.parseRoot(reqDER)
        XCTAssertEqual(root.tag, 0x30)

        let goodResp = buildOCSPResponse(certStatusTLV: Data([0x80, 0x00]))
        let active = await OCSPClient.checkStatus(cert: cert, issuer: cert, transport: MockOCSPTransport(result: .success(goodResp)))
        XCTAssertEqual(active, .active)

        let revokedTLV = DERParser.encodeTLV(
            tag: 0xA1,
            content: DERParser.encodeTLV(tag: 0x18, content: Data("20261201000000Z".utf8))
                + DERParser.encodeExplicitContext(tagNumber: 0, content: DERParser.encodeTLV(tag: 0x0A, content: Data([0x01])))
        )
        let revokedResp = buildOCSPResponse(certStatusTLV: revokedTLV)
        let revoked = await OCSPClient.checkStatus(cert: cert, issuer: cert, transport: MockOCSPTransport(result: .success(revokedResp)))
        guard case .revoked(let date, let reason) = revoked else {
            return XCTFail("Expected revoked status")
        }
        XCTAssertNotNil(date)
        XCTAssertEqual(reason, "keyCompromise")

        let unknownResp = buildOCSPResponse(certStatusTLV: Data([0x82, 0x00]))
        let unknown = await OCSPClient.checkStatus(cert: cert, issuer: cert, transport: MockOCSPTransport(result: .success(unknownResp)))
        if case .unknown = unknown {} else { XCTFail("Expected unknown") }

        let offline = await OCSPClient.checkStatus(cert: cert, issuer: cert, transport: MockOCSPTransport(result: .failure(URLError(.notConnectedToInternet))))
        if case .offline = offline {} else { XCTFail("Expected offline status, got \(offline)") }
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
