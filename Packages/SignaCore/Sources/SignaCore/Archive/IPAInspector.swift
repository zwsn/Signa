import Compression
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
    private static let eocdSignature: UInt32 = 0x06054B50
    private static let zip64EOCDLocatorSignature: UInt32 = 0x07064B50
    private static let zip64EOCDSignature: UInt32 = 0x06064B50
    private static let centralDirSignature: UInt32 = 0x02014B50
    private static let localFileHeaderSignature: UInt32 = 0x04034B50
    private static let maxEOCDSearchBytes: UInt64 = 65_557 // 22 + 65535 comment
    private static let maxPlistBytes = 4 * 1024 * 1024
    private static let maxIconBytes = 4 * 1024 * 1024

    private struct CentralDirectoryEntry {
        let name: String
        let compressionMethod: UInt16
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
    }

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

    private enum EntrySelection { case all, metadata, mainAppFiles }

    /// Inspect names before dropping assets from the metadata index. Keep only a slice of
    /// the first Payload/*.app prefix and do not allocate a String per archive member.
    private static func checkIPAPath(_ path: Data, appRoot: inout Data?) throws -> Bool {
        try path.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            let slash = UInt8(ascii: "/")
            let dot = UInt8(ascii: ".")
            func unsafePath() -> IPAInspectorError {
                .unsafeArchivePath(String(decoding: path, as: UTF8.self))
            }
            guard !bytes.isEmpty, bytes.first != slash, !(bytes.count >= 2 && bytes[1] == UInt8(ascii: ":")) else {
                throw unsafePath()
            }
            func isDotComponent(_ start: Int, _ length: Int) -> Bool {
                (length == 1 && bytes[start] == dot)
                    || (length == 2 && bytes[start] == dot && bytes[start + 1] == dot)
            }
            var depth = 1
            var start = 0
            for index in bytes.indices {
                let byte = bytes[index]
                guard byte != 0, byte != UInt8(ascii: "\\") else { throw unsafePath() }
                guard byte == slash else { continue }
                let length = index - start
                guard length > 0, !isDotComponent(start, length) else { throw unsafePath() }
                if depth == 2, length > 4, bytes.starts(with: "Payload/".utf8),
                   bytes[index - 4] == dot, bytes[index - 3] | 0x20 == UInt8(ascii: "a"),
                   bytes[index - 2] | 0x20 == UInt8(ascii: "p"), bytes[index - 1] | 0x20 == UInt8(ascii: "p") {
                    let prefix = path.prefix(index + 1)
                    if let existing = appRoot {
                        guard existing == prefix else { throw IPAInspectorError.invalidZipArchive }
                    } else {
                        appRoot = prefix
                    }
                }
                depth += 1
                start = index + 1
            }
            if isDotComponent(start, bytes.count - start) { throw unsafePath() }
            return depth == 3 && start < bytes.count
        }
    }

    private static func mainInfo(in entries: [CentralDirectoryEntry]) throws -> CentralDirectoryEntry {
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

    private static func readCentralDirectory(
        from handle: FileHandle, fileSize: UInt64, selection: EntrySelection = .all,
        checkCancellation: () throws -> Void = Task.checkCancellation
    ) throws -> [CentralDirectoryEntry] {
        let searchLen = Int(min(fileSize, maxEOCDSearchBytes))
        let searchOffset = fileSize - UInt64(searchLen)
        try handle.seek(toOffset: searchOffset)
        guard let tail = try handle.read(upToCount: searchLen), tail.count >= 22 else {
            throw IPAInspectorError.invalidZipArchive
        }

        // Scan backwards for EOCD signature.
        var eocdPos: Int?
        var i = tail.count - 22
        while i >= 0 {
            if readUInt32LE(tail, at: i) == eocdSignature {
                let commentLen = Int(readUInt16LE(tail, at: i + 20))
                if i + 22 + commentLen == tail.count {
                    eocdPos = i
                    break
                }
            }
            if i == 0 { break }
            i -= 1
        }
        guard let eocdIdx = eocdPos else {
            throw IPAInspectorError.invalidZipArchive
        }

        var entryCount = UInt64(readUInt16LE(tail, at: eocdIdx + 10))
        var cdSize = UInt64(readUInt32LE(tail, at: eocdIdx + 12))
        var cdOffset = UInt64(readUInt32LE(tail, at: eocdIdx + 16))

        // ZIP64 check: locator sits 20 bytes before standard EOCD.
        if (entryCount == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF),
           eocdIdx >= 20,
           readUInt32LE(tail, at: eocdIdx - 20) == zip64EOCDLocatorSignature {
            let zip64EOCDOffset = readUInt64LE(tail, at: eocdIdx - 12)
            guard fileSize >= 56, zip64EOCDOffset <= fileSize - 56 else {
                throw IPAInspectorError.invalidZipArchive
            }
            try handle.seek(toOffset: zip64EOCDOffset)
            guard let z64 = try handle.read(upToCount: 56), z64.count == 56,
                  readUInt32LE(z64, at: 0) == zip64EOCDSignature
            else {
                throw IPAInspectorError.invalidZipArchive
            }
            entryCount = readUInt64LE(z64, at: 32)
            cdSize = readUInt64LE(z64, at: 40)
            cdOffset = readUInt64LE(z64, at: 48)
        }

        guard cdSize <= 64 * 1024 * 1024, cdSize <= fileSize, cdOffset <= fileSize - cdSize else {
            throw IPAInspectorError.invalidZipArchive
        }

        try handle.seek(toOffset: cdOffset)
        guard let cdData = try handle.read(upToCount: Int(cdSize)), cdData.count == Int(cdSize) else {
            throw IPAInspectorError.invalidZipArchive
        }

        var entries: [CentralDirectoryEntry] = []
        entries.reserveCapacity(Int(min(entryCount, selection == .all ? 4096 : 32)))
        let infoSuffix = "/Info.plist".utf8
        var appRoot: Data?
        var parsed: UInt64 = 0
        var cursor = 0
        var nextCancellationCheck = 0
        while cursor + 46 <= cdData.count {
            if cursor >= nextCancellationCheck {
                try checkCancellation()
                nextCancellationCheck = cursor + 256 * 1024
            }
            guard readUInt32LE(cdData, at: cursor) == centralDirSignature else {
                break
            }
            let nameLen = Int(readUInt16LE(cdData, at: cursor + 28))
            let extraLen = Int(readUInt16LE(cdData, at: cursor + 30))
            let commentLen = Int(readUInt16LE(cdData, at: cursor + 32))

            let nameStart = cursor + 46
            let extraStart = nameStart + nameLen
            let nextEntry = extraStart + extraLen + commentLen
            guard nextEntry <= cdData.count else {
                throw IPAInspectorError.invalidZipArchive
            }

            let headerStart = cursor
            let nameData = cdData[nameStart..<extraStart]
            cursor = nextEntry
            parsed += 1
            let directChild = selection == .all ? false : try checkIPAPath(nameData, appRoot: &appRoot)
            if selection == .mainAppFiles && !directChild { continue }
            // Import only needs Info.plists and direct children of the app for
            // icons. Don't allocate strings or retain metadata for other assets.
            if selection == .metadata && !nameData.suffix(infoSuffix.count).elementsEqual(infoSuffix) {
                guard nameLen >= 4, cdData[extraStart - 4] == UInt8(ascii: "."),
                      cdData[extraStart - 3] | 0x20 == UInt8(ascii: "p"),
                      cdData[extraStart - 2] | 0x20 == UInt8(ascii: "n"),
                      cdData[extraStart - 1] | 0x20 == UInt8(ascii: "g"),
                      directChild else {
                    continue
                }
            }
            let method = readUInt16LE(cdData, at: headerStart + 10)
            var compressedSize = UInt64(readUInt32LE(cdData, at: headerStart + 20))
            var uncompressedSize = UInt64(readUInt32LE(cdData, at: headerStart + 24))
            var localHeaderOffset = UInt64(readUInt32LE(cdData, at: headerStart + 42))
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""

            // Parse ZIP64 extra field (header ID 0x0001) when any 32-bit field is saturated.
            if compressedSize == 0xFFFFFFFF || uncompressedSize == 0xFFFFFFFF || localHeaderOffset == 0xFFFFFFFF {
                let extra = cdData[extraStart..<(extraStart + extraLen)]
                var ec = 0
                while ec + 4 <= extra.count {
                    let fieldID = readUInt16LE(extra, at: ec)
                    let fieldSize = Int(readUInt16LE(extra, at: ec + 2))
                    let fieldStart = ec + 4
                    guard fieldStart + fieldSize <= extra.count else { break }
                    if fieldID == 0x0001 {
                        var zc = fieldStart
                        if uncompressedSize == 0xFFFFFFFF && zc + 8 <= fieldStart + fieldSize {
                            uncompressedSize = readUInt64LE(extra, at: zc)
                            zc += 8
                        }
                        if compressedSize == 0xFFFFFFFF && zc + 8 <= fieldStart + fieldSize {
                            compressedSize = readUInt64LE(extra, at: zc)
                            zc += 8
                        }
                        if localHeaderOffset == 0xFFFFFFFF && zc + 8 <= fieldStart + fieldSize {
                            localHeaderOffset = readUInt64LE(extra, at: zc)
                        }
                        break
                    }
                    ec = fieldStart + fieldSize
                }
            }

            if !name.isEmpty && !name.hasPrefix("__MACOSX/") {
                entries.append(
                    CentralDirectoryEntry(
                        name: name,
                        compressionMethod: method,
                        compressedSize: compressedSize,
                        uncompressedSize: uncompressedSize,
                        localHeaderOffset: localHeaderOffset
                    )
                )
            }
        }

        guard parsed == entryCount else { throw IPAInspectorError.invalidZipArchive }
        if selection != .all, appRoot == nil { throw IPAInspectorError.missingAppBundle }
        return entries
    }

    private static func extractEntry(
        _ entry: CentralDirectoryEntry,
        from handle: FileHandle,
        maxBytes: Int
    ) throws -> Data {
        guard entry.uncompressedSize <= UInt64(maxBytes), entry.compressedSize <= UInt64(maxBytes * 2) else {
            throw IPAInspectorError.decompressionFailed(entry.name)
        }
        try handle.seek(toOffset: entry.localHeaderOffset)
        guard let lfh = try handle.read(upToCount: 30), lfh.count == 30,
              readUInt32LE(lfh, at: 0) == localFileHeaderSignature
        else {
            throw IPAInspectorError.invalidZipArchive
        }
        let localNameLen = UInt64(readUInt16LE(lfh, at: 26))
        let localExtraLen = UInt64(readUInt16LE(lfh, at: 28))
        let payloadOffset = entry.localHeaderOffset + 30 + localNameLen + localExtraLen
        try handle.seek(toOffset: payloadOffset)

        let compCount = Int(entry.compressedSize)
        if compCount == 0 {
            guard entry.uncompressedSize == 0 else { throw IPAInspectorError.invalidZipArchive }
            return Data()
        }
        guard let compressed = try handle.read(upToCount: compCount), compressed.count == compCount else {
            throw IPAInspectorError.invalidZipArchive
        }

        switch entry.compressionMethod {
        case 0: // Stored
            guard entry.compressedSize == entry.uncompressedSize else { throw IPAInspectorError.invalidZipArchive }
            return compressed
        case 8: // Deflate (raw RFC 1951 stream — matches COMPRESSION_ZLIB)
            let expectedSize = max(Int(entry.uncompressedSize), 64)
            var dst = Data(count: expectedSize)
            let decodedCount: Int = compressed.withUnsafeBytes { srcRaw in
                dst.withUnsafeMutableBytes { dstRaw in
                    guard let srcPtr = srcRaw.bindMemory(to: UInt8.self).baseAddress,
                          let dstPtr = dstRaw.bindMemory(to: UInt8.self).baseAddress
                    else {
                        return 0
                    }
                    return compression_decode_buffer(
                        dstPtr,
                        expectedSize,
                        srcPtr,
                        compressed.count,
                        nil,
                        COMPRESSION_ZLIB
                    )
                }
            }
            guard decodedCount == Int(entry.uncompressedSize) else {
                throw IPAInspectorError.decompressionFailed(entry.name)
            }
            if dst.count != decodedCount { dst.count = decodedCount }
            return dst
        default:
            throw IPAInspectorError.unsupportedCompressionMethod(entry.compressionMethod)
        }
    }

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

    private static func pathComponents(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }

    private static func validateSafePath(_ path: String) throws {
        if path.hasPrefix("/") || path.hasPrefix("\\") || path.contains("..") {
            throw IPAInspectorError.unsafeArchivePath(path)
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        let base = data.startIndex + offset
        return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }

    private static func readUInt64LE(_ data: Data, at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(data, at: offset))
        let hi = UInt64(readUInt32LE(data, at: offset + 4))
        return lo | (hi << 32)
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return (UInt32(data[base]) << 24)
            | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8)
            | UInt32(data[base + 3])
    }

    private static func readUInt64BE(_ data: Data, at offset: Int) -> UInt64 {
        let hi = UInt64(readUInt32BE(data, at: offset))
        let lo = UInt64(readUInt32BE(data, at: offset + 4))
        return (hi << 32) | lo
    }

    /// Streams only the Mach-O header and load commands of the main executable to list
    /// non-system embedded `.dylib` dependencies without loading the entire binary into RAM.
    public static func inspectEmbeddedDylibs(ipaURL: URL) throws -> [EmbeddedDylibInfo] {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: ipaURL.path),
              let sizeNum = attrs[.size] as? NSNumber
        else {
            throw IPAInspectorError.unreadableArchive
        }
        let fileSize = sizeNum.uint64Value
        guard fileSize >= 22 else {
            throw IPAInspectorError.invalidZipArchive
        }

        let handle = try FileHandle(forReadingFrom: ipaURL)
        defer { try? handle.close() }

        let entries = try readCentralDirectory(from: handle, fileSize: fileSize, selection: .mainAppFiles)
        let infoEntry = try mainInfo(in: entries)
        let appFolder = pathComponents(infoEntry.name)[1]
        let infoData = try extractEntry(infoEntry, from: handle, maxBytes: maxPlistBytes)
        guard let infoDict = try? PropertyListSerialization.propertyList(
            from: infoData,
            options: [],
            format: nil
        ) as? [String: Any],
              let executableName = nonEmpty(infoDict["CFBundleExecutable"] as? String)
        else {
            return []
        }

        guard let execEntry = entries.first(where: { entry in
            guard entry.name.hasSuffix(executableName) else { return false }
            let comps = pathComponents(entry.name)
            return comps.count == 3 && comps[0] == "Payload" && comps[1] == appFolder && comps[2] == executableName
        }) else {
            return []
        }

        return try parseEmbeddedDylibs(from: execEntry, handle: handle)
    }

    private final class EntryByteReader {
        let handle: FileHandle
        let method: UInt16
        let payloadStart: UInt64
        let compressedTotal: UInt64
        private var compressedRead: UInt64 = 0
        private var stream = compression_stream(
            dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!,
            dst_size: 0,
            src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!,
            src_size: 0,
            state: nil
        )
        private var streamInitialized = false
        private var streamDone = false
        private let inChunkSize = 65_536
        private var srcBuffer = Data()
        private var srcOffset = 0
        private var logicalOffset: UInt64 = 0

        init(entry: CentralDirectoryEntry, handle: FileHandle) throws {
            self.handle = handle
            self.method = entry.compressionMethod
            self.compressedTotal = entry.compressedSize
            try handle.seek(toOffset: entry.localHeaderOffset)
            guard let lfh = try handle.read(upToCount: 30), lfh.count == 30,
                  readUInt32LE(lfh, at: 0) == localFileHeaderSignature
            else {
                throw IPAInspectorError.invalidZipArchive
            }
            let nameLen = UInt64(readUInt16LE(lfh, at: 26))
            let extraLen = UInt64(readUInt16LE(lfh, at: 28))
            self.payloadStart = entry.localHeaderOffset + 30 + nameLen + extraLen
            try handle.seek(toOffset: payloadStart)
            if method == 8 {
                let status = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
                guard status != COMPRESSION_STATUS_ERROR else {
                    throw IPAInspectorError.decompressionFailed(entry.name)
                }
                streamInitialized = true
            } else if method != 0 {
                throw IPAInspectorError.unsupportedCompressionMethod(method)
            }
        }

        deinit {
            if streamInitialized {
                compression_stream_destroy(&stream)
            }
        }

        func readBytes(count: Int) throws -> Data {
            guard count > 0 else { return Data() }
            if method == 0 {
                let remaining = compressedTotal > logicalOffset ? compressedTotal - logicalOffset : 0
                let toRead = Int(min(UInt64(count), remaining))
                guard toRead > 0 else { return Data() }
                let chunk = try handle.read(upToCount: toRead) ?? Data()
                logicalOffset += UInt64(chunk.count)
                return chunk
            }

            var out = Data()
            out.reserveCapacity(min(count, 65_536))
            let outChunkSize = min(max(count, 4096), 65_536)
            var outScratch = [UInt8](repeating: 0, count: outChunkSize)

            while out.count < count && !streamDone {
                if srcOffset >= srcBuffer.count {
                    let rem = compressedTotal > compressedRead ? compressedTotal - compressedRead : 0
                    if rem == 0 {
                        srcBuffer = Data()
                        srcOffset = 0
                    } else {
                        let fetch = Int(min(UInt64(inChunkSize), rem))
                        srcBuffer = try handle.read(upToCount: fetch) ?? Data()
                        compressedRead += UInt64(srcBuffer.count)
                        srcOffset = 0
                    }
                }
                let wanted = min(count - out.count, outChunkSize)
                let srcCount = srcBuffer.count - srcOffset
                let flags: Int32 = (srcCount == 0 && compressedRead >= compressedTotal)
                    ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue)
                    : 0
                let produced: Int
                let consumed: Int
                let status: compression_status

                (status, consumed, produced) = srcBuffer.withUnsafeBytes { rawSrc -> (compression_status, Int, Int) in
                    outScratch.withUnsafeMutableBytes { rawDst -> (compression_status, Int, Int) in
                        let srcBase = rawSrc.bindMemory(to: UInt8.self).baseAddress
                        let dstBase = rawDst.bindMemory(to: UInt8.self).baseAddress!
                        if let srcBase, srcCount > 0 {
                            stream.src_ptr = srcBase.advanced(by: srcOffset)
                        } else {
                            stream.src_ptr = UnsafePointer<UInt8>(bitPattern: 1)!
                        }
                        stream.src_size = srcCount
                        stream.dst_ptr = dstBase
                        stream.dst_size = wanted
                        let st = compression_stream_process(&stream, flags)
                        return (st, srcCount - stream.src_size, wanted - stream.dst_size)
                    }
                }

                srcOffset += consumed
                if produced > 0 {
                    out.append(contentsOf: outScratch[0..<produced])
                    logicalOffset += UInt64(produced)
                }
                if status == COMPRESSION_STATUS_END {
                    streamDone = true
                } else if status == COMPRESSION_STATUS_ERROR {
                    break
                } else if consumed == 0 && produced == 0 {
                    break
                }
            }
            return out
        }

        func skip(to targetOffset: UInt64) throws {
            guard targetOffset >= logicalOffset else { return }
            if method == 0 {
                let clamped = min(targetOffset, compressedTotal)
                try handle.seek(toOffset: payloadStart + clamped)
                logicalOffset = clamped
                return
            }
            var remaining = targetOffset - logicalOffset
            while remaining > 0 && !streamDone {
                let step = Int(min(remaining, 65_536))
                let chunk = try readBytes(count: step)
                if chunk.isEmpty { break }
                remaining -= UInt64(chunk.count)
            }
        }
    }

    private static func parseEmbeddedDylibs(
        from entry: CentralDirectoryEntry,
        handle: FileHandle
    ) throws -> [EmbeddedDylibInfo] {
        let mhMagic64: UInt32 = 0xFEEDFACF
        let mhCigam64: UInt32 = 0xCFFAEDFE
        let fatMagic: UInt32 = 0xCAFEBABE
        let fatCigam: UInt32 = 0xBEBAFECA
        let fatMagic64: UInt32 = 0xCAFEBABF
        let fatCigam64: UInt32 = 0xBFBAFECA
        let cpuTypeARM64: UInt32 = 0x0100000C
        let lcLoadDylib: UInt32 = 0x0000000C
        let lcLoadWeakDylib: UInt32 = 0x80000018
        let maxHeaderBytes: UInt64 = 512 * 1024

        let reader = try EntryByteReader(entry: entry, handle: handle)
        let prefix = try reader.readBytes(count: 8)
        guard prefix.count == 8 else { return [] }

        let leMagic = readUInt32LE(prefix, at: 0)
        let beMagic = readUInt32BE(prefix, at: 0)
        let headerData: Data
        let swap: Bool

        if leMagic == mhMagic64 || leMagic == mhCigam64 {
            swap = (leMagic == mhCigam64)
            let restHeader = try reader.readBytes(count: 24)
            guard restHeader.count == 24 else { return [] }
            var combined = prefix
            combined.append(restHeader)
            let sizeofcmds = UInt64(swap ? readUInt32BE(combined, at: 20) : readUInt32LE(combined, at: 20))
            guard sizeofcmds <= maxHeaderBytes else { return [] }
            let cmds = try reader.readBytes(count: Int(sizeofcmds))
            combined.append(cmds)
            headerData = combined
        } else if beMagic == fatMagic || beMagic == fatCigam || beMagic == fatMagic64 || beMagic == fatCigam64 {
            let is64 = (beMagic == fatMagic64 || beMagic == fatCigam64)
            let swapFat = (beMagic == fatCigam || beMagic == fatCigam64)
            let archCount = Int(swapFat ? readUInt32LE(prefix, at: 4) : readUInt32BE(prefix, at: 4))
            guard archCount > 0, archCount <= 16 else { return [] }
            let archSize = is64 ? 32 : 20
            let tableData = try reader.readBytes(count: archCount * archSize)
            guard tableData.count == archCount * archSize else { return [] }

            var selectedOffset: UInt64?
            var fallbackOffset: UInt64?
            for i in 0..<archCount {
                let base = i * archSize
                let cputype = swapFat ? readUInt32LE(tableData, at: base) : readUInt32BE(tableData, at: base)
                let sliceOffset: UInt64
                if is64 {
                    sliceOffset = swapFat ? readUInt64LE(tableData, at: base + 8) : readUInt64BE(tableData, at: base + 8)
                } else {
                    sliceOffset = UInt64(swapFat ? readUInt32LE(tableData, at: base + 8) : readUInt32BE(tableData, at: base + 8))
                }
                if fallbackOffset == nil { fallbackOffset = sliceOffset }
                if cputype == cpuTypeARM64 {
                    selectedOffset = sliceOffset
                    break
                }
            }
            guard let targetOffset = selectedOffset ?? fallbackOffset else { return [] }
            try reader.skip(to: targetOffset)
            let sliceHeader = try reader.readBytes(count: 32)
            guard sliceHeader.count == 32 else { return [] }
            let sMagic = readUInt32LE(sliceHeader, at: 0)
            guard sMagic == mhMagic64 || sMagic == mhCigam64 else { return [] }
            swap = (sMagic == mhCigam64)
            let sizeofcmds = UInt64(swap ? readUInt32BE(sliceHeader, at: 20) : readUInt32LE(sliceHeader, at: 20))
            guard sizeofcmds <= maxHeaderBytes else { return [] }
            var combined = sliceHeader
            combined.append(try reader.readBytes(count: Int(sizeofcmds)))
            headerData = combined
        } else {
            return []
        }

        guard headerData.count >= 32 else { return [] }
        let ncmds = Int(swap ? readUInt32BE(headerData, at: 16) : readUInt32LE(headerData, at: 16))
        let sizeofcmds = Int(swap ? readUInt32BE(headerData, at: 20) : readUInt32LE(headerData, at: 20))
        let cmdsEnd = min(32 + sizeofcmds, headerData.count)

        var cursor = 32
        var seen = Set<String>()
        var results: [EmbeddedDylibInfo] = []

        for _ in 0..<ncmds {
            guard cursor + 8 <= cmdsEnd else { break }
            let cmd = swap ? readUInt32BE(headerData, at: cursor) : readUInt32LE(headerData, at: cursor)
            let cmdsize = Int(swap ? readUInt32BE(headerData, at: cursor + 4) : readUInt32LE(headerData, at: cursor + 4))
            guard cmdsize >= 8, cursor + cmdsize <= cmdsEnd else { break }

            if (cmd == lcLoadDylib || cmd == lcLoadWeakDylib), cmdsize >= 24 {
                let nameOffset = Int(swap ? readUInt32BE(headerData, at: cursor + 8) : readUInt32LE(headerData, at: cursor + 8))
                let strStart = cursor + nameOffset
                if nameOffset >= 24, strStart < cursor + cmdsize {
                    let slice = headerData[strStart..<(cursor + cmdsize)]
                    if let endIdx = slice.firstIndex(of: 0),
                       let loadPath = String(data: slice[..<endIdx], encoding: .utf8),
                       let fileName = removableDylibName(loadPath),
                       seen.insert(loadPath).inserted {
                        results.append(EmbeddedDylibInfo(
                            loadPath: loadPath,
                            fileName: fileName,
                            isWeak: cmd == lcLoadWeakDylib
                        ))
                    }
                }
            }
            cursor += cmdsize
        }

        return results.sorted { $0.fileName.localizedCaseInsensitiveCompare($1.fileName) == .orderedAscending }
    }

    private static func removableDylibName(_ loadPath: String) -> String? {
        // Only surface paths that the native bundle remover understands. Its prefix
        // matching is case-sensitive and it rejects parent references.
        guard loadPath.hasPrefix("@executable_path/") || loadPath.hasPrefix("@rpath/")
                || loadPath.hasPrefix("@loader_path/"),
              !loadPath.contains(".."), !loadPath.contains("/./"), !loadPath.contains("//"),
              !loadPath.contains("\\"), let slash = loadPath.lastIndex(of: "/") else { return nil }
        let name = loadPath[loadPath.index(after: slash)...]
        let lower = name.lowercased()
        guard lower.hasSuffix(".dylib"), lower != ".dylib", !lower.hasPrefix("libswift") else { return nil }
        return String(name)
    }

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
}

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
