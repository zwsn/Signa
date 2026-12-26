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
