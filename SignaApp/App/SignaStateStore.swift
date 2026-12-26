import Foundation
import os
import SignaCore

/// Sandbox-safe local persistence storing metadata relative to `Application Support/Signa/`.
/// Versions 1 and 2 use fingerprint-only accounts. Version 3 adds material generations.
/// Never writes absolute sandbox container paths and never stores `.p12` bytes or passwords.
/// Writes are serialized. Ordinary updates debounce; credential changes wait for the commit.
final class SignaStateStore: @unchecked Sendable {
    static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.signa.app", category: "StateStore")
    let baseDirectory: URL
    let documentsDirectory: URL
    private let ioQueue = DispatchQueue(label: "org.signa.state-store", qos: .utility)
    private let lock = NSLock()
    private var pendingSnapshot: Snapshot?
    private var pendingDownloads: [UUID: PendingIPADownload] = [:]
    private var scheduledWorkItem: DispatchWorkItem?
    private static let debounceInterval: TimeInterval = 0.15

    var stateFileURL: URL { baseDirectory.appendingPathComponent("state-v1.json") }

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

    func save(_ snapshot: Snapshot) {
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
    func flush(completion: @escaping @MainActor @Sendable () -> Void) {
        cancelScheduledWrite()
        ioQueue.async {
            self.drainPendingSnapshot()
            DispatchQueue.main.async(execute: completion)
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
        do {
            try writeSnapshot(snapshot, downloads: downloads)
        } catch {
            Self.logger.error("Could not save app state; preserving the previous snapshot.")
        }
    }

    /// A certificate import may retire the old material only after this exact
    /// snapshot wins the atomic rename. A failed write must not cancel older saves.
    func commitCertificateChange(_ snapshot: Snapshot) throws {
        try ioQueue.sync {
            let (scheduled, downloads) = lock.withLock { (scheduledWorkItem, pendingDownloads) }
            try writeSnapshot(snapshot, downloads: downloads)
            lock.withLock {
                guard scheduledWorkItem === scheduled else { return }
                scheduledWorkItem?.cancel()
                scheduledWorkItem = nil
                pendingSnapshot = nil
            }
        }
    }

    private func writeSnapshot(_ snapshot: Snapshot, downloads: [UUID: PendingIPADownload]) throws {
        let fm = FileManager.default
        try? fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)

        let appRecords = makeAppRecords(from: snapshot, fileManager: fm)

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
    }
}
