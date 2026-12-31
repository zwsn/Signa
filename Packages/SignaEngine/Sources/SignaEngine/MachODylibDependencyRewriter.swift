import Foundation
import SignaCore

/// Clean-room Mach-O dependency inspector and load-command rewriter.
/// Supports thin 32/64-bit and FAT 32/64-bit binaries with both in-place updates
/// and bounds-checked load-command table expansion when the new path is longer.
public enum MachODylibDependencyRewriter {
    private static let mhMagic64: UInt32 = 0xFEED_FACF
    private static let mhCigam64: UInt32 = 0xCFFA_EDFE
    private static let mhMagic32: UInt32 = 0xFEED_FACE
    private static let mhCigam32: UInt32 = 0xCEFA_EDFE
    private static let fatMagic32BE: UInt32 = 0xCAFE_BABE
    private static let fatMagic64BE: UInt32 = 0xCAFE_BABF

    private static let lcSegment32: UInt32 = 0x0000_0001
    private static let lcSegment64: UInt32 = 0x0000_0019
    private static let lcLoadDylib: UInt32 = 0x0000_000C
    private static let lcLoadWeakDylib: UInt32 = 0x8000_0018
    private static let lcReexportDylib: UInt32 = 0x8000_001F
    private static let lcLazyLoadDylib: UInt32 = 0x0000_0020

    private static let maxFatSlices = 64
    private static let maxLoadCommandsBytes: UInt64 = 64 * 1024 * 1024

    private static let dylibLoadCommands: Set<UInt32> = [
        lcLoadDylib,
        lcLoadWeakDylib,
        lcReexportDylib,
        lcLazyLoadDylib,
    ]

    private struct SliceRange {
        let offset: UInt64
        let size: UInt64
    }

    private struct SliceHeader {
        let is64: Bool
        let swap: Bool
        let headerSize: UInt64
        let ncmds: Int
        let sizeofcmds: UInt64
    }

    private struct SlicePlan {
        let commandsOffset: UInt64
        let sizeofcmdsOffset: UInt64
        let swap: Bool
        let oldSizeOfCmds: Int
        let rebuiltCommands: Data
        let didResize: Bool
        let matchCount: Int
    }

    /// Returns unique dependency load paths across all slices of the Mach-O binary.
    public static func listDependencies(at binaryURL: URL) throws -> [String] {
        let handle = try FileHandle(forReadingFrom: binaryURL)
        defer { try? handle.close() }

        let fileSize = try handle.seekToEnd()
        let slices = try parseSliceRanges(handle: handle, fileSize: fileSize)
        var ordered: [String] = []
        var seen = Set<String>()

        for slice in slices {
            let header = try parseSliceHeader(handle: handle, slice: slice)
            let commands = try readBytes(handle: handle, offset: slice.offset + header.headerSize, count: Int(header.sizeofcmds))
            var cursor = 0
            for _ in 0..<header.ncmds {
                guard cursor + 8 <= commands.count else {
                    throw SigningEngineError.failed("Truncated Mach-O load commands in '\(binaryURL.lastPathComponent)'.")
                }
                let cmd = readUInt32(commands, at: cursor, swap: header.swap)
                let cmdsize = Int(readUInt32(commands, at: cursor + 4, swap: header.swap))
                guard cmdsize >= 8, cmdsize <= commands.count - cursor else {
                    throw SigningEngineError.failed("Invalid Mach-O load command size in '\(binaryURL.lastPathComponent)'.")
                }
                if dylibLoadCommands.contains(cmd),
                   let path = readDylibPath(from: commands, commandStart: cursor, cmdsize: cmdsize, swap: header.swap),
                   seen.insert(path).inserted {
                    ordered.append(path)
                }
                cursor += cmdsize
            }
        }

        return ordered
    }

    /// Rewrites matching dylib dependency paths across all slices atomically (validating every slice before writing).
    /// Returns the total number of rewritten load-command entries across all slices.
    @discardableResult
    public static func rewriteDependencies(at binaryURL: URL, transform: (String) -> String?) throws -> Int {
        let handle = try FileHandle(forUpdating: binaryURL)
        defer { try? handle.close() }

        let fileSize = try handle.seekToEnd()
        let slices = try parseSliceRanges(handle: handle, fileSize: fileSize)
        var plans: [SlicePlan] = []
        plans.reserveCapacity(slices.count)
        var totalMatches = 0

        for slice in slices {
            let plan = try planSliceRewrite(
                handle: handle,
                slice: slice,
                fileName: binaryURL.lastPathComponent,
                transform: transform
            )
            if let plan {
                totalMatches += plan.matchCount
                plans.append(plan)
            }
        }

        guard totalMatches > 0 else { return 0 }

        for plan in plans {
            try handle.seek(toOffset: plan.commandsOffset)
            try handle.write(contentsOf: plan.rebuiltCommands)
            if plan.didResize {
                let newSize = UInt32(plan.rebuiltCommands.count)
                var encoded = plan.swap ? newSize.bigEndian : newSize.littleEndian
                let sizeData = withUnsafeBytes(of: &encoded) { Data($0) }
                try handle.seek(toOffset: plan.sizeofcmdsOffset)
                try handle.write(contentsOf: sizeData)
            }
        }

        try handle.synchronize()
        return totalMatches
    }

    private static func planSliceRewrite(
        handle: FileHandle,
        slice: SliceRange,
        fileName: String,
        transform: (String) -> String?
    ) throws -> SlicePlan? {
        let header = try parseSliceHeader(handle: handle, slice: slice)
        let commandsOffset = slice.offset + header.headerSize
        let commands = try readBytes(handle: handle, offset: commandsOffset, count: Int(header.sizeofcmds))

        var cursor = 0
        var rebuilt = Data()
        rebuilt.reserveCapacity(commands.count)
        var minDataOffset: UInt64?
        var matchCount = 0
        var didResize = false

        for _ in 0..<header.ncmds {
            guard cursor + 8 <= commands.count else {
                throw SigningEngineError.failed("Truncated Mach-O load commands in '\(fileName)'.")
            }
            let cmd = readUInt32(commands, at: cursor, swap: header.swap)
            let cmdsize = Int(readUInt32(commands, at: cursor + 4, swap: header.swap))
            guard cmdsize >= 8, cmdsize <= commands.count - cursor else {
                throw SigningEngineError.failed("Invalid Mach-O load command size in '\(fileName)'.")
            }

            if cmd == lcSegment64 || cmd == lcSegment32 {
                if let segMin = minimumDataOffset(
                    in: commands,
                    commandStart: cursor,
                    cmdsize: cmdsize,
                    is64: cmd == lcSegment64,
                    swap: header.swap,
                    headerSize: header.headerSize
                ) {
                    minDataOffset = min(minDataOffset ?? segMin, segMin)
                }
            }

            if dylibLoadCommands.contains(cmd),
               let oldPath = readDylibPath(from: commands, commandStart: cursor, cmdsize: cmdsize, swap: header.swap),
               let newPath = transform(oldPath),
               newPath != oldPath {
                let encoded = encodeDylibCommand(
                    original: commands,
                    commandStart: cursor,
                    oldCmdSize: cmdsize,
                    newPath: newPath,
                    is64: header.is64,
                    swap: header.swap
                )
                if encoded.count != cmdsize {
                    didResize = true
                }
                rebuilt.append(encoded)
                matchCount += 1
            } else {
                rebuilt.append(contentsOf: commands[cursor..<(cursor + cmdsize)])
            }

            cursor += cmdsize
        }

        guard cursor == commands.count else {
            throw SigningEngineError.failed("Inconsistent Mach-O load command table in '\(fileName)'.")
        }
        guard matchCount > 0 else { return nil }

        if didResize {
            let upperBound = minDataOffset ?? slice.size
            guard UInt64(rebuilt.count) <= UInt64(UInt32.max),
                  header.headerSize + UInt64(rebuilt.count) <= upperBound else {
                throw SigningEngineError.failed(
                    "Insufficient Mach-O header free space in '\(fileName)' to rewrite dylib dependency path."
                )
            }
        }

        return SlicePlan(
            commandsOffset: commandsOffset,
            sizeofcmdsOffset: slice.offset + 20,
            swap: header.swap,
            oldSizeOfCmds: commands.count,
            rebuiltCommands: rebuilt,
            didResize: didResize,
            matchCount: matchCount
        )
    }

    private static func encodeDylibCommand(
        original: [UInt8],
        commandStart: Int,
        oldCmdSize: Int,
        newPath: String,
        is64: Bool,
        swap: Bool
    ) -> Data {
        let headerBytes = 24
        let utf8 = Array(newPath.utf8)
        let alignment = is64 ? 8 : 4
        let rawNeeded = headerBytes + utf8.count + 1
        let alignedNeeded = ((rawNeeded + alignment - 1) / alignment) * alignment
        let finalSize = alignedNeeded <= oldCmdSize ? oldCmdSize : alignedNeeded

        var out = [UInt8](repeating: 0, count: finalSize)
        out.replaceSubrange(0..<headerBytes, with: original[commandStart..<(commandStart + headerBytes)])
        writeUInt32(UInt32(finalSize), to: &out, at: 4, swap: swap)
        writeUInt32(UInt32(headerBytes), to: &out, at: 8, swap: swap)
        out.replaceSubrange(headerBytes..<(headerBytes + utf8.count), with: utf8)
        return Data(out)
    }

    private static func minimumDataOffset(
        in commands: [UInt8],
        commandStart: Int,
        cmdsize: Int,
        is64: Bool,
        swap: Bool,
        headerSize: UInt64
    ) -> UInt64? {
        let segSize = is64 ? 72 : 56
        let sectSize = is64 ? 80 : 68
        guard cmdsize >= segSize else { return nil }

        let fileoff: UInt64 = is64
            ? readUInt64(commands, at: commandStart + 40, swap: swap)
            : UInt64(readUInt32(commands, at: commandStart + 32, swap: swap))
        let filesize: UInt64 = is64
            ? readUInt64(commands, at: commandStart + 48, swap: swap)
            : UInt64(readUInt32(commands, at: commandStart + 36, swap: swap))
        let nsects = Int(readUInt32(commands, at: commandStart + (is64 ? 64 : 48), swap: swap))

        var candidate: UInt64?
        if filesize > 0 && fileoff > 0 && fileoff >= headerSize {
            candidate = fileoff
        }

        var sectCursor = commandStart + segSize
        for _ in 0..<nsects {
            guard sectCursor + sectSize <= commandStart + cmdsize else { break }
            let sectDataSize: UInt64 = is64
                ? readUInt64(commands, at: sectCursor + 40, swap: swap)
                : UInt64(readUInt32(commands, at: sectCursor + 36, swap: swap))
            let sectOffset = UInt64(readUInt32(commands, at: sectCursor + (is64 ? 48 : 40), swap: swap))
            if sectDataSize > 0 && sectOffset > 0 && sectOffset >= headerSize {
                candidate = min(candidate ?? sectOffset, sectOffset)
            }
            sectCursor += sectSize
        }

        return candidate
    }

    private static func readDylibPath(
        from commands: [UInt8],
        commandStart: Int,
        cmdsize: Int,
        swap: Bool
    ) -> String? {
        guard cmdsize >= 24 else { return nil }
        let nameOffset = Int(readUInt32(commands, at: commandStart + 8, swap: swap))
        guard nameOffset >= 24, nameOffset < cmdsize else { return nil }
        let slice = commands[(commandStart + nameOffset)..<(commandStart + cmdsize)]
        let truncated = slice.prefix { $0 != 0 }
        return String(decoding: truncated, as: UTF8.self)
    }

    private static func parseSliceRanges(handle: FileHandle, fileSize: UInt64) throws -> [SliceRange] {
        guard fileSize >= 8 else {
            throw SigningEngineError.failed("Mach-O binary is truncated.")
        }
        let prefix = try readBytes(handle: handle, offset: 0, count: 8)
        let topMagicBE = readUInt32BE(prefix, at: 0)

        if topMagicBE == fatMagic32BE {
            let nfat = Int(readUInt32BE(prefix, at: 4))
            guard nfat > 0, nfat <= maxFatSlices else {
                throw SigningEngineError.failed("Invalid FAT Mach-O slice count.")
            }
            let tableSize = nfat * 20
            guard 8 + UInt64(tableSize) <= fileSize else {
                throw SigningEngineError.failed("Truncated FAT Mach-O slice table.")
            }
            let table = try readBytes(handle: handle, offset: 8, count: tableSize)
            return try (0..<nfat).map { idx in
                let base = idx * 20
                let offset = UInt64(readUInt32BE(table, at: base + 8))
                let size = UInt64(readUInt32BE(table, at: base + 12))
                guard offset <= fileSize, size <= fileSize - offset else {
                    throw SigningEngineError.failed("FAT Mach-O slice exceeds file size.")
                }
                return SliceRange(offset: offset, size: size)
            }
        }

        if topMagicBE == fatMagic64BE {
            let nfat = Int(readUInt32BE(prefix, at: 4))
            guard nfat > 0, nfat <= maxFatSlices else {
                throw SigningEngineError.failed("Invalid FAT64 Mach-O slice count.")
            }
            let tableSize = nfat * 32
            guard 8 + UInt64(tableSize) <= fileSize else {
                throw SigningEngineError.failed("Truncated FAT64 Mach-O slice table.")
            }
            let table = try readBytes(handle: handle, offset: 8, count: tableSize)
            return try (0..<nfat).map { idx in
                let base = idx * 32
                let offset = readUInt64BE(table, at: base + 8)
                let size = readUInt64BE(table, at: base + 16)
                guard offset <= fileSize, size <= fileSize - offset else {
                    throw SigningEngineError.failed("FAT64 Mach-O slice exceeds file size.")
                }
                return SliceRange(offset: offset, size: size)
            }
        }

        return [SliceRange(offset: 0, size: fileSize)]
    }

    private static func parseSliceHeader(handle: FileHandle, slice: SliceRange) throws -> SliceHeader {
        guard slice.size >= 28 else {
            throw SigningEngineError.failed("Mach-O slice is truncated.")
        }
        let headerBytes = try readBytes(handle: handle, offset: slice.offset, count: min(32, Int(slice.size)))
        let magicLE = readUInt32LE(headerBytes, at: 0)

        let is64: Bool
        let swap: Bool
        let headerSize: UInt64
        switch magicLE {
        case mhMagic64:
            guard slice.size >= 32, headerBytes.count >= 32 else {
                throw SigningEngineError.failed("Mach-O 64-bit header is truncated.")
            }
            is64 = true; swap = false; headerSize = 32
        case mhCigam64:
            guard slice.size >= 32, headerBytes.count >= 32 else {
                throw SigningEngineError.failed("Mach-O 64-bit header is truncated.")
            }
            is64 = true; swap = true; headerSize = 32
        case mhMagic32:
            is64 = false; swap = false; headerSize = 28
        case mhCigam32:
            is64 = false; swap = true; headerSize = 28
        default:
            throw SigningEngineError.failed("Unrecognized Mach-O magic header.")
        }

        let ncmds = Int(readUInt32(headerBytes, at: 16, swap: swap))
        let sizeofcmds = UInt64(readUInt32(headerBytes, at: 20, swap: swap))
        guard sizeofcmds <= slice.size - headerSize,
              sizeofcmds <= maxLoadCommandsBytes,
              UInt64(ncmds) <= sizeofcmds / 8 else {
            throw SigningEngineError.failed("Invalid Mach-O load command bounds.")
        }
        return SliceHeader(is64: is64, swap: swap, headerSize: headerSize, ncmds: ncmds, sizeofcmds: sizeofcmds)
    }

    private static func readBytes(handle: FileHandle, offset: UInt64, count: Int) throws -> [UInt8] {
        guard count > 0 else { return [] }
        try handle.seek(toOffset: offset)
        let data = try handle.read(upToCount: count) ?? Data()
        guard data.count == count else {
            throw SigningEngineError.failed("Unexpected EOF while reading Mach-O binary.")
        }
        return Array(data)
    }

    private static func readUInt32(_ bytes: [UInt8], at index: Int, swap: Bool) -> UInt32 {
        swap ? readUInt32BE(bytes, at: index) : readUInt32LE(bytes, at: index)
    }

    private static func readUInt64(_ bytes: [UInt8], at index: Int, swap: Bool) -> UInt64 {
        swap ? readUInt64BE(bytes, at: index) : readUInt64LE(bytes, at: index)
    }

    private static func writeUInt32(_ value: UInt32, to bytes: inout [UInt8], at index: Int, swap: Bool) {
        let encoded = swap ? value.bigEndian : value.littleEndian
        bytes[index] = UInt8(encoded & 0xFF)
        bytes[index + 1] = UInt8((encoded >> 8) & 0xFF)
        bytes[index + 2] = UInt8((encoded >> 16) & 0xFF)
        bytes[index + 3] = UInt8((encoded >> 24) & 0xFF)
    }

    private static func readUInt32LE(_ bytes: [UInt8], at index: Int) -> UInt32 {
        UInt32(bytes[index])
            | (UInt32(bytes[index + 1]) << 8)
            | (UInt32(bytes[index + 2]) << 16)
            | (UInt32(bytes[index + 3]) << 24)
    }

    private static func readUInt32BE(_ bytes: [UInt8], at index: Int) -> UInt32 {
        (UInt32(bytes[index]) << 24)
            | (UInt32(bytes[index + 1]) << 16)
            | (UInt32(bytes[index + 2]) << 8)
            | UInt32(bytes[index + 3])
    }

    private static func readUInt64LE(_ bytes: [UInt8], at index: Int) -> UInt64 {
        UInt64(readUInt32LE(bytes, at: index)) | (UInt64(readUInt32LE(bytes, at: index + 4)) << 32)
    }

    private static func readUInt64BE(_ bytes: [UInt8], at index: Int) -> UInt64 {
        (UInt64(readUInt32BE(bytes, at: index)) << 32) | UInt64(readUInt32BE(bytes, at: index + 4))
    }
}
