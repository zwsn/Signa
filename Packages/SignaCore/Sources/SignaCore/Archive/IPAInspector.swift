import Foundation
import func zlib.crc32

public enum IPAInspectorError: LocalizedError, Equatable {
    case unreadableArchive
    case invalidZipArchive
    case missingAppBundle
    case missingInfoPlist
    case invalidInfoPlist
    case unsafeArchivePath(String)
    case decompressionFailed(String)
    case unsupportedCompressionMethod(UInt16)

    public var errorDescription: String? {
        switch self {
        case .unreadableArchive:
            "Unable to read the IPA archive."
        case .invalidZipArchive:
            "The selected file is not a valid IPA (ZIP) archive."
        case .missingAppBundle:
            "No Payload/*.app bundle was found inside the IPA."
        case .missingInfoPlist:
            "The app bundle inside the IPA is missing Info.plist."
        case .invalidInfoPlist:
            "The app's Info.plist could not be parsed."
        case .unsafeArchivePath(let path):
            "Blocked unsafe archive path: \(path)"
        case .decompressionFailed(let entry):
            "Failed to decompress archive entry: \(entry)"
        case .unsupportedCompressionMethod(let method):
            "Unsupported ZIP compression method \(method)."
        }
    }
}

public struct InspectedIPAMetadata: Sendable, Equatable {
    public let displayName: String
    public let bundleIdentifier: String
    public let version: String
    public let buildVersion: String?
    public let fileSizeBytes: Int64
    public let appBundleFolderName: String
    public let iconPNGData: Data?
    public let extensions: [AppExtensionInfo]

    public init(
        displayName: String,
        bundleIdentifier: String,
        version: String,
        buildVersion: String?,
        fileSizeBytes: Int64,
        appBundleFolderName: String,
        iconPNGData: Data?,
        extensions: [AppExtensionInfo]
    ) {
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.buildVersion = buildVersion
        self.fileSizeBytes = fileSizeBytes
        self.appBundleFolderName = appBundleFolderName
        self.iconPNGData = iconPNGData
        self.extensions = extensions
    }
}

/// Fast, zero-dependency random-access ZIP Central Directory inspector for `.ipa` bundles.
/// Reads only the Central Directory, `Info.plist`, `PlugIns/*.appex/Info.plist`, and the largest primary icon PNG
/// so multi-gigabyte IPAs inspect in milliseconds without full extraction.
public enum IPAInspector {
    static let maxPlistBytes = 4 * 1024 * 1024
    private static let maxIconBytes = 4 * 1024 * 1024

    public static func inspect(ipaURL: URL) throws -> InspectedIPAMetadata {
        try inspect(ipaURL: ipaURL, checkCancellation: Task.checkCancellation)
    }

    static func inspect(ipaURL: URL, checkCancellation: () throws -> Void) throws -> InspectedIPAMetadata {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: ipaURL.path),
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
            handle = try FileHandle(forReadingFrom: ipaURL)
        } catch {
            throw IPAInspectorError.unreadableArchive
        }
        defer { try? handle.close() }

        let entries = try readCentralDirectory(
            from: handle, fileSize: fileSize, selection: .metadata, checkCancellation: checkCancellation
        )
        try checkCancellation()
        let infoEntry = try mainInfo(in: entries)
        let appFolder = pathComponents(infoEntry.name)[1]
        let infoData = try extractEntry(infoEntry, from: handle, maxBytes: maxPlistBytes)
        guard let infoDict = try? PropertyListSerialization.propertyList(
            from: infoData,
            options: [],
            format: nil
        ) as? [String: Any] else {
            throw IPAInspectorError.invalidInfoPlist
        }

        let fallbackAppName = String(appFolder.dropLast(4))
        let displayName = nonEmpty(infoDict["CFBundleDisplayName"] as? String)
            ?? nonEmpty(infoDict["CFBundleName"] as? String)
            ?? fallbackAppName
        guard let bundleIdentifier = nonEmpty(infoDict["CFBundleIdentifier"] as? String) else {
            throw IPAInspectorError.invalidInfoPlist
        }
        let buildVersion = nonEmpty(infoDict["CFBundleVersion"] as? String)
        let version = nonEmpty(infoDict["CFBundleShortVersionString"] as? String)
            ?? buildVersion
            ?? "1.0"

        // Inspect embedded PlugIns/*.appex, Extensions/*.appex, and Watch/*.app (exact depth 5).
        var extensions: [AppExtensionInfo] = []
        for entry in entries where entry.name.hasSuffix("/Info.plist") {
            let comps = pathComponents(entry.name)
            guard comps.count == 5,
                  comps[0] == "Payload",
                  comps[1] == appFolder,
                  comps[4] == "Info.plist"
            else {
                continue
            }
            let isAppex = (comps[2] == "PlugIns" || comps[2] == "Extensions") && comps[3].hasSuffix(".appex")
            let isWatch = comps[2] == "Watch" && comps[3].hasSuffix(".app")
            guard isAppex || isWatch else { continue }
            guard let extData = try? extractEntry(entry, from: handle, maxBytes: maxPlistBytes),
                  let extPlist = try? PropertyListSerialization.propertyList(
                      from: extData,
                      options: [],
                      format: nil
                  ) as? [String: Any]
            else {
                continue
            }

            let extFallback = isWatch ? String(comps[3].dropLast(4)) : String(comps[3].dropLast(6))
            let extBundleID = nonEmpty(extPlist["CFBundleIdentifier"] as? String) ?? extFallback
            let extName = nonEmpty(extPlist["CFBundleDisplayName"] as? String)
                ?? nonEmpty(extPlist["CFBundleName"] as? String)
                ?? extFallback
            let nsExt = extPlist["NSExtension"] as? [String: Any]
            let pointID = isWatch ? nil : nonEmpty(nsExt?["NSExtensionPointIdentifier"] as? String)
            let kind: ExtensionKind = isWatch ? .watchApp : ExtensionKind.from(extensionPointIdentifier: pointID)

            extensions.append(
                AppExtensionInfo(
                    relativePath: "\(comps[2])/\(comps[3])",
                    displayName: extName,
                    bundleIdentifier: extBundleID,
                    extensionPointIdentifier: pointID,
                    kind: kind
                )
            )
        }
        extensions.sort { $0.relativePath < $1.relativePath }

        // Extract best matching primary app icon PNG (optional).
        try checkCancellation()
        let iconData = extractBestIcon(entries: entries, appFolder: appFolder, infoDict: infoDict, from: handle)

        return InspectedIPAMetadata(
            displayName: displayName,
            bundleIdentifier: bundleIdentifier,
            version: version,
            buildVersion: buildVersion,
            fileSizeBytes: Int64(fileSize),
            appBundleFolderName: appFolder,
            iconPNGData: iconData,
            extensions: extensions
        )
    }

    static func mainInfo(in entries: [CentralDirectoryEntry]) throws -> CentralDirectoryEntry {
        var result: CentralDirectoryEntry?
        for entry in entries where entry.name.hasSuffix("/Info.plist") {
            let parts = pathComponents(entry.name)
            guard parts.count == 3, parts[0] == "Payload", parts[1].hasSuffix(".app") else { continue }
            guard result == nil else { throw IPAInspectorError.invalidZipArchive }
            result = entry
        }
        guard let result else { throw IPAInspectorError.missingInfoPlist }
        return result
    }

    static func pathComponents(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    // MARK: - Primary icon selection and PNG validation

    private static func extractBestIcon(
        entries: [CentralDirectoryEntry],
        appFolder: String,
        infoDict: [String: Any],
        from handle: FileHandle
    ) -> Data? {
        var prefixes: [String] = []
        if let icons = infoDict["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            prefixes.append(contentsOf: files)
        }
        if let iconsIPad = infoDict["CFBundleIcons~ipad"] as? [String: Any],
           let primary = iconsIPad["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            prefixes.append(contentsOf: files)
        }
        if let legacy = infoDict["CFBundleIconFiles"] as? [String] {
            prefixes.append(contentsOf: legacy)
        }

        // Keep one alternate per class; a broken icon must not cause an unbounded
        // number of full-size ZIP extractions. The normal path still reads one PNG.
        struct Candidates {
            var best: CentralDirectoryEntry?
            var alternate: CentralDirectoryEntry?

            mutating func include(_ entry: CentralDirectoryEntry) {
                if entry.uncompressedSize > (best?.uncompressedSize ?? 0) {
                    alternate = best
                    best = entry
                } else if entry.uncompressedSize > (alternate?.uncompressedSize ?? 0) {
                    alternate = entry
                }
            }
        }

        var primary = Candidates()
        var fallback = Candidates()
        for entry in entries where entry.uncompressedSize > 0 && entry.uncompressedSize <= UInt64(maxIconBytes) {
            let comps = pathComponents(entry.name)
            guard comps.count == 3, comps[0] == "Payload", comps[1] == appFolder,
                  comps[2].lowercased().hasSuffix(".png") else { continue }
            let file = comps[2]
            if prefixes.contains(where: { file.hasPrefix($0) }) {
                primary.include(entry)
            } else if file.lowercased().contains("appicon") {
                fallback.include(entry)
            }
        }

        func load(_ candidate: CentralDirectoryEntry?) -> Data? {
            guard let candidate,
                  let data = try? extractEntry(candidate, from: handle, maxBytes: maxIconBytes),
                  isIntactPNG(data) else { return nil }
            return data
        }
        return load(primary.best) ?? load(primary.alternate) ?? load(fallback.best) ?? load(fallback.alternate)
    }

    /// Check framing and per-chunk integrity without allocating or decompressing a bitmap.
    private static func isIntactPNG(_ data: Data) -> Bool {
        guard data.starts(with: [0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10]) else { return false }
        var offset = 8
        var hasHeader = false
        var hasPixels = false
        while offset + 12 <= data.count {
            let length = Int(readUInt32BE(data, at: offset))
            guard length <= data.count - offset - 12 else { return false }
            let type = readUInt32BE(data, at: offset + 4)
            let checksum = data.withUnsafeBytes { bytes in
                crc32(0, bytes.bindMemory(to: UInt8.self).baseAddress?.advanced(by: offset + 4), UInt32(length + 4))
            }
            guard checksum == readUInt32BE(data, at: offset + 8 + length) else { return false }
            switch type {
            case 0x43674249: // CgBI, Apple's optimized PNGs
                guard offset == 8 else { return false }
            case 0x49484452: // IHDR
                guard !hasHeader, length == 13, readUInt32BE(data, at: offset + 8) > 0,
                      readUInt32BE(data, at: offset + 12) > 0 else { return false }
                hasHeader = true
            case 0x49444154: // IDAT
                guard hasHeader else { return false }
                if length > 0 { hasPixels = true }
            case 0x49454e44: // IEND
                return hasPixels && length == 0 && offset + 12 == data.count
            default:
                guard hasHeader else { return false }
            }
            offset += length + 12
        }
        return false
    }
}
