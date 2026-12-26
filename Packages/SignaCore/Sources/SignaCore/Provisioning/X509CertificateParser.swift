import CryptoKit
import Foundation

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
