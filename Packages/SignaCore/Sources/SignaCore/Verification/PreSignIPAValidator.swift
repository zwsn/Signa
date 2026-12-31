import Foundation

/// Structured pre-sign validation error reported before `zsign` runs.
public enum PreSignValidationIssue: Equatable, Hashable, Sendable, Error {
    public enum DylibIssue: Equatable, Hashable, Sendable {
        case unreadable
        case duplicateFilename
        case invalidMachO
        case unsupportedArchitecture
        case simulatorBinary
        case encrypted
    }

    case missingIPAFile
    case invalidAppBundle
    case missingInfoPlist
    case missingExecutable(expectedName: String?)
    case invalidExecutable(fileName: String)
    case unsupportedArchitecture(found: [String])
    case simulatorBinary
    case encryptedBinary(binaryPaths: [String])
    case invalidInjectedDylib(fileName: String, detail: DylibIssue)

    /// Plain-English fallback used by `LocalizedError` and non-UI logs.
    public var fallbackDescription: String {
        switch self {
        case .missingIPAFile:
            "The source IPA file is no longer available in Signa’s Library."
        case .invalidAppBundle:
            "The IPA is missing a valid Payload app bundle or Info.plist."
        case .missingInfoPlist:
            "The IPA is missing a valid Payload app bundle or Info.plist."
        case .missingExecutable(let expectedName):
            if let expectedName, !expectedName.isEmpty {
                "The app’s main executable '\(expectedName)' is missing."
            } else {
                "The app’s main executable is missing or not a valid Mach-O binary."
            }
        case .invalidExecutable(let fileName):
            "The app’s main executable '\(fileName)' is not a valid Mach-O binary."
        case .unsupportedArchitecture(let found):
            if found.isEmpty {
                "This IPA does not contain a 64-bit arm64 iOS binary."
            } else {
                "This IPA does not contain a 64-bit arm64 iOS binary (found: \(found.joined(separator: ", ")))."
            }
        case .simulatorBinary:
            "This IPA was built for the iOS Simulator and cannot run on a physical iPhone or iPad."
        case .encryptedBinary(let binaryPaths):
            if binaryPaths.isEmpty {
                "This IPA still has App Store FairPlay encryption and cannot be re-signed directly."
            } else {
                "This IPA still has App Store FairPlay encryption (\(binaryPaths.joined(separator: ", "))) and cannot be re-signed directly."
            }
        case .invalidInjectedDylib(let fileName, _):
            "Plugin '\(fileName)' is unreadable, encrypted, or not a valid arm64 iOS dynamic library."
        }
    }
}

/// Fast, streaming Mach-O and bundle pre-flight validator run before `zsign`.
/// Reads only small Mach-O headers and load commands via `FileHandle` so huge executables use minimal RAM.
public enum PreSignIPAValidator {
    private static let mhMagic64: UInt32 = 0xFEED_FACF
    private static let mhCigam64: UInt32 = 0xCFFA_EDFE
    private static let mhMagic32: UInt32 = 0xFEED_FACE
    private static let mhCigam32: UInt32 = 0xCEFA_EDFE
    private static let fatMagic32BE: UInt32 = 0xCAFE_BABE
    private static let fatMagic64BE: UInt32 = 0xCAFE_BABF

    private static let cpuTypeArm64: UInt32 = 0x0100_000C
    private static let cpuTypeArm: UInt32 = 0x0000_000C
    private static let cpuTypeX86_64: UInt32 = 0x0100_0007
    private static let cpuTypeI386: UInt32 = 0x0000_0007
    private static let cpuSubtypeMask: UInt32 = 0x00FF_FFFF
    private static let cpuSubtypeArm64e: UInt32 = 2

    private static let lcEncryptionInfo: UInt32 = 0x0000_0021
    private static let lcEncryptionInfo64: UInt32 = 0x0000_002C
    private static let lcBuildVersion: UInt32 = 0x0000_0032
    private static let lcVersionMinIPhoneOS: UInt32 = 0x0000_0025

    private static let platformIOSSimulator: UInt32 = 7
    private static let maxFatSlices: Int = 64
    private static let maxLoadCommandsBytes: UInt64 = 64 * 1024 * 1024

    public struct MachOSliceSummary: Sendable, Equatable {
        public let cpuType: UInt32
        public let cpuSubtype: UInt32
        public let isEncrypted: Bool
        public let platforms: Set<UInt32>
        public let hasLegacyIOSVersionMin: Bool

        public init(
            cpuType: UInt32,
            cpuSubtype: UInt32 = 0,
            isEncrypted: Bool,
            platforms: Set<UInt32>,
            hasLegacyIOSVersionMin: Bool
        ) {
            self.cpuType = cpuType
            self.cpuSubtype = cpuSubtype
            self.isEncrypted = isEncrypted
            self.platforms = platforms
            self.hasLegacyIOSVersionMin = hasLegacyIOSVersionMin
        }

        public var isArm64: Bool { cpuType == PreSignIPAValidator.cpuTypeArm64 }

        public var isArm64e: Bool {
            isArm64 && (cpuSubtype & PreSignIPAValidator.cpuSubtypeMask) == PreSignIPAValidator.cpuSubtypeArm64e
        }

        public var isStandardArm64: Bool { isArm64 && !isArm64e }

        public var isSimulatorOnly: Bool {
            !hasLegacyIOSVersionMin && platforms == [PreSignIPAValidator.platformIOSSimulator]
        }
    }

    public static func validate(appBundleURL: URL, injectedDylibURLs: [URL] = []) throws {
        let fm = FileManager.default
        guard try BundleEntry.directoryIfPresent(appBundleURL) else { throw PreSignValidationIssue.invalidAppBundle }
        let bundleRoot = appBundleURL

        // 1. Validate Info.plist
        guard let plist = BundleEntry.info(in: bundleRoot),
              let bundleID = (plist["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bundleID.isEmpty,
              let executableName = (plist["CFBundleExecutable"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !executableName.isEmpty
        else {
            throw PreSignValidationIssue.missingInfoPlist
        }

        // 2. Validate main executable path & regular file existence
        guard let mainExecURL = BundleEntry.regularFile(named: executableName, inside: bundleRoot) else {
            throw PreSignValidationIssue.missingExecutable(expectedName: executableName)
        }

        // 3. Inspect main executable Mach-O
        let mainSlices: [MachOSliceSummary]
        do {
            mainSlices = try inspectMachOSlices(at: mainExecURL)
        } catch {
            throw PreSignValidationIssue.invalidExecutable(fileName: executableName)
        }

        guard !mainSlices.isEmpty else {
            throw PreSignValidationIssue.invalidExecutable(fileName: executableName)
        }

        let mainArm64Slices = mainSlices.filter(\.isArm64)
        guard !mainArm64Slices.isEmpty else {
            let archNames = uniqueArchitectureNames(for: mainSlices)
            throw PreSignValidationIssue.unsupportedArchitecture(found: archNames)
        }

        if mainArm64Slices.allSatisfy(\.isSimulatorOnly) {
            throw PreSignValidationIssue.simulatorBinary
        }

        var encryptedPaths: [String] = []
        if mainArm64Slices.contains(where: \.isEncrypted) {
            encryptedPaths.append(executableName)
        }

        // 4. Scan embedded Frameworks/ and retained PlugIns/ + Extensions/ for FairPlay encryption
        try scanEmbeddedFrameworks(in: bundleRoot, fm: fm, encryptedPaths: &encryptedPaths)
        try scanEmbeddedExtensions(in: bundleRoot, folderName: "PlugIns", fm: fm, encryptedPaths: &encryptedPaths)
        try scanEmbeddedExtensions(in: bundleRoot, folderName: "Extensions", fm: fm, encryptedPaths: &encryptedPaths)

        if !encryptedPaths.isEmpty {
            throw PreSignValidationIssue.encryptedBinary(binaryPaths: encryptedPaths)
        }

        // 5. Validate user-selected injected .dylib files
        // Selected libraries share a single destination directory, regardless of their source.
        var libraryNames = Set<String>()
        for dylibURL in injectedDylibURLs {
            let fileName = dylibURL.lastPathComponent.isEmpty ? "plugin.dylib" : dylibURL.lastPathComponent
            if injectedDylibURLs.count > 1, !libraryNames.insert(fileName.lowercased()).inserted {
                throw PreSignValidationIssue.invalidInjectedDylib(fileName: fileName, detail: .duplicateFilename)
            }
            guard fm.isReadableFile(atPath: dylibURL.path) else {
                throw PreSignValidationIssue.invalidInjectedDylib(fileName: fileName, detail: .unreadable)
            }
            let dylibSlices: [MachOSliceSummary]
            do {
                dylibSlices = try inspectMachOSlices(at: dylibURL)
            } catch {
                throw PreSignValidationIssue.invalidInjectedDylib(fileName: fileName, detail: .invalidMachO)
            }
            let arm64Slices = dylibSlices.filter(\.isStandardArm64)
            guard !arm64Slices.isEmpty else {
                throw PreSignValidationIssue.invalidInjectedDylib(fileName: fileName, detail: .unsupportedArchitecture)
            }
            if arm64Slices.allSatisfy(\.isSimulatorOnly) {
                throw PreSignValidationIssue.invalidInjectedDylib(fileName: fileName, detail: .simulatorBinary)
            }
            if arm64Slices.contains(where: \.isEncrypted) {
                throw PreSignValidationIssue.invalidInjectedDylib(fileName: fileName, detail: .encrypted)
            }
        }
    }

    /// Parses thin 32/64-bit and FAT 32/64-bit Mach-O headers/load commands using `FileHandle`.
    public static func inspectMachOSlices(at binaryURL: URL) throws -> [MachOSliceSummary] {
        let handle = try FileHandle(forReadingFrom: binaryURL)
        defer { try? handle.close() }

        let fileSize = try handle.seekToEnd()
        guard fileSize >= 8 else { throw MachOError.truncated }

        let prefix = try readBytes(handle: handle, offset: 0, count: 8)
        let topMagicBE = readUInt32BE(prefix, at: 0)
        let ranges: [(offset: UInt64, size: UInt64)]

        if topMagicBE == fatMagic32BE {
            let nfat = Int(readUInt32BE(prefix, at: 4))
            guard nfat > 0, nfat <= maxFatSlices else { throw MachOError.unrecognizedHeader }
            let tableSize = nfat * 20
            guard 8 + UInt64(tableSize) <= fileSize else { throw MachOError.truncated }
            let table = try readBytes(handle: handle, offset: 8, count: tableSize)
            var parsed: [(UInt64, UInt64)] = []
            parsed.reserveCapacity(nfat)
            for idx in 0..<nfat {
                let entryOffset = idx * 20
                let sliceOffset = UInt64(readUInt32BE(table, at: entryOffset + 8))
                let sliceSize = UInt64(readUInt32BE(table, at: entryOffset + 12))
                guard sliceOffset <= fileSize, sliceSize <= fileSize - sliceOffset else {
                    throw MachOError.truncated
                }
                parsed.append((sliceOffset, sliceSize))
            }
            ranges = parsed
        } else if topMagicBE == fatMagic64BE {
            let nfat = Int(readUInt32BE(prefix, at: 4))
            guard nfat > 0, nfat <= maxFatSlices else { throw MachOError.unrecognizedHeader }
            let tableSize = nfat * 32
            guard 8 + UInt64(tableSize) <= fileSize else { throw MachOError.truncated }
            let table = try readBytes(handle: handle, offset: 8, count: tableSize)
            var parsed: [(UInt64, UInt64)] = []
            parsed.reserveCapacity(nfat)
            for idx in 0..<nfat {
                let entryOffset = idx * 32
                let sliceOffset = readUInt64BE(table, at: entryOffset + 8)
                let sliceSize = readUInt64BE(table, at: entryOffset + 16)
                guard sliceOffset <= fileSize, sliceSize <= fileSize - sliceOffset else {
                    throw MachOError.truncated
                }
                parsed.append((sliceOffset, sliceSize))
            }
            ranges = parsed
        } else {
            ranges = [(0, fileSize)]
        }

        var summaries: [MachOSliceSummary] = []
        summaries.reserveCapacity(ranges.count)
        for range in ranges {
            summaries.append(try inspectSlice(handle: handle, sliceOffset: range.offset, sliceSize: range.size))
        }
        return summaries
    }

    private static func inspectSlice(handle: FileHandle, sliceOffset: UInt64, sliceSize: UInt64) throws -> MachOSliceSummary {
        guard sliceSize >= 28 else { throw MachOError.truncated }
        let headerBytes = try readBytes(handle: handle, offset: sliceOffset, count: min(32, Int(sliceSize)))
        let magicLE = readUInt32LE(headerBytes, at: 0)

        let headerSize: UInt64
        let swap: Bool
        switch magicLE {
        case mhMagic64:
            guard sliceSize >= 32, headerBytes.count >= 32 else { throw MachOError.truncated }
            headerSize = 32
            swap = false
        case mhCigam64:
            guard sliceSize >= 32, headerBytes.count >= 32 else { throw MachOError.truncated }
            headerSize = 32
            swap = true
        case mhMagic32:
            headerSize = 28
            swap = false
        case mhCigam32:
            headerSize = 28
            swap = true
        default:
            throw MachOError.unrecognizedHeader
        }

        let cpuType = readUInt32(headerBytes, at: 4, swap: swap)
        let cpuSubtype = readUInt32(headerBytes, at: 8, swap: swap)
        let ncmds = Int(readUInt32(headerBytes, at: 16, swap: swap))
        let sizeofcmds = UInt64(readUInt32(headerBytes, at: 20, swap: swap))
        guard sizeofcmds <= sliceSize - headerSize, sizeofcmds <= maxLoadCommandsBytes,
              UInt64(ncmds) <= sizeofcmds / 8 else {
            throw MachOError.truncated
        }

        let commands = try readBytes(handle: handle, offset: sliceOffset + headerSize, count: Int(sizeofcmds))
        var cursor = 0
        var isEncrypted = false
        var platforms: Set<UInt32> = []
        var hasLegacyIOSVersionMin = false

        for _ in 0..<ncmds {
            guard cursor + 8 <= commands.count else { throw MachOError.truncated }
            let cmd = readUInt32(commands, at: cursor, swap: swap)
            let cmdsize = Int(readUInt32(commands, at: cursor + 4, swap: swap))
            guard cmdsize >= 8, cmdsize <= commands.count - cursor else { throw MachOError.truncated }

            switch cmd {
            case lcEncryptionInfo, lcEncryptionInfo64:
                guard cmdsize >= (cmd == lcEncryptionInfo64 ? 24 : 20) else { throw MachOError.truncated }
                if readUInt32(commands, at: cursor + 16, swap: swap) != 0 {
                    isEncrypted = true
                }
            case lcBuildVersion:
                guard cmdsize >= 24 else { throw MachOError.truncated }
                let tools = Int(readUInt32(commands, at: cursor + 20, swap: swap))
                guard tools <= (cmdsize - 24) / 8 else { throw MachOError.truncated }
                platforms.insert(readUInt32(commands, at: cursor + 8, swap: swap))
            case lcVersionMinIPhoneOS:
                guard cmdsize >= 16 else { throw MachOError.truncated }
                hasLegacyIOSVersionMin = true
            default:
                break
            }

            cursor += cmdsize
        }

        guard cursor == commands.count else { throw MachOError.truncated }
        return MachOSliceSummary(
            cpuType: cpuType,
            cpuSubtype: cpuSubtype,
            isEncrypted: isEncrypted,
            platforms: platforms,
            hasLegacyIOSVersionMin: hasLegacyIOSVersionMin
        )
    }

    private static func scanEmbeddedFrameworks(
        in bundleRoot: URL,
        fm: FileManager,
        encryptedPaths: inout [String]
    ) throws {
        let frameworksDir = bundleRoot.appendingPathComponent("Frameworks", isDirectory: true)
        guard try BundleEntry.directoryIfPresent(frameworksDir) else { return }
        let entries = try fm.contentsOfDirectory(
            at: frameworksDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )

        let sortedEntries = entries.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for entry in sortedEntries {
            let ext = entry.pathExtension.lowercased()
            if ext == "framework" {
                guard try BundleEntry.directoryIfPresent(entry) else { throw PreSignValidationIssue.invalidAppBundle }
                let plist = BundleEntry.info(in: entry)
                let execName = (plist?["CFBundleExecutable"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedName = execName.flatMap { $0.isEmpty ? nil : $0 } ?? entry.deletingPathExtension().lastPathComponent
                guard let execURL = BundleEntry.regularFile(named: resolvedName, inside: entry),
                      let slices = try? inspectMachOSlices(at: execURL) else {
                    throw PreSignValidationIssue.invalidAppBundle
                }
                if slices.contains(where: { $0.isArm64 && $0.isEncrypted }) {
                    encryptedPaths.append("Frameworks/\(entry.lastPathComponent)/\(resolvedName)")
                }
            } else if ext == "dylib" {
                guard let file = BundleEntry.regularFile(named: entry.lastPathComponent, inside: frameworksDir),
                      let slices = try? inspectMachOSlices(at: file) else { throw PreSignValidationIssue.invalidAppBundle }
                if slices.contains(where: { $0.isArm64 && $0.isEncrypted }) {
                    encryptedPaths.append("Frameworks/\(entry.lastPathComponent)")
                }
            }
        }
    }

    private static func scanEmbeddedExtensions(
        in bundleRoot: URL,
        folderName: String,
        fm: FileManager,
        encryptedPaths: inout [String]
    ) throws {
        let dir = bundleRoot.appendingPathComponent(folderName, isDirectory: true)
        guard try BundleEntry.directoryIfPresent(dir) else { return }
        let entries = try fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )

        let sortedEntries = entries.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for entry in sortedEntries where entry.pathExtension.lowercased() == "appex" {
            guard try BundleEntry.directoryIfPresent(entry),
                  let plist = BundleEntry.info(in: entry),
                  let execName = (plist["CFBundleExecutable"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !execName.isEmpty,
                  let execURL = BundleEntry.regularFile(named: execName, inside: entry),
                  let slices = try? inspectMachOSlices(at: execURL)
            else {
                throw PreSignValidationIssue.invalidAppBundle
            }
            if slices.contains(where: { $0.isArm64 && $0.isEncrypted }) {
                encryptedPaths.append("\(folderName)/\(entry.lastPathComponent)/\(execName)")
            }
        }
    }

    private static func uniqueArchitectureNames(for slices: [MachOSliceSummary]) -> [String] {
        var names: [String] = []
        for slice in slices {
            let name = architectureName(for: slice.cpuType)
            if !names.contains(name) {
                names.append(name)
            }
        }
        return names
    }

    private static func architectureName(for cpuType: UInt32) -> String {
        switch cpuType {
        case cpuTypeArm64: "arm64"
        case cpuTypeArm: "armv7"
        case cpuTypeX86_64: "x86_64"
        case cpuTypeI386: "i386"
        default: String(format: "0x%08x", cpuType)
        }
    }

    private static func readBytes(handle: FileHandle, offset: UInt64, count: Int) throws -> [UInt8] {
        guard count > 0 else { return [] }
        try handle.seek(toOffset: offset)
        let data = try handle.read(upToCount: count) ?? Data()
        guard data.count == count else { throw MachOError.truncated }
        return Array(data)
    }

    private static func readUInt32(_ bytes: [UInt8], at index: Int, swap: Bool) -> UInt32 {
        swap ? readUInt32BE(bytes, at: index) : readUInt32LE(bytes, at: index)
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
        (UInt64(readUInt32BE(bytes, at: index)) << 32) | UInt64(readUInt32BE(bytes, at: index + 4))
    }
}
