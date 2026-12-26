import Foundation

public enum MachOError: LocalizedError, Equatable {
    case unreadable
    case unrecognizedHeader
    case truncated

    public var errorDescription: String? {
        switch self {
        case .unreadable:
            "Unable to read Mach-O executable."
        case .unrecognizedHeader:
            "File is not a supported 64-bit Mach-O or FAT binary."
        case .truncated:
            "Mach-O load commands are truncated."
        }
    }
}

public enum MachOSignatureInspector {
    private static let mhMagic64: UInt32 = 0xFEEDFACF
    private static let mhCigam64: UInt32 = 0xCFFAEDFE
    private static let fatMagic: UInt32 = 0xCAFEBABE
    private static let fatMagic64: UInt32 = 0xCAFEBABF
    private static let lcCodeSignature: UInt32 = 0x0000001D

    /// Requires a nonempty, in-bounds LC_CODE_SIGNATURE for every Mach-O slice.
    public static func hasCodeSignatureLoadCommand(at binaryURL: URL) throws -> Bool {
        try hasCodeSignatureLoadCommand(in: Data(contentsOf: binaryURL, options: .mappedIfSafe))
    }

    public static func hasCodeSignatureLoadCommand(in data: Data) throws -> Bool {
        try !signatureRanges(in: data).isEmpty
    }

    /// All offsets below are relative to the start of the supplied Data, even for a slice.
    private static func signatureRanges(in data: Data) throws -> [Range<Int>] {
        guard data.count >= 8 else { throw MachOError.truncated }
        let magic = readUInt32BE(data, at: 0)
        guard magic == fatMagic || magic == fatMagic64 else {
            guard let signature = try signatureRange(in: data, slice: 0..<data.count) else { return [] }
            return [signature]
        }

        let count = Int(readUInt32BE(data, at: 4))
        let wide = magic == fatMagic64
        let stride = wide ? 32 : 20
        guard (1...64).contains(count), count <= (data.count - 8) / stride else { throw MachOError.truncated }
        let tableEnd = 8 + count * stride
        var signatures: [Range<Int>] = []
        var slices: [Range<Int>] = []
        for index in 0..<count {
            let base = 8 + index * stride
            let offset = wide ? readUInt64BE(data, at: base + 8) : UInt64(readUInt32BE(data, at: base + 8))
            let size = wide ? readUInt64BE(data, at: base + 16) : UInt64(readUInt32BE(data, at: base + 12))
            guard offset >= tableEnd, offset <= data.count, size <= UInt64(data.count) - offset else {
                throw MachOError.truncated
            }
            let slice = Int(offset)..<Int(offset + size)
            guard !slices.contains(where: { $0.overlaps(slice) }) else { throw MachOError.truncated }
            slices.append(slice)
            guard let range = try signatureRange(in: data, slice: slice) else { return [] }
            signatures.append(range)
        }
        return signatures
    }

    private static func signatureRange(in data: Data, slice: Range<Int>) throws -> Range<Int>? {
        guard slice.count >= 32 else { throw MachOError.truncated }
        let base = slice.lowerBound
        let magic = readUInt32LE(data, at: base)
        guard magic == mhMagic64 || magic == mhCigam64 else { throw MachOError.unrecognizedHeader }
        let swap = magic == mhCigam64
        let count = Int(readUInt32(data, at: base + 16, swap: swap))
        let bytes = Int(readUInt32(data, at: base + 20, swap: swap))
        guard bytes <= slice.count - 32, bytes <= 64 * 1024 * 1024, count <= bytes / 8 else { throw MachOError.truncated }
        var cursor = base + 32
        let end = cursor + bytes
        var result: Range<Int>?
        for _ in 0..<count {
            guard end - cursor >= 8 else { throw MachOError.truncated }
            let command = readUInt32(data, at: cursor, swap: swap)
            let length = Int(readUInt32(data, at: cursor + 4, swap: swap))
            guard length >= 8, length <= end - cursor else { throw MachOError.truncated }
            if command == lcCodeSignature {
                guard result == nil, length >= 16 else { return nil }
                let offset = Int(readUInt32(data, at: cursor + 8, swap: swap))
                let size = Int(readUInt32(data, at: cursor + 12, swap: swap))
                guard offset >= 32 + bytes, offset <= slice.count, size > 0, size <= slice.count - offset else {
                    return nil
                }
                result = (base + offset)..<(base + offset + size)
            }
            cursor += length
        }
        guard cursor == end else { throw MachOError.truncated }
        return result
    }

    /// Reads XML entitlements from the first slice, if present.
    public static func embeddedEntitlementsPlist(at binaryURL: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: binaryURL, options: .mappedIfSafe),
              let signature = try? signatureRanges(in: data).first,
              signature.count >= 12 else { return nil }
        let start = signature.lowerBound
        guard readUInt32BE(data, at: start) == 0xFADE_0CC0 else { return nil }
        let size = Int(readUInt32BE(data, at: start + 4))
        let count = Int(readUInt32BE(data, at: start + 8))
        guard size <= signature.count, (1...64).contains(count), 12 + 8 * count <= size else { return nil }
        for index in 0..<count {
            let record = start + 12 + 8 * index
            let offset = Int(readUInt32BE(data, at: record + 4))
            guard offset >= 12 + 8 * count, offset <= size - 8 else { return nil }
            let blob = start + offset
            guard readUInt32BE(data, at: blob) == 0xFADE_7171 else { continue }
            let length = Int(readUInt32BE(data, at: blob + 4))
            guard length > 8, length <= size - offset else { return nil }
            let plist = data[(blob + 8)..<(blob + length)]
            return try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
        }
        return nil
    }

    private static func readUInt32(_ data: Data, at offset: Int, swap: Bool) -> UInt32 {
        swap ? readUInt32BE(data, at: offset) : readUInt32LE(data, at: offset)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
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
}
