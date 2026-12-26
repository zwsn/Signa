import Compression
import Foundation

extension IPAInspector {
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

    private static func readUInt64BE(_ data: Data, at offset: Int) -> UInt64 {
        let hi = UInt64(readUInt32BE(data, at: offset))
        let lo = UInt64(readUInt32BE(data, at: offset + 4))
        return (hi << 32) | lo
    }
}
