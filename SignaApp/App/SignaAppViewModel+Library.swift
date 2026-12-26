import Foundation
import SignaCore

public enum IPAImportFailure: Equatable, Sendable {
    case invalidIPA
    case downloadFailed
    case fileImportFailed
}

extension SignaAppViewModel {
    enum StorageScan { case idle, running, needsRefresh }

    // Captured before scheduling the first storage scan; never advance it on foregrounding.
    private static let storageSessionStart = Date()

    public var isImportingIPA: Bool {
        activeIPAImport != nil
    }

    public var filteredApps: [ImportedAppItem] {
        switch libraryFilter {
        case .library:
            apps.filter { !$0.isSigned }
        case .signed:
            apps.filter(\.isSigned)
        }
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

    // MARK: - Storage usage and cleanup

    public func refreshStorageUsage() {
        refreshStorageUsage(removingAbandoned: false)
    }

    func refreshStorageUsage(removingAbandoned: Bool) {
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
}
