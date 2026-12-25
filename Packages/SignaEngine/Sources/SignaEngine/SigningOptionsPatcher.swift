import Foundation
import SignaCore

/// Clean-room Info.plist and Mach-O patcher for per-signing / default `SigningOptions`.
/// Runs on the extracted `.app` bundle before `zsign` computes `CodeResources` and signs the bundle.
public enum SigningOptionsPatcher {
    public static let sdkVersion26_0_0: UInt32 = 0x001A_0000

    private static let mhMagic64: UInt32 = 0xFEED_FACF
    private static let mhMagic32: UInt32 = 0xFEED_FACE
    private static let fatMagic32BE: UInt32 = 0xCAFE_BABE
    private static let fatMagic64BE: UInt32 = 0xCAFE_BABF

    private static let lcBuildVersion: UInt32 = 0x0000_0032
    private static let lcVersionMinIPhoneOS: UInt32 = 0x0000_0025

    /// Applies the requested `SigningOptions` to the extracted app bundle at `appBundleURL`.
    /// When `options.isFactoryDefault` is true, no files are read or modified.
    public static func apply(_ options: SigningOptions, toAppBundleAt appBundleURL: URL) throws {
        guard !options.isFactoryDefault else { return }

        let infoPlistURL = appBundleURL.appendingPathComponent("Info.plist")
        let plistData = try Data(contentsOf: infoPlistURL)
        var format = PropertyListSerialization.PropertyListFormat.xml
        guard var plist = try PropertyListSerialization.propertyList(
            from: plistData,
            options: [],
            format: &format
        ) as? [String: Any] else {
            throw SigningEngineError.failed("App bundle Info.plist is not a valid dictionary.")
        }

        var didModifyPlist = false

        if options.enableFileSharing {
            plist["UIFileSharingEnabled"] = true
            plist["LSSupportsOpeningDocumentsInPlace"] = true
            didModifyPlist = true
        }

        if options.removeURLSchemes {
            if plist.removeValue(forKey: "CFBundleURLTypes") != nil {
                didModifyPlist = true
            }
        }

        if options.allowProMotion {
            plist["CADisableMinimumFrameDurationOnPhone"] = true
            didModifyPlist = true
        }

        if options.enableGameMode {
            plist["LSSupportsGameMode"] = true
            plist["GCSupportsGameMode"] = true
            didModifyPlist = true
        }

        if options.enableIPadFullscreen {
            var families = (plist["UIDeviceFamily"] as? [Int]) ?? [1]
            if !families.contains(1) { families.append(1) }
            if !families.contains(2) { families.append(2) }
            plist["UIDeviceFamily"] = families
            plist["UIRequiresFullScreen"] = true
            didModifyPlist = true
        }

        if options.enableLiquidGlass {
            plist["UIDesignRequiresCompatibility"] = false
            didModifyPlist = true
        }

        if didModifyPlist {
            let updatedData = try PropertyListSerialization.data(
                fromPropertyList: plist,
                format: format,
                options: 0
            )
            try updatedData.write(to: infoPlistURL, options: .atomic)
        }

        if options.enableLiquidGlass,
           let executableName = plist["CFBundleExecutable"] as? String,
           !executableName.isEmpty {
            let bundleRoot = appBundleURL.resolvingSymlinksInPath().standardizedFileURL
            let execURL = bundleRoot.appendingPathComponent(executableName).resolvingSymlinksInPath().standardizedFileURL
            let rootPrefix = bundleRoot.path.hasSuffix("/") ? bundleRoot.path : bundleRoot.path + "/"
            guard execURL.path.hasPrefix(rootPrefix) else {
                throw SigningEngineError.failed("App bundle executable path escapes bundle root.")
            }
            let values = try? execURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values?.isRegularFile == true {
                _ = try patchMachOForSDK26(at: execURL)
            }
        }
    }

    /// Raises `LC_BUILD_VERSION` (or legacy `LC_VERSION_MIN_IPHONEOS`) `sdk` version fields below `26.0.0`
    /// (`0x001A0000`) up to `26.0.0` in-place across thin and fat Mach-O slices.
    /// Slices already targeting SDK `>= 26.0.0` are left untouched.
    /// Returns the number of slices updated.
    @discardableResult
    public static func patchMachOForSDK26(at executableURL: URL) throws -> Int {
        let handle = try FileHandle(forUpdating: executableURL)
        defer { try? handle.close() }

        let fileSize = try handle.seekToEnd()
        guard fileSize >= 8 else { return 0 }

        let prefixBytes = try readBytes(handle: handle, offset: 0, count: 8)
        let topMagicBE = readUInt32BE(prefixBytes, at: 0)
        let slices: [(offset: UInt64, size: UInt64)]

        if topMagicBE == fatMagic32BE {
            let nfat = UInt64(readUInt32BE(prefixBytes, at: 4))
            let tableSize = Int(min(nfat, 64)) * 20
            guard 8 + UInt64(tableSize) <= fileSize else { return 0 }
            let table = try readBytes(handle: handle, offset: 8, count: tableSize)
            var parsed: [(UInt64, UInt64)] = []
            parsed.reserveCapacity(Int(min(nfat, 64)))
            for idx in 0..<Int(min(nfat, 64)) {
                let entryOffset = idx * 20
                let sliceOffset = UInt64(readUInt32BE(table, at: entryOffset + 8))
                let sliceSize = UInt64(readUInt32BE(table, at: entryOffset + 12))
                if sliceOffset <= fileSize, sliceSize <= fileSize - sliceOffset {
                    parsed.append((sliceOffset, sliceSize))
                }
            }
            slices = parsed
        } else if topMagicBE == fatMagic64BE {
            let nfat = UInt64(readUInt32BE(prefixBytes, at: 4))
            let tableSize = Int(min(nfat, 64)) * 32
            guard 8 + UInt64(tableSize) <= fileSize else { return 0 }
            let table = try readBytes(handle: handle, offset: 8, count: tableSize)
            var parsed: [(UInt64, UInt64)] = []
            parsed.reserveCapacity(Int(min(nfat, 64)))
            for idx in 0..<Int(min(nfat, 64)) {
                let entryOffset = idx * 32
                let sliceOffset = readUInt64BE(table, at: entryOffset + 8)
                let sliceSize = readUInt64BE(table, at: entryOffset + 16)
                if sliceOffset <= fileSize, sliceSize <= fileSize - sliceOffset {
                    parsed.append((sliceOffset, sliceSize))
                }
            }
            slices = parsed
        } else {
            slices = [(0, fileSize)]
        }

        var patchedSlices = 0
        for slice in slices {
            if try patchSlice(handle: handle, sliceOffset: slice.offset, sliceSize: slice.size) {
                patchedSlices += 1
            }
        }

        if patchedSlices > 0 {
            try handle.synchronize()
        }
        return patchedSlices
    }

    private static func patchSlice(handle: FileHandle, sliceOffset: UInt64, sliceSize: UInt64) throws -> Bool {
        guard sliceSize >= 28 else { return false }
        let headerBytes = try readBytes(handle: handle, offset: sliceOffset, count: min(32, Int(sliceSize)))
        let magicLE = readUInt32LE(headerBytes, at: 0)

        let headerSize: UInt64
        if magicLE == mhMagic64 {
            guard sliceSize >= 32, headerBytes.count >= 32 else { return false }
            headerSize = 32
        } else if magicLE == mhMagic32 {
            headerSize = 28
        } else {
            return false
        }

        let ncmds = Int(readUInt32LE(headerBytes, at: 16))
        let sizeofcmds = UInt64(readUInt32LE(headerBytes, at: 20))
        guard sizeofcmds <= sliceSize - headerSize,
              sizeofcmds <= UInt64(64 * 1024 * 1024) else {
            return false
        }

        let commandsOffset = sliceOffset + headerSize
        let commands = try readBytes(handle: handle, offset: commandsOffset, count: Int(sizeofcmds))
        var cursor = 0
        var didPatch = false

        for _ in 0..<ncmds {
            guard cursor + 8 <= commands.count else { break }
            let cmd = readUInt32LE(commands, at: cursor)
            let cmdsize = Int(readUInt32LE(commands, at: cursor + 4))
            guard cmdsize >= 8, cmdsize <= commands.count - cursor else { break }

            if cmd == lcBuildVersion && cmdsize >= 24 {
                let sdkFieldOffset = cursor + 16
                let currentSDK = readUInt32LE(commands, at: sdkFieldOffset)
                if currentSDK < sdkVersion26_0_0 {
                    try writeUInt32LE(
                        sdkVersion26_0_0,
                        handle: handle,
                        offset: commandsOffset + UInt64(sdkFieldOffset)
                    )
                    didPatch = true
                }
            } else if cmd == lcVersionMinIPhoneOS && cmdsize >= 16 {
                let sdkFieldOffset = cursor + 12
                let currentSDK = readUInt32LE(commands, at: sdkFieldOffset)
                if currentSDK < sdkVersion26_0_0 {
                    try writeUInt32LE(
                        sdkVersion26_0_0,
                        handle: handle,
                        offset: commandsOffset + UInt64(sdkFieldOffset)
                    )
                    didPatch = true
                }
            }

            cursor += cmdsize
        }

        return didPatch
    }

    private static func readBytes(handle: FileHandle, offset: UInt64, count: Int) throws -> [UInt8] {
        guard count > 0 else { return [] }
        try handle.seek(toOffset: offset)
        let data = try handle.read(upToCount: count) ?? Data()
        return Array(data)
    }

    private static func writeUInt32LE(_ value: UInt32, handle: FileHandle, offset: UInt64) throws {
        var le = value.littleEndian
        let data = withUnsafeBytes(of: &le) { Data($0) }
        try handle.seek(toOffset: offset)
        try handle.write(contentsOf: data)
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

    private static func readUInt64BE(_ bytes: [UInt8], at index: Int) -> UInt64 {
        let high = UInt64(readUInt32BE(bytes, at: index))
        let low = UInt64(readUInt32BE(bytes, at: index + 4))
        return (high << 32) | low
    }
}
