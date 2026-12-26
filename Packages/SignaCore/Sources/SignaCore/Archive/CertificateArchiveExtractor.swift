import Foundation

public struct ExtractedProfileFile: Sendable, Equatable {
    public let filename: String
    public let data: Data

    public init(filename: String, data: Data) {
        self.filename = filename
        self.data = data
    }
}

public struct ExtractedCertificateBundle: Sendable, Equatable {
    public let p12Filename: String
    public let p12Data: Data
    public let profiles: [ExtractedProfileFile]

    public init(p12Filename: String, p12Data: Data, profiles: [ExtractedProfileFile]) {
        self.p12Filename = p12Filename
        self.p12Data = p12Data
        self.profiles = profiles
    }
}

public enum CertificateArchiveError: LocalizedError, Equatable {
    case missingP12
    case missingProvisioningProfile

    public var errorDescription: String? {
        switch self {
        case .missingP12:
            "No .p12 or .pfx certificate file was found inside the archive."
        case .missingProvisioningProfile:
            "No .mobileprovision file was found inside the archive."
        }
    }
}

/// Extracts `.p12`/`.pfx` and `.mobileprovision` entries safely from a user-selected ZIP archive.
public enum CertificateArchiveExtractor {
    private static let maxP12Bytes = 2 * 1024 * 1024
    private static let maxProfileBytes = 4 * 1024 * 1024

    public static func extract(from zipURL: URL) throws -> ExtractedCertificateBundle {
        let matched = try IPAInspector.extractMatchingEntries(
            from: zipURL,
            maxEntryBytes: maxProfileBytes
        ) { path in
            let lower = path.lowercased()
            return lower.hasSuffix(".p12") || lower.hasSuffix(".pfx") || lower.hasSuffix(".mobileprovision")
        }

        var p12Candidate: (filename: String, data: Data)?
        var profiles: [ExtractedProfileFile] = []

        for item in matched {
            let filename = URL(fileURLWithPath: item.path).lastPathComponent
            let lower = filename.lowercased()
            if lower.hasSuffix(".p12") || lower.hasSuffix(".pfx") {
                if item.data.count <= maxP12Bytes && p12Candidate == nil {
                    p12Candidate = (filename: filename, data: item.data)
                }
            } else if lower.hasSuffix(".mobileprovision") {
                profiles.append(ExtractedProfileFile(filename: filename, data: item.data))
            }
        }

        guard let p12 = p12Candidate else {
            throw CertificateArchiveError.missingP12
        }
        guard !profiles.isEmpty else {
            throw CertificateArchiveError.missingProvisioningProfile
        }

        return ExtractedCertificateBundle(
            p12Filename: p12.filename,
            p12Data: p12.data,
            profiles: profiles.sorted { $0.filename < $1.filename }
        )
    }
}

extension IPAInspector {
    fileprivate static func extractMatchingEntries(
        from zipURL: URL,
        maxEntryBytes: Int,
        predicate: (String) -> Bool
    ) throws -> [(path: String, data: Data)] {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: zipURL.path),
              let sizeNum = attrs[.size] as? NSNumber
        else {
            throw IPAInspectorError.unreadableArchive
        }
        let fileSize = sizeNum.uint64Value
        guard fileSize >= 22 else {
            throw IPAInspectorError.invalidZipArchive
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: zipURL)
        } catch {
            throw IPAInspectorError.unreadableArchive
        }
        defer { try? handle.close() }

        let entries = try readCentralDirectory(from: handle, fileSize: fileSize)
        var results: [(path: String, data: Data)] = []
        for entry in entries where predicate(entry.name) {
            try validateSafePath(entry.name)
            let data = try extractEntry(entry, from: handle, maxBytes: maxEntryBytes)
            results.append((path: entry.name, data: data))
        }
        return results
    }

    private static func validateSafePath(_ path: String) throws {
        if path.hasPrefix("/") || path.hasPrefix("\\") || path.contains("..") {
            throw IPAInspectorError.unsafeArchivePath(path)
        }
    }
}
