import Foundation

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
        guard appBundleURL.isFileURL, (try? BundleEntry.directoryIfPresent(appBundleURL)) == true else {
            return VerificationReport(checks: [
                VerificationCheck(kind: .codeSignature, outcome: .failed(
                    reason: "The signed app bundle is missing or invalid.",
                    repair: "Verify the source IPA is intact and re-import it."
                ))
            ])
        }

        // 1. Parse main Info.plist
        let main = SignedBundleMetadata(in: appBundleURL)
        let mainBundleID = main.identifier

        // 2. Embedded provisioning profile (primary defense against 0xe8008015)
        var parsedProfile: ProvisioningProfile?
        let embeddedOutcome: VerificationCheckOutcome
        if let embeddedURL = BundleEntry.regularFile(named: "embedded.mobileprovision", inside: appBundleURL) {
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
        } else {
            embeddedOutcome = .failed(
                reason: "embedded.mobileprovision is missing from the signed app bundle (triggers iOS 0xe8008015).",
                repair: "Re-sign the app with a valid provisioning profile selected."
            )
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

        // 4. Match signed bundle metadata against the executable's CodeDirectory.
        let team = expectedTeamID.flatMap { $0.isEmpty ? nil : $0 } ?? parsedProfile?.primaryTeamID
        let codeSignatureOutcome = main.signatureOutcome(teamID: team)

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
                    let signedAppID = main.executable.flatMap {
                        MachOSignatureInspector.embeddedEntitlementsPlist(at: $0)?["application-identifier"] as? String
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
                    guard let extProfileURL = BundleEntry.regularFile(named: "embedded.mobileprovision", inside: extURL),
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
                    if let team, !extProfile.teamIdentifiers.contains(team) {
                        broken = "Extension '\(ext.displayName)' Team ID does not match main app Team ID."
                        break
                    }
                    if signingCertSHA1 != nil || signingCertSHA256 != nil,
                       !extProfile.matchesCertificate(sha1: signingCertSHA1, sha256: signingCertSHA256) {
                        broken = "Extension '\(ext.displayName)' profile does not include the signing certificate."
                        break
                    }
                    if extProfile.isExpired(asOf: now) {
                        broken = "Extension '\(ext.displayName)' has an expired provisioning profile."
                        break
                    }
                    // A paired Watch has a different device identifier from the phone.
                    if ext.kind != .watchApp, let deviceUDID,
                       !deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       !extProfile.authorizes(deviceUDID: deviceUDID) {
                        broken = "Extension '\(ext.displayName)' profile does not authorize this device."
                        break
                    }
                    let metadata = SignedBundleMetadata(in: extURL)
                    guard metadata.identifier == ext.bundleIdentifier,
                          case .passed = metadata.signatureOutcome(teamID: team) else {
                        broken = "Extension '\(ext.displayName)' is missing a matching executable signature or bundle seal."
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

/// A single interpretation of the app and retained extension signature inputs.
private struct SignedBundleMetadata {
    let identifier: String?
    let executable: URL?
    private let info: Data?
    private let bundle: URL

    init(in bundle: URL) {
        self.bundle = bundle
        let data = BundleEntry.regularFile(named: "Info.plist", inside: bundle)
            .flatMap { try? Data(contentsOf: $0) }
        info = data
        let values = data.flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
        }
        identifier = values?["CFBundleIdentifier"] as? String
        executable = (values?["CFBundleExecutable"] as? String)
            .flatMap { BundleEntry.regularFile(named: $0, inside: bundle) }
    }

    func signatureOutcome(teamID: String?) -> VerificationCheckOutcome {
        guard let resources = BundleEntry.codeResources(in: bundle) else {
            return .failed(
                reason: "_CodeSignature/CodeResources is missing.",
                repair: "Re-run signing so the bundle seal is generated."
            )
        }
        guard let executable, let info, let identifier, !identifier.isEmpty else {
            return .failed(
                reason: "The signed app is missing valid bundle metadata or its main executable.",
                repair: "Verify the source IPA is intact and re-import it."
            )
        }
        guard MachOSignatureInspector.matchesBundleMetadata(
            at: executable, identifier: identifier, teamID: teamID, info: info, resourcesURL: resources
        ) else {
            return .failed(
                reason: "The executable signature is missing, malformed or does not match the bundle metadata.",
                repair: "Re-sign the app to regenerate the signature and bundle seal."
            )
        }
        return .passed(detail: "CodeResources & LC_CODE_SIGNATURE present")
    }
}
