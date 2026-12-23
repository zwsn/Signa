import Foundation

public enum OCSPError: LocalizedError, Equatable {
    case invalidResponse
    case responseStatusNotSuccessful(Int)
    case missingBasicResponse
    case unexpectedResponseType

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            "OCSP responder returned an invalid DER response."
        case .responseStatusNotSuccessful(let status):
            "OCSP responder returned status code \(status)."
        case .missingBasicResponse:
            "OCSP response did not contain a BasicOCSPResponse."
        case .unexpectedResponseType:
            "OCSP response type is not supported."
        }
    }
}

public protocol OCSPHTTPTransport: Sendable {
    func sendOCSPRequest(_ body: Data, to url: URL) async throws -> Data
}

public struct URLSessionOCSPTransport: OCSPHTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func sendOCSPRequest(_ body: Data, to url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/ocsp-request", forHTTPHeaderField: "Content-Type")
        request.setValue("application/ocsp-response", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 12

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw OCSPError.invalidResponse
        }
        return data
    }
}

public enum OCSPClient {
    public static let sha1OID = "1.3.14.3.2.26"
    public static let basicOCSPResponseOID = "1.3.6.1.5.5.7.48.1.1"

    /// Builds an RFC 6960 DER `OCSPRequest` using SHA-1 hashes of issuer DN and issuer SPKI key bits.
    public static func buildRequestDER(
        serialNumber: Data,
        issuerNameSHA1: Data,
        issuerKeySHA1: Data
    ) -> Data {
        let algId = DERParser.encodeSequence([
            DERParser.encodeOID(sha1OID),
            DERParser.encodeNull(),
        ])
        let certID = DERParser.encodeSequence([
            algId,
            DERParser.encodeOctetString(issuerNameSHA1),
            DERParser.encodeOctetString(issuerKeySHA1),
            DERParser.encodeInteger(serialNumber),
        ])
        let singleRequest = DERParser.encodeSequence([certID])
        let requestList = DERParser.encodeSequence([singleRequest])
        let tbsRequest = DERParser.encodeSequence([requestList])
        return DERParser.encodeSequence([tbsRequest])
    }

    public static func buildRequestDER(
        cert: X509CertificateInfo,
        issuer: X509CertificateInfo
    ) -> Data {
        buildRequestDER(
            serialNumber: cert.serialNumber,
            issuerNameSHA1: issuer.subjectNameSHA1,
            issuerKeySHA1: issuer.subjectPublicKeySHA1
        )
    }

    public static func findIssuer(
        for cert: X509CertificateInfo,
        in candidates: [X509CertificateInfo]
    ) -> X509CertificateInfo? {
        candidates.first { $0.subjectNameSHA1 == cert.issuerNameSHA1 }
    }

    /// Parses an RFC 6960 DER `OCSPResponse` into an `OCSPStatus`.
    public static func parseResponseDER(_ data: Data) throws -> OCSPStatus {
        let root = try DERParser.parseRoot(data)
        guard root.tag == 0x30 else { throw OCSPError.invalidResponse }
        let top = try root.children()
        guard let statusNode = top.first, statusNode.tag == 0x0A, let statusByte = statusNode.value.first else {
            throw OCSPError.invalidResponse
        }
        guard statusByte == 0 else {
            throw OCSPError.responseStatusNotSuccessful(Int(statusByte))
        }
        guard top.count >= 2, top[1].tag == 0xA0, let responseBytes = try top[1].children().first, responseBytes.tag == 0x30 else {
            throw OCSPError.missingBasicResponse
        }
        let rbFields = try responseBytes.children()
        guard rbFields.count >= 2 else { throw OCSPError.missingBasicResponse }
        let responseTypeOID = try rbFields[0].decodeOID()
        guard responseTypeOID == basicOCSPResponseOID else {
            throw OCSPError.unexpectedResponseType
        }
        guard rbFields[1].tag == 0x04 else { throw OCSPError.invalidResponse }

        let basicResp = try DERParser.parseRoot(rbFields[1].value)
        guard basicResp.tag == 0x30, let tbsRespData = try basicResp.children().first, tbsRespData.tag == 0x30 else {
            throw OCSPError.invalidResponse
        }
        let rdFields = try tbsRespData.children()
        var idx = 0
        // Optional [0] EXPLICIT version
        if idx < rdFields.count && rdFields[idx].tag == 0xA0 {
            idx += 1
        }
        // responderID, producedAt, responses (SEQUENCE OF SingleResponse)
        guard rdFields.count >= idx + 3, rdFields[idx + 2].tag == 0x30 else {
            throw OCSPError.invalidResponse
        }
        guard let singleResponse = try rdFields[idx + 2].children().first, singleResponse.tag == 0x30 else {
            throw OCSPError.invalidResponse
        }
        let srFields = try singleResponse.children()
        // SingleResponse ::= SEQUENCE { certID, certStatus, thisUpdate, ... }
        guard srFields.count >= 2 else { throw OCSPError.invalidResponse }
        let certStatusNode = srFields[1]

        switch certStatusNode.tag {
        case 0x80: // [0] IMPLICIT good NULL
            return .active
        case 0xA1: // [1] IMPLICIT RevokedInfo SEQUENCE
            let revokedFields = try certStatusNode.children()
            let revocationTime = revokedFields.first?.decodeASN1Date()
            var reason: String?
            if revokedFields.count >= 2,
               revokedFields[1].tag == 0xA0,
               let enumNode = try revokedFields[1].children().first,
               enumNode.tag == 0x0A,
               let code = enumNode.value.first {
                reason = revocationReasonName(code)
            }
            return .revoked(date: revocationTime, reason: reason)
        case 0x82: // [2] IMPLICIT unknown NULL
            return .unknown(reason: "OCSP responder reported status unknown.")
        default:
            throw OCSPError.invalidResponse
        }
    }

    public static func checkStatus(
        cert: X509CertificateInfo,
        issuer: X509CertificateInfo,
        responderURL: URL? = nil,
        transport: OCSPHTTPTransport = URLSessionOCSPTransport()
    ) async -> OCSPStatus {
        guard let url = responderURL ?? cert.ocspResponderURLs.first else {
            return .unknown(reason: "No OCSP responder URL present in certificate.")
        }
        let requestDER = buildRequestDER(cert: cert, issuer: issuer)
        do {
            let responseDER = try await transport.sendOCSPRequest(requestDER, to: url)
            return try parseResponseDER(responseDER)
        } catch let urlError as URLError {
            switch urlError.code {
            case .notConnectedToInternet,
                 .timedOut,
                 .cannotFindHost,
                 .cannotConnectToHost,
                 .networkConnectionLost,
                 .dnsLookupFailed,
                 .internationalRoamingOff,
                 .dataNotAllowed:
                return .offline(reason: urlError.localizedDescription)
            default:
                return .unknown(reason: urlError.localizedDescription)
            }
        } catch {
            return .unknown(reason: error.localizedDescription)
        }
    }

    private static func revocationReasonName(_ code: UInt8) -> String {
        switch code {
        case 0: "unspecified"
        case 1: "keyCompromise"
        case 2: "cACompromise"
        case 3: "affiliationChanged"
        case 4: "superseded"
        case 5: "cessationOfOperation"
        case 6: "certificateHold"
        default: "reason(\(code))"
        }
    }
}
