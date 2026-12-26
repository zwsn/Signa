import Foundation
import Security

public enum OCSPStatus: Sendable, Equatable, Codable {
    case active
    case revoked(date: Date?, reason: String?)
    case expired
    case offline(reason: String)
    case unknown(reason: String)
}

public struct CertificateIdentity: Identifiable, Sendable, Equatable {
    public var id: String { sha256Fingerprint }
    public let commonName: String
    public let teamID: String
    public let sha1Fingerprint: String
    public let sha256Fingerprint: String
    public let notBefore: Date?
    public let notAfter: Date?
    public let ocspResponderURLs: [URL]
    public var ocspStatus: OCSPStatus
    public var ocspCheckedAt: Date?
    public var profiles: [ProvisioningProfile]
    public var defaultProfileUUID: String?

    public init(
        commonName: String,
        teamID: String,
        sha1Fingerprint: String,
        sha256Fingerprint: String,
        notBefore: Date?,
        notAfter: Date?,
        ocspResponderURLs: [URL],
        ocspStatus: OCSPStatus = .unknown(reason: "Not checked"),
        ocspCheckedAt: Date? = nil,
        profiles: [ProvisioningProfile] = [],
        defaultProfileUUID: String? = nil
    ) {
        self.commonName = commonName
        self.teamID = teamID
        self.sha1Fingerprint = sha1Fingerprint
        self.sha256Fingerprint = sha256Fingerprint
        self.notBefore = notBefore
        self.notAfter = notAfter
        self.ocspResponderURLs = ocspResponderURLs
        self.ocspStatus = ocspStatus
        self.ocspCheckedAt = ocspCheckedAt
        self.profiles = profiles
        self.defaultProfileUUID = defaultProfileUUID
    }

    public func matchingWildcardProfile(for explicitProfile: ProvisioningProfile) -> ProvisioningProfile? {
        profiles.first { candidate in
            candidate.uuid != explicitProfile.uuid
                && candidate.isWildcard
                && candidate.primaryTeamID == explicitProfile.primaryTeamID
                && candidate.matchesCertificate(sha1: sha1Fingerprint, sha256: sha256Fingerprint)
        }
    }

    public func matchingExplicitProfile() -> ProvisioningProfile? {
        profiles.first { !$0.isWildcard && ProfileClassifier.classify($0).kind == .fullEntitlement }
            ?? profiles.first { !$0.isWildcard }
    }
}

public protocol KeychainStoreProtocol: Sendable {
    func saveSecret(_ data: Data, account: String) throws
    /// True only if this write is known to have created a previously absent item.
    func saveSecretReportingInsertion(_ data: Data, account: String) throws -> Bool
    func loadSecret(account: String) throws -> Data?
    func deleteSecret(account: String) throws
}

public extension KeychainStoreProtocol {
    func saveSecretReportingInsertion(_ data: Data, account: String) throws -> Bool {
        try saveSecret(data, account: account)
        return false // An older store cannot prove ownership, so never delete on its behalf.
    }

    /// Use the existing add/update results, not a second read or a backup of private keys.
    /// Updates of an existing pair are deliberately not treated as reversible insertions.
    func storeCertificateMaterial(
        fingerprint: String, p12: Data, password: String, writeProfiles: () throws -> Void
    ) throws {
        let newKey = try saveSecretReportingInsertion(p12, account: "\(fingerprint).p12")
        var newPassword = false
        do {
            newPassword = try saveSecretReportingInsertion(Data(password.utf8), account: "\(fingerprint).password")
            try writeProfiles()
        } catch {
            if newKey {
                if newPassword { try? deleteSecret(account: "\(fingerprint).password") }
                try? deleteSecret(account: "\(fingerprint).p12")
            }
            throw error
        }
    }
}

public enum KeychainStoreError: LocalizedError, Equatable {
    case unhandledStatus(OSStatus)
    case pkcs12ImportFailed(OSStatus)
    case pkcs12MissingIdentity

    public var errorDescription: String? {
        switch self {
        case .unhandledStatus(let status):
            "Keychain operation failed with status \(status)."
        case .pkcs12ImportFailed(let status):
            "Unable to open PKCS#12 certificate (status \(status)). Check the password."
        case .pkcs12MissingIdentity:
            "PKCS#12 file does not contain a valid signing identity."
        }
    }
}

public struct KeychainCertificateStore: KeychainStoreProtocol {
    public let service: String

    public init(service: String = "org.signa.certificates") {
        self.service = service
    }

    public func saveSecret(_ data: Data, account: String) throws {
        _ = try saveSecretReportingInsertion(data, account: account)
    }

    public func saveSecretReportingInsertion(_ data: Data, account: String) throws -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return false
        }
        if updateStatus != errSecItemNotFound {
            throw KeychainStoreError.unhandledStatus(updateStatus)
        }

        var addQuery = query
        for (k, v) in attributes {
            addQuery[k] = v
        }
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainStoreError.unhandledStatus(addStatus)
        }
        return true
    }

    public func loadSecret(account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainStoreError.unhandledStatus(status)
        }
        return result as? Data
    }

    public func deleteSecret(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainStoreError.unhandledStatus(status)
        }
    }
}

public final class InMemoryKeychainStore: KeychainStoreProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    public init() {}

    public func saveSecret(_ data: Data, account: String) throws {
        _ = try saveSecretReportingInsertion(data, account: account)
    }

    public func saveSecretReportingInsertion(_ data: Data, account: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return storage.updateValue(data, forKey: account) == nil
    }

    public func loadSecret(account: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    public func deleteSecret(account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: account)
    }
}

public enum PKCS12Inspector {
    public static func inspect(p12Data: Data, password: String) throws -> X509CertificateInfo {
        try inspectWithChain(p12Data: p12Data, password: password).leaf
    }

    public static func inspectWithChain(
        p12Data: Data,
        password: String
    ) throws -> (leaf: X509CertificateInfo, chain: [X509CertificateInfo]) {
        #if os(macOS) && compiler(>=6.0)
        var options: [String: Any] = [kSecImportExportPassphrase as String: password]
        if #available(macOS 15, *) {
            // Inspecting a bundle must not implicitly install its credentials on the host.
            options[kSecImportToMemoryOnly as String] = true
        }
        #else
        let options: [String: Any] = [kSecImportExportPassphrase as String: password]
        #endif
        var rawItems: CFArray?
        let status = SecPKCS12Import(p12Data as CFData, options as CFDictionary, &rawItems)
        guard status == errSecSuccess else {
            throw KeychainStoreError.pkcs12ImportFailed(status)
        }
        guard let items = rawItems as? [[String: Any]],
              let first = items.first,
              let identityRef = first[kSecImportItemIdentity as String]
        else {
            throw KeychainStoreError.pkcs12MissingIdentity
        }

        // CFTypeRef cast to SecIdentity guaranteed by kSecImportItemIdentity.
        let identity = identityRef as! SecIdentity
        var certificate: SecCertificate?
        let certStatus = SecIdentityCopyCertificate(identity, &certificate)
        guard certStatus == errSecSuccess, let cert = certificate else {
            throw KeychainStoreError.pkcs12MissingIdentity
        }
        let der = SecCertificateCopyData(cert) as Data
        let leaf = try X509CertificateParser.parse(der: der)

        var chain: [X509CertificateInfo] = []
        if let rawChain = first[kSecImportItemCertChain as String] as? [SecCertificate] {
            for item in rawChain where !CFEqual(item, cert) {
                let chainDER = SecCertificateCopyData(item) as Data
                if let info = try? X509CertificateParser.parse(der: chainDER) {
                    chain.append(info)
                }
            }
        }
        return (leaf: leaf, chain: chain)
    }
}
