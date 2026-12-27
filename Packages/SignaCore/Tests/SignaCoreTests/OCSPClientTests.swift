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

    func testOnlyTheRequestedCertIDCanSupplyAStatusRegardlessOfPosition() async throws {
        let issuer = try X509CertificateParser.parse(der: TestFixtures.makeSyntheticCertDER(
            serial: [1], commonName: "Test issuer", teamID: nil, keyBytes: [4, 1, 3]
        ))
        let leaf = try X509CertificateParser.parse(der: TestFixtures.makeSyntheticCertDER(
            serial: [0, 0x81], commonName: "Test leaf", issuerCN: "Test issuer", ocspURL: "https://ocsp.example/"
        ))
        func check(_ rows: [Data]) async -> OCSPStatus {
            await OCSPClient.checkStatus(
                cert: leaf, issuer: issuer, transport: MockOCSPTransport(result: .success(response(rows)))
            )
        }
        let correct = certID(leaf, issuer: issuer)
        let other = certID(leaf, issuer: issuer, serial: Data([3]))
        for wrong in [
            other, certID(leaf, issuer: issuer, name: leaf.subjectNameSHA1),
            certID(leaf, issuer: issuer, key: leaf.subjectPublicKeySHA1),
            certID(leaf, issuer: issuer, algorithm: "1.2.3"),
        ] {
            let result = await check([single(wrong)])
            guard case .unknown = result else { return XCTFail("Mismatched CertID yielded \(result)") }
        }
        let revoked = DERParser.encodeTLV(tag: 0xA1, content: generalizedTime("20240101000000Z"))
        let matchLast = await check([single(other), single(correct, status: revoked)])
        XCTAssertEqual(matchLast, .revoked(date: Date(timeIntervalSince1970: 1_704_067_200), reason: nil))
        let matchFirst = await check([single(correct), single(other, status: revoked)])
        XCTAssertEqual(matchFirst, .active)
        let ambiguous = await check([single(correct), single(correct, status: revoked)])
        guard case .unknown = ambiguous else { return XCTFail("Conflicting responses must not be accepted") }
    }

    func testInvalidUpdateWindowsNeverProduceAnActiveStatus() async throws {
        let cert = try X509CertificateParser.parse(der: TestFixtures.makeSyntheticCertDER())
        let id = certID(cert)
        for row in [
            single(id, nextUpdate: "20250102000000Z"),
            single(id, thisUpdate: "20990101000000Z"),
            single(id, thisUpdate: "20250230000000Z"),
            single(id, nextUpdate: "not a date"),
            single(id, extra: [DERParser.encodeExplicitContext(tagNumber: 0, content: DERParser.encodeNull())]),
        ] {
            let data = response([row])
            XCTAssertThrowsError(try OCSPClient.parseResponseDER(data))
            let result = await OCSPClient.checkStatus(cert: cert, issuer: cert, transport: MockOCSPTransport(result: .success(data)))
            guard case .unknown = result else { return XCTFail("Unreliable update interval yielded \(result)") }
        }
    }

    func testBoundSerialAcceptsUnsignedOrRedundantPaddingOnlyForTheSameNumber() throws {
        let cert = try X509CertificateParser.parse(der: TestFixtures.makeSyntheticCertDER(
            serial: [0, 0x81], ocspURL: "https://ocsp.example/"
        ))
        for bytes in [Data([0x81]), Data([0, 0, 0x81])] {
            let data = response([single(certID(cert, serial: bytes))])
            XCTAssertEqual(try OCSPClient.parseResponseDER(data, now: Date(), matching: (cert, cert)), .active)
            XCTAssertThrowsError(try OCSPClient.parseResponseDER(data))
        }
        for bytes in [Data(), Data([0, 0, 0x82])] {
            let data = response([single(certID(cert, serial: bytes))])
            XCTAssertThrowsError(try OCSPClient.parseResponseDER(data, now: Date(), matching: (cert, cert)))
        }
    }

    func testCancelledTransportReturnsNoStatus() async throws {
        let cert = try X509CertificateParser.parse(der: TestFixtures.makeSyntheticCertDER(ocspURL: "https://ocsp.example/"))
        for error: Error in [CancellationError(), URLError(.cancelled)] {
            let result = await OCSPClient.checkStatusIfNotCancelled(
                cert: cert, issuer: cert, transport: MockOCSPTransport(result: .failure(error))
            )
            XCTAssertNil(result)
        }
    }

    func testClockSkewLimits() throws {
        let cert = try X509CertificateParser.parse(der: TestFixtures.makeSyntheticCertDER())
        let id = certID(cert)
        let start = Date(timeIntervalSince1970: 1_735_689_600)
        let revoked = DERParser.encodeTLV(tag: 0xA1, content: generalizedTime("20250101000500Z"))
        let cases: [(Data, Date, TimeInterval, OCSPStatus)] = [
            (single(id, thisUpdate: "20241231230000Z"), start.addingTimeInterval(-300), -1, .active),
            (single(id, thisUpdate: "20250101000500Z"), start, -1, .active),
            (single(id, nextUpdate: "20250101000000Z"), start.addingTimeInterval(300), 1, .active),
            (single(id, status: revoked), start, -1, .revoked(date: start.addingTimeInterval(300), reason: nil)),
        ]
        for (row, now, direction, expected) in cases {
            let data = response([row])
            XCTAssertThrowsError(try OCSPClient.parseResponseDER(data, now: now))
            XCTAssertEqual(try OCSPClient.parseResponseDER(data, now: now, clockSkewLeeway: 300), expected)
            XCTAssertThrowsError(try OCSPClient.parseResponseDER(
                data, now: now.addingTimeInterval(direction), clockSkewLeeway: 300
            ))
        }
    }

    func testFreshnessBoundsAreInclusiveAndNextUpdateIsOptional() throws {
        let cert = try X509CertificateParser.parse(der: TestFixtures.makeSyntheticCertDER())
        let id = certID(cert)
        let start = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01 00:00:00 UTC
        let bounded = response([single(id, nextUpdate: "20250101000100Z")], version: true)
        for seconds in [0.0, 30, 60] {
            XCTAssertEqual(try OCSPClient.parseResponseDER(bounded, now: start.addingTimeInterval(seconds)), .active)
        }
        XCTAssertThrowsError(try OCSPClient.parseResponseDER(bounded, now: start.addingTimeInterval(61)))
        let future = response([single(id, thisUpdate: "20250101000001Z")])
        XCTAssertThrowsError(try OCSPClient.parseResponseDER(future, now: start))
        XCTAssertEqual(try OCSPClient.parseResponseDER(response([single(id)]), now: start), .active)
        XCTAssertThrowsError(try OCSPClient.parseResponseDER(response([single(id), single(id)]), now: start))
    }

    func testRevocationReasonsAreDecodedWithoutLosingTheTime() throws {
        let cert = try X509CertificateParser.parse(der: TestFixtures.makeSyntheticCertDER())
        let reasons: [UInt8: String] = [
            0: "unspecified", 1: "keyCompromise", 2: "cACompromise", 3: "affiliationChanged",
            4: "superseded", 5: "cessationOfOperation", 6: "certificateHold", 8: "removeFromCRL",
            9: "privilegeWithdrawn", 10: "aACompromise",
        ]
        for (code, name) in reasons {
            let reason = DERParser.encodeExplicitContext(tagNumber: 0, content: Data([0x0A, 1, code]))
            let revoked = DERParser.encodeTLV(tag: 0xA1, content: generalizedTime("20240101000000Z") + reason)
            let result = try OCSPClient.parseResponseDER(response([single(certID(cert), status: revoked)]))
            XCTAssertEqual(result, .revoked(date: Date(timeIntervalSince1970: 1_704_067_200), reason: name))
        }
    }

    func testMalformedSingleResponsesAreNotTreatedAsGoodOrRevoked() throws {
        let cert = try X509CertificateParser.parse(der: TestFixtures.makeSyntheticCertDER())
        let id = certID(cert)
        let badReason = DERParser.encodeExplicitContext(tagNumber: 0, content: DERParser.encodeNull())
        let rows = [
            single(DERParser.encodeSequence([])),
            single(certID(cert, serial: Data([0, 1]))),
            single(certID(cert, key: Data([0]))),
            DERParser.encodeSequence([id, Data([0x80, 0])]),
            single(id, status: Data([0x80, 1, 0])),
            single(id, status: Data([0x82, 1, 0])),
            single(id, status: Data([0xA1, 0])),
            single(id, status: DERParser.encodeTLV(tag: 0xA1, content: generalizedTime("20240101000000Z") + badReason)),
            single(id, extra: [DERParser.encodeNull()]),
        ]
        for row in rows { XCTAssertThrowsError(try OCSPClient.parseResponseDER(response([row]))) }
        XCTAssertThrowsError(try OCSPClient.parseResponseDER(response([single(id)], includeSignature: false)))
        let invalidStatus = DERParser.encodeSequence([Data([0x0A, 2, 0, 0])])
        XCTAssertThrowsError(try OCSPClient.parseResponseDER(invalidStatus)) {
            XCTAssertEqual($0 as? OCSPError, .invalidResponse)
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
