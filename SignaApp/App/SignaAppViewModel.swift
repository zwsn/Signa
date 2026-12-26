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
    @ObservationIgnored private weak var backgroundDownloads: BackgroundIPADownloadManager?
    public var isImportingIPA: Bool {
        activeIPAImport != nil
    }
    public var isSigningInProgress: Bool {
        signingWork != nil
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
    @ObservationIgnored var queuedSourceRefreshes: [QueuedSourceRefresh] = []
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
    public private(set) var isServingLocalOTA: Bool = false
    public private(set) var lastOTAInstallURL: URL?

    // Error feedback
    public var lastBannerError: String?
    public var lastIPAImportFailure: IPAImportFailure?

    private let signingEngine: SignaSigningEngineProtocol
    private let keychainStore: KeychainStoreProtocol
    private let syncClient: CertSyncProviderClient
    private let stateStore: SignaStateStore?
    let sourceDataLoader: @MainActor (URL) async throws -> Data
    private var isRestoringState = false
    private var didTriggerLaunchSourceRefresh = false
    private var loopbackServer: LoopbackHTTPServer?
    private let liveActivityController = SignaLiveActivityController()
    private let deviceUDIDBox: LockedStringBox
    private struct SigningWork {
        let task: Task<Void, Never>
        let materialKey: String
        var retireMaterial: (() -> Void)?
    }
    private var signingWork: SigningWork?
    private var downloadActivityID: UUID?
    private var otaSessionToken: UUID?
    private var otaTimeoutTask: Task<Void, Never>?
    private enum StorageScan { case idle, running, needsRefresh }
    @ObservationIgnored private var storageScan: StorageScan = .idle
    // Captured before scheduling the first storage scan; never advance it on foregrounding.
    private static let storageSessionStart = Date()
    private static let localOTAHostingTimeoutSeconds: Int = 180
    #if canImport(UIKit)
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    #endif

    public convenience init(
        signingEngine: SignaSigningEngineProtocol? = nil,
        keychainStore: KeychainStoreProtocol = KeychainCertificateStore(),
        syncClient: CertSyncProviderClient = CertSyncProviderClient(),
        enablePersistence: Bool? = nil
    ) {
        let shouldPersist = enablePersistence ?? (signingEngine == nil)
        let store = shouldPersist ? SignaStateStore() : nil
        if let store { try? ManagedIPAStorage(store: store).prepareAndMigrate() }
        self.init(
            signingEngine: signingEngine,
            keychainStore: keychainStore,
            syncClient: syncClient,
            stateStore: store
        )
        if shouldPersist {
            if stateStore != nil { seedOfficialSourceIfNeeded() }
            wireBackgroundDownloadCallbacks(.shared)
            BackgroundIPADownloadManager.shared.activate()
            refreshStorageUsage(removingAbandoned: stateStore != nil)
        }
    }

    init(
        signingEngine: SignaSigningEngineProtocol?,
        keychainStore: KeychainStoreProtocol,
        syncClient: CertSyncProviderClient = CertSyncProviderClient(),
        stateStore: SignaStateStore?,
        sourceDataLoader: @escaping @MainActor (URL) async throws -> Data = SignaAppViewModel.fetchSourceData
    ) {
        let udidBox = LockedStringBox()
        self.deviceUDIDBox = udidBox
        self.keychainStore = keychainStore
        self.syncClient = syncClient
        self.sourceDataLoader = sourceDataLoader
        self.signingEngine = signingEngine ?? SignaSigningEngine(
            keychainStore: keychainStore,
            deviceUDIDProvider: { udidBox.get() }
        )

        let loaded: SignaStateStore.Snapshot?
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

    func wireBackgroundDownloadCallbacks(_ manager: BackgroundIPADownloadManager) {
        backgroundDownloads = manager
        manager.onRestore = { [weak self] description, originalURL in
            guard let self else { return nil }
            return SourceDownloadContext.restore(description: description, originalURL: originalURL, sources: self.sources)
        }
        manager.onRestoreOrigin = { [weak self] origin in
            guard let self else { return nil }
            return origin.resolve(in: self.sources)
        }
        manager.onRecover = { [weak self] transfer in
            guard let self, self.stateStore != nil, self.activeIPAImport?.id != transfer.id else { return }
            // Replaying an old hand-off must not clear a new download or replay its haptics.
            do {
                _ = try await self.indexPendingIPA(transfer, context: transfer.origin?.resolve(in: self.sources))
            } catch {
                if let storage = try? ManagedIPAStorage(store: self.stateStore),
                   transfer.retireIfEmpty(in: storage) { return }
                Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.signa.app", category: "Downloads")
                    .error("Could not recover a pending IPA download.")
            }
        }
        manager.onProgress = { [weak self] owner, bytesWritten, totalExpected in
            guard let self else { return }
            if let direct = owner.direct {
                self.updateDirectImport(direct, written: bytesWritten, expected: totalExpected)
                return
            }
            guard let context = owner.source else { return }
            var state = self.activeDownloads[context.key] ?? context.initialState
            state.bytesWritten = bytesWritten
            state.totalBytesExpected = totalExpected
            state.fractionCompleted = totalExpected > 0 ? min(max(Double(bytesWritten) / Double(totalExpected), 0), 1) : nil
            self.activeDownloads[context.key] = state
            self.syncLiveActivity()
        }
        manager.onComplete = { [weak self] owner, transfer in
            guard let self else { return }
            if let direct = owner?.direct {
                await self.finishDirectImport(direct, transfer: transfer)
                return
            }
            let context = owner?.source
            if let context {
                self.activeDownloads.removeValue(forKey: context.key)
                self.downloadErrors.removeValue(forKey: context.key)
            }
            if !self.activeDownloads.isEmpty { self.syncLiveActivity() }
            do {
                let imported = try await self.indexPendingIPA(transfer, context: context)
                self.syncLiveActivity(completedDownloadName: context?.name ?? imported.displayName)
                SignaHaptics.downloadCompleted()
            } catch {
                self.failSourceDownload(context, error: error)
            }
        }
        manager.onFailure = { [weak self] owner, error in
            guard let self else { return }
            if let direct = owner?.direct {
                guard self.activeImportRunToken == nil || self.activeImportRunToken == direct.id else { return }
                self.activeImportRunToken = nil
                self.activeIPAImport = nil
                self.recordIPAImportFailure(error, local: false)
            } else {
                self.failSourceDownload(owner?.source, error: error)
            }
        }
        manager.onFinishEvents = { [weak self] completion in
            guard let store = self?.stateStore else { completion(); return }
            store.flush { completion() }
        }
    }

    private func indexPendingIPA(
        _ transfer: PendingIPADownload, context: SourceDownloadContext?
    ) async throws -> ImportedAppItem {
        guard let stateStore else { throw CocoaError(.fileWriteNoPermission) }
        let storage = try ManagedIPAStorage(store: stateStore)
        if let existing = apps.first(where: { $0.id == transfer.id }) {
            // The snapshot may have committed immediately before termination.
            guard !existing.isSigned, existing.ipaURL == storage.documents.appendingPathComponent(transfer.relativePath),
                  !FileManager.default.fileExists(atPath: transfer.stagedURL.path) else {
                throw CocoaError(.fileWriteFileExists)
            }
            stateStore.acknowledgeWhenSaved(transfer)
            persistState()
            return existing
        }
        let item: ImportedAppItem
        do {
            item = try await transfer.prepareForLibrary(in: storage, context: context)
        } catch let error as IPAInspectorError where error != .unreadableArchive {
            // Only a conclusively invalid private staging file can be discarded.
            // Storage, protection and transient I/O errors remain retryable.
            if !transfer.preparedForPublication { transfer.discard() }
            throw error
        }
        stateStore.acknowledgeWhenSaved(transfer)
        apps.insert(item, at: 0)
        refreshStorageUsage()
        return item
    }

    private func failSourceDownload(_ context: SourceDownloadContext?, error: Error) {
        if let context { activeDownloads.removeValue(forKey: context.key) }
        if (error as? URLError)?.code == .cancelled {
            syncLiveActivity()
            return
        }
        let message = error.localizedDescription
        if let context { downloadErrors[context.key] = message }
        lastBannerError = message
        syncLiveActivity(failedDownloadName: context?.name)
        SignaHaptics.downloadFailed()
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
        stateStore.save(stateSnapshot)
    }

    private var stateSnapshot: SignaStateStore.Snapshot {
        SignaStateStore.Snapshot(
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
        SourceDownloadContext.key(for: entry, version: version ?? entry.version)
    }

    public func activeDownload(for entry: SourceAppEntry, version: String? = nil) -> SourceDownloadState? {
        guard !activeDownloads.isEmpty else { return nil }
        return activeDownloads[downloadKey(for: entry, version: version)]
    }

    public func startSourceDownload(entry: SourceAppEntry, version selectedVersion: SourceAppVersion? = nil) {
        let context = SourceDownloadContext(entry: entry, version: selectedVersion?.version ?? entry.version)
        let url = selectedVersion?.downloadURL ?? entry.downloadURL
        do {
            guard try (backgroundDownloads ?? .shared).startDownload(context: .source(context), from: url) else { return }
            downloadErrors.removeValue(forKey: context.key)
            var state = context.initialState
            state.totalBytesExpected = selectedVersion?.sizeBytes ?? entry.sizeBytes ?? -1
            activeDownloads[context.key] = state
            syncLiveActivity()
            SignaHaptics.downloadStarted()
        } catch {
            failSourceDownload(context, error: error)
        }
    }

    public func cancelSourceDownload(key: String) {
        (backgroundDownloads ?? .shared).cancelDownload(key: key)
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
            let key = identities[idx].materialKey
            let directory = try managedProfilesDirectory(for: key, create: false)
            try keychainStore.deleteSecret(account: "\(key).password")
            do {
                try FileManager.default.removeItem(at: directory)
            } catch CocoaError.fileNoSuchFile {
                // The identity may have no profiles or this may be a retry.
            }
            // Restore uses the P12 as the existence marker. Delete it last so an
            // interrupted removal is still reachable for retry after relaunch.
            try keychainStore.deleteSecret(account: "\(key).p12")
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
        try ingestCertificate(
            p12Data: payload.p12Data,
            password: payload.p12Password,
            profilePayloads: payload.profiles.map(\.data),
            deviceUDID: payload.deviceUDID
        )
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

        let key = identities[idx].materialKey
        guard let p12Data = try? keychainStore.loadSecret(account: "\(key).p12") else {
            identities[idx].recordOCSPStatus(.unknown(reason: "Certificate data unavailable."))
            return
        }
        let passwordData = try? keychainStore.loadSecret(account: "\(key).password")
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
        profilePayloads: [Data],
        deviceUDID: String? = nil
    ) throws -> CertificateIdentity {
        guard let stateStore else { throw CocoaError(.fileWriteNoPermission) }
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

        let initialOCSP: OCSPStatus = {
            if let notAfter = certInfo.notAfter, notAfter <= Date() {
                return .expired
            }
            return .unknown(reason: "Checking…")
        }()

        let teamID = certInfo.teamID ?? parsedProfiles.first?.primaryTeamID ?? ""
        let existingIndex = identities.firstIndex { $0.id == certInfo.sha256Fingerprint }
        let previous = existingIndex.map { identities[$0] }
        var identity = previous ?? CertificateIdentity(
            commonName: certInfo.commonName,
            teamID: teamID,
            sha1Fingerprint: certInfo.sha1Fingerprint,
            sha256Fingerprint: certInfo.sha256Fingerprint,
            notBefore: certInfo.notBefore,
            notAfter: certInfo.notAfter,
            ocspResponderURLs: certInfo.ocspResponderURLs,
            ocspStatus: initialOCSP
        )
        var payloads = [String: Data]()
        for (profile, data) in zip(parsedProfiles, profilePayloads) {
            identity.mergeProfile(profile)
            payloads[profile.uuid] = data
        }
        if identity.defaultProfileUUID == nil {
            identity.defaultProfileUUID = identity.matchingExplicitProfile()?.uuid ?? identity.profiles.first?.uuid
        }
        identity.materialGeneration = UUID()
        var proposal = stateSnapshot
        if let existingIndex {
            proposal.identities[existingIndex] = identity
        } else {
            proposal.identities.insert(identity, at: 0)
        }
        proposal.selectedIdentityID = identity.id
        proposal.selectedProfileUUID = identity.defaultProfileUUID
        if let udid = deviceUDID?.trimmingCharacters(in: .whitespacesAndNewlines), !udid.isEmpty {
            proposal.boundOrderUDID = udid
            proposal.knownDeviceUDID = udid
        }

        let change = try CertificateMaterialTransaction(
            store: stateStore, keys: keychainStore, replacing: previous, with: identity
        )
        try change.publish(p12: p12Data, password: password, payloads: payloads) {
            try stateStore.commitCertificateChange(proposal)
        }
        // No observer sees the replacement before its credentials and snapshot
        // have committed. Do not schedule another identical debounced save.
        isRestoringState = true
        identities = proposal.identities
        selectedIdentityID = proposal.selectedIdentityID
        selectedProfileUUID = proposal.selectedProfileUUID
        if boundOrderUDID != proposal.boundOrderUDID { boundOrderUDID = proposal.boundOrderUDID }
        isRestoringState = false

        if let previous, signingWork?.materialKey == previous.materialKey {
            // Only the generation named in the running request is still borrowed.
            // Repeated imports must not retain every intermediate key and profile.
            signingWork?.retireMaterial = change.retirePrevious
        } else {
            change.retirePrevious()
        }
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
        guard let idx = identities.firstIndex(where: { identity in
            profile.teamIdentifiers.contains(identity.teamID)
                && profile.matchesCertificate(sha1: identity.sha1Fingerprint, sha256: identity.sha256Fingerprint)
        }) else {
            throw CertificateImportError.profileDoesNotMatchCertificate(profileName: profile.name)
        }
        let profilesDir = try managedProfilesDirectory(for: identities[idx].materialKey)
        let dest = profilesDir.appendingPathComponent("\(profile.uuid).mobileprovision")
        try data.write(to: dest, options: .atomic)
        identities[idx].mergeProfile(profile)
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
        signingWork = SigningWork(task: task, materialKey: request.identity.materialKey)
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func performSigning(_ request: SigningRequest, jobID: UUID) async {
        defer {
            signingWork?.retireMaterial?()
            signingWork = nil
        }
        let accessedDylibs = request.injectedDylibURLs.filter { $0.startAccessingSecurityScopedResource() }
        defer {
            for url in accessedDylibs {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            try Task.checkCancellation()
            var finished = try await signingEngine.sign(request, jobID: jobID) { [weak self] snapshot in
                // The initial state and published result are already delivered by this method.
                guard snapshot.signedIPAURL == nil,
                      snapshot.jobID != jobID || snapshot.phase != .unpack || snapshot.fractionCompleted > 0.05 else { return }
                Task { @MainActor [weak self] in
                    guard let self, let current = self.activeSigningJob,
                          current.jobID == jobID || current.jobID == snapshot.jobID,
                          current.phase.rawValue <= snapshot.phase.rawValue,
                          current.phase != snapshot.phase || current.fractionCompleted <= snapshot.fractionCompleted,
                          self.signingWork?.task.isCancelled == false else { return }
                    self.activeSigningJob = snapshot
                }
            }
            // If publication won the cancellation race, keep the finished artifact indexed.
            if finished.verificationReport?.isVerified == true, let signedURL = finished.signedIPAURL {
                let attrs = try? FileManager.default.attributesOfItem(atPath: signedURL.path)
                let sizeBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? request.app.fileSizeBytes
                // The next OTA may reuse this job. Repacking changes the transfer length.
                finished.fileSizeBytes = sizeBytes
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
            activeSigningJob = finished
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
        guard let task = signingWork?.task, let jobID = activeSigningJob?.jobID else { return }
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
                throw CancellationError()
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

    /// Resending the same IPA can reuse its signing job. Only the install URL
    /// contains the per-session route UUID. Consume each openURL result once.
    func handleInstallOpenResult(for installURL: URL, accepted: Bool) -> Bool {
        guard isServingLocalOTA, lastOTAInstallURL == installURL,
              activeSigningJob?.phase == .install, activeSigningJob?.sentToiOS == false else { return false }
        if accepted {
            activeSigningJob?.sentToiOS = true
        } else {
            stopLocalServer()
        }
        return true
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
        cancelImportWork()
        activeImportCleanupDirectory = cleanupDirectory
        let runToken = UUID()
        activeImportRunToken = runToken

        selectedTab = .apps
        libraryFilter = .library
        lastBannerError = nil
        lastIPAImportFailure = nil
        SignaHaptics.downloadStarted()
        if !url.isFileURL, let backgroundDownloads, cleanupDirectory == nil {
            let name = url.lastPathComponent.isEmpty ? "app.ipa" : url.lastPathComponent
            let direct = DirectIPAContext(id: runToken, name: name, hostname: url.host ?? "")
            do {
                guard try backgroundDownloads.startDownload(context: .direct(direct), from: url) else {
                    throw URLError(.cannotCreateFile)
                }
                updateDirectImport(direct, written: 0, expected: -1)
            } catch {
                activeImportRunToken = nil
                activeIPAImport = nil
                recordIPAImportFailure(error, local: false)
            }
            return
        }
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
                self.recordIPAImportFailure(error, local: url.isFileURL)
            }
        }
    }

    private func updateDirectImport(_ direct: DirectIPAContext, written: Int64, expected: Int64) {
        guard activeImportRunToken == nil || activeImportRunToken == direct.id else { return }
        activeImportRunToken = direct.id
        activeIPAImport = IPAImportProgress(
            id: direct.id, fileName: direct.name, stage: .transferring,
            bytesCompleted: written, totalBytesExpected: expected
        )
    }

    private func finishDirectImport(_ direct: DirectIPAContext, transfer: PendingIPADownload) async {
        guard !Task.isCancelled else { transfer.discard(); return }
        // A restored transfer may reach its terminal event before the first progress event.
        // Never replace a newer local file import with the old transfer's card.
        if activeImportRunToken == nil || activeImportRunToken == direct.id {
            activeImportRunToken = direct.id
            activeIPAImport = IPAImportProgress(id: direct.id, fileName: direct.name, stage: .inspecting)
        }
        defer {
            if activeImportRunToken == direct.id {
                activeImportRunToken = nil
                activeIPAImport = nil
            }
        }
        do {
            _ = try await indexPendingIPA(transfer, context: nil)
            if activeImportRunToken == direct.id, !Task.isCancelled { SignaHaptics.downloadCompleted() }
        } catch {
            if Task.isCancelled || error is CancellationError {
                if FileManager.default.fileExists(atPath: transfer.stagedURL.path) { transfer.discard() }
                return
            }
            guard activeImportRunToken == direct.id else { return }
            recordIPAImportFailure(error, local: false)
        }
    }

    private func recordIPAImportFailure(_ error: Error, local: Bool) {
        guard !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
        switch error {
        case is IPAInspectorError:
            lastIPAImportFailure = .invalidIPA
            lastBannerError = IPAInspectorError.invalidZipArchive.errorDescription
        case is URLError, is SignaNetworkError, is SourceParserError:
            lastIPAImportFailure = .downloadFailed
            lastBannerError = "Couldn’t download this IPA. Check the HTTPS URL and try again."
        default:
            lastIPAImportFailure = local ? .fileImportFailed : .downloadFailed
            lastBannerError = error.localizedDescription
        }
        SignaHaptics.downloadFailed()
    }

    private func cancelImportWork() {
        activeImportTask?.cancel()
        activeImportTask = nil
        backgroundDownloads?.cancelDownload(key: IPADownloadContext.directKey)
    }

    public func cancelActiveIPAImport() {
        cancelImportWork()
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

        let storage = try ManagedIPAStorage(store: stateStore)
        // Never expose a half-copied file as a Library IPA. A picker or Files import
        // uses the same publication receipt as a download, with no additional IPA copy.
        let local = url.isFileURL && sourceMetadata == nil && showImportCard && stateStore != nil
            ? PendingIPADownload(localFile: rawFilename, id: entryID, in: storage.downloads) : nil
        let entryDir = local?.directory ?? storage.library.appendingPathComponent(entryID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: entryDir, withIntermediateDirectories: true)
        guard ManagedIPAStorage.isDirectory(entryDir) else { throw CocoaError(.fileWriteInvalidFileName) }
        let destURL = local?.stagedURL ?? entryDir.appendingPathComponent(IPATransfer.ipaFilename(rawFilename))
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
                try await IPATransfer.transferLocalIPA(from: url, to: destURL, move: moveStagedFile, onProgress: onProgress)
            } else {
                let verifiedURL = try UniversalSourceParser.validateHTTPSURL(url.absoluteString)
                if sourceHostname == nil {
                    sourceHostname = verifiedURL.host
                }
                try await IPATransfer.downloadHTTPSIPAWithProgress(from: verifiedURL, to: destURL, onProgress: onProgress)
            }

            try Task.checkCancellation()
            if showImportCard, var current = activeIPAImport, current.id == entryID {
                current.stage = .inspecting
                current.canCancel = true
                activeIPAImport = current
            }

            if let local { return try await indexPendingIPA(local, context: nil) }
            let metadata = try await IPATransfer.inspectLocalIPA(at: destURL)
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
            if let local {
                local.discard()
            } else {
                try? FileManager.default.removeItem(at: entryDir)
            }
            try Task.checkCancellation()
            throw error
        }
    }

    public func removeApp(id: UUID) {
        guard let idx = apps.firstIndex(where: { $0.id == id }) else { return }
        lastBannerError = nil
        do {
            try ManagedIPAStorage(store: stateStore).removeFile(for: apps[idx])
        } catch {
            lastBannerError = error.localizedDescription
            return
        }
        apps.remove(at: idx)
        stateStore?.removeAppArtifacts(for: id)
        refreshStorageUsage()
    }

    public func refreshStorageUsage() {
        refreshStorageUsage(removingAbandoned: false)
    }

    private func refreshStorageUsage(removingAbandoned: Bool) {
        // Coalesce requests instead of running full traversals concurrently and
        // discarding all but one of their results.
        guard storageScan == .idle else {
            storageScan = .needsRefresh
            return
        }
        guard let storage = try? ManagedIPAStorage(store: stateStore) else { return }
        storageScan = .running
        let activeJobID = activeSigningJob?.jobID
        let includeStalePicks = activeJobID == nil && activeIPAImport == nil
        let cutoff = Self.storageSessionStart
        Task.detached(priority: .utility) { [weak self] in
            if removingAbandoned {
                storage.removeAbandonedFiles(before: cutoff, activeJobID: activeJobID, includeStalePicks: includeStalePicks)
            }
            let result = await storage.measure(activeJobID: activeJobID, includeStalePicks: includeStalePicks, before: cutoff)
            await MainActor.run { [weak self] in
                guard let self else { return }
                let refreshAgain = self.storageScan == .needsRefresh
                self.storageScan = .idle
                if refreshAgain {
                    self.refreshStorageUsage()
                    return
                }
                self.storageBreakdown = result
                self.cacheSizeBytes = result.tempCacheBytes
            }
        }
    }

    public func clearCache() {
        guard let storage = try? ManagedIPAStorage(store: stateStore) else { return }
        let activeJobID = activeSigningJob?.jobID
        let includePicks = activeJobID == nil && activeIPAImport == nil
        let cutoff = Self.storageSessionStart
        Task.detached(priority: .utility) { [weak self] in
            storage.clearDisposableCache(before: cutoff, activeJobID: activeJobID, includeStalePicks: includePicks)
            #if canImport(UIKit)
            URLCache.shared.removeAllCachedResponses()
            await SignaImageCache.shared.clearDiskCache()
            #endif
            await self?.refreshStorageUsage()
        }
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

private struct PreviewSigningEngine: SignaSigningEngineProtocol {
    func sign(
        _ request: SigningRequest,
        onProgress: @escaping @Sendable (SigningJobSnapshot) -> Void
    ) async throws -> SigningJobSnapshot {
        try await sign(request, jobID: UUID(), onProgress: onProgress)
    }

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
