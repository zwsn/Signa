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

    /// Decode one unambiguous RFC 6960 response. Parsing alone does not authenticate the responder.
    public static func parseResponseDER(_ data: Data) throws -> OCSPStatus {
        try parseResponseDER(data, now: Date())
    }

    static func parseResponseDER(
        _ data: Data, now: Date,
        matching request: (cert: X509CertificateInfo, issuer: X509CertificateInfo)? = nil,
        clockSkewLeeway: TimeInterval = 0
    ) throws -> OCSPStatus {
        let root = try DERParser.parseRoot(data)
        guard root.tag == 0x30 else { throw OCSPError.invalidResponse }
        let top = try root.children()
        guard let status = top.first, status.tag == 0x0A, status.value.count == 1,
              let code = status.value.first else { throw OCSPError.invalidResponse }
        guard code == 0 else { throw OCSPError.responseStatusNotSuccessful(Int(code)) }
        guard top.count == 2, top[1].tag == 0xA0 else { throw OCSPError.missingBasicResponse }
        let bytes = try explicitValue(top[1], tag: 0x30).children()
        guard bytes.count == 2, bytes[1].tag == 0x04 else { throw OCSPError.invalidResponse }
        guard try bytes[0].decodeOID() == basicOCSPResponseOID else { throw OCSPError.unexpectedResponseType }

        let basic = try DERParser.parseRoot(bytes[1].value)
        guard basic.tag == 0x30 else { throw OCSPError.invalidResponse }
        let fields = try basic.children()
        guard fields.count == 3 || (fields.count == 4 && fields[3].tag == 0xA0),
              fields[0].tag == 0x30, fields[1].tag == 0x30,
              fields[2].tag == 0x03, fields[2].value.count > 1, fields[2].value.first == 0 else {
            throw OCSPError.invalidResponse
        }
        let signatureAlgorithm = try fields[1].children()
        guard (1...2).contains(signatureAlgorithm.count) else { throw OCSPError.invalidResponse }
        _ = try signatureAlgorithm[0].decodeOID()
        if fields.count == 4 { _ = try explicitValue(fields[3], tag: 0x30) }
        let response = try fields[0].children()
        let start: Int
        if response.first?.tag == 0xA0 {
            guard try explicitValue(response[0], tag: 0x02).value == Data([0]) else { throw OCSPError.invalidResponse }
            start = 1
        } else {
            start = 0
        }
        guard response.count == start + 3 || (response.count == start + 4 && response[start + 3].tag == 0xA1),
              response[start].tag == 0xA1 || response[start].tag == 0xA2,
              response[start + 2].tag == 0x30 else { throw OCSPError.invalidResponse }
        if response[start].tag == 0xA2 {
            guard try explicitValue(response[start], tag: 0x04).value.count == 20 else { throw OCSPError.invalidResponse }
        } else {
            _ = try explicitValue(response[start], tag: 0x30)
        }
        guard try date(response[start + 1]) <= now.addingTimeInterval(clockSkewLeeway) else { throw OCSPError.invalidResponse }
        if response.count == start + 4 { _ = try explicitValue(response[start + 3], tag: 0x30) }

        // A responder may include other certificates. Never return the first row blindly,
        // or let a second matching row override the first one.
        var match: [DERNode]?
        let singles = try response[start + 2].children()
        guard request != nil || singles.count == 1 else { throw OCSPError.invalidResponse }
        for single in singles {
            guard single.tag == 0x30 else { throw OCSPError.invalidResponse }
            let row = try single.children()
            guard (3...5).contains(row.count), row[0].tag == 0x30 else { throw OCSPError.invalidResponse }
            guard try matches(row[0], request: request) else { continue }
            guard match == nil else { throw OCSPError.invalidResponse }
            match = row
        }
        guard let match else { throw OCSPError.invalidResponse }
        return try parseStatus(match, now: now, clockSkewLeeway: clockSkewLeeway)
    }

    private static func matches(
        _ node: DERNode, request: (cert: X509CertificateInfo, issuer: X509CertificateInfo)?
    ) throws -> Bool {
        let id = try node.children()
        guard id.count == 4, id[0].tag == 0x30, id[1].tag == 0x04, id[2].tag == 0x04,
              id[3].tag == 0x02, !id[3].value.isEmpty else {
            throw OCSPError.invalidResponse
        }
        let serial = id[3].value
        // Only a known request lets us disambiguate a missing or redundant sign byte.
        if request == nil {
            guard let first = serial.first, first < 0x80 else { throw OCSPError.invalidResponse }
            if first == 0, let second = serial.dropFirst().first, second < 0x80 {
                throw OCSPError.invalidResponse
            }
        }
        let algorithm = try id[0].children()
        guard algorithm.count == 1 || (algorithm.count == 2 && algorithm[1].raw == DERParser.encodeNull()) else {
            throw OCSPError.invalidResponse
        }
        guard try algorithm[0].decodeOID() == sha1OID else { return false }
        guard id[1].value.count == 20, id[2].value.count == 20 else { throw OCSPError.invalidResponse }
        guard let request else { return true }
        return id[1].value == request.issuer.subjectNameSHA1
            && id[2].value == request.issuer.subjectPublicKeySHA1
            && (serial == request.cert.serialNumber
                || serial.drop(while: { $0 == 0 }) == request.cert.serialNumber.drop(while: { $0 == 0 }))
    }

    private static func explicitValue(_ wrapper: DERNode, tag: UInt8) throws -> DERNode {
        let children = try wrapper.children()
        guard children.count == 1, children[0].tag == tag else { throw OCSPError.invalidResponse }
        return children[0]
    }

    private static func date(_ node: DERNode) throws -> Date {
        guard node.tag == 0x18, node.value.count == 15, node.value.prefix(14).allSatisfy({ (48...57).contains($0) }),
              let date = node.decodeASN1Date() else { throw OCSPError.invalidResponse }
        return date
    }

    private static func parseStatus(_ row: [DERNode], now: Date, clockSkewLeeway: TimeInterval = 0) throws -> OCSPStatus {
        // RFC 6960 §4.2.2.1: nextUpdate is optional; when present it bounds freshness.
        guard try date(row[2]) <= now.addingTimeInterval(clockSkewLeeway) else { throw OCSPError.invalidResponse }
        var index = 3
        if row.count > index, row[index].tag == 0xA0 {
            guard try date(explicitValue(row[index], tag: 0x18)) >= now.addingTimeInterval(-clockSkewLeeway) else { throw OCSPError.invalidResponse }
            index += 1
        }
        if row.count > index {
            guard row.count == index + 1, row[index].tag == 0xA1 else { throw OCSPError.invalidResponse }
            _ = try explicitValue(row[index], tag: 0x30)
        }

        let status = row[1]
        switch status.tag {
        case 0x80 where status.value.isEmpty:
            return .active
        case 0x82 where status.value.isEmpty:
            return .unknown(reason: "OCSP responder reported status unknown.")
        case 0xA1:
            let revoked = try status.children()
            guard (1...2).contains(revoked.count) else { throw OCSPError.invalidResponse }
            let time = try date(revoked[0])
            guard time <= now.addingTimeInterval(clockSkewLeeway) else { throw OCSPError.invalidResponse }
            var reason: String?
            if revoked.count == 2 {
                guard revoked[1].tag == 0xA0 else { throw OCSPError.invalidResponse }
                let value = try explicitValue(revoked[1], tag: 0x0A).value
                guard value.count == 1, let code = value.first else { throw OCSPError.invalidResponse }
                reason = revocationReasonName(code)
            }
            return .revoked(date: time, reason: reason)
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
        await checkStatusIfNotCancelled(cert: cert, issuer: issuer, responderURL: responderURL, transport: transport)
            ?? .unknown(reason: "OCSP request cancelled.")
    }

    /// Cancellation is not a certificate status; callers should retain their last observation.
    public static func checkStatusIfNotCancelled(
        cert: X509CertificateInfo,
        issuer: X509CertificateInfo,
        responderURL: URL? = nil,
        transport: OCSPHTTPTransport = URLSessionOCSPTransport()
    ) async -> OCSPStatus? {
        guard !Task.isCancelled else { return nil }
        guard let url = responderURL ?? cert.ocspResponderURLs.first else {
            return .unknown(reason: "No OCSP responder URL present in certificate.")
        }
        let requestDER = buildRequestDER(cert: cert, issuer: issuer)
        do {
            let responseDER = try await transport.sendOCSPRequest(requestDER, to: url)
            try Task.checkCancellation()
            let status = try parseResponseDER(responseDER, now: Date(), matching: (cert, issuer), clockSkewLeeway: 300)
            return Task.isCancelled ? nil : status
        } catch is CancellationError {
            return nil
        } catch let urlError as URLError {
            guard !Task.isCancelled, urlError.code != .cancelled else { return nil }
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
            return Task.isCancelled ? nil : .unknown(reason: error.localizedDescription)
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
        case 8: "removeFromCRL"
        case 9: "privilegeWithdrawn"
        case 10: "aACompromise"
        default: "reason(\(code))"
        }
    }
}
