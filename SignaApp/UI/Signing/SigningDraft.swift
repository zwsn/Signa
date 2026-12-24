import Foundation
import SignaCore

/// V2.1 Signing Draft: no editable Version box (original `app.version` is preserved read-only),
/// supports symmetric embedded `.dylib` removal + new `.dylib` injection and smart explicit/wildcard defaults.
struct SigningDraft {
    var displayName: String
    var bundleID: String
    var icon: Data?
    var libraries: [URL] = []
    var removedDylibLoadPaths: Set<String> = []
    var signingOptions: SigningOptions = SigningOptions()
    /// User override for Full Entitlements vs Wildcard (`nil` uses smart default).
    var preferWildcardOverride: Bool?
    /// User override for removing extensions (`nil` uses smart default).
    var removeExtensionsOverride: Bool?

    init(app: ImportedAppItem) {
        self.displayName = app.displayName
        self.bundleID = app.bundleIdentifier
    }

    var name: String { displayName.trimmingCharacters(in: .whitespacesAndNewlines) }
    var identifier: String { bundleID.trimmingCharacters(in: .whitespacesAndNewlines) }

    var metadataIssue: SigningIssue? {
        guard (1...120).contains(name.utf16.count),
              !name.unicodeScalars.contains(where: { $0.properties.isBidiControl || $0.properties.generalCategory == .control })
        else { return .name }
        guard (2...255).contains(identifier.utf8.count),
              identifier.firstMatch(of: #/^[A-Za-z0-9][A-Za-z0-9.-]+$/#) != nil,
              !identifier.contains(".."),
              !identifier.hasSuffix(".")
        else { return .bundle }
        return nil
    }

    mutating func clone(avoiding apps: [ImportedAppItem]) {
        let used = Set(apps.map { $0.bundleIdentifier.lowercased() })
        let base = identifier + ".copy"
        var candidate = base
        var number = 2
        while used.contains(candidate.lowercased()) {
            candidate = base + String(number)
            number += 1
        }
        bundleID = candidate
        preferWildcardOverride = nil
        removeExtensionsOverride = nil
    }
}

enum SigningIssue: Equatable {
    case name, bundle, missingIdentity, missingProfile, invalidCertificate
    case invalidProfile, profileMismatch, device, bundleMismatch, extensionMismatch
}

/// Evaluates V2 smart defaults:
/// - Both Full Entitlements + Wildcard matching + has extensions -> default Full Entitlements + Remove Extensions ON.
/// - Only Wildcard matching + has extensions -> default Wildcard + Keep Extensions ON.
/// - Only Explicit matching + has extensions -> Remove Extensions required.
/// Always overridable when valid alternatives exist.
struct SigningPlan {
    let app: ImportedAppItem
    let draft: SigningDraft
    let identity: CertificateIdentity?
    let matchingExplicit: ProvisioningProfile?
    let matchingWildcard: ProvisioningProfile?
    let effectiveProfile: ProvisioningProfile?
    let extensionPolicy: ExtensionHandlingPolicy
    let delta: ProfilePairDelta?
    let deviceID: String?

    var hasBothProfileKinds: Bool { matchingExplicit != nil && matchingWildcard != nil }
    var hasExtensions: Bool { !app.extensions.isEmpty }
    var isRemovalRequired: Bool {
        hasExtensions && matchingWildcard == nil && effectiveProfile?.isWildcard == false
    }

    init(
        app: ImportedAppItem,
        draft: SigningDraft,
        identity: CertificateIdentity?,
        selectedProfile: ProvisioningProfile?,
        deviceID: String?,
        defaultCompression: SigningCompressionMode = .fastLocalOTA
    ) {
        self.app = app
        self.draft = draft
        self.identity = identity
        let trimmedDevice = deviceID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let known = (trimmedDevice?.isEmpty == false) ? trimmedDevice : nil
        self.deviceID = known

        guard let identity else {
            self.matchingExplicit = nil
            self.matchingWildcard = nil
            self.effectiveProfile = nil
            self.extensionPolicy = .removeAll
            self.delta = nil
            return
        }

        let validProfiles = CertificatePresentation.profiles(in: identity).filter { candidate in
            CertificatePresentation.matches(candidate, identity: identity)
                && CertificatePresentation.validDates(candidate)
                && (known.map(candidate.authorizes(deviceUDID:)) ?? true)
        }

        // Per real iOS 17-27 installd + zsign rules:
        // Explicit Full-Entitlement profiles support arbitrary CFBundleIdentifier values
        // (preserving native profile entitlements.application-identifier while Info.plist keeps custom/original ID).
        let explicitCandidates = validProfiles.filter { !$0.isWildcard }
        let explicitMatch = explicitCandidates.first {
            $0.matches(bundleIdentifier: draft.identifier)
        } ?? (selectedProfile.flatMap { sel in explicitCandidates.first { $0.uuid == sel.uuid } })
            ?? explicitCandidates.first { ProfileClassifier.classify($0).kind == .fullEntitlement }
            ?? explicitCandidates.first

        let wildcardCandidates = validProfiles.filter(\.isWildcard)
        let wildcardMatch = wildcardCandidates.first {
            $0.matches(bundleIdentifier: draft.identifier)
                && Self.coversExtensions($0, app: app, identifier: draft.identifier)
        } ?? wildcardCandidates.first {
            $0.matches(bundleIdentifier: draft.identifier)
        } ?? (selectedProfile.flatMap { sel in wildcardCandidates.first { $0.uuid == sel.uuid } })
            ?? wildcardCandidates.first

        self.matchingExplicit = explicitMatch
        self.matchingWildcard = wildcardMatch

        if let explicitMatch, let wildcardMatch {
            self.delta = ProfileClassifier.compare(explicit: explicitMatch, wildcard: wildcardMatch)
        } else {
            self.delta = nil
        }

        // Resolve profile choice using smart defaults + explicit user override.
        let chosenProfile: ProvisioningProfile?
        if let explicitMatch, let wildcardMatch {
            if let overrideWild = draft.preferWildcardOverride {
                chosenProfile = overrideWild ? wildcardMatch : explicitMatch
            } else {
                // Both available -> default Full Entitlements!
                chosenProfile = explicitMatch
            }
        } else if let explicitMatch {
            chosenProfile = explicitMatch
        } else if let wildcardMatch {
            chosenProfile = wildcardMatch
        } else {
            chosenProfile = selectedProfile
        }
        self.effectiveProfile = chosenProfile

        // Resolve extension handling policy.
        if app.extensions.isEmpty {
            self.extensionPolicy = .keepAll
        } else if let chosenProfile, !chosenProfile.isWildcard {
            // Explicit profile cannot retain arbitrary app extensions without individual explicit profiles.
            self.extensionPolicy = .removeAll
        } else if let overrideRemove = draft.removeExtensionsOverride {
            self.extensionPolicy = overrideRemove ? .removeAll : .keepAll
        } else {
            // Wildcard default: keep extensions!
            self.extensionPolicy = .keepAll
        }
    }

    static func coversExtensions(_ profile: ProvisioningProfile, app: ImportedAppItem, identifier: String) -> Bool {
        app.extensions.allSatisfy { item in
            var target = item.bundleIdentifier
            if target.hasPrefix(app.bundleIdentifier + ".") {
                target = identifier + target.dropFirst(app.bundleIdentifier.count)
            }
            return profile.matches(bundleIdentifier: target)
        }
    }

    var issue: SigningIssue? {
        if let issue = draft.metadataIssue { return issue }
        guard let identity else { return .missingIdentity }
        guard CertificatePresentation.selectable(identity) else { return .invalidCertificate }
        guard let profile = effectiveProfile, identity.profiles.contains(profile) else { return .missingProfile }
        guard CertificatePresentation.validDates(profile) else { return .invalidProfile }
        guard CertificatePresentation.matches(profile, identity: identity) else { return .profileMismatch }
        // Only Wildcard profiles require Info.plist CFBundleIdentifier to match the profile pattern;
        // Explicit Full-Entitlement profiles intentionally allow custom/cloned CFBundleIdentifier values.
        if profile.isWildcard && !profile.matches(bundleIdentifier: draft.identifier) {
            return .bundleMismatch
        }
        if extensionPolicy == .keepAll, !Self.coversExtensions(profile, app: app, identifier: draft.identifier) {
            return .extensionMismatch
        }
        if let deviceID, !profile.authorizes(deviceUDID: deviceID) { return .device }
        return nil
    }

    func makeRequest(compressionMode: SigningCompressionMode) -> SigningRequest? {
        guard issue == nil, let identity, let profile = effectiveProfile else { return nil }
        return SigningRequest(
            app: app,
            displayName: draft.name,
            bundleIdentifier: draft.identifier,
            version: app.version,
            customIconData: draft.icon,
            identity: identity,
            profile: profile,
            extensionPolicy: extensionPolicy,
            injectedDylibURLs: draft.libraries,
            removedDylibLoadPaths: Array(draft.removedDylibLoadPaths).sorted(),
            compressionMode: compressionMode,
            signingOptions: draft.signingOptions
        )
    }
}
