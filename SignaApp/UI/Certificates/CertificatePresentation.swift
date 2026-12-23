import SignaCore
import SwiftUI

enum CertificatePresentation {
    static func profiles(in identity: CertificateIdentity) -> [ProvisioningProfile] {
        // The order of entries in a ZIP is not the order of the profile pair.
        var seen = Set<String>()
        let unique = identity.profiles.filter { seen.insert($0.uuid).inserted }
        return unique.filter { !$0.isWildcard } + unique.filter(\.isWildcard)
    }

    static func matches(_ profile: ProvisioningProfile, identity: CertificateIdentity) -> Bool {
        !identity.teamID.isEmpty && profile.teamIdentifiers.contains(identity.teamID)
            && profile.matchesCertificate(sha1: identity.sha1Fingerprint, sha256: identity.sha256Fingerprint)
    }

    /// Selection is a preference, not a claim of a verified or installable signature.
    static func selectable(_ identity: CertificateIdentity, at now: Date = .now) -> Bool {
        if let start = identity.notBefore, start > now { return false }
        if let end = identity.notAfter, end <= now { return false }
        switch identity.ocspStatus {
        case .expired, .revoked: return false
        case .active, .offline, .unknown: return true
        }
    }

    static func validDates(_ profile: ProvisioningProfile, at now: Date = .now) -> Bool {
        (profile.creationDate ?? .distantPast) <= now && !profile.isExpired(asOf: now)
    }

    static func kind(_ profile: ProvisioningProfile) -> LocalizedStringKey {
        switch ProfileClassifier.classify(profile).kind {
        case .fullEntitlement: "Full Entitlements"
        case .wildcard: "Wildcard"
        case .explicitStandard: "Standard Explicit"
        }
    }

    /// Only compare two compatible profiles from this identity, not a similarly named
    /// profile from a different team. Preserve the actual selection when there are many.
    static func delta(for selected: ProvisioningProfile, in identity: CertificateIdentity) -> ProfilePairDelta? {
        guard selectable(identity), matches(selected, identity: identity), validDates(selected) else { return nil }
        let companions = profiles(in: identity).filter {
            $0.isWildcard != selected.isWildcard && validDates($0) && matches($0, identity: identity)
        }
        guard let companion = companions.first(where: {
            selected.isWildcard
                ? selected.matches(bundleIdentifier: $0.bundleIdentifierPattern)
                : $0.matches(bundleIdentifier: selected.bundleIdentifierPattern)
        }) else { return nil }
        return ProfileClassifier.compare(explicit: selected.isWildcard ? companion : selected,
                                         wildcard: selected.isWildcard ? selected : companion)
    }
}

extension CapabilityKey {
    var displayTitle: LocalizedStringKey {
        switch self {
        case .appGroups: "App Groups"
        case .pushNotifications: "Push Notifications"
        case .increasedMemoryLimit: "Increased Memory Limit"
        case .vpnNetworkExtensions: "VPN and Network Extensions"
        case .iCloud: "iCloud"
        case .associatedDomains: "Associated Domains"
        case .healthKit: "HealthKit"
        case .homeKit: "HomeKit"
        case .nfc: "NFC"
        case .keychainSharing: "Keychain Sharing"
        case .wifiInfo: "Wi-Fi Information"
        case .siri: "Siri"
        case .gameCenter: "Game Center"
        case .dataProtection: "Data Protection"
        case .autofillCredentialProvider: "AutoFill"
        case .interAppAudio: "Inter-App Audio"
        case .appleSignIn: "Sign in with Apple"
        }
    }
}

struct CertificateStatusBadge: View {
    let identity: CertificateIdentity

    var body: some View {
        Group {
            if let date = identity.notAfter, date <= .now {
                badge("Expired", "clock.badge.exclamationmark", SignaTheme.block)
            } else if let start = identity.notBefore, start > .now {
                badge("Not valid yet", "clock", SignaTheme.caution)
            } else {
                switch identity.ocspStatus {
                case .active:
                    badge("Active", "checkmark.circle", SignaTheme.pass)
                case .revoked:
                    badge("Revoked", "xmark.octagon", SignaTheme.block)
                case .expired:
                    badge("Expired", "clock.badge.exclamationmark", SignaTheme.block)
                case .offline:
                    badge("Offline", "icloud.slash", SignaTheme.secondary)
                case .unknown(let reason):
                    if reason.localizedCaseInsensitiveContains("offline") {
                        badge("Offline", "icloud.slash", SignaTheme.secondary)
                    } else {
                        badge("Unknown", "questionmark.circle", SignaTheme.secondary)
                    }
                }
            }
        }
        .font(.footnote.weight(.medium))
    }

    private func badge(_ title: LocalizedStringKey, _ symbol: String, _ color: Color) -> some View {
        Label(title, systemImage: symbol)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct DeviceEligibilityLabel: View {
    let profile: ProvisioningProfile
    let deviceID: String?

    var body: some View {
        if profile.provisionsAllDevices {
            Label("All devices", systemImage: "iphone")
        } else if let deviceID, !deviceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if profile.authorizes(deviceUDID: deviceID) {
                Label("Device eligible", systemImage: "checkmark.circle")
                    .foregroundStyle(SignaTheme.pass)
            } else {
                Label("Device not eligible", systemImage: "xmark.circle")
                    .foregroundStyle(SignaTheme.block)
            }
        } else {
            Label("Device eligibility unknown", systemImage: "questionmark.circle")
                .foregroundStyle(SignaTheme.secondary)
        }
    }
}
