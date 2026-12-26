import Compression
import Foundation

extension IPAInspector {
    private static let eocdSignature: UInt32 = 0x06054B50
    private static let zip64EOCDLocatorSignature: UInt32 = 0x07064B50
    private static let zip64EOCDSignature: UInt32 = 0x06064B50
    private static let centralDirSignature: UInt32 = 0x02014B50
    static let localFileHeaderSignature: UInt32 = 0x04034B50
    private static let maxEOCDSearchBytes: UInt64 = 65_557 // 22 + 65535 comment

    struct CentralDirectoryEntry {
        let name: String
        let compressionMethod: UInt16
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
    }

    enum EntrySelection { case all, metadata, mainAppFiles }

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

    static func readCentralDirectory(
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

    static func extractEntry(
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

    // MARK: - Binary readers

    static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        let base = data.startIndex + offset
        return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
    }

    static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }

    static func readUInt64LE(_ data: Data, at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(data, at: offset))
        let hi = UInt64(readUInt32LE(data, at: offset + 4))
        return lo | (hi << 32)
    }

    static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return (UInt32(data[base]) << 24)
            | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8)
            | UInt32(data[base + 3])
    }
}
