import CryptoKit
import Foundation
import Observation
import os
import SignaCore
import SignaEngine
import SignaInstall
#if canImport(UIKit)
import UIKit
#endif

public enum CertificateImportError: LocalizedError, Equatable {
    case profileDoesNotMatchCertificate(profileName: String)
    case profileTeamMismatch(profileName: String, expectedTeam: String)
    case unsafeProfileUUID(String)

    public var errorDescription: String? {
        switch self {
        case .profileDoesNotMatchCertificate(let name):
            "Provisioning profile '\(name)' does not match the imported certificate."
        case .profileTeamMismatch(let name, let team):
            "Provisioning profile '\(name)' does not belong to Team '\(team)'."
        case .unsafeProfileUUID(let uuid):
            "Provisioning profile UUID '\(uuid)' contains unsupported characters."
        }
    }
}

public enum SignaNetworkError: LocalizedError, Equatable {
    case httpStatus(Int)

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code):
            "Server returned HTTP \(code)."
        }
    }
}

public enum LocalOTAInstallError: LocalizedError, Equatable {
    case unverifiedPackage
    case signingInProgress

    public var errorDescription: String? {
        switch self {
        case .unverifiedPackage:
            "Only signed apps that passed post-sign verification can be installed."
        case .signingInProgress:
            "Wait for the active signing job to finish before installing another app."
        }
    }
}

public enum AddSourceOutcome: Equatable, Sendable {
    case duplicate(existingID: String)
    case started(pendingID: UUID)
}

public enum IPAImportFailure: Equatable, Sendable {
    case invalidIPA
    case downloadFailed
    case fileImportFailed
}

private final class LockedStringBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    init(_ initialValue: String? = nil) {
        self.value = initialValue
    }

    func get() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: String?) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }
}

public struct PendingSigningEngine: SignaSigningEngineProtocol {
    public init() {}

    public func sign(
        _ request: SigningRequest,
        jobID: UUID,
        onProgress: @escaping @Sendable (SigningJobSnapshot) -> Void
    ) async throws -> SigningJobSnapshot {
        throw SigningEngineError.engineUnavailable
    }

    public func cancel(jobID: UUID) async {}
}

@MainActor
@Observable
public final class SignaAppViewModel {
    public var selectedTab: SignaTab = .apps
    public var libraryFilter: AppLibraryFilter = .library

    // Onboarding state
    public var hasCompletedOnboarding: Bool = false {
        didSet { persistState() }
    }
    private var didSeedOfficialSource: Bool = false

    // Apps & signing state
    public var apps: [ImportedAppItem] = [] {
        didSet { persistState() }
    }
    public var activeIPAImport: IPAImportProgress? {
        didSet {
            syncLiveActivity()
        }
    }
    private var activeImportTask: Task<Void, Never>?
    private var activeImportRunToken: UUID?
    private var activeImportCleanupDirectory: URL?
    public var isImportingIPA: Bool {
        activeIPAImport != nil
    }
    public var isSigningInProgress: Bool {
        activeSigningTask != nil
    }
    public var activeSigningJob: SigningJobSnapshot? {
        didSet {
            syncLiveActivity()
        }
    }

    // Sources state (zero built-in feeds by design)
    public var sources: [SubscribedSource] = [] {
        didSet { persistState() }
    }
    public var pendingSourceAdds: [PendingSourceAdd] = []
    public var refreshingSourceIDs: Set<String> = []
    public var sourceSearchQuery: String = ""
    public var activeDownloads: [String: SourceDownloadState] = [:]
    public var downloadErrors: [String: String] = [:]

    // Certificates & profiles state
    public var identities: [CertificateIdentity] = [] {
        didSet { persistState() }
    }
    public var selectedIdentityID: String? {
        didSet { persistState() }
    }
    public var selectedProfileUUID: String? {
        didSet { persistState() }
    }
    public var pendingProviderDeepLink: CertSyncDeepLink?
    public var isSyncingCertificate: Bool = false
    public var isDownloadingSourceApp: Bool {
        !activeDownloads.isEmpty
    }

    // Settings state (single Worker mode only)
    public var installMode: OTAInstallMode = .localZeroUpload
    public var customManifestWorkerURLString: String = "" {
        didSet { persistState() }
    }
    public var effectiveManifestWorkerURLString: String {
        let trimmed = customManifestWorkerURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? SignaDefaults.manifestWorkerURL : trimmed
    }
    public var manifestWorkerURLString: String {
        get { effectiveManifestWorkerURLString }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            customManifestWorkerURLString = (trimmed == SignaDefaults.manifestWorkerURL) ? "" : trimmed
        }
    }
    public var relayConsentGrantedForHosts: Set<String> = []
    public var defaultCompression: SigningCompressionMode = .fastLocalOTA {
        didSet { persistState() }
    }
    public var defaultSigningOptions: SigningOptions = SigningOptions() {
        didSet { persistState() }
    }
    public var languagePreference: AppLanguagePreference = .system {
        didSet { persistState() }
    }
    public var boundOrderUDID: String? {
        didSet {
            if let bound = boundOrderUDID, !bound.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                knownDeviceUDID = bound
            }
            persistState()
        }
    }
    public var knownDeviceUDID: String? {
        didSet {
            deviceUDIDBox.set(knownDeviceUDID)
            persistState()
        }
    }
    public var storageBreakdown: StorageUsageBreakdown = StorageUsageBreakdown()
    public var cacheSizeBytes: Int64 = 0
    /// Session-scoped 429 cooldown deadline (not persisted to disk).
    public var orderImportRateLimitUntil: Date?

    // Local Zero-Upload OTA install state
    public var otaRequestLogs: [RequestLogEntry] = []
    public var isServingLocalOTA: Bool = false
    public var lastOTAInstallURL: URL?

    // Error feedback
    public var lastBannerError: String?
    public var lastIPAImportFailure: IPAImportFailure?

    private let signingEngine: SignaSigningEngineProtocol
    private let keychainStore: KeychainStoreProtocol
    private let syncClient: CertSyncProviderClient
    private let stateStore: SignaStateStore?
    private var isRestoringState = false
    private var didTriggerLaunchSourceRefresh = false
    private var loopbackServer: LoopbackHTTPServer?
    private let liveActivityController = SignaLiveActivityController()
    private let deviceUDIDBox: LockedStringBox
    private var activeSigningTask: Task<Void, Never>?
    private var downloadActivityID: UUID?
    private var otaSessionToken: UUID?
    private var otaTimeoutTask: Task<Void, Never>?
    private var pendingDownloadContexts: [String: SourceDownloadContext] = [:]
    private var storageRefreshGeneration: UInt64 = 0
    private static let localOTAHostingTimeoutSeconds: Int = 180
    #if canImport(UIKit)
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    #endif

    private struct SourceDownloadContext {
        let entry: SourceAppEntry
        let version: String
    }

    public convenience init(
        signingEngine: SignaSigningEngineProtocol? = nil,
        keychainStore: KeychainStoreProtocol = KeychainCertificateStore(),
        syncClient: CertSyncProviderClient = CertSyncProviderClient(),
        enablePersistence: Bool? = nil
    ) {
        let shouldPersist = enablePersistence ?? (signingEngine == nil)
        if shouldPersist {
            Self.prepareSharedDocumentsDirectoriesAndMigrateLegacy()
        }
        self.init(
            signingEngine: signingEngine,
            keychainStore: keychainStore,
            syncClient: syncClient,
            stateStore: shouldPersist ? SignaStateStore() : nil
        )
        if shouldPersist {
            if stateStore != nil { seedOfficialSourceIfNeeded() }
            wireBackgroundDownloadCallbacks()
            refreshStorageUsage()
        }
    }

    init(
        signingEngine: SignaSigningEngineProtocol?,
        keychainStore: KeychainStoreProtocol,
        syncClient: CertSyncProviderClient = CertSyncProviderClient(),
        stateStore: SignaStateStore?
    ) {
        let udidBox = LockedStringBox()
        self.deviceUDIDBox = udidBox
        self.keychainStore = keychainStore
        self.syncClient = syncClient
        self.signingEngine = signingEngine ?? SignaSigningEngine(
            keychainStore: keychainStore,
            deviceUDIDProvider: { udidBox.get() }
        )

        let loaded: SignaStateStore.LoadedState?
        do {
            loaded = try stateStore?.load(keychainStore: keychainStore)
            self.stateStore = stateStore
        } catch {
            // Never let a seed, didSet or background flush replace an unreadable snapshot.
            self.stateStore = nil
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.signa.app", category: "StateStore")
                .error("State restore failed. Writes disabled until next launch.")
            return
        }

        if let loaded {
            isRestoringState = true
            defer { isRestoringState = false }
            customManifestWorkerURLString = loaded.customManifestWorkerURLString
            defaultCompression = loaded.defaultCompression
            defaultSigningOptions = loaded.defaultSigningOptions
            languagePreference = loaded.languagePreference
            boundOrderUDID = loaded.boundOrderUDID
            knownDeviceUDID = loaded.knownDeviceUDID ?? loaded.boundOrderUDID
            udidBox.set(knownDeviceUDID)
            hasCompletedOnboarding = loaded.hasCompletedOnboarding
            didSeedOfficialSource = loaded.didSeedOfficialSource
            identities = loaded.identities
            selectedIdentityID = loaded.selectedIdentityID
            selectedProfileUUID = loaded.selectedProfileUUID
            apps = loaded.apps
            sources = loaded.sources
        }
    }

    public static func isCurrentAppBundleIdentifier(_ bundleIdentifier: String) -> Bool {
        guard let hostID = Bundle.main.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !hostID.isEmpty else {
            return false
        }
        let candidate = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        return !candidate.isEmpty && candidate.caseInsensitiveCompare(hostID) == .orderedSame
    }

    private func seedOfficialSourceIfNeeded() {
        guard !didSeedOfficialSource else { return }
        didSeedOfficialSource = true
        let officialURL = SignaDefaults.officialSourceURL
        if !sources.contains(where: { $0.feedURL == officialURL }) {
            let official = SubscribedSource(
                feedURL: officialURL,
                hostname: officialURL.host ?? "udidsign.com",
                name: "Signa Official Source",
                subtitle: "Official releases of Signa",
                lastRefreshedAt: nil,
                lastError: nil,
                feed: nil
            )
            sources.append(official)
            let officialID = official.id
            Task { @MainActor [weak self] in
                await self?.refreshSource(id: officialID)
            }
        }
        persistState()
    }

    private func wireBackgroundDownloadCallbacks() {
        let manager = BackgroundIPADownloadManager.shared
        manager.onProgress = { [weak self] key, bytesWritten, totalExpected in
            guard let self else { return }
            let fraction: Double? = totalExpected > 0 ? min(max(Double(bytesWritten) / Double(totalExpected), 0), 1) : nil
            if var state = self.activeDownloads[key] {
                state.bytesWritten = bytesWritten
                state.totalBytesExpected = totalExpected
                state.fractionCompleted = fraction
                self.activeDownloads[key] = state
                self.syncLiveActivity()
            }
        }
        manager.onComplete = { [weak self] key, stagedFileURL in
            guard let self else { return }
            let ctx = self.pendingDownloadContexts.removeValue(forKey: key)
            self.activeDownloads.removeValue(forKey: key)
            self.downloadErrors.removeValue(forKey: key)
            if !self.activeDownloads.isEmpty {
                self.syncLiveActivity()
            }
            Task { @MainActor [weak self] in
                guard let self else {
                    try? FileManager.default.removeItem(at: stagedFileURL)
                    return
                }
                defer {
                    if FileManager.default.fileExists(atPath: stagedFileURL.path) {
                        try? FileManager.default.removeItem(at: stagedFileURL)
                    }
                }
                do {
                    let metadata = ctx.map { (hostname: $0.entry.sourceHostname, sourceURL: $0.entry.sourceURL, version: $0.version) }
                    let imported = try await self.importIPA(
                        from: stagedFileURL,
                        moveStagedFile: true,
                        showImportCard: false,
                        sourceMetadata: metadata
                    )
                    self.syncLiveActivity(completedDownloadName: ctx?.entry.name ?? imported.displayName)
                    SignaHaptics.downloadCompleted()
                } catch {
                    self.downloadErrors[key] = error.localizedDescription
                    self.lastBannerError = error.localizedDescription
                    self.syncLiveActivity(failedDownloadName: ctx?.entry.name)
                    SignaHaptics.downloadFailed()
                }
            }
        }
        manager.onFailure = { [weak self] key, error in
            guard let self else { return }
            let ctx = self.pendingDownloadContexts.removeValue(forKey: key)
            self.activeDownloads.removeValue(forKey: key)
            self.downloadErrors[key] = error.localizedDescription
            self.lastBannerError = error.localizedDescription
            self.syncLiveActivity(failedDownloadName: ctx?.entry.name)
            SignaHaptics.downloadFailed()
        }
    }

    private func syncLiveActivity(
        completedDownloadName: String? = nil,
        failedDownloadName: String? = nil
    ) {
        // Priority 1: Active signing or local OTA install job
        if let job = activeSigningJob, job.phase != .install || isServingLocalOTA {
            downloadActivityID = nil
            liveActivityController.sync(with: job)
            return
        }

        // Priority 2: Active Sources download
        if let dl = activeDownloads.values.min(by: { $0.key < $1.key }) {
            let activityID = downloadActivityID ?? UUID()
            downloadActivityID = activityID
            let state = SignaLiveActivityState(
                appName: dl.bundleIdentifier,
                phase: .download,
                fractionCompleted: dl.fractionCompleted ?? 0,
                isVerified: false,
                hasSignedPackage: false,
                sentToiOS: false,
                hasFailed: false,
                isIndeterminate: dl.fractionCompleted == nil
            )
            liveActivityController.sync(state: state, jobID: activityID)
            return
        }

        // Priority 3: Active IPA import
        if let imp = activeIPAImport {
            let activityID = downloadActivityID ?? imp.id
            downloadActivityID = activityID
            let state = SignaLiveActivityState(
                appName: imp.fileName,
                phase: .download,
                fractionCompleted: imp.fractionCompleted ?? 0,
                isVerified: false,
                hasSignedPackage: false,
                sentToiOS: false,
                hasFailed: false,
                isIndeterminate: imp.fractionCompleted == nil
            )
            liveActivityController.sync(state: state, jobID: activityID)
            return
        }

        // Terminal download notifications (auto-dismiss cleanly)
        if let name = completedDownloadName {
            let activityID = downloadActivityID ?? UUID()
            downloadActivityID = nil
            let state = SignaLiveActivityState(
                appName: name,
                phase: .download,
                fractionCompleted: 1,
                isVerified: true,
                hasSignedPackage: false,
                sentToiOS: false,
                hasFailed: false,
                isIndeterminate: false
            )
            liveActivityController.sync(state: state, jobID: activityID, autoDismissAfterSeconds: 5)
            return
        }

        if let name = failedDownloadName {
            let activityID = downloadActivityID ?? UUID()
            downloadActivityID = nil
            let state = SignaLiveActivityState(
                appName: name,
                phase: .download,
                fractionCompleted: 0,
                isVerified: false,
                hasSignedPackage: false,
                sentToiOS: false,
                hasFailed: true,
                isIndeterminate: false
            )
            liveActivityController.sync(state: state, jobID: activityID, autoDismissAfterSeconds: 8)
            return
        }

        downloadActivityID = nil
        liveActivityController.endImmediately()
    }

    private func persistState() {
        guard !isRestoringState, let stateStore else { return }
        stateStore.save(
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
    }

    public func flushPersistence() {
        stateStore?.flushSync()
    }

    public func completeOnboarding() {
        hasCompletedOnboarding = true
    }

    public var filteredApps: [ImportedAppItem] {
        switch libraryFilter {
        case .library:
            apps.filter { !$0.isSigned }
        case .signed:
            apps.filter(\.isSigned)
        }
    }

    public var selectedIdentity: CertificateIdentity? {
        if let selectedIdentityID, let match = identities.first(where: { $0.id == selectedIdentityID }) {
            return match
        }
        return identities.first
    }

    public var selectedProfile: ProvisioningProfile? {
        guard let identity = selectedIdentity else { return nil }
        if let selectedProfileUUID, let match = identity.profiles.first(where: { $0.uuid == selectedProfileUUID }) {
            return match
        }
        if let defaultUUID = identity.defaultProfileUUID,
           let match = identity.profiles.first(where: { $0.uuid == defaultUUID }) {
            return match
        }
        return identity.profiles.first
    }

    public var sourceConflicts: [String: [SourceAppCandidate]] {
        let parsedFeeds = sources.compactMap(\.feed)
        return SourceConflictDetector.findConflicts(in: parsedFeeds)
    }

    public var searchableSourceApps: [SourceAppEntry] {
        let allApps = sources.compactMap(\.feed).flatMap(\.apps)
        let query = sourceSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return allApps }
        return allApps.filter {
            $0.name.lowercased().contains(query)
                || $0.bundleIdentifier.lowercased().contains(query)
                || $0.sourceHostname.lowercased().contains(query)
        }
    }

    public var availableUpdates: [(entry: SourceAppEntry, existing: ImportedAppItem)] {
        guard !apps.isEmpty else { return [] }
        var seen = Set<UUID>()
        var results: [(SourceAppEntry, ImportedAppItem)] = []
        for source in sources {
            guard let appsInFeed = source.feed?.apps else { continue }
            for entry in appsInFeed {
                if case .updateAvailable(let existing) = libraryMatch(for: entry),
                   seen.insert(existing.id).inserted {
                    results.append((entry, existing))
                }
            }
        }
        return results
    }

    public func libraryMatch(for entry: SourceAppEntry) -> SourceLibraryMatch {
        let library = apps
        guard !library.isEmpty else { return .notDownloaded }
        let bundleID = entry.bundleIdentifier.lowercased()
        var olderIndex: Int?
        var manualIndex: Int?
        for (index, item) in library.enumerated() where !item.isSigned {
            guard item.bundleIdentifier.lowercased() == bundleID else { continue }
            guard let origin = item.sourceURL else {
                // A file or direct URL has no proven feed. It can be opened, not auto-updated.
                if manualIndex == nil { manualIndex = index }
                continue
            }
            guard origin == entry.sourceURL else { continue }
            let version = item.sourceVersion ?? item.version
            if entry.version.compare(version, options: .numeric) != .orderedDescending {
                return .inLibrary(item)
            }
            // A more recent manual downgrade must not hide an already present current copy.
            if olderIndex == nil { olderIndex = index }
        }
        if let olderIndex { return .updateAvailable(existing: library[olderIndex]) }
        if let manualIndex { return .inLibrary(library[manualIndex]) }
        return .notDownloaded
    }

    public func preflightAdvice(for app: ImportedAppItem, profile: ProvisioningProfile) -> AppexPreflightAdvice {
        let allProfiles = identities.flatMap(\.profiles)
        return SigningPreflightAdvisor.evaluate(
            extensions: app.extensions,
            selectedProfile: profile,
            availableProfiles: allProfiles
        )
    }

    public func selectProfile(identityID: String, profileUUID: String) {
        selectedIdentityID = identityID
        selectedProfileUUID = profileUUID
    }

    public func previewSourceFeed(from rawURL: String) async throws -> ParsedSourceFeed {
        let url = try UniversalSourceParser.validateHTTPSURL(rawURL)
        let data = try await fetchSourceData(from: url)
        return try UniversalSourceParser.parse(data: data, sourceURL: url)
    }

    private func fetchSourceData(from url: URL) async throws -> Data {
        let delegate = SignaHTTPSOnlyRedirectDelegate()
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            if let blocked = delegate.blockedInsecureRedirectURL {
                throw SourceParserError.insecureSchemeBlocked(blocked)
            }
            throw error
        }
        if let blocked = delegate.blockedInsecureRedirectURL {
            throw SourceParserError.insecureSchemeBlocked(blocked)
        }
        guard let http = response as? HTTPURLResponse else {
            throw SignaNetworkError.httpStatus(0)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SignaNetworkError.httpStatus(http.statusCode)
        }
        if let finalURL = response.url, finalURL.scheme?.lowercased() != "https" {
            throw SourceParserError.insecureSchemeBlocked(finalURL.absoluteString)
        }
        return data
    }

    /// Direct Add Source (no preview step): validates HTTPS synchronously, adds a compact pending row,
    /// and resolves into either a subscribed source card or an inline single-row retry icon.
    @discardableResult
    public func addSource(rawURL: String) throws -> AddSourceOutcome {
        let url = try UniversalSourceParser.validateHTTPSURL(rawURL)
        if let existing = sources.first(where: { $0.feedURL == url }) {
            return .duplicate(existingID: existing.id)
        }
        if let pending = pendingSourceAdds.first(where: { $0.feedURL == url }) {
            if case .failed = pending.status {
                retryPendingSourceAdd(id: pending.id)
            }
            return .started(pendingID: pending.id)
        }
        let host = url.host ?? url.absoluteString
        let pending = PendingSourceAdd(feedURL: url, hostname: host, status: .adding)
        pendingSourceAdds.insert(pending, at: 0)
        Task { await performPendingSourceAdd(id: pending.id, url: url) }
        return .started(pendingID: pending.id)
    }

    public func retryPendingSourceAdd(id: UUID) {
        guard let idx = pendingSourceAdds.firstIndex(where: { $0.id == id }),
              case .failed = pendingSourceAdds[idx].status else { return }
        let url = pendingSourceAdds[idx].feedURL
        pendingSourceAdds[idx].status = .adding
        Task { await performPendingSourceAdd(id: id, url: url) }
    }

    public func removePendingSourceAdd(id: UUID) {
        pendingSourceAdds.removeAll { $0.id == id }
    }

    private func performPendingSourceAdd(id: UUID, url: URL) async {
        guard pendingSourceAdds.contains(where: { $0.id == id }) else { return }
        do {
            let data = try await fetchSourceData(from: url)
            try finishPendingSourceAdd(id: id, data: data)
        } catch {
            guard let idx = pendingSourceAdds.firstIndex(where: { $0.id == id }) else { return }
            pendingSourceAdds[idx].status = .failed(error.localizedDescription)
        }
    }

    func finishPendingSourceAdd(id: UUID, data: Data) throws {
        // A removed request must not consume a later add of the same URL.
        guard let index = pendingSourceAdds.firstIndex(where: { $0.id == id }) else { return }
        let feed = try UniversalSourceParser.parse(data: data, sourceURL: pendingSourceAdds[index].feedURL)
        pendingSourceAdds.remove(at: index)
        guard !sources.contains(where: { $0.feedURL == feed.sourceURL }) else { return }
        sources.insert(
            SubscribedSource(
                feedURL: feed.sourceURL,
                hostname: feed.sourceHostname,
                name: feed.name,
                subtitle: feed.subtitle,
                lastRefreshedAt: Date(),
                lastError: nil,
                feed: feed
            ),
            at: 0
        )
    }

    public func subscribe(to feed: ParsedSourceFeed) {
        guard !sources.contains(where: { $0.feedURL == feed.sourceURL }) else { return }
        sources.append(
            SubscribedSource(
                feedURL: feed.sourceURL,
                hostname: feed.sourceHostname,
                name: feed.name,
                subtitle: feed.subtitle,
                lastRefreshedAt: Date(),
                lastError: nil,
                feed: feed
            )
        )
    }

    public func removeSource(id: String) {
        sources.removeAll { $0.id == id }
    }

    private static func isOfflineNetworkError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            return true
        default:
            return false
        }
    }

    public func refreshSource(id: String, silentOfflineFailure: Bool = false) async {
        guard let url = sources.first(where: { $0.id == id })?.feedURL else { return }
        guard !refreshingSourceIDs.contains(id) else { return }
        refreshingSourceIDs.insert(id)
        defer { refreshingSourceIDs.remove(id) }
        do {
            let feed = try await previewSourceFeed(from: url.absoluteString)
            guard let currentIdx = sources.firstIndex(where: { $0.id == id }) else { return }
            sources[currentIdx].name = feed.name
            sources[currentIdx].subtitle = feed.subtitle
            sources[currentIdx].feed = feed
            sources[currentIdx].lastRefreshedAt = Date()
            sources[currentIdx].lastError = nil
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
                return
            }
            if silentOfflineFailure, Self.isOfflineNetworkError(error) {
                return
            }
            // Preserve the last snapshot and expose the compact amber retry state.
            guard let currentIdx = sources.firstIndex(where: { $0.id == id }) else { return }
            sources[currentIdx].lastError = error.localizedDescription
        }
    }

    public func refreshAllSources(silentOfflineFailure: Bool = false) async {
        let ids = sources.map(\.id)
        guard !ids.isEmpty else { return }
        let maxConcurrent = 4
        await withTaskGroup(of: Void.self) { group in
            var nextIndex = 0
            while nextIndex < min(maxConcurrent, ids.count) {
                let id = ids[nextIndex]
                nextIndex += 1
                group.addTask { await self.refreshSource(id: id, silentOfflineFailure: silentOfflineFailure) }
            }
            while await group.next() != nil, nextIndex < ids.count {
                let id = ids[nextIndex]
                nextIndex += 1
                group.addTask { await self.refreshSource(id: id, silentOfflineFailure: silentOfflineFailure) }
            }
        }
    }

    public func refreshSourcesOnLaunchIfNeeded() async {
        guard !didTriggerLaunchSourceRefresh else { return }
        didTriggerLaunchSourceRefresh = true
        guard !sources.isEmpty else { return }
        await refreshAllSources(silentOfflineFailure: true)
    }

    public func handleIncomingURL(_ url: URL) {
        if url.scheme?.lowercased() == "signa" {
            if url.host?.lowercased() == "signing-activity" {
                selectedTab = .apps
                if !isSigningInProgress {
                    libraryFilter = .library
                }
                lastBannerError = nil
                return
            }
            do {
                let link = try CertSyncProviderClient.parseDeepLink(url)
                pendingProviderDeepLink = link
                selectedTab = .certificates
                lastBannerError = nil
            } catch {
                lastBannerError = error.localizedDescription
            }
            return
        }
        if url.isFileURL && url.pathExtension.lowercased() == "ipa" {
            startBackgroundIPAImport(from: url)
        }
    }

    public func downloadKey(for entry: SourceAppEntry, version: String? = nil) -> String {
        "\(entry.sourceHostname)::\(entry.bundleIdentifier)::\(version ?? entry.version)"
    }

    public func activeDownload(for entry: SourceAppEntry, version: String? = nil) -> SourceDownloadState? {
        activeDownloads[downloadKey(for: entry, version: version)]
    }

    public func startSourceDownload(entry: SourceAppEntry, version selectedVersion: SourceAppVersion? = nil) {
        let ver = selectedVersion?.version ?? entry.version
        let dlURL = selectedVersion?.downloadURL ?? entry.downloadURL
        let key = downloadKey(for: entry, version: ver)
        guard activeDownloads[key] == nil else { return }
        downloadErrors.removeValue(forKey: key)
        let state = SourceDownloadState(
            key: key,
            bundleIdentifier: entry.bundleIdentifier,
            version: ver,
            sourceHostname: entry.sourceHostname,
            fractionCompleted: nil,
            bytesWritten: 0,
            totalBytesExpected: selectedVersion?.sizeBytes ?? entry.sizeBytes ?? -1
        )
        activeDownloads[key] = state
        pendingDownloadContexts[key] = SourceDownloadContext(entry: entry, version: ver)
        syncLiveActivity()
        do {
            try BackgroundIPADownloadManager.shared.startDownload(key: key, from: dlURL)
            SignaHaptics.downloadStarted()
        } catch {
            pendingDownloadContexts.removeValue(forKey: key)
            activeDownloads.removeValue(forKey: key)
            downloadErrors[key] = error.localizedDescription
            lastBannerError = error.localizedDescription
            syncLiveActivity(failedDownloadName: entry.name)
            SignaHaptics.downloadFailed()
        }
    }

    public func cancelSourceDownload(key: String) {
        BackgroundIPADownloadManager.shared.cancelDownload(key: key)
        pendingDownloadContexts.removeValue(forKey: key)
        activeDownloads.removeValue(forKey: key)
        syncLiveActivity()
        SignaHaptics.downloadCancelled()
    }

    @discardableResult
    public func downloadAppFromSource(_ entry: SourceAppEntry) async throws -> ImportedAppItem {
        try await importIPA(
            from: entry.downloadURL,
            sourceMetadata: (hostname: entry.sourceHostname, sourceURL: entry.sourceURL, version: entry.version)
        )
    }

    @discardableResult
    public func importCertificateFiles(
        p12URL: URL,
        password: String,
        profileURLs: [URL]
    ) async throws -> CertificateIdentity {
        let p12Access = p12URL.startAccessingSecurityScopedResource()
        defer {
            if p12Access { p12URL.stopAccessingSecurityScopedResource() }
        }
        let p12Data = try Data(contentsOf: p12URL)

        var profilePayloads: [Data] = []
        for url in profileURLs {
            let profAccess = url.startAccessingSecurityScopedResource()
            defer {
                if profAccess { url.stopAccessingSecurityScopedResource() }
            }
            profilePayloads.append(try Data(contentsOf: url))
        }

        return try ingestCertificate(p12Data: p12Data, password: password, profilePayloads: profilePayloads)
    }

    @discardableResult
    public func importCertificateBundleZIP(
        from zipURL: URL,
        password: String
    ) async throws -> CertificateIdentity {
        let didAccess = zipURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { zipURL.stopAccessingSecurityScopedResource() }
        }
        let extracted = try CertificateArchiveExtractor.extract(from: zipURL)
        return try ingestCertificate(
            p12Data: extracted.p12Data,
            password: password,
            profilePayloads: extracted.profiles.map(\.data)
        )
    }

    @discardableResult
    public func removeIdentity(id: String) -> Bool {
        guard let idx = identities.firstIndex(where: { $0.id == id }) else { return false }
        lastBannerError = nil
        do {
            let directory = try managedProfilesDirectory(for: id, create: false)
            try keychainStore.deleteSecret(account: "\(id).p12")
            try keychainStore.deleteSecret(account: "\(id).password")
            do {
                try FileManager.default.removeItem(at: directory)
            } catch CocoaError.fileNoSuchFile {
                // The identity may have no profiles or this may be a retry.
            }
        } catch {
            // Keychain deletion is idempotent. Keep the selection and record for retry.
            lastBannerError = error.localizedDescription
            return false
        }
        identities.remove(at: idx)
        if selectedIdentityID == id {
            selectedIdentityID = identities.first?.id
            selectedProfileUUID = identities.first?.defaultProfileUUID ?? identities.first?.profiles.first?.uuid
        }
        return true
    }

    @discardableResult
    public func exchangeProviderSyncToken(
        providerOrigin: URL,
        token: String
    ) async throws -> CertificateIdentity {
        isSyncingCertificate = true
        lastBannerError = nil
        defer {
            isSyncingCertificate = false
            if let pending = pendingProviderDeepLink,
               pending.providerOrigin == providerOrigin,
               pending.token == token {
                pendingProviderDeepLink = nil
            }
        }

        let payload = try await syncClient.exchangeToken(providerOrigin: providerOrigin, token: token)
        return try ingestProviderCertificate(payload)
    }

    private func ingestProviderCertificate(_ payload: VerifiedCertSyncPayload) throws -> CertificateIdentity {
        let identity = try ingestCertificate(
            p12Data: payload.p12Data,
            password: payload.p12Password,
            profilePayloads: payload.profiles.map(\.data)
        )
        if let udid = payload.deviceUDID?.trimmingCharacters(in: .whitespacesAndNewlines), !udid.isEmpty {
            boundOrderUDID = udid
        }
        return identity
    }

    @discardableResult
    public func importCertificateByOrder(
        providerOrigin: URL,
        orderNo: String
    ) async throws -> CertificateIdentity {
        isSyncingCertificate = true
        lastBannerError = nil
        defer { isSyncingCertificate = false }

        do {
            let payload = try await syncClient.importByOrder(providerOrigin: providerOrigin, orderNo: orderNo)
            orderImportRateLimitUntil = nil
            return try ingestProviderCertificate(payload)
        } catch let error as CertSyncError {
            if case .apiError(let statusCode, let detail) = error,
               statusCode == 429 || detail.code == "RATE_LIMITED" {
                let waitSeconds = max(1, detail.retryAfterSeconds ?? 60)
                orderImportRateLimitUntil = Date().addingTimeInterval(TimeInterval(waitSeconds))
            }
            throw error
        }
    }

    /// Live RFC 6960 OCSP verification matching the leaf certificate against its PKCS#12 chain
    /// and all embedded Apple WWDR G1–G8 intermediates.
    public func refreshOCSPStatus(forIdentityID id: String) async {
        guard let idx = identities.firstIndex(where: { $0.id == id }) else { return }
        if let notAfter = identities[idx].notAfter, notAfter <= Date() {
            identities[idx].recordOCSPStatus(.expired)
            return
        }

        let fingerprint = identities[idx].sha256Fingerprint
        guard let p12Data = try? keychainStore.loadSecret(account: "\(fingerprint).p12") else {
            identities[idx].recordOCSPStatus(.unknown(reason: "Certificate data unavailable."))
            return
        }
        let passwordData = try? keychainStore.loadSecret(account: "\(fingerprint).password")
        let password = passwordData.flatMap { String(data: $0, encoding: .utf8) } ?? ""

        let inspected: (leaf: X509CertificateInfo, chain: [X509CertificateInfo])
        do {
            inspected = try PKCS12Inspector.inspectWithChain(p12Data: p12Data, password: password)
        } catch {
            identities[idx].recordOCSPStatus(.unknown(reason: error.localizedDescription))
            return
        }

        guard inspected.leaf.sha256Fingerprint == id else {
            identities[idx].recordOCSPStatus(.unknown(reason: "Certificate data unavailable."))
            return
        }
        await refreshOCSPStatus(using: inspected)
    }

    private func refreshOCSPStatus(using inspected: (leaf: X509CertificateInfo, chain: [X509CertificateInfo])) async {
        let id = inspected.leaf.sha256Fingerprint
        guard let idx = identities.firstIndex(where: { $0.id == id }) else { return }
        if let notAfter = inspected.leaf.notAfter, notAfter <= Date() {
            identities[idx].recordOCSPStatus(.expired)
            return
        }
        guard !inspected.leaf.ocspResponderURLs.isEmpty else {
            identities[idx].recordOCSPStatus(.unknown(reason: "No OCSP responder URL in certificate."))
            return
        }

        var issuer = OCSPClient.findIssuer(for: inspected.leaf, in: inspected.chain)
        if issuer == nil {
            for gen in 1...8 {
                if let pem = ZSignBridge.appleWWDRIntermediatePEM(generation: gen),
                   let parsed = X509CertificateParser.parsePEM(pem),
                   parsed.subjectNameSHA1 == inspected.leaf.issuerNameSHA1 {
                    issuer = parsed
                    break
                }
            }
        }
        guard let issuer else {
            identities[idx].recordOCSPStatus(.unknown(reason: "Issuing Apple WWDR intermediate certificate not found."))
            return
        }

        let status = await OCSPClient.checkStatus(cert: inspected.leaf, issuer: issuer)
        if let currentIdx = identities.firstIndex(where: { $0.id == id }) {
            identities[currentIdx].recordOCSPStatus(status)
        }
    }

    private func ingestCertificate(
        p12Data: Data,
        password: String,
        profilePayloads: [Data]
    ) throws -> CertificateIdentity {
        let inspected = try PKCS12Inspector.inspectWithChain(p12Data: p12Data, password: password)
        let certInfo = inspected.leaf
        let parsedProfiles = try profilePayloads.map { try MobileProvisionParser.parse(data: $0) }

        let expectedTeamFromProfiles = parsedProfiles.first?.primaryTeamID
        for profile in parsedProfiles {
            guard ProvisioningProfile.isSafeStorageUUID(profile.uuid) else {
                throw CertificateImportError.unsafeProfileUUID(profile.uuid)
            }
            guard profile.matchesCertificate(sha1: certInfo.sha1Fingerprint, sha256: certInfo.sha256Fingerprint) else {
                throw CertificateImportError.profileDoesNotMatchCertificate(profileName: profile.name)
            }
            if let certTeam = certInfo.teamID, !certTeam.isEmpty {
                guard profile.teamIdentifiers.contains(certTeam) else {
                    throw CertificateImportError.profileTeamMismatch(profileName: profile.name, expectedTeam: certTeam)
                }
            } else if let expectedTeam = expectedTeamFromProfiles, !expectedTeam.isEmpty {
                guard profile.teamIdentifiers.contains(expectedTeam) else {
                    throw CertificateImportError.profileTeamMismatch(profileName: profile.name, expectedTeam: expectedTeam)
                }
            }
        }

        // Resolve/create the destination before modifying any credentials.
        let profilesDir = try managedProfilesDirectory(for: certInfo.sha256Fingerprint)
        try keychainStore.saveSecret(p12Data, account: "\(certInfo.sha256Fingerprint).p12")
        try keychainStore.saveSecret(Data(password.utf8), account: "\(certInfo.sha256Fingerprint).password")

        for (profile, rawData) in zip(parsedProfiles, profilePayloads) {
            let dest = profilesDir.appendingPathComponent("\(profile.uuid).mobileprovision")
            try rawData.write(to: dest, options: .atomic)
        }

        let initialOCSP: OCSPStatus = {
            if let notAfter = certInfo.notAfter, notAfter <= Date() {
                return .expired
            }
            return .unknown(reason: "Checking…")
        }()

        let teamID = certInfo.teamID ?? parsedProfiles.first?.primaryTeamID ?? ""
        if let existingIdx = identities.firstIndex(where: { $0.id == certInfo.sha256Fingerprint }) {
            var updated = identities[existingIdx]
            for profile in parsedProfiles { updated.mergeProfile(profile) }
            if updated.defaultProfileUUID == nil {
                updated.defaultProfileUUID = updated.matchingExplicitProfile()?.uuid ?? updated.profiles.first?.uuid
            }
            identities[existingIdx] = updated
            selectedIdentityID = updated.id
            selectedProfileUUID = updated.defaultProfileUUID
            Task { await refreshOCSPStatus(using: inspected) }
            return updated
        }

        var identity = CertificateIdentity(
            commonName: certInfo.commonName,
            teamID: teamID,
            sha1Fingerprint: certInfo.sha1Fingerprint,
            sha256Fingerprint: certInfo.sha256Fingerprint,
            notBefore: certInfo.notBefore,
            notAfter: certInfo.notAfter,
            ocspResponderURLs: certInfo.ocspResponderURLs,
            ocspStatus: initialOCSP,
            profiles: parsedProfiles
        )
        identity.defaultProfileUUID = identity.matchingExplicitProfile()?.uuid ?? parsedProfiles.first?.uuid
        identities.insert(identity, at: 0)
        selectedIdentityID = identity.id
        selectedProfileUUID = identity.defaultProfileUUID
        Task { await refreshOCSPStatus(using: inspected) }
        return identity
    }

    private func managedProfilesDirectory(for fingerprint: String, create: Bool = true) throws -> URL {
        guard ProvisioningProfile.isSafeStorageUUID(fingerprint) else {
            throw CertificateImportError.unsafeProfileUUID(fingerprint)
        }
        let base = try stateStore?.baseDirectory ?? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: create
        ).appendingPathComponent("Signa", isDirectory: true)
        let dir = base.appendingPathComponent("Profiles/\(fingerprint)", isDirectory: true)
        if create { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        return dir
    }

    public func importProvisioningProfile(data: Data) throws -> ProvisioningProfile {
        let profile = try MobileProvisionParser.parse(data: data)
        guard ProvisioningProfile.isSafeStorageUUID(profile.uuid) else {
            throw CertificateImportError.unsafeProfileUUID(profile.uuid)
        }
        if let idx = identities.firstIndex(where: { identity in
            identity.teamID == profile.primaryTeamID
                && profile.matchesCertificate(sha1: identity.sha1Fingerprint, sha256: identity.sha256Fingerprint)
        }) {
            let profilesDir = try managedProfilesDirectory(for: identities[idx].sha256Fingerprint)
            let dest = profilesDir.appendingPathComponent("\(profile.uuid).mobileprovision")
            try data.write(to: dest, options: .atomic)
            identities[idx].mergeProfile(profile)
        }
        return profile
    }

    public func startSigning(_ request: SigningRequest) async {
        guard !isSigningInProgress, !Task.isCancelled else { return }
        if loopbackServer != nil { stopLocalServer() }
        lastBannerError = nil
        let jobID = UUID()
        activeSigningJob = SigningJobSnapshot(
            jobID: jobID,
            appName: request.displayName,
            bundleIdentifier: request.bundleIdentifier,
            version: request.version,
            fileSizeBytes: request.app.fileSizeBytes,
            phase: .unpack,
            fractionCompleted: 0.05,
            canCancel: true,
            transportUsed: .localZeroUpload
        )
        let task = Task { await performSigning(request, jobID: jobID) }
        activeSigningTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func performSigning(_ request: SigningRequest, jobID: UUID) async {
        defer { activeSigningTask = nil }
        let accessedDylibs = request.injectedDylibURLs.filter { $0.startAccessingSecurityScopedResource() }
        defer {
            for url in accessedDylibs {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            try Task.checkCancellation()
            let finished = try await signingEngine.sign(request, jobID: jobID) { [weak self] snapshot in
                // The initial state and published result are already delivered by this method.
                guard snapshot.signedIPAURL == nil, snapshot.phase != .unpack || snapshot.fractionCompleted > 0.05 else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.activeSigningJob?.jobID == jobID,
                          self.activeSigningTask?.isCancelled == false else { return }
                    self.activeSigningJob = snapshot
                }
            }
            // If publication won the cancellation race, keep the finished artifact indexed.
            activeSigningJob = finished

            if finished.verificationReport?.isVerified == true, let signedURL = finished.signedIPAURL {
                let attrs = try? FileManager.default.attributesOfItem(atPath: signedURL.path)
                let sizeBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? request.app.fileSizeBytes
                let signedItem = ImportedAppItem(
                    displayName: request.displayName,
                    bundleIdentifier: request.bundleIdentifier,
                    version: request.version,
                    fileSizeBytes: sizeBytes,
                    ipaURL: signedURL,
                    iconPNGData: request.customIconData ?? request.app.iconPNGData,
                    extensions: request.extensionPolicy == .removeAll ? [] : request.app.extensions,
                    isSigned: true,
                    signedDate: Date(),
                    sourceHostname: request.app.sourceHostname,
                    sourceURL: request.app.sourceURL,
                    sourceVersion: request.app.sourceVersion,
                    lastVerificationReport: finished.verificationReport
                )
                apps.insert(signedItem, at: 0)
                refreshStorageUsage()
            }
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? SigningEngineError) == .cancelled {
                activeSigningJob = nil
                return
            }
            var job = activeSigningJob
            if case SigningEngineError.preSignValidationFailed(let issue) = error {
                job?.phase = issue == .missingIPAFile ? .unpack : .prepare
                job?.preSignIssue = issue
            } else if case SigningEngineError.verificationFailed(let report) = error {
                job?.phase = .verify
                job?.verificationReport = report
            }
            job?.canCancel = false
            job?.errorMessage = error.localizedDescription
            activeSigningJob = job
            lastBannerError = job?.errorMessage
        }
    }

    public func cancelActiveJob() async {
        guard let task = activeSigningTask, let jobID = activeSigningJob?.jobID else { return }
        task.cancel()
        await signingEngine.cancel(jobID: jobID)
        // Keep staged files and security scopes alive until native work has actually stopped.
        await task.value
    }

    public func dismissActiveSigningJob() {
        guard !isSigningInProgress else { return }
        stopLocalServer()
        activeSigningJob = nil
    }

    public func resetManifestWorkerToDefault() {
        customManifestWorkerURLString = ""
    }

    public func testWorkerHealth(urlString: String? = nil) async throws -> WorkerHealthStatus {
        let candidate = (urlString ?? effectiveManifestWorkerURLString).trimmingCharacters(in: .whitespacesAndNewlines)
        let target = candidate.isEmpty ? SignaDefaults.manifestWorkerURL : candidate
        guard let url = URL(string: target) else {
            throw OTAManifestError.invalidWorkerURL
        }
        return try await OTAManifestURLBuilder.checkWorkerHealth(workerBaseURL: url)
    }

    @discardableResult
    public func prepareLocalOTAInstall(
        ipaURL: URL,
        bundleIdentifier: String,
        version: String,
        title: String,
        loopbackHost: LoopbackHost = .ipv4,
        expectedFileSize: Int64? = nil,
        signedAt: Date? = nil
    ) async throws -> URL {
        let trimmedWorker = effectiveManifestWorkerURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let workerURL = URL(string: trimmedWorker), workerURL.host != nil else {
            throw OTAManifestError.invalidWorkerURL
        }
        guard workerURL.scheme?.lowercased() == "https" else {
            throw OTAManifestError.insecureWorkerURL
        }

        try Task.checkCancellation()
        guard !isSigningInProgress else { throw LocalOTAInstallError.signingInProgress }
        stopLocalServer()
        otaRequestLogs.removeAll()
        let sessionToken = UUID()
        let routePath = "/\(sessionToken.uuidString.lowercased())/app.ipa"
        otaSessionToken = sessionToken
        let server = LoopbackHTTPServer()
        loopbackServer = server

        do {
            let port = try await server.start(
                servingFileAt: ipaURL,
                routePath: routePath,
                expectedFileSize: expectedFileSize,
                modifiedNoLaterThan: signedAt,
                onLog: { [weak self] entry in
                    Task { @MainActor [weak self] in
                        guard let self, self.otaSessionToken == sessionToken else { return }
                        self.otaRequestLogs.append(entry)
                        if self.otaRequestLogs.count > 50 {
                            self.otaRequestLogs.removeFirst(self.otaRequestLogs.count - 50)
                        }
                    }
                },
                onProgress: { [weak self] bytesTransferred, totalBytes in
                    Task { @MainActor [weak self] in
                        guard let self, self.otaSessionToken == sessionToken else { return }
                        guard var job = self.activeSigningJob, job.signedIPAURL == ipaURL else { return }
                        let clamped = totalBytes > 0 ? min(bytesTransferred, totalBytes) : bytesTransferred
                        if clamped > job.bytesTransferred {
                            job.bytesTransferred = clamped
                            self.activeSigningJob = job
                        }
                    }
                }
            )

            guard otaSessionToken == sessionToken, !Task.isCancelled else { throw CancellationError() }
            let manifestURL = try OTAManifestURLBuilder.buildManifestURL(
                OTAManifestRequest(
                    workerBaseURL: workerURL,
                    loopbackHost: loopbackHost,
                    port: port,
                    packagePath: routePath,
                    bundleId: bundleIdentifier,
                    version: version,
                    title: title
                )
            )
            let itmsURL = try OTAManifestURLBuilder.buildITMSServicesURL(manifestURL: manifestURL)
            beginOTABackgroundTask(sessionToken: sessionToken)
            isServingLocalOTA = true
            lastOTAInstallURL = itmsURL
            if var job = activeSigningJob, job.signedIPAURL == ipaURL {
                job.phase = .install
                job.fractionCompleted = 1.0
                job.canCancel = false
                job.transportUsed = .localZeroUpload
                job.sentToiOS = false
                job.bytesTransferred = 0
                job.errorMessage = nil
                activeSigningJob = job
            }
            otaTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(Self.localOTAHostingTimeoutSeconds))
                guard let self, !Task.isCancelled, self.otaSessionToken == sessionToken else { return }
                self.stopLocalServer()
            }
            return itmsURL
        } catch {
            if otaSessionToken == sessionToken {
                stopLocalServer()
            } else {
                server.stop()
            }
            if case LoopbackServerError.fileChanged = error { throw LocalOTAInstallError.unverifiedPackage }
            throw error
        }
    }

    @discardableResult
    public func prepareLocalOTAInstall(
        for app: ImportedAppItem,
        loopbackHost: LoopbackHost = .ipv4
    ) async throws -> URL {
        guard !isSigningInProgress else {
            throw LocalOTAInstallError.signingInProgress
        }
        guard app.isSigned, let report = app.lastVerificationReport, report.isVerified else {
            throw LocalOTAInstallError.unverifiedPackage
        }

        let itmsURL = try await prepareLocalOTAInstall(
            ipaURL: app.ipaURL,
            bundleIdentifier: app.bundleIdentifier,
            version: app.version,
            title: app.displayName,
            loopbackHost: loopbackHost,
            expectedFileSize: app.fileSizeBytes,
            signedAt: app.signedDate
        )
        guard lastOTAInstallURL == itmsURL else { throw CancellationError() }
        if activeSigningJob?.signedIPAURL == app.ipaURL {
            if activeSigningJob?.verificationReport != report { activeSigningJob?.verificationReport = report }
        } else {
            activeSigningJob = SigningJobSnapshot(
                appName: app.displayName,
                bundleIdentifier: app.bundleIdentifier,
                version: app.version,
                fileSizeBytes: app.fileSizeBytes,
                phase: .install,
                fractionCompleted: 1.0,
                canCancel: false,
                verificationReport: report,
                signedIPAURL: app.ipaURL,
                transportUsed: .localZeroUpload,
                sentToiOS: false,
                bytesTransferred: 0,
                errorMessage: nil
            )
        }
        return itmsURL
    }

    public func markInstallHandedOffToiOS() {
        guard isServingLocalOTA, activeSigningJob?.phase == .install else { return }
        activeSigningJob?.sentToiOS = true
    }

    public func stopLocalServer() {
        guard let server = loopbackServer else { return }
        loopbackServer = nil
        otaTimeoutTask?.cancel()
        otaTimeoutTask = nil
        otaSessionToken = nil
        server.stop()
        if isServingLocalOTA { endOTABackgroundTask() }
        isServingLocalOTA = false
        lastOTAInstallURL = nil
        if activeSigningJob?.phase == .install { syncLiveActivity() }
    }

    private func beginOTABackgroundTask(sessionToken: UUID) {
        #if canImport(UIKit)
        endOTABackgroundTask()
        UIApplication.shared.isIdleTimerDisabled = true
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "SignaLocalOTA") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.otaSessionToken == sessionToken else { return }
                self.stopLocalServer()
            }
        }
        #endif
    }

    private func endOTABackgroundTask() {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = false
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
        #endif
    }

    public func startBackgroundIPAImport(
        from url: URL,
        moveStagedFile: Bool = false,
        cleanupDirectory: URL? = nil
    ) {
        activeImportTask?.cancel()
        activeImportCleanupDirectory = cleanupDirectory
        let runToken = UUID()
        activeImportRunToken = runToken

        selectedTab = .apps
        libraryFilter = .library
        lastBannerError = nil
        lastIPAImportFailure = nil
        SignaHaptics.downloadStarted()
        activeImportTask = Task { @MainActor [weak self] in
            defer {
                if let cleanupDirectory,
                   self?.activeImportRunToken == runToken || self?.activeImportCleanupDirectory != cleanupDirectory {
                    try? FileManager.default.removeItem(at: cleanupDirectory)
                }
                if let self, self.activeImportRunToken == runToken {
                    self.activeImportCleanupDirectory = nil
                    self.activeImportTask = nil
                    self.activeImportRunToken = nil
                }
            }
            guard let self, self.activeImportRunToken == runToken, !Task.isCancelled else { return }
            do {
                _ = try await self.importIPA(from: url, moveStagedFile: moveStagedFile)
                guard self.activeImportRunToken == runToken, !Task.isCancelled else { return }
                self.libraryFilter = .library
                SignaHaptics.downloadCompleted()
            } catch {
                guard self.activeImportRunToken == runToken, !Task.isCancelled, !(error is CancellationError) else { return }
                switch error {
                case is IPAInspectorError:
                    self.lastIPAImportFailure = .invalidIPA
                    self.lastBannerError = IPAInspectorError.invalidZipArchive.errorDescription
                case is URLError, is SignaNetworkError, is SourceParserError:
                    self.lastIPAImportFailure = .downloadFailed
                    self.lastBannerError = "Couldn’t download this IPA. Check the HTTPS URL and try again."
                default:
                    self.lastIPAImportFailure = url.isFileURL ? .fileImportFailed : .downloadFailed
                    self.lastBannerError = error.localizedDescription
                }
                SignaHaptics.downloadFailed()
            }
        }
    }

    public func cancelActiveIPAImport() {
        activeImportTask?.cancel()
        activeImportTask = nil
        activeImportRunToken = nil
        // The task owns its staging directory until any coordinated read has unwound.
        activeImportCleanupDirectory = nil
        activeIPAImport = nil
        SignaHaptics.downloadCancelled()
    }

    @discardableResult
    public func importIPA(
        from url: URL,
        moveStagedFile: Bool = false,
        showImportCard: Bool = true,
        sourceMetadata: (hostname: String, sourceURL: URL, version: String)? = nil
    ) async throws -> ImportedAppItem {
        try Task.checkCancellation()
        let entryID = UUID()
        let rawFilename = url.lastPathComponent.isEmpty ? "app.ipa" : url.lastPathComponent
        let sanitizedFilename = sanitizeFilename(rawFilename)
        let finalFilename = sanitizedFilename.lowercased().hasSuffix(".ipa")
            ? sanitizedFilename
            : "\(sanitizedFilename).ipa"

        lastBannerError = nil
        if showImportCard {
            let initialSize: Int64 = {
                guard url.isFileURL else { return -1 }
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let num = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
                return num ?? -1
            }()

            activeIPAImport = IPAImportProgress(
                id: entryID,
                fileName: rawFilename,
                stage: .transferring,
                bytesCompleted: 0,
                totalBytesExpected: initialSize,
                canCancel: true
            )
        }
        defer {
            if showImportCard && activeIPAImport?.id == entryID {
                activeIPAImport = nil
            }
        }

        let libraryDir = try managedLibraryDirectory()
        let entryDir = libraryDir.appendingPathComponent(entryID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: entryDir, withIntermediateDirectories: true)
        let destURL = entryDir.appendingPathComponent(finalFilename)
        var sourceHostname = sourceMetadata?.hostname

        let onProgress: @Sendable (Int64, Int64) -> Void = { [weak self] written, expected in
            guard showImportCard else { return }
            Task { @MainActor [weak self] in
                guard let self, var current = self.activeIPAImport, current.id == entryID,
                      current.stage == .transferring else { return }
                current.bytesCompleted = written
                if expected > 0 { current.totalBytesExpected = expected }
                self.activeIPAImport = current
            }
        }
        do {
            if url.isFileURL {
                try await Self.transferLocalIPA(from: url, to: destURL, move: moveStagedFile, onProgress: onProgress)
            } else {
                let verifiedURL = try UniversalSourceParser.validateHTTPSURL(url.absoluteString)
                if sourceHostname == nil {
                    sourceHostname = verifiedURL.host
                }
                try await Self.downloadHTTPSIPAWithProgress(from: verifiedURL, to: destURL, onProgress: onProgress)
            }

            try Task.checkCancellation()
            if showImportCard, var current = activeIPAImport, current.id == entryID {
                current.stage = .inspecting
                current.canCancel = true
                activeIPAImport = current
            }

            let metadata = try await Self.inspectLocalIPA(at: destURL)
            try Task.checkCancellation()

            let resolvedVersion = metadata.version.isEmpty ? (sourceMetadata?.version ?? metadata.version) : metadata.version
            let item = ImportedAppItem(
                id: entryID,
                displayName: metadata.displayName,
                bundleIdentifier: metadata.bundleIdentifier,
                version: resolvedVersion,
                fileSizeBytes: metadata.fileSizeBytes,
                ipaURL: destURL,
                iconPNGData: metadata.iconPNGData,
                extensions: metadata.extensions,
                isSigned: false,
                sourceHostname: sourceHostname,
                sourceURL: sourceMetadata?.sourceURL,
                sourceVersion: sourceMetadata?.version
            )
            apps.insert(item, at: 0)
            refreshStorageUsage()
            return item
        } catch {
            try? FileManager.default.removeItem(at: entryDir)
            try Task.checkCancellation()
            throw error
        }
    }

    // Nonisolated async work runs off the main actor in the importing task itself,
    // so the existing chunk-level cancellation check observes the caller's flag.
    private nonisolated static func inspectLocalIPA(at url: URL) async throws -> InspectedIPAMetadata {
        try Task.checkCancellation()
        return try IPAInspector.inspect(ipaURL: url)
    }

    nonisolated static func transferLocalIPA(
        from sourceURL: URL,
        to destinationURL: URL,
        move: Bool,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        if move {
            do {
                try fm.moveItem(at: sourceURL, to: destinationURL)
                return
            } catch {
                try Task.checkCancellation()
                // Some providers only allow a coordinated copy.
            }
        }
        let didAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }
        guard fm.createFile(atPath: destinationURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var coordinationError: NSError?
        var copyError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: sourceURL, options: [], error: &coordinationError) { coordinatedURL in
            do {
                let expected = (try? fm.attributesOfItem(atPath: coordinatedURL.path)[.size] as? NSNumber)?.int64Value ?? -1
                let reader = try FileHandle(forReadingFrom: coordinatedURL)
                defer { try? reader.close() }
                let writer = try FileHandle(forWritingTo: destinationURL)
                defer { try? writer.close() }

                let chunkSize = 256 * 1024
                var totalCopied: Int64 = 0
                var lastEmitTime = ContinuousClock.now
                let minInterval: Duration = .milliseconds(70)

                while true {
                    try Task.checkCancellation()
                    guard let chunk = try reader.read(upToCount: chunkSize), !chunk.isEmpty else {
                        break
                    }
                    try writer.write(contentsOf: chunk)
                    totalCopied += Int64(chunk.count)
                    let now = ContinuousClock.now
                    if now - lastEmitTime >= minInterval {
                        lastEmitTime = now
                        onProgress(totalCopied, expected)
                    }
                }
                try writer.synchronize()
                onProgress(totalCopied, expected > 0 ? expected : totalCopied)
            } catch {
                copyError = error
            }
        }
        if let copyError {
            throw copyError
        }
        if let coordinationError {
            throw coordinationError
        }
    }

    private nonisolated static func downloadHTTPSIPAWithProgress(
        from url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws {
        let delegate = StreamingIPADownloadDelegate(destinationURL: destinationURL, onProgress: onProgress)
        let config = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.timeoutInterval = 180
        let task = session.downloadTask(with: request)

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.start(task: task, continuation: continuation)
            }
        } onCancel: {
            delegate.cancel()
        }
    }

    public func removeApp(id: UUID) {
        guard let idx = apps.firstIndex(where: { $0.id == id }) else { return }
        let removed = apps.remove(at: idx)
        stateStore?.deleteIcon(for: removed.id)
        let libraryRoots = [try? managedLibraryDirectory(), Self.legacyLibraryDirectory()].compactMap { $0 }
        let signedRoots = [try? managedSignedDirectory(), Self.legacySignedDirectory()].compactMap { $0 }
        if libraryRoots.contains(where: { removed.ipaURL.path.hasPrefix($0.path) }) {
            try? FileManager.default.removeItem(at: removed.ipaURL.deletingLastPathComponent())
        } else if signedRoots.contains(where: { removed.ipaURL.path.hasPrefix($0.path) }) {
            try? FileManager.default.removeItem(at: removed.ipaURL)
        }
        refreshStorageUsage()
    }

    public func refreshStorageUsage() {
        storageRefreshGeneration &+= 1
        let generation = storageRefreshGeneration
        let activeJobID = activeSigningJob?.jobID
        let includeStalePicks = activeSigningJob == nil && activeIPAImport == nil
        let libDir = try? managedLibraryDirectory()
        let legacyLibDir = Self.legacyLibraryDirectory()
        let signedDir = try? managedSignedDirectory()
        let legacySignedDir = Self.legacySignedDirectory()
        let cacheDir = managedCacheDirectory()
        let downloadsDir = try? BackgroundIPADownloadManager.stagingDirectory()

        Task.detached(priority: .utility) { [weak self] in
            let libBytes = (libDir.map(Self.directorySizeBytes(at:)) ?? 0)
                + (legacyLibDir.map(Self.directorySizeBytes(at:)) ?? 0)
            let signedBytes = (signedDir.map(Self.directorySizeBytes(at:)) ?? 0)
                + (legacySignedDir.map(Self.directorySizeBytes(at:)) ?? 0)
            let tmpCache = Self.directorySizeBytes(at: cacheDir)
            let staleWork = Self.orphanedWorkDirectoriesSizeBytes(
                skippingJobID: activeJobID,
                includeStalePicks: includeStalePicks
            )
            let urlCacheBytes = Int64(URLCache.shared.currentDiskUsage)
            let downloadsBytes = downloadsDir.map(Self.directorySizeBytes(at:)) ?? 0
            #if canImport(UIKit)
            let imageBytes = await SignaImageCache.shared.diskCacheSizeBytes()
            #else
            let imageBytes: Int64 = 0
            #endif
            let totalTemp = tmpCache + staleWork + urlCacheBytes + downloadsBytes + imageBytes
            let breakdown = StorageUsageBreakdown(
                libraryBytes: libBytes,
                signedBytes: signedBytes,
                tempCacheBytes: totalTemp
            )
            await MainActor.run { [weak self] in
                guard let self, self.storageRefreshGeneration == generation else { return }
                self.storageBreakdown = breakdown
                self.cacheSizeBytes = totalTemp
            }
        }
    }

    public func clearCache() {
        let fm = FileManager.default
        let cacheDir = managedCacheDirectory()
        try? fm.removeItem(at: cacheDir)
        try? fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let tmp = fm.temporaryDirectory
        if let items = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) {
            for item in items {
                let name = item.lastPathComponent
                if activeSigningJob == nil && (name.hasPrefix("SignaWork-") || name.hasPrefix("SignaDylibPick-")) {
                    try? fm.removeItem(at: item)
                } else if activeIPAImport == nil && name.hasPrefix("SignaIPAPick-") {
                    try? fm.removeItem(at: item)
                } else if activeSigningJob == nil && activeIPAImport == nil && name.hasPrefix("SignaCertPick-") {
                    try? fm.removeItem(at: item)
                }
            }
        }
        if activeDownloads.isEmpty, let dlDir = try? BackgroundIPADownloadManager.stagingDirectory() {
            try? fm.removeItem(at: dlDir)
            try? fm.createDirectory(at: dlDir, withIntermediateDirectories: true)
        }
        URLCache.shared.removeAllCachedResponses()
        #if canImport(UIKit)
        Task { @MainActor [weak self] in
            await SignaImageCache.shared.clearDiskCache()
            self?.refreshStorageUsage()
        }
        #else
        refreshStorageUsage()
        #endif
    }

    private func managedLibraryDirectory() throws -> URL {
        let docs = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = docs.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func managedSignedDirectory() throws -> URL {
        let docs = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = docs.appendingPathComponent("Signed", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated private static func legacyLibraryDirectory() -> URL? {
        guard let base = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else {
            return nil
        }
        return base.appendingPathComponent("Signa/Library", isDirectory: true)
    }

    nonisolated private static func legacySignedDirectory() -> URL? {
        guard let base = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else {
            return nil
        }
        return base.appendingPathComponent("Signa/Signed", isDirectory: true)
    }

    /// Creates shared `Documents/{Library,Signed}` folders so iOS Files app shows them immediately,
    /// and migrates any legacy IPAs out of private `Application Support/Signa/{Library,Signed}`.
    private static func prepareSharedDocumentsDirectoriesAndMigrateLegacy() {
        let fm = FileManager.default
        guard let docs = try? fm.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else {
            return
        }
        let targetLibrary = docs.appendingPathComponent("Library", isDirectory: true)
        let targetSigned = docs.appendingPathComponent("Signed", isDirectory: true)
        try? fm.createDirectory(at: targetLibrary, withIntermediateDirectories: true)
        try? fm.createDirectory(at: targetSigned, withIntermediateDirectories: true)

        for (legacy, destination) in [
            (legacyLibraryDirectory(), targetLibrary),
            (legacySignedDirectory(), targetSigned),
        ] {
            guard let legacy, fm.fileExists(atPath: legacy.path),
                  let items = try? fm.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil)
            else {
                continue
            }
            for item in items {
                let target = destination.appendingPathComponent(item.lastPathComponent)
                if !fm.fileExists(atPath: target.path) {
                    try? fm.moveItem(at: item, to: target)
                }
            }
            if let remaining = try? fm.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil), remaining.isEmpty {
                try? fm.removeItem(at: legacy)
            }
        }
    }

    private func managedCacheDirectory() -> URL {
        let base = FileManager.default.temporaryDirectory
        return base.appendingPathComponent("SignaCache", isDirectory: true)
    }

    private func sanitizeFilename(_ raw: String) -> String {
        let cleaned = raw.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        let trimmed = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return trimmed.isEmpty ? "app.ipa" : trimmed
    }

    nonisolated private static func orphanedWorkDirectoriesSizeBytes(
        skippingJobID: UUID?,
        includeStalePicks: Bool = false
    ) -> Int64 {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        guard let items = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) else {
            return 0
        }
        let activeName = skippingJobID.map { "SignaWork-\($0.uuidString)" }
        var total: Int64 = 0
        for item in items {
            let name = item.lastPathComponent
            let isOrphanedWork = name.hasPrefix("SignaWork-") && name != activeName
            let isStalePick = includeStalePicks && (
                name.hasPrefix("SignaIPAPick-")
                    || name.hasPrefix("SignaDylibPick-")
                    || name.hasPrefix("SignaCertPick-")
            )
            if isOrphanedWork || isStalePick {
                total += directorySizeBytes(at: item)
            }
        }
        return total
    }

    nonisolated private static func directorySizeBytes(at url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               vals.isRegularFile == true,
               let size = vals.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    /// Synthetic V2 fixtures for Xcode Previews and UI development (never shipped as built-in feeds).
    public static var preview: SignaAppViewModel {
        let vm = SignaAppViewModel(
            signingEngine: PreviewSigningEngine(),
            keychainStore: InMemoryKeychainStore(),
            enablePersistence: false
        )
        vm.hasCompletedOnboarding = true
        let dummyURL = URL(fileURLWithPath: "/dev/null")
        let fullProfile = ProvisioningProfile(
            uuid: "preview-full-001",
            name: "North Studio Full",
            appIDName: "North Studio Explicit",
            teamIdentifiers: ["DEMO7K2Q9X"],
            teamName: "North Studio",
            creationDate: Date().addingTimeInterval(-86400 * 30),
            expirationDate: Date().addingTimeInterval(86400 * 180),
            provisionedDevices: ["00000000-A1B2C3D4E5F60708"],
            provisionsAllDevices: false,
            developerCertificates: [Data("preview-cert".utf8)],
            applicationIdentifier: "DEMO7K2Q9X.app.demo.ridge",
            bundleIdentifierPattern: "app.demo.ridge",
            entitlementKeys: [
                "application-identifier",
                "com.apple.security.application-groups",
                "aps-environment",
                "com.apple.developer.kernel.increased-memory-limit",
                "com.apple.developer.ubiquity-kvstore-identifier",
                "keychain-access-groups",
            ],
            rawEntitlementsPlist: Data("<plist/>".utf8)
        )
        let wildcardProfile = ProvisioningProfile(
            uuid: "preview-wild-002",
            name: "North Studio Wildcard",
            appIDName: "North Studio Wildcard",
            teamIdentifiers: ["DEMO7K2Q9X"],
            teamName: "North Studio",
            creationDate: Date().addingTimeInterval(-86400 * 30),
            expirationDate: Date().addingTimeInterval(86400 * 180),
            provisionedDevices: ["00000000-A1B2C3D4E5F60708"],
            provisionsAllDevices: false,
            developerCertificates: [Data("preview-cert".utf8)],
            applicationIdentifier: "DEMO7K2Q9X.*",
            bundleIdentifierPattern: "*",
            entitlementKeys: [
                "application-identifier",
                "keychain-access-groups",
            ],
            rawEntitlementsPlist: Data("<plist/>".utf8)
        )
        let certHash = SHA256.hash(data: Data("preview-cert".utf8))
            .map { String(format: "%02x", $0) }.joined()
        let certSHA1 = Insecure.SHA1.hash(data: Data("preview-cert".utf8))
            .map { String(format: "%02x", $0) }.joined()
        vm.identities = [
            CertificateIdentity(
                commonName: "Apple Distribution: North Studio",
                teamID: "DEMO7K2Q9X",
                sha1Fingerprint: certSHA1,
                sha256Fingerprint: certHash,
                notBefore: Date().addingTimeInterval(-86400 * 30),
                notAfter: Date().addingTimeInterval(86400 * 180),
                ocspResponderURLs: [],
                ocspStatus: .active,
                ocspCheckedAt: Date(),
                profiles: [fullProfile, wildcardProfile],
                defaultProfileUUID: fullProfile.uuid
            ),
        ]
        vm.selectedIdentityID = certHash
        vm.selectedProfileUUID = fullProfile.uuid
        vm.boundOrderUDID = "00000000-A1B2C3D4E5F60708"
        vm.apps = [
            ImportedAppItem(
                displayName: "Ridge",
                bundleIdentifier: "app.demo.ridge",
                version: "2.4.1",
                fileSizeBytes: 24_800_000,
                ipaURL: dummyURL,
                extensions: [
                    AppExtensionInfo(
                        relativePath: "PlugIns/RidgeWidget.appex",
                        displayName: "Ridge Widget",
                        bundleIdentifier: "app.demo.ridge.widget",
                        extensionPointIdentifier: "com.apple.widgetkit-extension",
                        kind: .widget
                    ),
                    AppExtensionInfo(
                        relativePath: "PlugIns/RidgeShare.appex",
                        displayName: "Share to Ridge",
                        bundleIdentifier: "app.demo.ridge.share",
                        extensionPointIdentifier: "com.apple.share-services",
                        kind: .share
                    ),
                ],
                sourceHostname: "ridge.example",
                sourceVersion: "2.4.1"
            ),
            ImportedAppItem(
                displayName: "Folio",
                bundleIdentifier: "app.demo.folio",
                version: "1.8",
                fileSizeBytes: 14_200_000,
                ipaURL: dummyURL
            ),
            ImportedAppItem(
                displayName: "Dusk",
                bundleIdentifier: "app.demo.dusk",
                version: "3.0",
                fileSizeBytes: 19_500_000,
                ipaURL: dummyURL
            ),
        ]
        let northURL = URL(string: "https://ridge.example/apps.json")!
        let orbitURL = URL(string: "https://orbit.example/feed.json")!
        let northFeed = ParsedSourceFeed(
            sourceURL: northURL,
            sourceHostname: "ridge.example",
            name: "North Studio",
            subtitle: "First-party releases",
            iconURL: nil,
            detectedFormat: .altStoreV2,
            compatibility: .full,
            apps: [
                SourceAppEntry(
                    name: "Ridge",
                    bundleIdentifier: "app.demo.ridge",
                    version: "2.5.0",
                    versionDate: "2026-12-20",
                    sizeBytes: 24_000_000,
                    downloadURL: URL(string: "https://cdn.ridge.example/ridge-2.5.0.ipa")!,
                    iconURL: nil,
                    developerName: "North Studio",
                    subtitle: "Field notes & maps",
                    localizedDescription: "Synthetic preview entry.",
                    versionDescription: "Faster sync.",
                    sourceURL: northURL,
                    sourceHostname: "ridge.example",
                    sourceName: "North Studio"
                ),
            ],
            dylibs: [],
            tintColorHex: "#2447C5"
        )
        let orbitFeed = ParsedSourceFeed(
            sourceURL: orbitURL,
            sourceHostname: "orbit.example",
            name: "Orbit Lab",
            subtitle: "Community mirror",
            iconURL: nil,
            detectedFormat: .communityCompat,
            compatibility: .partial(skippedCount: 1, reasons: ["Insecure HTTP item skipped"]),
            apps: [
                SourceAppEntry(
                    name: "Ridge",
                    bundleIdentifier: "app.demo.ridge",
                    version: "2.6.0",
                    versionDate: "2026-12-21",
                    sizeBytes: 25_100_000,
                    downloadURL: URL(string: "https://orbit.example/ridge-2.6.0.ipa")!,
                    iconURL: nil,
                    developerName: "Orbit Lab",
                    subtitle: "Community build",
                    localizedDescription: "Synthetic conflict preview entry.",
                    versionDescription: "Experimental patch.",
                    sourceURL: orbitURL,
                    sourceHostname: "orbit.example",
                    sourceName: "Orbit Lab"
                ),
            ],
            dylibs: []
        )
        vm.sources = [
            SubscribedSource(
                feedURL: northURL,
                hostname: "ridge.example",
                name: "North Studio",
                subtitle: northFeed.subtitle,
                lastRefreshedAt: Date(),
                feed: northFeed
            ),
            SubscribedSource(
                feedURL: orbitURL,
                hostname: "orbit.example",
                name: "Orbit Lab",
                subtitle: orbitFeed.subtitle,
                lastRefreshedAt: Date().addingTimeInterval(-3600),
                feed: orbitFeed
            ),
        ]
        vm.storageBreakdown = StorageUsageBreakdown(
            libraryBytes: 239_100_000,
            signedBytes: 62_200_000,
            tempCacheBytes: 18_700_000
        )
        vm.cacheSizeBytes = 18_700_000
        return vm
    }
}

private extension CertificateIdentity {
    mutating func recordOCSPStatus(_ status: OCSPStatus) {
        ocspStatus = status
        ocspCheckedAt = Date()
    }
    mutating func mergeProfile(_ profile: ProvisioningProfile) {
        if let index = profiles.firstIndex(where: { $0.uuid == profile.uuid }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
    }
}

private final class StreamingIPADownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var task: URLSessionDownloadTask?
    private var blockedURL: String?
    private var finished = false
    private var moveError: Error?
    private var lastEmit = ContinuousClock.now

    init(destinationURL: URL, onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
    }

    func start(task: URLSessionDownloadTask, continuation: CheckedContinuation<Void, Error>) {
        // Publish the continuation before cancellation can reach the URLSession task.
        lock.lock()
        self.task = task
        self.continuation = continuation
        lock.unlock()
        if Task.isCancelled {
            task.cancel()
        } else {
            task.resume()
        }
    }

    func cancel() {
        lock.lock()
        let activeTask = task
        lock.unlock()
        activeTask?.cancel()
    }

    private func resumeOnce(with result: Result<Void, Error>) {
        lock.lock()
        guard !finished, let cont = continuation else {
            lock.unlock()
            return
        }
        finished = true
        continuation = nil
        task = nil
        lock.unlock()
        cont.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard request.url?.scheme?.lowercased() == "https" else {
            lock.lock()
            blockedURL = request.url?.absoluteString ?? "http"
            lock.unlock()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = ContinuousClock.now
        lock.lock()
        let shouldEmit = (now - lastEmit >= .milliseconds(70))
            || (totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite)
        if shouldEmit {
            lastEmit = now
        }
        lock.unlock()
        if shouldEmit {
            onProgress(totalBytesWritten, totalBytesExpectedToWrite)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            lock.lock()
            moveError = SignaNetworkError.httpStatus(http.statusCode)
            lock.unlock()
            return
        }
        if let finalURL = downloadTask.response?.url, finalURL.scheme?.lowercased() != "https" {
            lock.lock()
            moveError = SourceParserError.insecureSchemeBlocked(finalURL.absoluteString)
            lock.unlock()
            return
        }
        do {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: location, to: destinationURL)
        } catch {
            lock.lock()
            moveError = error
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let blocked = blockedURL
        let fileErr = moveError
        lock.unlock()

        if let blocked {
            resumeOnce(with: .failure(SourceParserError.insecureSchemeBlocked(blocked)))
            return
        }
        if let fileErr {
            resumeOnce(with: .failure(fileErr))
            return
        }
        if let error {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                resumeOnce(with: .failure(CancellationError()))
            } else {
                resumeOnce(with: .failure(error))
            }
            return
        }
        resumeOnce(with: .success(()))
    }
}

private struct PreviewSigningEngine: SignaSigningEngineProtocol {
    func sign(
        _ request: SigningRequest,
        jobID: UUID,
        onProgress: @escaping @Sendable (SigningJobSnapshot) -> Void
    ) async throws -> SigningJobSnapshot {
        let report = VerificationReport(checks: [
            VerificationCheck(kind: .embeddedProfile, outcome: .passed(detail: request.profile.name)),
            VerificationCheck(kind: .teamAndCertificate, outcome: .passed(detail: "Team \(request.identity.teamID)")),
            VerificationCheck(kind: .codeSignature, outcome: .passed(detail: "CodeResources & LC_CODE_SIGNATURE present")),
            VerificationCheck(kind: .profileValidity, outcome: .passed(detail: "Active")),
            VerificationCheck(kind: .bundleIdentifierMatch, outcome: .passed(detail: request.bundleIdentifier)),
            VerificationCheck(kind: .extensionsIntegrity, outcome: .passed(detail: "Verified")),
            VerificationCheck(kind: .deviceEligibility, outcome: .passed(detail: "Authorized")),
        ])
        let snap = SigningJobSnapshot(
            jobID: jobID,
            appName: request.displayName,
            bundleIdentifier: request.bundleIdentifier,
            version: request.version,
            fileSizeBytes: request.app.fileSizeBytes,
            phase: .verify,
            fractionCompleted: 1.0,
            canCancel: false,
            verificationReport: report,
            signedIPAURL: request.app.ipaURL,
            transportUsed: .localZeroUpload
        )
        onProgress(snap)
        return snap
    }

    func cancel(jobID: UUID) async {}
}
