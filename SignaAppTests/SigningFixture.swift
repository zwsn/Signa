import CryptoKit
import Foundation
import SignaCore

/// Synthetic values only: no app sandbox, system Keychain, or device lookup.
enum SigningFixture {
    static let bundle = "org.example.reader"
    static let team = "fixture-team"
    static let certificate = Data("fixture-certificate".utf8)
    static let sha1 = HexEncoding.lowercaseHex(Insecure.SHA1.hash(data: certificate))
    static let sha256 = HexEncoding.lowercaseHex(SHA256.hash(data: certificate))
    static let full = profile("full", keys: [
        "com.apple.security.application-groups", "aps-environment", "keychain-access-groups"
    ])
    static let wildcard = profile("wildcard", pattern: "org.example.*", keys: ["keychain-access-groups"])

    static func app(id: String = bundle, extensions: [String] = []) -> ImportedAppItem {
        ImportedAppItem(
            displayName: "Reader", bundleIdentifier: id, version: "2.3.4", fileSizeBytes: 64,
            ipaURL: URL(fileURLWithPath: "/fixtures/Reader.ipa"),
            extensions: extensions.enumerated().map { index, identifier in
                AppExtensionInfo(
                    relativePath: "PlugIns/Widget\(index).appex", displayName: "Widget \(index)",
                    bundleIdentifier: identifier, extensionPointIdentifier: nil, kind: .widget
                )
            }
        )
    }

    static func profile(
        _ id: String, pattern: String = bundle, teams: [String] = [team],
        cert: Data = certificate, start: Date? = .distantPast, end: Date = .distantFuture,
        devices: [String] = ["test-device"], allDevices: Bool = false, keys: Set<String> = []
    ) -> ProvisioningProfile {
        ProvisioningProfile(
            uuid: id, name: id, appIDName: nil, teamIdentifiers: teams, teamName: "Fixture",
            creationDate: start, expirationDate: end, provisionedDevices: devices,
            provisionsAllDevices: allDevices, developerCertificates: [cert],
            applicationIdentifier: "\(teams.first ?? "").\(pattern)", bundleIdentifierPattern: pattern,
            entitlementKeys: keys, rawEntitlementsPlist: Data()
        )
    }

    static func identity(
        _ profiles: [ProvisioningProfile], teamID: String = team, status: OCSPStatus = .active,
        start: Date? = .distantPast, end: Date? = .distantFuture,
        fingerprint1: String = sha1, fingerprint256: String = sha256
    ) -> CertificateIdentity {
        CertificateIdentity(
            commonName: "Test identity", teamID: teamID,
            sha1Fingerprint: fingerprint1, sha256Fingerprint: fingerprint256,
            notBefore: start, notAfter: end, ocspResponderURLs: [], ocspStatus: status, profiles: profiles
        )
    }
}
