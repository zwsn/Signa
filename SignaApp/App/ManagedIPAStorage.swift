import Darwin
import Foundation
import SignaCore

/// Uses the same roots as the state snapshot, including the pre-migration layout.
/// Looking up a path never creates a directory.
struct ManagedIPAStorage: Sendable {
    let documents: URL
    let support: URL

    init(store: SignaStateStore?) throws {
        documents = try store?.documentsDirectory ?? FileManager.default.url(
            for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false
        )
        support = try store?.baseDirectory ?? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
        ).appendingPathComponent("Signa", isDirectory: true)
    }

    var library: URL { documents.appendingPathComponent("Library", isDirectory: true) }
    var signed: URL { documents.appendingPathComponent("Signed", isDirectory: true) }
    var legacyLibrary: URL { support.appendingPathComponent("Library", isDirectory: true) }
    var legacySigned: URL { support.appendingPathComponent("Signed", isDirectory: true) }
    var downloads: URL { support.appendingPathComponent("Downloads", isDirectory: true) }

    /// Unlink only this IPA. Neither a similarly named folder nor a neighboring file
    /// belongs to the record. Remove an entry directory only when it has become empty.
    func removeFile(for item: ImportedAppItem) throws {
        let file = item.ipaURL.standardizedFileURL
        guard file.isFileURL, file.pathExtension.lowercased() == "ipa" else { return }
        let parent = file.deletingLastPathComponent()
        let grouped = !item.isSigned && parent.lastPathComponent == item.id.uuidString
        let root = grouped ? parent.deletingLastPathComponent() : parent
        let current = item.isSigned ? signed : library
        guard root.path == current.standardizedFileURL.path ||
                root.path == (item.isSigned ? legacySigned : legacyLibrary).standardizedFileURL.path else {
            // An unmanaged reference can be forgotten, never deleted from disk.
            return
        }

        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let rootFD = open(root.path, flags)
        guard rootFD >= 0 else { return try ignoreMissing(errno) }
        defer { close(rootFD) }

        let directoryFD = grouped ? openat(rootFD, parent.lastPathComponent, flags) : rootFD
        guard directoryFD >= 0 else { return try ignoreMissing(errno) }
        defer { if grouped { close(directoryFD) } }
        if unlinkat(directoryFD, file.lastPathComponent, 0) != 0 {
            try ignoreMissing(errno)
        }
        if grouped {
            _ = unlinkat(rootFD, parent.lastPathComponent, AT_REMOVEDIR)
        }
    }

    private func ignoreMissing(_ code: Int32) throws {
        guard code != ENOENT else { return }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    static var cacheDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("SignaCache", isDirectory: true)
    }

    func prepareAndMigrate() {
        let fm = FileManager.default
        for (legacy, destination) in [(legacyLibrary, library), (legacySigned, signed)] {
            try? fm.createDirectory(at: destination, withIntermediateDirectories: true)
            guard legacy != destination,
                  let items = try? fm.contentsOfDirectory(at: legacy, includingPropertiesForKeys: []) else { continue }
            for item in items {
                // A collision must keep both copies; moveItem never replaces an existing target.
                try? fm.moveItem(at: item, to: destination.appendingPathComponent(item.lastPathComponent))
            }
            // Unlike recursive removal, this succeeds only while the folder is still empty.
            _ = rmdir(legacy.path)
        }
    }

    func measure(activeJobID: UUID?, includeStalePicks: Bool) async -> StorageUsageBreakdown {
        let includeLegacy = documents != support
        let libraryBytes = Self.directorySizeBytes(at: library)
            + (includeLegacy ? Self.directorySizeBytes(at: legacyLibrary) : 0)
        let signedBytes = Self.directorySizeBytes(at: signed)
            + (includeLegacy ? Self.directorySizeBytes(at: legacySigned) : 0)
        var tempBytes = Self.directorySizeBytes(at: downloads)
        #if canImport(UIKit)
        tempBytes += Self.directorySizeBytes(at: Self.cacheDirectory)
        tempBytes += Self.orphanedWorkDirectoriesSizeBytes(skippingJobID: activeJobID, includeStalePicks: includeStalePicks)
        tempBytes += Int64(URLCache.shared.currentDiskUsage)
        tempBytes += await SignaImageCache.shared.diskCacheSizeBytes()
        #endif
        return StorageUsageBreakdown(libraryBytes: libraryBytes, signedBytes: signedBytes, tempCacheBytes: tempBytes)
    }

    private static func orphanedWorkDirectoriesSizeBytes(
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

    private static func directorySizeBytes(at url: URL) -> Int64 {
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
}
