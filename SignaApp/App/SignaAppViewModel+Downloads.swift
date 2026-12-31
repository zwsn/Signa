import Foundation
import os
import SignaCore

public enum SignaNetworkError: LocalizedError, Equatable {
    case httpStatus(Int)

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code):
            "Server returned HTTP \(code)."
        }
    }
}

extension SignaAppViewModel {
    public var isDownloadingSourceApp: Bool {
        !activeDownloads.isEmpty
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

    func indexPendingIPA(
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

    // MARK: - Source downloads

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

    // MARK: - Direct IPA imports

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

    // MARK: - Live Activity coordination

    func syncLiveActivity(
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
                isIndeterminate: dl.fractionCompleted == nil,
                isSourceDownload: true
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
                isIndeterminate: imp.fractionCompleted == nil,
                isSourceDownload: false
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
                isIndeterminate: false,
                isSourceDownload: true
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
                isIndeterminate: false,
                isSourceDownload: true
            )
            liveActivityController.sync(state: state, jobID: activityID, autoDismissAfterSeconds: 8)
            return
        }

        downloadActivityID = nil
        liveActivityController.endImmediately()
    }
}
