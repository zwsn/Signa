import Foundation
import Observation
import os
import SignaCore
import SignaEngine
import SignaInstall
#if canImport(UIKit)
import UIKit
#endif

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
    var activeImportTask: Task<Void, Never>?
    var activeImportRunToken: UUID?
    var activeImportCleanupDirectory: URL?
    @ObservationIgnored weak var backgroundDownloads: BackgroundIPADownloadManager?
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

    // Settings state (single Worker mode only)
    public var installMode: OTAInstallMode = .localZeroUpload
    public var customManifestWorkerURLString: String = "" {
        didSet { persistState() }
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

    let signingEngine: SignaSigningEngineProtocol
    let keychainStore: KeychainStoreProtocol
    let syncClient: CertSyncProviderClient
    let stateStore: SignaStateStore?
    let sourceDataLoader: @MainActor (URL) async throws -> Data
    var isRestoringState = false
    private var didTriggerLaunchSourceRefresh = false
    private(set) var loopbackServer: LoopbackHTTPServer?
    let liveActivityController = SignaLiveActivityController()
    private let deviceUDIDBox: LockedStringBox
    var signingWork: SigningWork?
    var downloadActivityID: UUID?
    private(set) var otaSessionToken: UUID?
    private var otaTimeoutTask: Task<Void, Never>?
    @ObservationIgnored var storageScan: StorageScan = .idle
    private static let localOTAHostingTimeoutSeconds: Int = 180
    #if canImport(UIKit)
    var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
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
            deviceUDIDProvider: { udidBox.get() },
            substrateShimProvider: {
                Bundle.main.privateFrameworksURL?.appendingPathComponent("libSignaSubstrate.dylib")
            }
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

    private func seedOfficialSourceIfNeeded() {
        guard !didSeedOfficialSource else { return }
        didSeedOfficialSource = true
        let officialURL = SignaDefaults.officialSourceURL
        if subscribedSource(for: officialURL) == nil {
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

    func persistState() {
        guard !isRestoringState, let stateStore else { return }
        stateStore.save(stateSnapshot)
    }

    var stateSnapshot: SignaStateStore.Snapshot {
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

    public func refreshSourcesOnLaunchIfNeeded() async {
        guard !didTriggerLaunchSourceRefresh else { return }
        didTriggerLaunchSourceRefresh = true
        guard !sources.isEmpty else { return }
        await refreshAllSources(silentOfflineFailure: true)
    }

    public func handleIncomingURL(_ url: URL) {
        if url.scheme?.lowercased() == "signa" {
            if url.host?.lowercased() == "signing-activity" {
                handleSigningActivityURL(url)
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

    private func handleSigningActivityURL(_ url: URL) {
        let route = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "route" })?
            .value?
            .lowercased()

        // Priority 1: Active signing or local OTA install job
        if isSigningInProgress || (activeSigningJob != nil && (activeSigningJob?.phase != .install || isServingLocalOTA)) {
            if selectedTab != .apps { selectedTab = .apps }
            lastBannerError = nil
            return
        }

        // Priority 2: Active Sources download (never switch tabs away from the user's Sources screen)
        if !activeDownloads.isEmpty {
            if selectedTab != .sources { selectedTab = .sources }
            lastBannerError = nil
            return
        }

        // Priority 3: Active direct IPA import
        if activeIPAImport != nil {
            if selectedTab != .apps { selectedTab = .apps }
            libraryFilter = .library
            lastBannerError = nil
            return
        }

        // Fallback: terminal / cold-relaunch / legacy bare URL
        switch route {
        case "source-download", "source-download-failed":
            if selectedTab != .sources { selectedTab = .sources }
        case "download-ready", "direct-download", "direct-download-failed":
            if selectedTab != .apps { selectedTab = .apps }
            libraryFilter = .library
        case "signing":
            if selectedTab != .apps { selectedTab = .apps }
            if activeSigningJob == nil { libraryFilter = .library }
        default:
            if !downloadErrors.isEmpty {
                if selectedTab != .sources { selectedTab = .sources }
            } else {
                if selectedTab != .apps { selectedTab = .apps }
                if activeSigningJob == nil { libraryFilter = .library }
            }
        }

        if route != "source-download-failed" && route != "direct-download-failed" {
            lastBannerError = nil
        }
    }

    // MARK: - Local server lifetime (owns the private setters for the current session)

    @discardableResult
    public func prepareLocalOTAInstall(
        ipaURL: URL,
        bundleIdentifier: String,
        version: String,
        title: String,
        loopbackHost: LoopbackHost = .ipv4,
        expectedFileSize: Int64? = nil,
        signedAt: Date? = nil,
        iconPNGData: Data? = nil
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
        let sessionPath = "/\(sessionToken.uuidString.lowercased())"
        let routePath = "\(sessionPath)/app.ipa"
        let iconRoutePath = iconPNGData.flatMap {
            LoopbackHTTPServer.hasPNGSignature($0) ? "\(sessionPath)/icon.png" : nil
        }
        otaSessionToken = sessionToken
        let server = LoopbackHTTPServer()
        loopbackServer = server

        do {
            let port = try await server.start(
                servingFileAt: ipaURL,
                routePath: routePath,
                expectedFileSize: expectedFileSize,
                modifiedNoLaterThan: signedAt,
                iconData: iconPNGData,
                iconRoutePath: iconRoutePath,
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
            let iconURL = try iconRoutePath.map {
                try OTAManifestURLBuilder.buildLoopbackPackageURL(host: loopbackHost, port: port, packagePath: $0)
            }
            let manifestURL = try OTAManifestURLBuilder.buildManifestURL(
                OTAManifestRequest(
                    workerBaseURL: workerURL,
                    loopbackHost: loopbackHost,
                    port: port,
                    packagePath: routePath,
                    bundleId: bundleIdentifier,
                    version: version,
                    title: title,
                    iconURL: iconURL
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
}
