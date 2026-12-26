import Foundation
import os
import SignaCore

/// Sandbox-safe local persistence storing metadata relative to `Application Support/Signa/`.
/// Versions 1 and 2 use fingerprint-only accounts. Version 3 adds material generations.
/// Never writes absolute sandbox container paths and never stores `.p12` bytes or passwords.
/// All encoding and disk writes execute off the main thread on a serial debounced queue.
final class SignaStateStore: @unchecked Sendable {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.signa.app", category: "StateStore")
    enum LoadError: Error { case unsupportedSchema }
    let baseDirectory: URL
    let documentsDirectory: URL
    private let ioQueue = DispatchQueue(label: "org.signa.state-store", qos: .utility)
    private let lock = NSLock()
    private var pendingSnapshot: SaveSnapshot?
    private var pendingDownloads: [UUID: PendingIPADownload] = [:]
    private var scheduledWorkItem: DispatchWorkItem?
    private static let debounceInterval: TimeInterval = 0.15

    private var stateFileURL: URL { baseDirectory.appendingPathComponent("state-v1.json") }
    private var iconsDirectory: URL { baseDirectory.appendingPathComponent("Icons", isDirectory: true) }
    private var profilesDirectory: URL { baseDirectory.appendingPathComponent("Profiles", isDirectory: true) }

    private struct SaveSnapshot: Sendable {
        let customManifestWorkerURLString: String
        let defaultCompression: SigningCompressionMode
        let defaultSigningOptions: SigningOptions
        let languagePreference: AppLanguagePreference
        let knownDeviceUDID: String?
        let boundOrderUDID: String?
        let hasCompletedOnboarding: Bool
        let didSeedOfficialSource: Bool
        let selectedIdentityID: String?
        let selectedProfileUUID: String?
        let apps: [ImportedAppItem]
        let identities: [CertificateIdentity]
        let sources: [SubscribedSource]
    }

    init(baseDirectory: URL? = nil, documentsDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = (try? FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )) ?? FileManager.default.temporaryDirectory
            self.baseDirectory = appSupport.appendingPathComponent("Signa", isDirectory: true)
        }
        if let documentsDirectory {
            self.documentsDirectory = documentsDirectory
        } else {
            self.documentsDirectory = (try? FileManager.default.url(
                for: .documentDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )) ?? self.baseDirectory
        }
    }

    struct LoadedState {
        let customManifestWorkerURLString: String
        let defaultCompression: SigningCompressionMode
        let defaultSigningOptions: SigningOptions
        let languagePreference: AppLanguagePreference
        let knownDeviceUDID: String?
        let boundOrderUDID: String?
        let hasCompletedOnboarding: Bool
        let didSeedOfficialSource: Bool
        let selectedIdentityID: String?
        let selectedProfileUUID: String?
        let apps: [ImportedAppItem]
        let identities: [CertificateIdentity]
        let sources: [SubscribedSource]
    }

    /// Only a genuinely missing file permits first-launch initialization.
    func load(keychainStore: KeychainStoreProtocol) throws -> LoadedState? {
        let data: Data
        do {
            data = try Data(contentsOf: stateFileURL)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let persisted = try decoder.decode(PersistedState.self, from: data)
        guard (1...3).contains(persisted.schemaVersion) else {
            throw LoadError.unsupportedSchema
        }

        let fm = FileManager.default
        let restoredApps: [ImportedAppItem] = persisted.apps.compactMap { record in
            guard let ipaURL = resolveSafeURL(relativePath: record.relativeIPAPath),
                  fm.fileExists(atPath: ipaURL.path) else {
                return nil
            }
            let iconData: Data? = record.relativeIconPath
                .flatMap(resolveSafeURL(relativePath:))
                .flatMap { try? Data(contentsOf: $0) }
            return ImportedAppItem(
                id: record.id,
                displayName: record.displayName,
                bundleIdentifier: record.bundleIdentifier,
                version: record.version,
                fileSizeBytes: record.fileSizeBytes,
                ipaURL: ipaURL,
                iconPNGData: iconData,
                extensions: record.extensions.map(\.model),
                isSigned: record.isSigned,
                signedDate: record.signedDate,
                sourceHostname: record.sourceHostname,
                sourceURL: record.sourceURL,
                sourceVersion: record.sourceVersion,
                lastVerificationReport: record.lastVerificationReport?.model
            )
        }

        let restoredIdentities: [CertificateIdentity] = persisted.identities.compactMap { record in
            let materialKey = CertificateIdentity.materialKey(
                fingerprint: record.sha256Fingerprint, generation: record.materialGeneration
            )
            guard ProvisioningProfile.isSafeStorageUUID(record.sha256Fingerprint),
                  ProvisioningProfile.isSafeStorageUUID(materialKey) else { return nil }
            do {
                guard let existing = try keychainStore.loadSecret(account: "\(materialKey).p12"),
                      !existing.isEmpty else { return nil }
            } catch {
                // Unavailable is not absent. Keep the metadata; signing still requires a successful Keychain read.
                Self.logger.error("Keychain unavailable during restore; retaining certificate metadata.")
            }
            let certDir = profilesDirectory.appendingPathComponent(materialKey, isDirectory: true)
            let parsedProfiles: [ProvisioningProfile] = record.profileUUIDs.compactMap { uuid in
                guard ProvisioningProfile.isSafeStorageUUID(uuid) else { return nil }
                let profileURL = certDir.appendingPathComponent("\(uuid).mobileprovision")
                guard let profile = try? MobileProvisionParser.parse(fileAt: profileURL) else { return nil }
                return profile
            }
            let initialOCSP: OCSPStatus = {
                if let notAfter = record.notAfter, notAfter <= Date() {
                    return .expired
                }
                return record.ocspStatus ?? .unknown(reason: "Not checked")
            }()
            return CertificateIdentity(
                commonName: record.commonName,
                teamID: record.teamID,
                sha1Fingerprint: record.sha1Fingerprint,
                sha256Fingerprint: record.sha256Fingerprint,
                notBefore: record.notBefore,
                notAfter: record.notAfter,
                ocspResponderURLs: record.ocspResponderURLs,
                ocspStatus: initialOCSP,
                ocspCheckedAt: record.ocspCheckedAt,
                profiles: parsedProfiles,
                defaultProfileUUID: record.defaultProfileUUID,
                materialGeneration: record.materialGeneration
            )
        }

        let restoredSources: [SubscribedSource] = persisted.sources.map(\.model)

        let customWorker: String
        if let v2Custom = persisted.customManifestWorkerURLString {
            let trimmed = v2Custom.trimmingCharacters(in: .whitespacesAndNewlines)
            customWorker = (trimmed == SignaDefaults.manifestWorkerURL) ? "" : trimmed
        } else {
            let legacy = (persisted.manifestWorkerURLString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            customWorker = (legacy.isEmpty || legacy == SignaDefaults.manifestWorkerURL) ? "" : legacy
        }

        let inferredOnboardingComplete: Bool
        if let explicit = persisted.hasCompletedOnboarding {
            inferredOnboardingComplete = explicit
        } else {
            inferredOnboardingComplete = !restoredIdentities.isEmpty || !restoredApps.isEmpty || !restoredSources.isEmpty
        }

        return LoadedState(
            customManifestWorkerURLString: customWorker,
            defaultCompression: persisted.defaultCompression,
            defaultSigningOptions: persisted.defaultSigningOptions ?? SigningOptions(),
            languagePreference: persisted.languagePreference,
            knownDeviceUDID: persisted.knownDeviceUDID ?? persisted.boundOrderUDID,
            boundOrderUDID: persisted.boundOrderUDID,
            hasCompletedOnboarding: inferredOnboardingComplete,
            didSeedOfficialSource: persisted.didSeedOfficialSource ?? false,
            selectedIdentityID: persisted.selectedIdentityID,
            selectedProfileUUID: persisted.selectedProfileUUID,
            apps: restoredApps,
            identities: restoredIdentities,
            sources: restoredSources
        )
    }

    func save(
        customManifestWorkerURLString: String,
        defaultCompression: SigningCompressionMode,
        defaultSigningOptions: SigningOptions = SigningOptions(),
        languagePreference: AppLanguagePreference,
        knownDeviceUDID: String?,
        boundOrderUDID: String?,
        hasCompletedOnboarding: Bool,
        didSeedOfficialSource: Bool = false,
        selectedIdentityID: String?,
        selectedProfileUUID: String?,
        apps: [ImportedAppItem],
        identities: [CertificateIdentity],
        sources: [SubscribedSource]
    ) {
        let snapshot = SaveSnapshot(
            customManifestWorkerURLString: customManifestWorkerURLString,
            defaultCompression: defaultCompression,
            defaultSigningOptions: defaultSigningOptions,
            languagePreference: languagePreference,
            knownDeviceUDID: knownDeviceUDID,
            boundOrderUDID: boundOrderUDID,
            hasCompletedOnboarding: hasCompletedOnboarding,
            didSeedOfficialSource: didSeedOfficialSource,
            selectedIdentityID: selectedIdentityID,
            selectedProfileUUID: selectedProfileUUID,
            apps: apps,
            identities: identities,
            sources: sources
        )

        lock.lock()
        pendingSnapshot = snapshot
        scheduledWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.drainPendingSnapshot()
        }
        scheduledWorkItem = work
        lock.unlock()

        ioQueue.asyncAfter(deadline: .now() + Self.debounceInterval, execute: work)
    }

    func flushSync() {
        cancelScheduledWrite()
        ioQueue.sync { self.drainPendingSnapshot() }
    }

    /// Finish a background session after pending writes, without blocking the main thread.
    func flush(completion: @escaping () -> Void) {
        cancelScheduledWrite()
        ioQueue.async {
            self.drainPendingSnapshot()
            DispatchQueue.main.async { completion() }
        }
    }

    private func cancelScheduledWrite() {
        lock.lock()
        scheduledWorkItem?.cancel()
        scheduledWorkItem = nil
        lock.unlock()
    }

    // Register before inserting the app. Batched snapshots keep the normal debounce;
    // a failed write must leave a replayable ticket, not merely finish a callback.
    func acknowledgeWhenSaved(_ download: PendingIPADownload) {
        lock.withLock { pendingDownloads[download.id] = download }
    }

    func removeAppArtifacts(for appID: UUID) {
        // Called only after successful file removal. Do not resurrect an explicit deletion.
        let removed = lock.withLock { pendingDownloads.removeValue(forKey: appID) }
        let iconURL = iconsDirectory.appendingPathComponent("\(appID.uuidString).png")
        ioQueue.async {
            removed?.acknowledge()
            try? FileManager.default.removeItem(at: iconURL)
        }
    }

    private func drainPendingSnapshot() {
        lock.lock()
        let snapshot = pendingSnapshot
        let downloads = pendingDownloads
        pendingSnapshot = nil
        scheduledWorkItem = nil
        lock.unlock()

        guard let snapshot else { return }
        writeSnapshot(snapshot, downloads: downloads)
    }

    private func writeSnapshot(_ snapshot: SaveSnapshot, downloads: [UUID: PendingIPADownload]) {
        let fm = FileManager.default
        try? fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)

        // Resolve each root only if used, once per snapshot rather than once per app.
        lazy var docsPrefix = Self.directoryPrefix(documentsDirectory)
        lazy var basePrefix = Self.directoryPrefix(baseDirectory)
        func relativePath(for url: URL) -> String? {
            let target = url.resolvingSymlinksInPath().standardizedFileURL.path
            if target.hasPrefix(docsPrefix) {
                let relative = String(target.dropFirst(docsPrefix.count))
                return isSafeRelativePath(relative) ? "Documents/\(relative)" : nil
            }
            guard target.hasPrefix(basePrefix) else { return nil }
            let relative = String(target.dropFirst(basePrefix.count))
            return isSafeRelativePath(relative) ? relative : nil
        }

        var preparedIcons = false
        let appRecords: [PersistedAppRecord] = snapshot.apps.compactMap { app in
            guard let relativeIPAPath = relativePath(for: app.ipaURL) else { return nil }
            var relativeIconPath: String?
            if let iconData = app.iconPNGData, !iconData.isEmpty {
                let relIcon = "Icons/\(app.id.uuidString).png"
                let iconURL = baseDirectory.appendingPathComponent(relIcon)
                if fm.fileExists(atPath: iconURL.path) {
                    relativeIconPath = relIcon
                } else {
                    do {
                        if !preparedIcons {
                            try fm.createDirectory(at: iconsDirectory, withIntermediateDirectories: true)
                            preparedIcons = true
                        }
                        try iconData.write(to: iconURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                        relativeIconPath = relIcon
                    } catch {
                        Self.logger.error("Could not save a library icon.")
                    }
                }
            }
            return PersistedAppRecord(
                id: app.id,
                displayName: app.displayName,
                bundleIdentifier: app.bundleIdentifier,
                version: app.version,
                fileSizeBytes: app.fileSizeBytes,
                relativeIPAPath: relativeIPAPath,
                relativeIconPath: relativeIconPath,
                extensions: app.extensions.map(PersistedAppExtension.init),
                isSigned: app.isSigned,
                signedDate: app.signedDate,
                sourceHostname: app.sourceHostname,
                sourceURL: app.sourceURL,
                sourceVersion: app.sourceVersion,
                lastVerificationReport: app.lastVerificationReport.map(PersistedVerificationReport.init)
            )
        }

        let identityRecords = snapshot.identities.map { identity in
            PersistedIdentityRecord(
                commonName: identity.commonName,
                teamID: identity.teamID,
                sha1Fingerprint: identity.sha1Fingerprint,
                sha256Fingerprint: identity.sha256Fingerprint,
                notBefore: identity.notBefore,
                notAfter: identity.notAfter,
                ocspResponderURLs: identity.ocspResponderURLs,
                ocspStatus: identity.ocspStatus,
                ocspCheckedAt: identity.ocspCheckedAt,
                defaultProfileUUID: identity.defaultProfileUUID,
                profileUUIDs: identity.profiles.map(\.uuid),
                materialGeneration: identity.materialGeneration
            )
        }

        let sourceRecords = snapshot.sources.map(PersistedSourceRecord.init)

        let payload = PersistedState(
            // Older apps must not silently drop certificates they cannot resolve.
            schemaVersion: identityRecords.contains { $0.materialGeneration != nil } ? 3 : 2,
            manifestWorkerURLString: nil,
            customManifestWorkerURLString: snapshot.customManifestWorkerURLString,
            defaultCompression: snapshot.defaultCompression,
            defaultSigningOptions: snapshot.defaultSigningOptions,
            languagePreference: snapshot.languagePreference,
            knownDeviceUDID: snapshot.knownDeviceUDID,
            boundOrderUDID: snapshot.boundOrderUDID,
            hasCompletedOnboarding: snapshot.hasCompletedOnboarding,
            didSeedOfficialSource: snapshot.didSeedOfficialSource,
            selectedIdentityID: snapshot.selectedIdentityID,
            selectedProfileUUID: snapshot.selectedProfileUUID,
            apps: appRecords,
            identities: identityRecords,
            sources: sourceRecords
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            let encoded = try encoder.encode(payload)
            try encoded.write(to: stateFileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            if !downloads.isEmpty {
                for record in appRecords {
                    guard let transfer = downloads[record.id], !record.isSigned,
                          record.relativeIPAPath == "Documents/\(transfer.relativePath)" else { continue }
                    transfer.acknowledge()
                    _ = lock.withLock { pendingDownloads.removeValue(forKey: record.id) }
                }
            }
        } catch {
            Self.logger.error("Could not save app state; preserving the previous snapshot.")
        }
    }

    private static func directoryPrefix(_ directory: URL) -> String {
        let path = directory.resolvingSymlinksInPath().standardizedFileURL.path
        return path.hasSuffix("/") ? path : "\(path)/"
    }

    private func resolveSafeURL(relativePath: String) -> URL? {
        guard isSafeRelativePath(relativePath) else { return nil }
        if relativePath.hasPrefix("Documents/") {
            let inner = String(relativePath.dropFirst("Documents/".count))
            guard isSafeRelativePath(inner) else { return nil }
            return documentsDirectory.appendingPathComponent(inner)
        }
        // A migration collision leaves the original in place. Don't silently bind a
        // verified record to an unrelated Documents file with the same name.
        let original = baseDirectory.appendingPathComponent(relativePath)
        if (relativePath.hasPrefix("Library/") || relativePath.hasPrefix("Signed/")),
           !FileManager.default.fileExists(atPath: original.path) {
            return documentsDirectory.appendingPathComponent(relativePath)
        }
        return original
    }

    private func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
}

private struct PersistedState: Codable {
    let schemaVersion: Int
    let manifestWorkerURLString: String?
    let customManifestWorkerURLString: String?
    let defaultCompression: SigningCompressionMode
    let defaultSigningOptions: SigningOptions?
    let languagePreference: AppLanguagePreference
    let knownDeviceUDID: String?
    let boundOrderUDID: String?
    let hasCompletedOnboarding: Bool?
    let didSeedOfficialSource: Bool?
    let selectedIdentityID: String?
    let selectedProfileUUID: String?
    let apps: [PersistedAppRecord]
    let identities: [PersistedIdentityRecord]
    let sources: [PersistedSourceRecord]
}

private struct PersistedAppRecord: Codable {
    let id: UUID
    let displayName: String
    let bundleIdentifier: String
    let version: String
    let fileSizeBytes: Int64
    let relativeIPAPath: String
    let relativeIconPath: String?
    let extensions: [PersistedAppExtension]
    let isSigned: Bool
    let signedDate: Date?
    let sourceHostname: String?
    let sourceURL: URL?
    let sourceVersion: String?
    let lastVerificationReport: PersistedVerificationReport?
}

private struct PersistedAppExtension: Codable {
    let relativePath: String
    let displayName: String
    let bundleIdentifier: String
    let extensionPointIdentifier: String?
    let kind: ExtensionKind

    init(_ info: AppExtensionInfo) {
        self.relativePath = info.relativePath
        self.displayName = info.displayName
        self.bundleIdentifier = info.bundleIdentifier
        self.extensionPointIdentifier = info.extensionPointIdentifier
        self.kind = info.kind
    }

    var model: AppExtensionInfo {
        AppExtensionInfo(
            relativePath: relativePath,
            displayName: displayName,
            bundleIdentifier: bundleIdentifier,
            extensionPointIdentifier: extensionPointIdentifier,
            kind: kind
        )
    }
}

private struct PersistedVerificationReport: Codable {
    let checks: [PersistedVerificationCheck]

    init(_ report: VerificationReport) {
        self.checks = report.checks.map(PersistedVerificationCheck.init)
    }

    var model: VerificationReport {
        VerificationReport(checks: checks.map(\.model))
    }
}

private struct PersistedVerificationCheck: Codable {
    let kindRaw: String
    let outcome: PersistedVerificationOutcome

    init(_ check: VerificationCheck) {
        self.kindRaw = Self.raw(for: check.kind)
        self.outcome = PersistedVerificationOutcome(check.outcome)
    }

    var model: VerificationCheck {
        VerificationCheck(kind: Self.kind(from: kindRaw), outcome: outcome.model)
    }

    private static func raw(for kind: VerificationCheckKind) -> String {
        switch kind {
        case .embeddedProfile: "embeddedProfile"
        case .teamAndCertificate: "teamAndCertificate"
        case .codeSignature: "codeSignature"
        case .profileValidity: "profileValidity"
        case .bundleIdentifierMatch: "bundleIdentifierMatch"
        case .extensionsIntegrity: "extensionsIntegrity"
        case .deviceEligibility: "deviceEligibility"
        }
    }

    private static func kind(from raw: String) -> VerificationCheckKind {
        switch raw {
        case "embeddedProfile": .embeddedProfile
        case "teamAndCertificate": .teamAndCertificate
        case "codeSignature": .codeSignature
        case "profileValidity": .profileValidity
        case "bundleIdentifierMatch": .bundleIdentifierMatch
        case "extensionsIntegrity": .extensionsIntegrity
        default: .deviceEligibility
        }
    }
}

private enum PersistedVerificationOutcome: Codable {
    case passed(detail: String)
    case failed(reason: String, repair: String)
    case unknown(reason: String)
    case notRun

    init(_ outcome: VerificationCheckOutcome) {
        switch outcome {
        case .passed(let detail):
            self = .passed(detail: detail)
        case .failed(let reason, let repair):
            self = .failed(reason: reason, repair: repair)
        case .unknown(let reason):
            self = .unknown(reason: reason)
        case .notRun:
            self = .notRun
        }
    }

    var model: VerificationCheckOutcome {
        switch self {
        case .passed(let detail): .passed(detail: detail)
        case .failed(let reason, let repair): .failed(reason: reason, repair: repair)
        case .unknown(let reason): .unknown(reason: reason)
        case .notRun: .notRun
        }
    }
}

private struct PersistedIdentityRecord: Codable {
    let commonName: String
    let teamID: String
    let sha1Fingerprint: String
    let sha256Fingerprint: String
    let notBefore: Date?
    let notAfter: Date?
    let ocspResponderURLs: [URL]
    let ocspStatus: OCSPStatus?
    let ocspCheckedAt: Date?
    let defaultProfileUUID: String?
    let profileUUIDs: [String]
    let materialGeneration: UUID?
}

private struct PersistedSourceRecord: Codable {
    let feedURL: URL
    let hostname: String
    let name: String
    let subtitle: String?
    let lastRefreshedAt: Date?
    let lastError: String?
    let feed: PersistedParsedSourceFeed?

    init(_ source: SubscribedSource) {
        self.feedURL = source.feedURL
        self.hostname = source.hostname
        self.name = source.name
        self.subtitle = source.subtitle
        self.lastRefreshedAt = source.lastRefreshedAt
        self.lastError = source.lastError
        self.feed = source.feed.map(PersistedParsedSourceFeed.init)
    }

    var model: SubscribedSource {
        SubscribedSource(
            feedURL: feedURL,
            hostname: hostname,
            name: name,
            subtitle: subtitle,
            lastRefreshedAt: lastRefreshedAt,
            lastError: lastError,
            feed: feed?.model
        )
    }
}

private struct PersistedParsedSourceFeed: Codable {
    let sourceURL: URL
    let sourceHostname: String
    let name: String
    let subtitle: String?
    let iconURL: URL?
    let detectedFormat: SourceFeedFormat
    let compatibility: PersistedSourceCompatibility
    let apps: [PersistedSourceAppEntry]
    let dylibs: [PersistedSourceDylibEntry]
    let identifier: String?
    let descriptionText: String?
    let headerURL: URL?
    let tintColorHex: String?
    let websiteURL: URL?
    let isNSFW: Bool?
    let featuredAppIDs: [String]?
    let news: [SourceNewsItem]?

    init(_ feed: ParsedSourceFeed) {
        self.sourceURL = feed.sourceURL
        self.sourceHostname = feed.sourceHostname
        self.name = feed.name
        self.subtitle = feed.subtitle
        self.iconURL = feed.iconURL
        self.detectedFormat = feed.detectedFormat
        self.compatibility = PersistedSourceCompatibility(feed.compatibility)
        self.apps = feed.apps.map(PersistedSourceAppEntry.init)
        self.dylibs = feed.dylibs.map(PersistedSourceDylibEntry.init)
        self.identifier = feed.identifier
        self.descriptionText = feed.descriptionText
        self.headerURL = feed.headerURL
        self.tintColorHex = feed.tintColorHex
        self.websiteURL = feed.websiteURL
        self.isNSFW = feed.isNSFW
        self.featuredAppIDs = feed.featuredAppIDs
        self.news = feed.news
    }

    var model: ParsedSourceFeed {
        ParsedSourceFeed(
            sourceURL: sourceURL,
            sourceHostname: sourceHostname,
            name: name,
            subtitle: subtitle,
            iconURL: iconURL,
            detectedFormat: detectedFormat,
            compatibility: compatibility.model,
            apps: apps.map(\.model),
            dylibs: dylibs.map(\.model),
            identifier: identifier,
            descriptionText: descriptionText,
            headerURL: headerURL,
            tintColorHex: tintColorHex,
            websiteURL: websiteURL,
            isNSFW: isNSFW ?? false,
            featuredAppIDs: featuredAppIDs ?? [],
            news: news ?? []
        )
    }
}

private enum PersistedSourceCompatibility: Codable {
    case full
    case partial(skippedCount: Int, reasons: [String])
    case empty

    init(_ status: SourceCompatibilityStatus) {
        switch status {
        case .full:
            self = .full
        case .partial(let count, let reasons):
            self = .partial(skippedCount: count, reasons: reasons)
        case .empty:
            self = .empty
        }
    }

    var model: SourceCompatibilityStatus {
        switch self {
        case .full: .full
        case .partial(let count, let reasons): .partial(skippedCount: count, reasons: reasons)
        case .empty: .empty
        }
    }
}

private struct PersistedSourceAppEntry: Codable {
    let name: String
    let bundleIdentifier: String
    let version: String
    let versionDate: String?
    let sizeBytes: Int64?
    let downloadURL: URL
    let iconURL: URL?
    let developerName: String?
    let subtitle: String?
    let localizedDescription: String?
    let versionDescription: String?
    let sourceURL: URL
    let sourceHostname: String
    let sourceName: String
    let category: String?
    let tintColorHex: String?
    let minOSVersion: String?
    let screenshotURLs: [URL]?
    let versions: [SourceAppVersion]?
    let permissions: SourceAppPermissions?

    init(_ entry: SourceAppEntry) {
        self.name = entry.name
        self.bundleIdentifier = entry.bundleIdentifier
        self.version = entry.version
        self.versionDate = entry.versionDate
        self.sizeBytes = entry.sizeBytes
        self.downloadURL = entry.downloadURL
        self.iconURL = entry.iconURL
        self.developerName = entry.developerName
        self.subtitle = entry.subtitle
        self.localizedDescription = entry.localizedDescription
        self.versionDescription = entry.versionDescription
        self.sourceURL = entry.sourceURL
        self.sourceHostname = entry.sourceHostname
        self.sourceName = entry.sourceName
        self.category = entry.category
        self.tintColorHex = entry.tintColorHex
        self.minOSVersion = entry.minOSVersion
        self.screenshotURLs = entry.screenshotURLs
        self.versions = entry.versions
        self.permissions = entry.permissions
    }

    var model: SourceAppEntry {
        SourceAppEntry(
            name: name,
            bundleIdentifier: bundleIdentifier,
            version: version,
            versionDate: versionDate,
            sizeBytes: sizeBytes,
            downloadURL: downloadURL,
            iconURL: iconURL,
            developerName: developerName,
            subtitle: subtitle,
            localizedDescription: localizedDescription,
            versionDescription: versionDescription,
            sourceURL: sourceURL,
            sourceHostname: sourceHostname,
            sourceName: sourceName,
            category: category,
            tintColorHex: tintColorHex,
            minOSVersion: minOSVersion,
            screenshotURLs: screenshotURLs ?? [],
            versions: versions ?? [],
            permissions: permissions
        )
    }
}

private struct PersistedSourceDylibEntry: Codable {
    let name: String
    let version: String?
    let downloadURL: URL
    let localizedDescription: String?
    let sourceHostname: String

    init(_ entry: SourceDylibEntry) {
        self.name = entry.name
        self.version = entry.version
        self.downloadURL = entry.downloadURL
        self.localizedDescription = entry.localizedDescription
        self.sourceHostname = entry.sourceHostname
    }

    var model: SourceDylibEntry {
        SourceDylibEntry(
            name: name,
            version: version,
            downloadURL: downloadURL,
            localizedDescription: localizedDescription,
            sourceHostname: sourceHostname
        )
    }
}
