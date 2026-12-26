import CryptoKit
import Foundation

public enum DERError: LocalizedError, Equatable {
    case truncated
    case invalidLength
    case invalidTag
    case unsupportedIndefiniteLength
    case unexpectedTag(expected: UInt8, actual: UInt8)
    case invalidOID
    case invalidCMSContentType
    case missingSignedDataPayload
    case invalidCertificate(String)

    public var errorDescription: String? {
        switch self {
        case .truncated:
            "ASN.1 DER data is truncated."
        case .invalidLength:
            "ASN.1 DER length field is invalid."
        case .invalidTag:
            "ASN.1 DER tag is invalid or unsupported."
        case .unsupportedIndefiniteLength:
            "ASN.1 indefinite length encoding is not supported."
        case .unexpectedTag(let expected, let actual):
            String(format: "Unexpected ASN.1 tag 0x%02X (expected 0x%02X).", actual, expected)
        case .invalidOID:
            "Invalid ASN.1 OBJECT IDENTIFIER."
        case .invalidCMSContentType:
            "CMS envelope does not contain SignedData."
        case .missingSignedDataPayload:
            "CMS SignedData payload (eContent) is missing."
        case .invalidCertificate(let reason):
            "Invalid X.509 certificate: \(reason)"
        }
    }
}

public struct DERNode: Sendable, Equatable {
    public let tag: UInt8
    public let value: Data
    public let raw: Data

    public init(tag: UInt8, value: Data, raw: Data) {
        self.tag = tag
        self.value = value
        self.raw = raw
    }

    public var isConstructed: Bool {
        (tag & 0x20) != 0
    }

    public func children() throws -> [DERNode] {
        var nodes: [DERNode] = []
        var offset = value.startIndex
        while offset < value.endIndex {
            let (node, nextOffset) = try DERParser.parseNode(in: value, at: offset)
            nodes.append(node)
            offset = nextOffset
        }
        return nodes
    }

    public func decodeOID() throws -> String {
        guard tag == 0x06 else {
            throw DERError.unexpectedTag(expected: 0x06, actual: tag)
        }
        guard !value.isEmpty else {
            throw DERError.invalidOID
        }
        var arcs: [UInt64] = []
        var current: UInt64 = 0
        for byte in value {
            guard !(current == 0 && byte == 0x80), current <= (UInt64.max >> 7) else {
                throw DERError.invalidOID
            }
            current = (current << 7) | UInt64(byte & 0x7F)
            guard byte & 0x80 == 0 else { continue }
            if arcs.isEmpty {
                // The first two arcs share one base-128 subidentifier, not necessarily one byte.
                let first = min(current / 40, 2)
                arcs.append(first)
                arcs.append(current - first * 40)
            } else {
                arcs.append(current)
            }
            current = 0
        }
        guard current == 0 else { throw DERError.invalidOID }
        return arcs.map(String.init).joined(separator: ".")
    }

    public func decodeString() -> String? {
        String(data: value, encoding: .utf8)
            ?? String(data: value, encoding: .ascii)
            ?? String(data: value, encoding: .isoLatin1)
    }

    public func decodeASN1Date() -> Date? {
        guard let text = String(data: value, encoding: .ascii) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)

        if tag == 0x17 { // UTCTime
            if text.count == 13 && text.hasSuffix("Z") {
                formatter.dateFormat = "yyMMddHHmmss'Z'"
                formatter.twoDigitStartDate = Date(timeIntervalSince1970: 0) // 1970–2069
                return formatter.date(from: text)
            }
            return nil
        } else if tag == 0x18 { // GeneralizedTime
            if text.count == 15 && text.hasSuffix("Z") {
                formatter.dateFormat = "yyyyMMddHHmmss'Z'"
                return formatter.date(from: text)
            }
            return nil
        }
        return nil
    }
}

public enum DERParser {
    public static func parseRoot(_ data: Data) throws -> DERNode {
        let (node, next) = try parseNode(in: data, at: data.startIndex)
        guard next == data.endIndex else {
            throw DERError.invalidLength
        }
        return node
    }

    public static func parseNode(in data: Data, at start: Data.Index) throws -> (DERNode, Data.Index) {
        guard start >= data.startIndex, start < data.endIndex else {
            throw DERError.truncated
        }
        let tag = data[start]
        // DERNode represents single-octet tags. Never consume a high-tag number as the length.
        guard tag != 0, tag != 0x20, tag & 0x1F != 0x1F else { throw DERError.invalidTag }
        let lengthStart = data.index(after: start)
        guard lengthStart < data.endIndex else {
            throw DERError.truncated
        }

        let firstLen = data[lengthStart]
        let valueStart: Data.Index
        let contentLength: Int

        if (firstLen & 0x80) == 0 {
            contentLength = Int(firstLen)
            valueStart = data.index(after: lengthStart)
        } else {
            let numOctets = Int(firstLen & 0x7F)
            guard numOctets > 0 else {
                throw DERError.unsupportedIndefiniteLength
            }
            guard numOctets <= MemoryLayout<Int>.size else {
                throw DERError.invalidLength
            }
            guard let octetsEnd = data.index(lengthStart, offsetBy: 1 + numOctets, limitedBy: data.endIndex) else {
                throw DERError.truncated
            }
            var len = 0
            var cursor = data.index(after: lengthStart)
            guard data[cursor] != 0 else { throw DERError.invalidLength }
            while cursor < octetsEnd {
                let byte = Int(data[cursor])
                if len > (Int.max >> 8) {
                    throw DERError.invalidLength
                }
                len = (len << 8) | byte
                cursor = data.index(after: cursor)
            }
            guard len >= 0x80 else { throw DERError.invalidLength }
            contentLength = len
            valueStart = octetsEnd
        }

        guard contentLength <= data.endIndex - valueStart else { throw DERError.truncated }
        let valueEnd = valueStart + contentLength
        let value = data.subdata(in: valueStart..<valueEnd)
        let raw = data.subdata(in: start..<valueEnd)
        return (DERNode(tag: tag, value: value, raw: raw), valueEnd)
    }

    /// Minimal DER encoder helpers useful for OCSP requests and clean-room unit tests.
    public static func encodeLength(_ length: Int) -> Data {
        if length < 0x80 {
            return Data([UInt8(length)])
        }
        var temp = length
        var bytes: [UInt8] = []
        while temp > 0 {
            bytes.insert(UInt8(temp & 0xFF), at: 0)
            temp >>= 8
        }
        var out = Data([0x80 | UInt8(bytes.count)])
        out.append(contentsOf: bytes)
        return out
    }

    public static func encodeTLV(tag: UInt8, content: Data) -> Data {
        var out = Data([tag])
        out.append(encodeLength(content.count))
        out.append(content)
        return out
    }

    public static func encodeSequence(_ elements: [Data]) -> Data {
        var body = Data()
        for el in elements { body.append(el) }
        return encodeTLV(tag: 0x30, content: body)
    }

    public static func encodeOID(_ oid: String) -> Data {
        let fields = oid.split(separator: ".", omittingEmptySubsequences: false)
        var parts = fields.compactMap { UInt64($0) }
        guard parts.count == fields.count, parts.count >= 2, parts[0] <= 2,
              parts[0] == 2 || parts[1] < 40, parts[1] <= UInt64.max - parts[0] * 40 else {
            return encodeTLV(tag: 0x06, content: Data())
        }
        parts[1] += parts[0] * 40
        var bytes: [UInt8] = []
        for arc in parts.dropFirst() {
            if arc == 0 {
                bytes.append(0)
                continue
            }
            var val = arc
            var encoded: [UInt8] = [UInt8(val & 0x7F)]
            val >>= 7
            while val > 0 {
                encoded.insert(UInt8((val & 0x7F) | 0x80), at: 0)
                val >>= 7
            }
            bytes.append(contentsOf: encoded)
        }
        return encodeTLV(tag: 0x06, content: Data(bytes))
    }

    public static func encodeOctetString(_ data: Data) -> Data {
        encodeTLV(tag: 0x04, content: data)
    }

    public static func encodeInteger(_ bytes: Data) -> Data {
        encodeTLV(tag: 0x02, content: bytes)
    }

    public static func encodeNull() -> Data {
        Data([0x05, 0x00])
    }

    public static func encodeExplicitContext(tagNumber: UInt8, content: Data) -> Data {
        encodeTLV(tag: 0xA0 | (tagNumber & 0x1F), content: content)
    }
}

public enum CMSUnwrapper {
    public static let signedDataOID = "1.2.840.113549.1.7.2"

    /// Extracts the encapsulated payload bytes (e.g., XML plist in `.mobileprovision`) from a DER CMS `SignedData` envelope.
    public static func extractSignedDataPayload(from derData: Data) throws -> Data {
        let (root, _) = try DERParser.parseNode(in: derData, at: derData.startIndex)
        guard root.tag == 0x30 else {
            throw DERError.unexpectedTag(expected: 0x30, actual: root.tag)
        }
        let topChildren = try root.children()
        guard topChildren.count >= 2 else {
            throw DERError.invalidCMSContentType
        }
        let contentType = try topChildren[0].decodeOID()
        guard contentType == signedDataOID else {
            throw DERError.invalidCMSContentType
        }

        // [0] EXPLICIT SignedData
        let explicitSignedData = topChildren[1]
        guard explicitSignedData.tag == 0xA0 else {
            throw DERError.unexpectedTag(expected: 0xA0, actual: explicitSignedData.tag)
        }
        let signedDataNodes = try explicitSignedData.children()
        guard let signedDataSeq = signedDataNodes.first, signedDataSeq.tag == 0x30 else {
            throw DERError.missingSignedDataPayload
        }

        let sdFields = try signedDataSeq.children()
        // SignedData ::= SEQUENCE { version, digestAlgorithms, encapContentInfo, ... }
        guard sdFields.count >= 3, sdFields[2].tag == 0x30 else {
            throw DERError.missingSignedDataPayload
        }

        let encapFields = try sdFields[2].children()
        guard encapFields.count >= 2, encapFields[1].tag == 0xA0 else {
            throw DERError.missingSignedDataPayload
        }

        let eContentChildren = try encapFields[1].children()
        guard let octetNode = eContentChildren.first else {
            throw DERError.missingSignedDataPayload
        }

        return try extractOctetStringBytes(octetNode)
    }

    private static func extractOctetStringBytes(_ node: DERNode) throws -> Data {
        if node.tag == 0x04 {
            return node.value
        }
        if node.tag == 0x24 {
            // Constructed OCTET STRING: concatenate inner segments.
            var combined = Data()
            for child in try node.children() {
                combined.append(try extractOctetStringBytes(child))
            }
            return combined
        }
        throw DERError.unexpectedTag(expected: 0x04, actual: node.tag)
    }
}

public struct X509CertificateInfo: Sendable, Equatable {
    public let rawDER: Data
    public let serialNumber: Data
    public let commonName: String
    public let teamID: String?
    public let issuerRawDER: Data
    public let issuerNameSHA1: Data
    public let subjectRawDER: Data
    public let subjectNameSHA1: Data
    public let subjectPublicKeyBytes: Data
    public let subjectPublicKeySHA1: Data
    public let notBefore: Date?
    public let notAfter: Date?
    public let ocspResponderURLs: [URL]
    public let sha1Fingerprint: String
    public let sha256Fingerprint: String

    public init(
        rawDER: Data,
        serialNumber: Data,
        commonName: String,
        teamID: String?,
        issuerRawDER: Data,
        issuerNameSHA1: Data,
        subjectPublicKeyBytes: Data,
        subjectPublicKeySHA1: Data,
        notBefore: Date?,
        notAfter: Date?,
        ocspResponderURLs: [URL],
        sha1Fingerprint: String,
        sha256Fingerprint: String,
        subjectRawDER: Data = Data(),
        subjectNameSHA1: Data = Data()
    ) {
        self.rawDER = rawDER
        self.serialNumber = serialNumber
        self.commonName = commonName
        self.teamID = teamID
        self.issuerRawDER = issuerRawDER
        self.issuerNameSHA1 = issuerNameSHA1
        self.subjectRawDER = subjectRawDER
        self.subjectNameSHA1 = subjectNameSHA1
        self.subjectPublicKeyBytes = subjectPublicKeyBytes
        self.subjectPublicKeySHA1 = subjectPublicKeySHA1
        self.notBefore = notBefore
        self.notAfter = notAfter
        self.ocspResponderURLs = ocspResponderURLs
        self.sha1Fingerprint = sha1Fingerprint
        self.sha256Fingerprint = sha256Fingerprint
    }
}

public enum HexEncoding {
    public static func lowercaseHex<S: Sequence>(_ data: S) -> String where S.Element == UInt8 {
        data.map { String(format: "%02x", $0) }.joined()
    }
}

public enum X509CertificateParser {
    private static let oidCommonName = "2.5.4.3"
    private static let oidOrganizationalUnit = "2.5.4.11"
    private static let oidAuthorityInfoAccess = "1.3.6.1.5.5.7.1.1"
    private static let oidAccessMethodOCSP = "1.3.6.1.5.5.7.48.1"

    public static func parse(der: Data) throws -> X509CertificateInfo {
        let certNode = try DERParser.parseRoot(der)
        guard certNode.tag == 0x30 else {
            throw DERError.invalidCertificate("Certificate root is not SEQUENCE")
        }
        let certChildren = try certNode.children()
        guard certChildren.count >= 3, certChildren[0].tag == 0x30 else {
            throw DERError.invalidCertificate("Missing TBSCertificate")
        }

        let tbsFields = try certChildren[0].children()
        var idx = 0
        // Optional [0] EXPLICIT version
        if idx < tbsFields.count && tbsFields[idx].tag == 0xA0 {
            idx += 1
        }
        // serialNumber, signature, issuer, validity, subject, subjectPublicKeyInfo
        guard tbsFields.count >= idx + 6 else {
            throw DERError.invalidCertificate("TBSCertificate has too few fields")
        }

        let serialNode = tbsFields[idx]
        guard serialNode.tag == 0x02 else {
            throw DERError.invalidCertificate("serialNumber is not INTEGER")
        }
        let issuerNode = tbsFields[idx + 2]
        let validityNode = tbsFields[idx + 3]
        let subjectNode = tbsFields[idx + 4]
        let spkiNode = tbsFields[idx + 5]

        let validityChildren = try validityNode.children()
        let notBefore = validityChildren.indices.contains(0) ? validityChildren[0].decodeASN1Date() : nil
        let notAfter = validityChildren.indices.contains(1) ? validityChildren[1].decodeASN1Date() : nil

        let subjectAttrs = try parseNameAttributes(subjectNode)
        let commonName = subjectAttrs[oidCommonName] ?? "Unknown Certificate"
        let teamID = subjectAttrs[oidOrganizationalUnit]

        let spkiChildren = try spkiNode.children()
        guard spkiChildren.count >= 2, spkiChildren[1].tag == 0x03 else {
            throw DERError.invalidCertificate("Missing subjectPublicKey BIT STRING")
        }
        let bitString = spkiChildren[1].value
        guard !bitString.isEmpty else {
            throw DERError.invalidCertificate("Empty subjectPublicKey BIT STRING")
        }
        // Strip leading unused-bits octet from DER BIT STRING.
        let keyBytes = bitString.subdata(in: bitString.index(after: bitString.startIndex)..<bitString.endIndex)

        var ocspURLs: [URL] = []
        for field in tbsFields.dropFirst(idx + 6) {
            if field.tag == 0xA3 { // [3] EXPLICIT extensions
                ocspURLs.append(contentsOf: try parseOCSPURLs(fromExtensionsExplicit: field))
            }
        }

        let issuerHash = Data(Insecure.SHA1.hash(data: issuerNode.raw))
        let subjectHash = Data(Insecure.SHA1.hash(data: subjectNode.raw))
        let keyHash = Data(Insecure.SHA1.hash(data: keyBytes))
        let sha1 = HexEncoding.lowercaseHex(Insecure.SHA1.hash(data: der))
        let sha256 = HexEncoding.lowercaseHex(SHA256.hash(data: der))

        return X509CertificateInfo(
            rawDER: der,
            serialNumber: serialNode.value,
            commonName: commonName,
            teamID: teamID,
            issuerRawDER: issuerNode.raw,
            issuerNameSHA1: issuerHash,
            subjectPublicKeyBytes: keyBytes,
            subjectPublicKeySHA1: keyHash,
            notBefore: notBefore,
            notAfter: notAfter,
            ocspResponderURLs: ocspURLs,
            sha1Fingerprint: sha1,
            sha256Fingerprint: sha256,
            subjectRawDER: subjectNode.raw,
            subjectNameSHA1: subjectHash
        )
    }

    public static func parsePEM(_ pem: String) -> X509CertificateInfo? {
        let lines = pem.split(whereSeparator: \.isNewline)
        var capturing = false
        var b64 = ""
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.contains("BEGIN CERTIFICATE") {
                capturing = true
                b64 = ""
                continue
            }
            if line.contains("END CERTIFICATE") {
                capturing = false
                if let der = Data(base64Encoded: b64), let parsed = try? parse(der: der) {
                    return parsed
                }
                b64 = ""
                continue
            }
            if capturing {
                b64.append(line)
            }
        }
        return nil
    }

    private static func parseNameAttributes(_ nameNode: DERNode) throws -> [String: String] {
        var result: [String: String] = [:]
        guard nameNode.tag == 0x30 else { return result }
        for rdn in try nameNode.children() {
            guard rdn.tag == 0x31 else { continue }
            for atv in try rdn.children() {
                guard atv.tag == 0x30 else { continue }
                let pair = try atv.children()
                guard pair.count >= 2,
                      let oid = try? pair[0].decodeOID(),
                      let val = pair[1].decodeString()
                else { continue }
                if result[oid] == nil {
                    result[oid] = val
                }
            }
        }
        return result
    }

    private static func parseOCSPURLs(fromExtensionsExplicit node: DERNode) throws -> [URL] {
        var urls: [URL] = []
        guard let seq = try node.children().first, seq.tag == 0x30 else { return urls }
        for ext in try seq.children() {
            guard ext.tag == 0x30 else { continue }
            let fields = try ext.children()
            guard fields.count >= 2, (try? fields[0].decodeOID()) == oidAuthorityInfoAccess else { continue }
            guard let extnValue = fields.last, extnValue.tag == 0x04 else { continue }
            let aiaSeq = try DERParser.parseRoot(extnValue.value)
            guard aiaSeq.tag == 0x30 else { continue }
            for accessDesc in try aiaSeq.children() {
                guard accessDesc.tag == 0x30 else { continue }
                let descFields = try accessDesc.children()
                guard descFields.count >= 2,
                      (try? descFields[0].decodeOID()) == oidAccessMethodOCSP,
                      descFields[1].tag == 0x86, // [6] IMPLICIT uniformResourceIdentifier (IA5String)
                      let urlString = String(data: descFields[1].value, encoding: .ascii),
                      let url = URL(string: urlString)
                else { continue }
                urls.append(url)
            }
        }
        return urls
    }
}
