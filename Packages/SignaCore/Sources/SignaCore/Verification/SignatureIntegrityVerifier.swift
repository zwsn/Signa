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
    private static let fatCigam: UInt32 = 0xBEBAFECA
    private static let fatMagic64: UInt32 = 0xCAFEBABF
    private static let fatCigam64: UInt32 = 0xBFBAFECA
    private static let lcCodeSignature: UInt32 = 0x0000001D

    /// Verifies that a Mach-O executable (or every slice of a FAT binary) carries a non-empty `LC_CODE_SIGNATURE` load command.
    public static func hasCodeSignatureLoadCommand(at binaryURL: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: binaryURL)
        defer { try? handle.close() }
        return try hasCodeSignatureLoadCommand(in: handle)
    }

    public static func hasCodeSignatureLoadCommand(in data: Data) throws -> Bool {
        guard data.count >= 8 else { throw MachOError.truncated }
        let magic = readUInt32LE(data, at: 0)
        switch magic {
        case mhMagic64:
            return try sliceHasCodeSignature(data: data, offset: 0, swap: false)
        case mhCigam64:
            return try sliceHasCodeSignature(data: data, offset: 0, swap: true)
        default:
            let beMagic = readUInt32BE(data, at: 0)
            if beMagic == fatMagic || beMagic == fatMagic64 {
                let is64 = (beMagic == fatMagic64)
                let archCount = Int(readUInt32BE(data, at: 4))
                guard archCount > 0 else { return false }
                let archSize = is64 ? 32 : 20
                for i in 0..<archCount {
                    let base = 8 + i * archSize
                    guard base + archSize <= data.count else { throw MachOError.truncated }
                    let sliceOffset: Int
                    if is64 {
                        sliceOffset = Int(readUInt64BE(data, at: base + 8))
                    } else {
                        sliceOffset = Int(readUInt32BE(data, at: base + 8))
                    }
                    guard sliceOffset + 32 <= data.count else { throw MachOError.truncated }
                    let sliceMagic = readUInt32LE(data, at: sliceOffset)
                    let swap: Bool
                    if sliceMagic == mhMagic64 {
                        swap = false
                    } else if sliceMagic == mhCigam64 {
                        swap = true
                    } else {
                        throw MachOError.unrecognizedHeader
                    }
                    if !(try sliceHasCodeSignature(data: data, offset: sliceOffset, swap: swap)) {
                        return false
                    }
                }
                return true
            }
            throw MachOError.unrecognizedHeader
        }
    }

    /// Reads the embedded XML entitlements plist from a 64-bit Mach-O or FAT binary's `LC_CODE_SIGNATURE`
    /// SuperBlob (`0xFADE0CC0` -> `CSMAGIC_EMBEDDED_ENTITLEMENTS` `0xFADE7171`), if present.
    public static func embeddedEntitlementsPlist(at binaryURL: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: binaryURL, options: .mappedIfSafe),
              data.count >= 32
        else {
            return nil
        }
        let superBlobMagic: UInt32 = 0xFADE0CC0
        let embeddedEntitlementsMagic: UInt32 = 0xFADE7171

        let sliceOffset: Int
        let swap: Bool
        let leMagic = readUInt32LE(data, at: 0)
        if leMagic == mhMagic64 || leMagic == mhCigam64 {
            sliceOffset = 0
            swap = (leMagic == mhCigam64)
        } else {
            let beMagic = readUInt32BE(data, at: 0)
            guard beMagic == fatMagic || beMagic == fatMagic64 else { return nil }
            let is64 = (beMagic == fatMagic64)
            let archCount = Int(readUInt32BE(data, at: 4))
            guard archCount > 0 else { return nil }
            let base = 8
            let archSize = is64 ? 32 : 20
            guard base + archSize <= data.count else { return nil }
            let offsetVal = is64 ? Int(readUInt64BE(data, at: base + 8)) : Int(readUInt32BE(data, at: base + 8))
            guard offsetVal + 32 <= data.count else { return nil }
            let sliceMagic = readUInt32LE(data, at: offsetVal)
            guard sliceMagic == mhMagic64 || sliceMagic == mhCigam64 else { return nil }
            sliceOffset = offsetVal
            swap = (sliceMagic == mhCigam64)
        }

        let ncmds = Int(readUInt32(data, at: sliceOffset + 16, swap: swap))
        let sizeofcmds = Int(readUInt32(data, at: sliceOffset + 20, swap: swap))
        let cmdsStart = sliceOffset + 32
        guard cmdsStart + sizeofcmds <= data.count else { return nil }

        var cursor = cmdsStart
        var sigOffset: Int?
        var sigSize: Int?
        for _ in 0..<ncmds {
            guard cursor + 8 <= cmdsStart + sizeofcmds else { break }
            let cmd = readUInt32(data, at: cursor, swap: swap)
            let cmdsize = Int(readUInt32(data, at: cursor + 4, swap: swap))
            guard cmdsize >= 8, cursor + cmdsize <= cmdsStart + sizeofcmds else { break }
            if cmd == lcCodeSignature, cmdsize >= 16 {
                sigOffset = sliceOffset + Int(readUInt32(data, at: cursor + 8, swap: swap))
                sigSize = Int(readUInt32(data, at: cursor + 12, swap: swap))
                break
            }
            cursor += cmdsize
        }

        guard let sbOffset = sigOffset, let sbSize = sigSize, sbSize >= 12,
              sbOffset >= 0, sbOffset + sbSize <= data.count,
              readUInt32BE(data, at: sbOffset) == superBlobMagic
        else {
            return nil
        }

        let blobCount = Int(readUInt32BE(data, at: sbOffset + 8))
        guard blobCount > 0, blobCount <= 64, 12 + blobCount * 8 <= sbSize else { return nil }

        for i in 0..<blobCount {
            let idxOffset = sbOffset + 12 + i * 8
            let relBlobOffset = Int(readUInt32BE(data, at: idxOffset + 4))
            let blobStart = sbOffset + relBlobOffset
            guard relBlobOffset >= 0, blobStart + 8 <= sbOffset + sbSize else { continue }
            let blobMagic = readUInt32BE(data, at: blobStart)
            let blobLength = Int(readUInt32BE(data, at: blobStart + 4))
            guard blobMagic == embeddedEntitlementsMagic,
                  blobLength > 8,
                  blobStart + blobLength <= sbOffset + sbSize
            else {
                continue
            }
            let plistData = data.subdata(in: (blobStart + 8)..<(blobStart + blobLength))
            return (try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil)) as? [String: Any]
        }
        return nil
    }

    private static func hasCodeSignatureLoadCommand(in handle: FileHandle) throws -> Bool {
        let data = try handle.readToEnd() ?? Data()
        return try hasCodeSignatureLoadCommand(in: data)
    }

    private static func sliceHasCodeSignature(data: Data, offset: Int, swap: Bool) throws -> Bool {
        // mach_header_64 is 32 bytes.
        guard offset + 32 <= data.count else { throw MachOError.truncated }
        let ncmds = Int(readUInt32(data, at: offset + 16, swap: swap))
        let sizeofcmds = Int(readUInt32(data, at: offset + 20, swap: swap))
        let cmdsStart = offset + 32
        guard cmdsStart + sizeofcmds <= data.count else { throw MachOError.truncated }

        var cursor = cmdsStart
        for _ in 0..<ncmds {
            guard cursor + 8 <= cmdsStart + sizeofcmds else { throw MachOError.truncated }
            let cmd = readUInt32(data, at: cursor, swap: swap)
            let cmdsize = Int(readUInt32(data, at: cursor + 4, swap: swap))
            guard cmdsize >= 8, cursor + cmdsize <= cmdsStart + sizeofcmds else {
                throw MachOError.truncated
            }
            if cmd == lcCodeSignature {
                guard cmdsize >= 16 else { return false }
                let datasize = readUInt32(data, at: cursor + 12, swap: swap)
                return datasize > 0
            }
            cursor += cmdsize
        }
        return false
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

public enum VerificationCheckKind: String, CaseIterable, Sendable, Equatable, Codable {
    case embeddedProfile
    case teamAndCertificate
    case codeSignature
    case profileValidity
    case bundleIdentifierMatch
    case extensionsIntegrity
    case deviceEligibility
}

public enum VerificationCheckOutcome: Sendable, Equatable {
    case passed(detail: String)
    case failed(reason: String, repair: String)
    case unknown(reason: String)
    case notRun
}

public struct VerificationCheck: Identifiable, Sendable, Equatable {
    public var id: VerificationCheckKind { kind }
    public let kind: VerificationCheckKind
    public let outcome: VerificationCheckOutcome

    public init(kind: VerificationCheckKind, outcome: VerificationCheckOutcome) {
        self.kind = kind
        self.outcome = outcome
    }
}

public struct VerificationReport: Sendable, Equatable {
    public let checks: [VerificationCheck]

    public init(checks: [VerificationCheck]) {
        self.checks = checks
    }

    /// Strictly `true` only when every mandatory check passed and device eligibility did not fail.
    public var isVerified: Bool {
        let mandatory: Set<VerificationCheckKind> = [
            .embeddedProfile,
            .teamAndCertificate,
            .codeSignature,
            .profileValidity,
            .bundleIdentifierMatch,
            .extensionsIntegrity,
        ]
        for kind in mandatory {
            guard let check = check(for: kind), case .passed = check.outcome else {
                return false
            }
        }
        if let deviceCheck = check(for: .deviceEligibility), case .failed = deviceCheck.outcome {
            return false
        }
        return true
    }

    public var passedCount: Int {
        checks.filter {
            if case .passed = $0.outcome { return true }
            return false
        }.count
    }

    public func check(for kind: VerificationCheckKind) -> VerificationCheck? {
        checks.first { $0.kind == kind }
    }
}

/// Post-sign, pre-install integrity verifier catching silent failures (e.g., missing `embedded.mobileprovision` / `0xe8008015`) before invoking iOS install.
public enum SignatureIntegrityVerifier {
    public static func verify(
        appBundleURL: URL,
        signingCertSHA1: String?,
        signingCertSHA256: String?,
        expectedTeamID: String?,
        ocspStatus: OCSPStatus? = nil,
        deviceUDID: String? = nil,
        now: Date = Date()
    ) -> VerificationReport {
        let fm = FileManager.default

        // 1. Parse main Info.plist
        let infoURL = appBundleURL.appendingPathComponent("Info.plist")
        let mainInfo = (try? Data(contentsOf: infoURL))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil) as? [String: Any] }
        let mainBundleID = mainInfo?["CFBundleIdentifier"] as? String
        let mainExecutableName = mainInfo?["CFBundleExecutable"] as? String

        // 2. Embedded provisioning profile (primary defense against 0xe8008015)
        let embeddedURL = appBundleURL.appendingPathComponent("embedded.mobileprovision")
        var parsedProfile: ProvisioningProfile?
        let embeddedOutcome: VerificationCheckOutcome
        if !fm.fileExists(atPath: embeddedURL.path) {
            embeddedOutcome = .failed(
                reason: "embedded.mobileprovision is missing from the signed app bundle (triggers iOS 0xe8008015).",
                repair: "Re-sign the app with a valid provisioning profile selected."
            )
        } else {
            do {
                let profile = try MobileProvisionParser.parse(fileAt: embeddedURL)
                parsedProfile = profile
                embeddedOutcome = .passed(detail: "\(profile.name) (\(profile.bundleIdentifierPattern))")
            } catch {
                embeddedOutcome = .failed(
                    reason: "embedded.mobileprovision could not be parsed: \(error.localizedDescription)",
                    repair: "Re-import a valid .mobileprovision file and sign again."
                )
            }
        }

        // 3. Team ID & Certificate match
        let teamCertOutcome: VerificationCheckOutcome
        if let profile = parsedProfile {
            let teamMatches: Bool
            if let expectedTeamID, !expectedTeamID.isEmpty {
                teamMatches = profile.teamIdentifiers.contains(expectedTeamID)
            } else {
                teamMatches = !profile.teamIdentifiers.isEmpty
            }

            let certMatches: Bool
            if signingCertSHA1 != nil || signingCertSHA256 != nil {
                certMatches = profile.matchesCertificate(sha1: signingCertSHA1, sha256: signingCertSHA256)
            } else {
                certMatches = true
            }

            if !teamMatches {
                teamCertOutcome = .failed(
                    reason: "Certificate Team ID (\(expectedTeamID ?? "unknown")) does not match embedded profile Team ID (\(profile.primaryTeamID ?? "none")).",
                    repair: "Select a provisioning profile issued for the same Team ID as your certificate."
                )
            } else if !certMatches {
                teamCertOutcome = .failed(
                    reason: "Signing certificate is not listed in the embedded profile's DeveloperCertificates.",
                    repair: "Import the matching .p12 and .mobileprovision pair and re-sign."
                )
            } else {
                teamCertOutcome = .passed(detail: "Team \(profile.primaryTeamID ?? "-")")
            }
        } else {
            teamCertOutcome = .notRun
        }

        // 4. Code signature structure (`_CodeSignature/CodeResources` + `LC_CODE_SIGNATURE`)
        let codeSignatureOutcome: VerificationCheckOutcome
        let codeResourcesURL = appBundleURL
            .appendingPathComponent("_CodeSignature", isDirectory: true)
            .appendingPathComponent("CodeResources")
        if !fm.fileExists(atPath: codeResourcesURL.path) {
            codeSignatureOutcome = .failed(
                reason: "_CodeSignature/CodeResources is missing.",
                repair: "Re-run signing so the bundle seal is generated."
            )
        } else if let execName = mainExecutableName, !execName.isEmpty {
            let execURL = appBundleURL.appendingPathComponent(execName)
            if !fm.fileExists(atPath: execURL.path) {
                codeSignatureOutcome = .failed(
                    reason: "Main executable '\(execName)' declared in Info.plist was not found.",
                    repair: "Verify the source IPA is intact and re-import it."
                )
            } else {
                do {
                    let hasLC = try MachOSignatureInspector.hasCodeSignatureLoadCommand(at: execURL)
                    codeSignatureOutcome = hasLC
                        ? .passed(detail: "CodeResources & LC_CODE_SIGNATURE present")
                        : .failed(
                            reason: "Executable '\(execName)' is missing a valid LC_CODE_SIGNATURE load command.",
                            repair: "Re-sign the app to embed a Mach-O code signature."
                        )
                } catch {
                    codeSignatureOutcome = .failed(
                        reason: "Unable to inspect Mach-O signature: \(error.localizedDescription)",
                        repair: "Ensure the app binary is valid 64-bit Mach-O and re-sign."
                    )
                }
            }
        } else {
            codeSignatureOutcome = .failed(
                reason: "Info.plist is missing CFBundleExecutable.",
                repair: "Verify the source IPA bundle structure."
            )
        }

        // 5. Profile validity (expiration + OCSP revocation status)
        let validityOutcome: VerificationCheckOutcome
        if let profile = parsedProfile {
            if profile.isExpired(asOf: now) {
                validityOutcome = .failed(
                    reason: "Provisioning profile expired on \(ISO8601DateFormatter().string(from: profile.expirationDate)).",
                    repair: "Import a renewed provisioning profile and re-sign."
                )
            } else if case .revoked = ocspStatus {
                validityOutcome = .failed(
                    reason: "Signing certificate is revoked according to OCSP.",
                    repair: "Switch to an active certificate and re-sign."
                )
            } else if case .expired = ocspStatus {
                validityOutcome = .failed(
                    reason: "Signing certificate has expired.",
                    repair: "Import a valid certificate and re-sign."
                )
            } else {
                validityOutcome = .passed(detail: "Valid until \(ISO8601DateFormatter().string(from: profile.expirationDate))")
            }
        } else {
            validityOutcome = .notRun
        }

        // 6. Bundle ID / entitlements consistency (dual-mode per real iOS 17-27 installd rules)
        let bundleIDOutcome: VerificationCheckOutcome
        if let profile = parsedProfile {
            if let bundleID = mainBundleID, !bundleID.isEmpty {
                if profile.isWildcard {
                    if profile.matches(bundleIdentifier: bundleID) {
                        bundleIDOutcome = .passed(detail: bundleID)
                    } else {
                        bundleIDOutcome = .failed(
                            reason: "Bundle ID '\(bundleID)' does not match Wildcard profile pattern '\(profile.bundleIdentifierPattern)'.",
                            repair: "Change the Bundle ID prefix to match the Wildcard profile (for example, com.* requires a com. prefix)."
                        )
                    }
                } else {
                    // Explicit Full-Entitlement profiles intentionally allow any Info.plist CFBundleIdentifier
                    // (enabling cloning & multi-install) as long as the Mach-O CodeSignature entitlements
                    // keep the profile's own explicit application-identifier.
                    var signedAppID: String?
                    if let execName = mainExecutableName, !execName.isEmpty {
                        let execURL = appBundleURL.appendingPathComponent(execName)
                        if let ent = MachOSignatureInspector.embeddedEntitlementsPlist(at: execURL) {
                            signedAppID = ent["application-identifier"] as? String
                        }
                    }
                    if let signedAppID, !signedAppID.isEmpty, signedAppID != profile.applicationIdentifier {
                        bundleIDOutcome = .failed(
                            reason: "Signed entitlement application-identifier '\(signedAppID)' does not match explicit profile '\(profile.applicationIdentifier)' (triggers iOS 0xe8008015).",
                            repair: "Re-sign using the profile's native entitlements without overriding application-identifier."
                        )
                    } else {
                        bundleIDOutcome = .passed(detail: bundleID)
                    }
                }
            } else {
                bundleIDOutcome = .failed(
                    reason: "App Info.plist is missing CFBundleIdentifier.",
                    repair: "Set a valid Bundle ID in Sign Options and re-sign."
                )
            }
        } else {
            bundleIDOutcome = .notRun
        }

        // 7. Remaining .appex extensions & Watch/*.app integrity
        let extensionsOutcome: VerificationCheckOutcome
        if let profile = parsedProfile,
           let remainingExtensions = try? AppexInspector.inspectAppBundle(at: appBundleURL) {
            if remainingExtensions.isEmpty {
                extensionsOutcome = .passed(detail: "No embedded extensions")
            } else if let mainID = mainBundleID, !profile.isWildcard {
                extensionsOutcome = .failed(
                    reason: "\(remainingExtensions.count) embedded extension(s) or Watch app(s) remain inside '\(mainID)' while using an explicit profile.",
                    repair: "Remove the extensions and Watch apps or switch to a matching Wildcard profile and re-sign."
                )
            } else {
                var broken: String?
                for ext in remainingExtensions {
                    let extURL = appBundleURL.appendingPathComponent(ext.relativePath, isDirectory: true)
                    let extProfileURL = extURL.appendingPathComponent("embedded.mobileprovision")
                    guard fm.fileExists(atPath: extProfileURL.path),
                          let extProfile = try? MobileProvisionParser.parse(fileAt: extProfileURL)
                    else {
                        broken = "Extension '\(ext.displayName)' is missing a valid embedded.mobileprovision."
                        break
                    }
                    if !extProfile.matches(bundleIdentifier: ext.bundleIdentifier) {
                        broken = "Extension '\(ext.displayName)' Bundle ID (\(ext.bundleIdentifier)) does not match its profile (\(extProfile.bundleIdentifierPattern))."
                        break
                    }
                    if ext.kind != .watchApp,
                       let mainID = mainBundleID,
                       !mainID.isEmpty,
                       !ext.bundleIdentifier.hasPrefix("\(mainID).") {
                        broken = "Extension '\(ext.displayName)' Bundle ID (\(ext.bundleIdentifier)) must begin with '\(mainID).'."
                        break
                    }
                    if let expectedTeamID, !expectedTeamID.isEmpty, !extProfile.teamIdentifiers.contains(expectedTeamID) {
                        broken = "Extension '\(ext.displayName)' Team ID does not match main app Team ID."
                        break
                    }
                }
                if let broken {
                    extensionsOutcome = .failed(
                        reason: broken,
                        repair: "Remove incompatible extensions or re-sign with a matching Wildcard profile."
                    )
                } else {
                    extensionsOutcome = .passed(detail: "\(remainingExtensions.count) extension(s) verified")
                }
            }
        } else if parsedProfile != nil {
            extensionsOutcome = .failed(
                reason: "Unable to inspect embedded extensions.",
                repair: "Remove incompatible extensions or re-sign with a matching Wildcard profile."
            )
        } else {
            extensionsOutcome = .notRun
        }

        // 8. Device UDID eligibility (optional when UDID not yet configured)
        let deviceOutcome: VerificationCheckOutcome
        if let profile = parsedProfile {
            if profile.provisionsAllDevices {
                deviceOutcome = .passed(detail: "All devices authorized")
            } else if let deviceUDID, !deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if profile.authorizes(deviceUDID: deviceUDID) {
                    deviceOutcome = .passed(detail: "Device UDID authorized")
                } else {
                    deviceOutcome = .failed(
                        reason: "This device's UDID is not listed in the embedded provisioning profile.",
                        repair: "Import a profile that includes this device's UDID and re-sign."
                    )
                }
            } else {
                deviceOutcome = .unknown(reason: "Device UDID not provided; skipped local UDID match.")
            }
        } else {
            deviceOutcome = .notRun
        }

        return VerificationReport(checks: [
            VerificationCheck(kind: .embeddedProfile, outcome: embeddedOutcome),
            VerificationCheck(kind: .teamAndCertificate, outcome: teamCertOutcome),
            VerificationCheck(kind: .codeSignature, outcome: codeSignatureOutcome),
            VerificationCheck(kind: .profileValidity, outcome: validityOutcome),
            VerificationCheck(kind: .bundleIdentifierMatch, outcome: bundleIDOutcome),
            VerificationCheck(kind: .extensionsIntegrity, outcome: extensionsOutcome),
            VerificationCheck(kind: .deviceEligibility, outcome: deviceOutcome),
        ])
    }
}
