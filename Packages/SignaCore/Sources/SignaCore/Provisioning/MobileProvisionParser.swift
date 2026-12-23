import CryptoKit
import Foundation

public enum MobileProvisionError: LocalizedError, Equatable {
    case invalidPlist
    case missingRequiredField(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPlist:
            "Embedded provisioning profile plist is invalid."
        case .missingRequiredField(let field):
            "Provisioning profile is missing required field: \(field)."
        }
    }
}

public struct ProvisioningProfile: Identifiable, Sendable, Equatable {
    public var id: String { uuid }
    public let uuid: String
    public let name: String
    public let appIDName: String?
    public let teamIdentifiers: [String]
    public let teamName: String
    public let creationDate: Date?
    public let expirationDate: Date
    public let provisionedDevices: [String]
    public let provisionsAllDevices: Bool
    public let developerCertificates: [Data]
    public let developerCertificateSHA1s: Set<String>
    public let developerCertificateSHA256s: Set<String>
    public let applicationIdentifier: String
    public let bundleIdentifierPattern: String
    public let entitlementKeys: Set<String>
    public let rawEntitlementsPlist: Data
    public let isWildcard: Bool

    public var primaryTeamID: String? {
        teamIdentifiers.first
    }

    public init(
        uuid: String,
        name: String,
        appIDName: String?,
        teamIdentifiers: [String],
        teamName: String,
        creationDate: Date?,
        expirationDate: Date,
        provisionedDevices: [String],
        provisionsAllDevices: Bool,
        developerCertificates: [Data],
        applicationIdentifier: String,
        bundleIdentifierPattern: String,
        entitlementKeys: Set<String>,
        rawEntitlementsPlist: Data
    ) {
        self.uuid = uuid
        self.name = name
        self.appIDName = appIDName
        self.teamIdentifiers = teamIdentifiers
        self.teamName = teamName
        self.creationDate = creationDate
        self.expirationDate = expirationDate
        self.provisionedDevices = provisionedDevices
        self.provisionsAllDevices = provisionsAllDevices
        self.developerCertificates = developerCertificates
        self.developerCertificateSHA1s = Set(developerCertificates.map { HexEncoding.lowercaseHex(Insecure.SHA1.hash(data: $0)) })
        self.developerCertificateSHA256s = Set(developerCertificates.map { HexEncoding.lowercaseHex(SHA256.hash(data: $0)) })
        self.applicationIdentifier = applicationIdentifier
        self.bundleIdentifierPattern = bundleIdentifierPattern
        self.entitlementKeys = entitlementKeys
        self.rawEntitlementsPlist = rawEntitlementsPlist
        self.isWildcard = bundleIdentifierPattern == "*" || bundleIdentifierPattern.hasSuffix(".*")
    }

    public static func isSafeStorageUUID(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 128 else {
            return false
        }
        let bytes = Array(value.utf8)
        let first = bytes[0]
        let isFirstValid = (first >= 0x41 && first <= 0x5A) // A-Z
            || (first >= 0x61 && first <= 0x7A) // a-z
            || (first >= 0x30 && first <= 0x39) // 0-9
        guard isFirstValid else {
            return false
        }
        for byte in bytes.dropFirst() {
            let valid = (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
                || (byte >= 0x30 && byte <= 0x39)
                || byte == 0x2D // '-'
                || byte == 0x5F // '_'
            if !valid {
                return false
            }
        }
        return true
    }

    public func isExpired(asOf now: Date = Date()) -> Bool {
        expirationDate <= now
    }

    public func matches(bundleIdentifier: String) -> Bool {
        let candidate = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return false }
        if bundleIdentifierPattern == "*" {
            return true
        }
        if bundleIdentifierPattern.hasSuffix(".*") {
            let prefix = String(bundleIdentifierPattern.dropLast(1)) // keeps trailing "."
            return candidate.hasPrefix(prefix) && candidate.count > prefix.count
        }
        return candidate == bundleIdentifierPattern
    }

    public func authorizes(deviceUDID: String) -> Bool {
        if provisionsAllDevices {
            return true
        }
        let target = deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !target.isEmpty else { return false }
        return provisionedDevices.contains { $0.lowercased() == target }
    }

    public func matchesCertificate(sha1: String?, sha256: String?) -> Bool {
        if let sha256, !sha256.isEmpty, developerCertificateSHA256s.contains(sha256.lowercased()) {
            return true
        }
        if let sha1, !sha1.isEmpty, developerCertificateSHA1s.contains(sha1.lowercased()) {
            return true
        }
        return false
    }

    public func entitlementsDictionary() -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: rawEntitlementsPlist, options: [], format: nil)) as? [String: Any]
    }
}

public enum MobileProvisionParser {
    public static func parse(fileAt url: URL) throws -> ProvisioningProfile {
        let data = try Data(contentsOf: url)
        return try parse(data: data)
    }

    public static func parse(data: Data) throws -> ProvisioningProfile {
        let plistData = try CMSUnwrapper.extractSignedDataPayload(from: data)
        guard let dict = try PropertyListSerialization.propertyList(
            from: plistData,
            options: [],
            format: nil
        ) as? [String: Any] else {
            throw MobileProvisionError.invalidPlist
        }

        guard let uuid = dict["UUID"] as? String, !uuid.isEmpty else {
            throw MobileProvisionError.missingRequiredField("UUID")
        }
        guard let name = dict["Name"] as? String, !name.isEmpty else {
            throw MobileProvisionError.missingRequiredField("Name")
        }
        guard let teamIdentifiers = dict["TeamIdentifier"] as? [String], !teamIdentifiers.isEmpty else {
            throw MobileProvisionError.missingRequiredField("TeamIdentifier")
        }
        guard let expirationDate = dict["ExpirationDate"] as? Date else {
            throw MobileProvisionError.missingRequiredField("ExpirationDate")
        }
        guard let entitlements = dict["Entitlements"] as? [String: Any] else {
            throw MobileProvisionError.missingRequiredField("Entitlements")
        }
        guard let appIdentifier = entitlements["application-identifier"] as? String, !appIdentifier.isEmpty else {
            throw MobileProvisionError.missingRequiredField("Entitlements.application-identifier")
        }

        let teamName = (dict["TeamName"] as? String) ?? teamIdentifiers[0]
        let appIDName = dict["AppIDName"] as? String
        let creationDate = dict["CreationDate"] as? Date
        let provisionedDevices = (dict["ProvisionedDevices"] as? [String]) ?? []
        let provisionsAllDevices = (dict["ProvisionsAllDevices"] as? Bool) ?? false
        let developerCertificates = (dict["DeveloperCertificates"] as? [Data]) ?? []

        let pattern = stripTeamPrefix(from: appIdentifier, teamIdentifiers: teamIdentifiers)
        let rawEntitlementsPlist = try PropertyListSerialization.data(
            fromPropertyList: entitlements,
            format: .xml,
            options: 0
        )

        return ProvisioningProfile(
            uuid: uuid,
            name: name,
            appIDName: appIDName,
            teamIdentifiers: teamIdentifiers,
            teamName: teamName,
            creationDate: creationDate,
            expirationDate: expirationDate,
            provisionedDevices: provisionedDevices,
            provisionsAllDevices: provisionsAllDevices,
            developerCertificates: developerCertificates,
            applicationIdentifier: appIdentifier,
            bundleIdentifierPattern: pattern,
            entitlementKeys: Set(entitlements.keys),
            rawEntitlementsPlist: rawEntitlementsPlist
        )
    }

    private static func stripTeamPrefix(from applicationIdentifier: String, teamIdentifiers: [String]) -> String {
        for teamID in teamIdentifiers {
            let prefix = "\(teamID)."
            if applicationIdentifier.hasPrefix(prefix) {
                return String(applicationIdentifier.dropFirst(prefix.count))
            }
        }
        if let dot = applicationIdentifier.firstIndex(of: ".") {
            return String(applicationIdentifier[applicationIdentifier.index(after: dot)...])
        }
        return applicationIdentifier
    }
}
