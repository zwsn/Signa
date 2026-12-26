import Foundation

public enum ExtensionKind: String, Sendable, Equatable, Codable {
    case widget
    case liveActivity
    case share
    case notificationService
    case notificationContent
    case intents
    case action
    case networkExtension
    case keyboard
    case watchApp
    case other

    public static func from(extensionPointIdentifier: String?) -> ExtensionKind {
        guard let id = extensionPointIdentifier?.lowercased() else { return .other }
        switch id {
        case "com.apple.widgetkit-extension":
            return .widget
        case "com.apple.share-services":
            return .share
        case "com.apple.usernotifications.service":
            return .notificationService
        case "com.apple.usernotifications.content-extension":
            return .notificationContent
        case "com.apple.intents-service", "com.apple.intents-ui-service":
            return .intents
        case "com.apple.services", "com.apple.ui-services":
            return .action
        case "com.apple.networkextension.packet-tunnel",
             "com.apple.networkextension.app-proxy",
             "com.apple.networkextension.dns-proxy",
             "com.apple.networkextension.filter-data":
            return .networkExtension
        case "com.apple.keyboard-service":
            return .keyboard
        default:
            if id.contains("widget") { return .widget }
            if id.contains("liveactivity") { return .liveActivity }
            return .other
        }
    }
}

public struct AppExtensionInfo: Identifiable, Sendable, Equatable {
    public var id: String { relativePath }
    public let relativePath: String
    public let displayName: String
    public let bundleIdentifier: String
    public let extensionPointIdentifier: String?
    public let kind: ExtensionKind

    public init(
        relativePath: String,
        displayName: String,
        bundleIdentifier: String,
        extensionPointIdentifier: String?,
        kind: ExtensionKind
    ) {
        self.relativePath = relativePath
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.extensionPointIdentifier = extensionPointIdentifier
        self.kind = kind
    }
}

public enum AppexPreflightAdvice: Sendable, Equatable {
    case noConflict
    case explicitProfileConflict(
        extensions: [AppExtensionInfo],
        explicitCapabilities: [CapabilityKey],
        matchingWildcard: ProvisioningProfile?,
        deltaIfSwitchingToWildcard: ProfilePairDelta?
    )
}

public enum AppexInspector {
    public static func inspectAppBundle(at appBundleURL: URL) throws -> [AppExtensionInfo] {
        guard try BundleEntry.directoryIfPresent(appBundleURL) else { throw PreSignValidationIssue.invalidAppBundle }
        var extensions: [AppExtensionInfo] = []
        for folder in ["PlugIns", "Extensions", "Watch"] {
            let directory = appBundleURL.appendingPathComponent(folder, isDirectory: true)
            guard try BundleEntry.directoryIfPresent(directory) else { continue }
            let watch = folder == "Watch"
            let entries = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            )
            for entry in entries where entry.pathExtension.lowercased() == (watch ? "app" : "appex") {
                guard try BundleEntry.directoryIfPresent(entry),
                      let plist = BundleEntry.info(in: entry),
                      let bundleID = plist["CFBundleIdentifier"] as? String,
                      !bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw PreSignValidationIssue.invalidAppBundle
                }
                let name = (plist["CFBundleDisplayName"] as? String)
                    ?? (plist["CFBundleName"] as? String)
                    ?? entry.deletingPathExtension().lastPathComponent
                let metadata = plist["NSExtension"] as? [String: Any]
                let pointID = watch ? nil : metadata?["NSExtensionPointIdentifier"] as? String
                extensions.append(AppExtensionInfo(
                    relativePath: "\(folder)/\(entry.lastPathComponent)",
                    displayName: name,
                    bundleIdentifier: bundleID,
                    extensionPointIdentifier: pointID,
                    kind: watch ? .watchApp : ExtensionKind.from(extensionPointIdentifier: pointID)
                ))
            }
        }
        return extensions.sorted { $0.relativePath < $1.relativePath }
    }
}

public enum SigningPreflightAdvisor {
    public static func evaluate(
        extensions: [AppExtensionInfo],
        selectedProfile: ProvisioningProfile,
        availableProfiles: [ProvisioningProfile]
    ) -> AppexPreflightAdvice {
        guard !extensions.isEmpty, !selectedProfile.isWildcard else {
            return .noConflict
        }

        let selectedClass = ProfileClassifier.classify(selectedProfile)
        let matchingWildcard = availableProfiles.first { candidate in
            candidate.uuid != selectedProfile.uuid
                && candidate.isWildcard
                && candidate.primaryTeamID == selectedProfile.primaryTeamID
                && !candidate.developerCertificateSHA256s.isDisjoint(with: selectedProfile.developerCertificateSHA256s)
        }
        let delta = matchingWildcard.map { ProfileClassifier.compare(explicit: selectedProfile, wildcard: $0) }
        let orderedCaps = CapabilityKey.allCases.filter { selectedClass.capabilities.contains($0) }

        return .explicitProfileConflict(
            extensions: extensions,
            explicitCapabilities: orderedCaps,
            matchingWildcard: matchingWildcard,
            deltaIfSwitchingToWildcard: delta
        )
    }
}
