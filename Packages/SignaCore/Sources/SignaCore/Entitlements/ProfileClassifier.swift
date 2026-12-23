import Foundation

public enum CapabilityKey: String, CaseIterable, Hashable, Sendable, Codable {
    case appGroups
    case pushNotifications
    case increasedMemoryLimit
    case vpnNetworkExtensions
    case iCloud
    case associatedDomains
    case healthKit
    case homeKit
    case nfc
    case keychainSharing
    case wifiInfo
    case siri
    case gameCenter
    case dataProtection
    case autofillCredentialProvider
    case interAppAudio
    case appleSignIn

    /// Capabilities that are typically stripped or unavailable on wildcard (`*` / `com.*`) profiles.
    public var requiresExplicitAppID: Bool {
        switch self {
        case .appGroups, .pushNotifications, .increasedMemoryLimit, .vpnNetworkExtensions,
             .iCloud, .associatedDomains, .healthKit, .homeKit, .nfc, .wifiInfo, .siri,
             .gameCenter, .autofillCredentialProvider, .interAppAudio, .appleSignIn:
            true
        case .keychainSharing, .dataProtection:
            false
        }
    }
}

public enum ProfileKind: String, Sendable, Equatable, Codable {
    case fullEntitlement
    case wildcard
    case explicitStandard
}

public struct ProfileClassification: Sendable, Equatable {
    public let kind: ProfileKind
    public let capabilities: Set<CapabilityKey>
    public let entitlementCount: Int
    public let supportsEmbeddedExtensions: Bool

    public init(
        kind: ProfileKind,
        capabilities: Set<CapabilityKey>,
        entitlementCount: Int,
        supportsEmbeddedExtensions: Bool
    ) {
        self.kind = kind
        self.capabilities = capabilities
        self.entitlementCount = entitlementCount
        self.supportsEmbeddedExtensions = supportsEmbeddedExtensions
    }
}

public struct ProfilePairDelta: Sendable, Equatable {
    public let lostWhenSwitchingToWildcard: [CapabilityKey]
    public let retainedInWildcard: [CapabilityKey]
    public let explicitEntitlementCount: Int
    public let wildcardEntitlementCount: Int

    public init(
        lostWhenSwitchingToWildcard: [CapabilityKey],
        retainedInWildcard: [CapabilityKey],
        explicitEntitlementCount: Int,
        wildcardEntitlementCount: Int
    ) {
        self.lostWhenSwitchingToWildcard = lostWhenSwitchingToWildcard
        self.retainedInWildcard = retainedInWildcard
        self.explicitEntitlementCount = explicitEntitlementCount
        self.wildcardEntitlementCount = wildcardEntitlementCount
    }
}

public enum ProfileClassifier {
    private static let highValueExplicitMarkers: Set<CapabilityKey> = [
        .appGroups,
        .pushNotifications,
        .increasedMemoryLimit,
        .vpnNetworkExtensions,
        .iCloud,
        .associatedDomains,
    ]

    public static func classify(_ profile: ProvisioningProfile) -> ProfileClassification {
        let capabilities = extractCapabilities(from: profile)
        let count = profile.entitlementKeys.count

        let kind: ProfileKind
        if profile.isWildcard {
            kind = .wildcard
        } else {
            let explicitCount = capabilities.intersection(highValueExplicitMarkers).count
            if explicitCount >= 2 || count >= 12 {
                kind = .fullEntitlement
            } else {
                kind = .explicitStandard
            }
        }

        return ProfileClassification(
            kind: kind,
            capabilities: capabilities,
            entitlementCount: count,
            supportsEmbeddedExtensions: profile.isWildcard
        )
    }

    public static func compare(explicit: ProvisioningProfile, wildcard: ProvisioningProfile) -> ProfilePairDelta {
        let explicitCaps = extractCapabilities(from: explicit)
        let wildcardCaps = extractCapabilities(from: wildcard)

        let order = CapabilityKey.allCases
        let lost = order.filter { explicitCaps.contains($0) && !wildcardCaps.contains($0) }
        let retained = order.filter { explicitCaps.contains($0) && wildcardCaps.contains($0) }

        return ProfilePairDelta(
            lostWhenSwitchingToWildcard: lost,
            retainedInWildcard: retained,
            explicitEntitlementCount: explicit.entitlementKeys.count,
            wildcardEntitlementCount: wildcard.entitlementKeys.count
        )
    }

    public static func extractCapabilities(from profile: ProvisioningProfile) -> Set<CapabilityKey> {
        let keys = profile.entitlementKeys
        var caps: Set<CapabilityKey> = []

        if keys.contains("com.apple.security.application-groups") {
            caps.insert(.appGroups)
        }
        if keys.contains("aps-environment") {
            caps.insert(.pushNotifications)
        }
        if keys.contains("com.apple.developer.kernel.increased-memory-limit") {
            caps.insert(.increasedMemoryLimit)
        }
        if keys.contains("com.apple.developer.networking.networkextension")
            || keys.contains("com.apple.developer.networking.vpn.api") {
            caps.insert(.vpnNetworkExtensions)
        }
        if keys.contains("com.apple.developer.icloud-container-identifiers")
            || keys.contains("com.apple.developer.ubiquity-kvstore-identifier")
            || keys.contains("com.apple.developer.icloud-services") {
            caps.insert(.iCloud)
        }
        if keys.contains("com.apple.developer.associated-domains") {
            caps.insert(.associatedDomains)
        }
        if keys.contains("com.apple.developer.healthkit") {
            caps.insert(.healthKit)
        }
        if keys.contains("com.apple.developer.homekit") {
            caps.insert(.homeKit)
        }
        if keys.contains("com.apple.developer.nfc.readersession.formats") {
            caps.insert(.nfc)
        }
        if keys.contains("keychain-access-groups") {
            caps.insert(.keychainSharing)
        }
        if keys.contains("com.apple.developer.networking.wifi-info") {
            caps.insert(.wifiInfo)
        }
        if keys.contains("com.apple.developer.siri") {
            caps.insert(.siri)
        }
        if keys.contains("com.apple.developer.game-center") {
            caps.insert(.gameCenter)
        }
        if keys.contains("com.apple.developer.default-data-protection") {
            caps.insert(.dataProtection)
        }
        if keys.contains("com.apple.developer.authentication-services.autofill-credential-provider") {
            caps.insert(.autofillCredentialProvider)
        }
        if keys.contains("inter-app-audio") {
            caps.insert(.interAppAudio)
        }
        if keys.contains("com.apple.developer.applesignin") {
            caps.insert(.appleSignIn)
        }
        return caps
    }
}
