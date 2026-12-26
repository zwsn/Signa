import Darwin
import Foundation
import SignaCore

/// Uses the same roots as the state snapshot, including the pre-migration layout.
/// Looking up a path never creates a directory.
struct ManagedIPAStorage: Sendable {
    let documents: URL
    let support: URL
    let temporary: URL

    init(store: SignaStateStore?, temporary: URL = FileManager.default.temporaryDirectory) throws {
        self.temporary = temporary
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

    static func isDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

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

    var cacheDirectory: URL {
        temporary.appendingPathComponent("SignaCache", isDirectory: true)
    }

    func prepareAndMigrate() {
        let fm = FileManager.default
        for (legacy, destination) in [(legacyLibrary, library), (legacySigned, signed)] {
            try? fm.createDirectory(at: destination, withIntermediateDirectories: true)
            guard legacy != destination, Self.isDirectory(legacy), Self.isDirectory(destination),
                  let items = try? fm.contentsOfDirectory(at: legacy, includingPropertiesForKeys: []) else { continue }
            for item in items {
                // Do not expose an interrupted archive in Files or refresh its
                // change time during migration. Cleanup inspects both Signed roots.
                if destination == signed, Self.partialID(item.lastPathComponent) != nil { continue }
                // A collision must keep both copies; moveItem never replaces an existing target.
                try? fm.moveItem(at: item, to: destination.appendingPathComponent(item.lastPathComponent))
            }
            // Unlike recursive removal, this succeeds only while the folder is still empty.
            _ = rmdir(legacy.path)
        }
    }

    /// Only exact names created by the engine and picker are ours. A directory
    /// created in this process may still belong to an open form or a pending copy.
    private static let workPrefixes = ["SignaWork-", "SignaIPAPick-", "SignaDylibPick-", "SignaCertPick-"]
    private static let partialNameLength = 1 + 36 + ".partial".utf8.count

    private static func partialID(_ name: String) -> UUID? {
        guard name.utf8.count == partialNameLength, name.hasPrefix("."), name.hasSuffix(".partial"),
              let id = UUID(uuidString: String(name.dropFirst().prefix(36))),
              name == ".\(id.uuidString).partial" else { return nil }
        return id
    }

    private static func knownWorkID(_ name: String, includePicks: Bool) -> UUID? {
        guard let prefix = workPrefixes.first(where: { name.hasPrefix($0) }),
              includePicks || prefix == "SignaWork-",
              let id = UUID(uuidString: String(name.dropFirst(prefix.count))),
              name == prefix + id.uuidString else { return nil }
        return id
    }

    private static func predates(_ info: stat, _ cutoff: Date) -> Bool {
        // Use whole seconds conservatively: a close call can wait for the next launch.
        let limit = Int(cutoff.timeIntervalSince1970)
        return info.st_birthtimespec.tv_sec < limit && info.st_mtimespec.tv_sec < limit && info.st_ctimespec.tv_sec < limit
    }

    /// No deep discovery walk. Only a confirmed, abandoned private work directory
    /// is removed recursively. Never remove a regular IPA or traverse a symlink.
    @discardableResult
    func removeAbandonedFiles(before cutoff: Date, activeJobID: UUID?, includeStalePicks: Bool) -> Int {
        var removed = 0
        for root in documents == support ? [signed, downloads] : [signed, legacySigned, downloads] {
            let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { continue }
            guard let stream = fdopendir(fd) else { close(fd); continue }
            defer { closedir(stream) } // fdopendir consumed fd
            // Stream the pinned directory. No list of all signed filenames, and
            // no String allocation or file metadata reads for unrelated entries.
            while let entry = readdir(stream) {
                guard entry.pointee.d_namlen == Self.partialNameLength,
                      entry.pointee.d_name.0 == 0x2e else { continue }
                let name = withUnsafeBytes(of: &entry.pointee.d_name) { bytes in
                    String(decoding: bytes.prefix(Self.partialNameLength), as: UTF8.self)
                }
                guard let id = Self.partialID(name), id != activeJobID else { continue }
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                      info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, Self.predates(info, cutoff) else { continue }
                if root == downloads {
                    // A publication ticket means inspection succeeded. The file must
                    // be replayed, not deleted, even if the last rename was interrupted.
                    let marker = "\(id.uuidString).\(PendingIPADownload.ticketExtension)"
                    guard fstatat(fd, marker, &info, AT_SYMLINK_NOFOLLOW) < 0, errno == ENOENT else { continue }
                }
                if unlinkat(fd, name, 0) == 0 { removed += 1 }
            }
        }
        visitTemporaryWork(before: cutoff, skipping: activeJobID, includePicks: includeStalePicks) { url in
            do {
                try FileManager.default.removeItem(at: url)
                removed += 1
            } catch {
                // A busy or protected folder is retried on a later launch.
            }
        }
        return removed
    }

    private func visitTemporaryWork(
        before cutoff: Date, skipping activeJobID: UUID?, includePicks: Bool, visit: (URL) -> Void
    ) {
        guard Self.isDirectory(temporary),
              let names = try? FileManager.default.contentsOfDirectory(atPath: temporary.path) else { return }
        for name in names {
            guard let id = Self.knownWorkID(name, includePicks: includePicks), id != activeJobID else { continue }
            let url = temporary.appendingPathComponent(name, isDirectory: true)
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  Self.predates(info, cutoff) else { continue }
            visit(url)
        }
    }

    func clearDisposableCache(before cutoff: Date, activeJobID: UUID?, includeStalePicks: Bool) {
        if Self.isDirectory(cacheDirectory) {
            try? FileManager.default.removeItem(at: cacheDirectory)
        }
        removeAbandonedFiles(before: cutoff, activeJobID: activeJobID, includeStalePicks: includeStalePicks)
        // Downloads contains durable hand-offs, not disposable cache data.
    }

    func measure(activeJobID: UUID?, includeStalePicks: Bool, before cutoff: Date = Date()) async -> StorageUsageBreakdown {
        let includeLegacy = documents != support
        let libraryBytes = Self.directorySizeBytes(at: library)
            + (includeLegacy ? Self.directorySizeBytes(at: legacyLibrary) : 0)
        let signedBytes = Self.directorySizeBytes(at: signed)
            + (includeLegacy ? Self.directorySizeBytes(at: legacySigned) : 0)
        var tempBytes: Int64 = 0
        #if canImport(UIKit)
        tempBytes += Self.directorySizeBytes(at: cacheDirectory)
        visitTemporaryWork(before: cutoff, skipping: activeJobID, includePicks: includeStalePicks) {
            tempBytes += Self.directorySizeBytes(at: $0)
        }
        tempBytes += Int64(URLCache.shared.currentDiskUsage)
        tempBytes += await SignaImageCache.shared.diskCacheSizeBytes()
        #endif
        return StorageUsageBreakdown(libraryBytes: libraryBytes, signedBytes: signedBytes, tempCacheBytes: tempBytes)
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
