import CryptoKit
import Darwin
import Foundation
import SignaCore

/// Only small identifiers are persisted here. The feed and package URLs may
/// contain credentials; neither URLs nor absolute container paths belong in a ticket.
struct DownloadOrigin: Codable, Sendable {
    let feed: Data
    let name: String
    let bundleIdentifier: String
    let version: String

    init(_ context: SourceDownloadContext) {
        feed = Self.identifier(context.sourceURL)
        name = context.name
        bundleIdentifier = context.bundleIdentifier
        version = context.version
    }

    static func identifier(_ url: URL) -> Data {
        Data(SHA256.hash(data: Data(url.absoluteString.utf8)))
    }

    func resolve(in sources: [SubscribedSource]) -> SourceDownloadContext? {
        guard let source = sources.first(where: { Self.identifier($0.feedURL) == feed }) else { return nil }
        return SourceDownloadContext(origin: self, source: source)
    }
}

/// One small atomic ticket per download, not a global index rewritten on every progress event.
/// An incoming file is recoverable before the state snapshot is committed, including after
/// the same-volume rename into Documents. Never infer ownership of arbitrary library files.
struct PendingIPADownload: Sendable {
    private static let prefix = "signa.ipa.v1:"
    static let ticketExtension = "signa-download"
    let directory: URL
    let id: UUID
    private var record: Record

    private struct Record: Codable, Sendable {
        let schema: Int
        let id: UUID
        let request: Data?
        let sessionTaskID: Int?
        let direct: DirectFile?
        let localFilename: String?
        var origin: DownloadOrigin?
        var publication: FileStamp?
    }

    private struct DirectFile: Codable, Sendable {
        let hostname: String
        let filename: String
    }

    /// A rename preserves the file identity; a different file at the same path is not evidence
    /// of a successful move. This is a local recovery guard, not a content integrity check.
    private struct FileStamp: Codable, Equatable, Sendable {
        let inode: UInt64
        let size: Int64
        let seconds: Int
        let nanoseconds: Int

        init(_ url: URL) throws {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadInvalidFileName) }
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    var origin: DownloadOrigin? { record.origin }
    var stagedURL: URL {
        // A local copy must remain invisible to recovery until inspection has succeeded.
        directory.appendingPathComponent(record.localFilename == nil ? "\(id.uuidString).ipa" : ".\(id.uuidString).partial")
    }
    var ticketURL: URL { directory.appendingPathComponent("\(id.uuidString).\(Self.ticketExtension)") }
    var taskDescription: String { Self.prefix + id.uuidString }
    var relativePath: String {
        let filename = record.direct?.filename ?? record.localFilename ?? "\(id.uuidString).ipa"
        return "Library/\(id.uuidString)/\(filename)"
    }
    var preparedForPublication: Bool { record.publication != nil }

    init(
        in directory: URL, id: UUID = UUID(), context: SourceDownloadContext? = nil,
        request: URL? = nil, direct: DirectIPAContext? = nil, sessionTaskID: Int? = nil
    ) {
        self.directory = directory
        self.id = direct?.id ?? id
        record = Record(
            schema: 1, id: self.id, request: request.map(DownloadOrigin.identifier), sessionTaskID: sessionTaskID,
            direct: direct.map { DirectFile(hostname: $0.hostname, filename: IPATransfer.ipaFilename($0.name)) },
            localFilename: nil,
            origin: context.map(DownloadOrigin.init), publication: nil
        )
    }

    init(localFile name: String, id: UUID, in directory: URL) {
        self.id = id
        self.directory = directory
        record = Record(
            schema: 1, id: id, request: nil, sessionTaskID: nil, direct: nil,
            localFilename: IPATransfer.ipaFilename(name), origin: nil, publication: nil
        )
    }

    func directContext(for task: URLSessionDownloadTask) -> DirectIPAContext? {
        guard let direct = record.direct else { return nil }
        let raw = task.originalRequest?.url?.lastPathComponent ?? ""
        return DirectIPAContext(id: id, name: raw.isEmpty ? direct.filename : raw, hostname: direct.hostname)
    }

    static func identifier(_ description: String?) -> UUID? {
        guard let description, description.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(description.dropFirst(prefix.count)))
    }

    func save() throws {
        let data = try JSONEncoder().encode(record)
        guard data.count <= 64 * 1024 else { throw CocoaError(.fileWriteInvalidFileName) }
        try data.write(to: ticketURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// A missing ticket is allowed only for a private, UUID-named staging file
    /// produced by older releases. Malformed or future tickets are never overwritten.
    static func read(in directory: URL, id: UUID) throws -> Self {
        var ticket = Self(in: directory, id: id)
        let stamp = try FileStamp(ticket.ticketURL)
        guard stamp.size <= 64 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
        ticket.record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: ticket.ticketURL))
        guard ticket.record.id == id, ticket.record.schema == 1 else { throw CocoaError(.fileReadCorruptFile) }
        if let direct = ticket.record.direct {
            guard ticket.origin == nil, direct.filename == IPATransfer.ipaFilename(direct.filename) else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        if let local = ticket.record.localFilename {
            guard ticket.record.direct == nil, ticket.record.request == nil, ticket.origin == nil,
                  ticket.preparedForPublication, local == IPATransfer.ipaFilename(local) else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        return ticket
    }

    static func registered(in directory: URL, for task: URLSessionDownloadTask) throws -> Self? {
        if let id = identifier(task.taskDescription) {
            let ticket = try read(in: directory, id: id)
            if let request = task.originalRequest?.url, ticket.record.request != DownloadOrigin.identifier(request) {
                throw URLError(.badServerResponse)
            }
            return ticket
        }
        // A session-local task number alone is not a durable identity. If the tag
        // is absent, require both the exact request and one unambiguous ticket.
        guard task.taskDescription?.isEmpty != false, let url = task.originalRequest?.url else { return nil }
        let digest = DownloadOrigin.identifier(url)
        var restored: Self?
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
            guard name.hasSuffix(".\(ticketExtension)"), let id = UUID(uuidString: String(name.prefix(36))),
                  name == "\(id.uuidString).\(ticketExtension)",
                  let ticket = try? read(in: directory, id: id), !ticket.preparedForPublication,
                  ticket.record.sessionTaskID == task.taskIdentifier, ticket.record.request == digest else { continue }
            guard restored == nil else { return nil }
            restored = ticket
        }
        if let restored { task.taskDescription = restored.taskDescription }
        return restored
    }

    /// Enumerate only Signa's private, flat transfer directory. Read metadata, not IPA
    /// contents, and never traverse the user's Library to find prospective imports.
    static func scan(
        in directory: URL, excluding live: Set<UUID>, onEmpty: @Sendable (Self) -> Void
    ) async -> [Self] {
        guard ManagedIPAStorage.isDirectory(directory),
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        var seen = live
        var results = [Self]()
        for name in names {
            guard !Task.isCancelled else { break }
            guard name.hasSuffix(".ipa") || name.hasSuffix(".\(ticketExtension)"),
                  let id = UUID(uuidString: String(name.prefix(36))),
                  name == "\(id.uuidString).ipa" || name == "\(id.uuidString).\(ticketExtension)",
                  seen.insert(id).inserted else { continue }
            let ticket: Self
            do {
                ticket = try read(in: directory, id: id)
            } catch let error as POSIXError where error.code == .ENOENT {
                // Older releases staged UUID.ipa files without any receipt.
                ticket = Self(in: directory, id: id)
            } catch {
                continue
            }
            if ticket.preparedForPublication || (try? FileStamp(ticket.stagedURL)) != nil {
                results.append(ticket)
            } else {
                onEmpty(ticket)
            }
        }
        return results
    }

    /// Keep a one-day grace period for a late system callback. A stat failure is
    /// not proof of absence: only ENOENT permits retiring a recognized record.
    @discardableResult
    func retireIfEmpty(in storage: ManagedIPAStorage? = nil) -> Bool {
        func missing(_ url: URL) -> Bool {
            var info = stat()
            return lstat(url.path, &info) < 0 && errno == ENOENT
        }
        guard let stamp = try? FileStamp(ticketURL),
              stamp.seconds < Int(Date().timeIntervalSince1970) - 24 * 60 * 60,
              missing(stagedURL), let current = try? Self.read(in: directory, id: id) else { return false }
        if current.preparedForPublication {
            guard let storage, ManagedIPAStorage.isDirectory(storage.library) else { return false }
            let file = storage.documents.appendingPathComponent(current.relativePath)
            let folder = file.deletingLastPathComponent()
            guard (missing(folder) || ManagedIPAStorage.isDirectory(folder)), missing(file) else { return false }
        }
        return unlink(ticketURL.path) == 0
    }

    /// Never delete a directory, follow a link, or remove a published Documents file.
    func discard() {
        if unlink(stagedURL.path) == 0 || errno == ENOENT { acknowledge() }
    }

    func acknowledge() {
        _ = unlink(ticketURL.path)
    }

    func stageTemporaryFile(at location: URL) throws {
        do {
            try FileManager.default.moveItem(at: location, to: stagedURL)
        } catch CocoaError.fileWriteFileExists where record.request != nil {
            // The same task may be delivered again after a process exit between
            // staging and its terminal callback. Keep our first regular file;
            // URLSession owns the second location and will remove it on return.
            _ = try FileStamp(stagedURL)
        }
    }

    func prepareForLibrary(in storage: ManagedIPAStorage, context: SourceDownloadContext?) async throws -> ImportedAppItem {
        try Task.checkCancellation()
        let fm = FileManager.default
        let destination = storage.documents.appendingPathComponent(relativePath)
        let folder = destination.deletingLastPathComponent()
        let staged = fm.fileExists(atPath: stagedURL.path)
        if !staged {
            guard record.publication != nil, ManagedIPAStorage.isDirectory(storage.library),
                  ManagedIPAStorage.isDirectory(folder) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
        }
        let source = staged ? stagedURL : destination
        let stamp = try FileStamp(source)
        if let expected = record.publication, expected != stamp { throw CocoaError(.fileReadCorruptFile) }
        let metadata = try IPAInspector.inspect(ipaURL: source)
        try Task.checkCancellation()
        if staged {
            try fm.createDirectory(at: storage.library, withIntermediateDirectories: true)
            // Make the rename replayable even if the process dies immediately after mkdir.
            var ticket = self
            ticket.record.publication = stamp
            if let context { ticket.record.origin = DownloadOrigin(context) }
            try ticket.save()
            try Task.checkCancellation()
            try publish(in: storage.library, filename: destination.lastPathComponent)
        }
        return ImportedAppItem(
            id: id, displayName: metadata.displayName, bundleIdentifier: metadata.bundleIdentifier,
            version: metadata.version.isEmpty ? (context?.version ?? metadata.version) : metadata.version,
            fileSizeBytes: metadata.fileSizeBytes, ipaURL: destination, iconPNGData: metadata.iconPNGData,
            extensions: metadata.extensions, isSigned: false, sourceHostname: context?.hostname ?? record.direct?.hostname,
            sourceURL: context?.sourceURL, sourceVersion: context?.version
        )
    }

    /// Documents is visible in Files. Pin both output directories, do not follow links
    /// and never overwrite an existing entry, even on a replay after a crash.
    private func publish(in library: URL, filename: String) throws {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let root = open(library.path, flags)
        guard root >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(root) }
        let folder = id.uuidString
        let created = mkdirat(root, folder, 0o755) == 0
        guard created || errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let entry = openat(root, folder, flags)
        guard entry >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(entry) }
        guard renameatx_np(AT_FDCWD, stagedURL.path, entry, filename, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            if created { _ = unlinkat(root, folder, AT_REMOVEDIR) }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}
