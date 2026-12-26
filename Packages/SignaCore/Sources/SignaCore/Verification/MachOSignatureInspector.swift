import CryptoKit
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
              let range = try? signatureRanges(in: data).first,
              let xml = blobs(in: data[range])?[5],
              readUInt32BE(xml, at: 0) == 0xFADE_7171 else { return nil }
        return try? PropertyListSerialization.propertyList(from: xml.dropFirst(8), format: nil) as? [String: Any]
    }

    /// Check the metadata sealed by each CodeDirectory. This does not authenticate
    /// the signer or rehash executable pages and individual resource files.
    static func matchesBundleMetadata(
        at binaryURL: URL, identifier: String, teamID: String?, info: Data, resourcesURL: URL
    ) -> Bool {
        guard let data = try? Data(contentsOf: binaryURL, options: .mappedIfSafe),
              let ranges = try? signatureRanges(in: data), !ranges.isEmpty,
              let resources = try? Data(contentsOf: resourcesURL, options: .mappedIfSafe),
              !resources.isEmpty else { return false }

        // Reuse metadata digests across architectures with the same hash type.
        var digests: [UInt8: (info: Data, resources: Data)] = [:]
        for range in ranges {
            guard let slots = blobs(in: data[range]), slots[0] != nil else { return false }
            for (slot, directory) in slots where slot == 0 || (0x1000..<0x1005).contains(slot) {
                guard directory.count >= 44, readUInt32BE(directory, at: 0) == 0xFADE_0C02 else { return false }
                let version = readUInt32BE(directory, at: 8)
                let hashes = Int(readUInt32BE(directory, at: 16))
                let name = Int(readUInt32BE(directory, at: 20))
                let special = Int(readUInt32BE(directory, at: 24))
                let pages = Int(readUInt32BE(directory, at: 28))
                let width = Int(directory[directory.startIndex + 36])
                let type = directory[directory.startIndex + 37]
                guard width > 0, hashes <= directory.count,
                      pages > 0, pages <= (directory.count - hashes) / width,
                      special >= 3, special <= hashes / width else { return false }
                let stringsEnd = hashes - special * width
                let hasTeamField = version >= 0x20200
                func matches(_ value: String, at offset: Int) -> Bool {
                    guard offset >= (hasTeamField ? 52 : 44), offset + value.utf8.count < stringsEnd else { return false }
                    let start = directory.startIndex + offset
                    let end = start + value.utf8.count
                    return directory[end] == 0 && directory[start..<end].elementsEqual(value.utf8)
                }
                guard matches(identifier, at: name) else { return false }
                if hasTeamField, let teamID {
                    // Ad hoc directories have no team string. If present, compare it exactly.
                    let offset = Int(readUInt32BE(directory, at: 48))
                    guard offset == 0 || matches(teamID, at: offset) else { return false }
                }

                if digests[type] == nil {
                    guard let infoHash = digest(info, type: type),
                          let resourceHash = digest(resources, type: type) else { return false }
                    digests[type] = (infoHash, resourceHash)
                }
                let base = directory.startIndex + hashes
                // Info.plist and CodeResources are special slots -1 and -3.
                guard let expected = digests[type], width == expected.info.count,
                      directory[(base - width)..<base] == expected.info,
                      directory[(base - 3 * width)..<(base - 2 * width)] == expected.resources else { return false }
            }
        }
        return true
    }

    private static func digest(_ data: Data, type: UInt8) -> Data? {
        switch type {
        case 1: Data(Insecure.SHA1.hash(data: data)) // Legacy primary CodeDirectory
        case 2: Data(SHA256.hash(data: data))
        case 3: Data(SHA256.hash(data: data).prefix(20))
        case 4: Data(SHA384.hash(data: data))
        default: nil
        }
    }

    private static func blobs(in signature: Data) -> [UInt32: Data]? {
        guard signature.count >= 12, readUInt32BE(signature, at: 0) == 0xFADE_0CC0 else { return nil }
        let size = Int(readUInt32BE(signature, at: 4))
        let count = Int(readUInt32BE(signature, at: 8))
        guard size <= signature.count, (1...64).contains(count), 12 + 8 * count <= size else { return nil }
        var slots: [UInt32: Data] = [:]
        for index in 0..<count {
            let record = 12 + 8 * index
            let slot = readUInt32BE(signature, at: record)
            let offset = Int(readUInt32BE(signature, at: record + 4))
            guard offset >= 12 + 8 * count, offset <= size - 8, slots[slot] == nil else { return nil }
            let length = Int(readUInt32BE(signature, at: offset + 4))
            guard length >= 8, length <= size - offset else { return nil }
            let start = signature.startIndex + offset
            slots[slot] = signature[start..<(start + length)]
        }
        return slots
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
