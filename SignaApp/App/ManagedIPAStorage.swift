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
}
