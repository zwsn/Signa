import CryptoKit
import Foundation
import SignaCore

extension SignaAppViewModel {
    /// Synthetic V2 fixtures for Xcode Previews and UI development (never shipped as built-in feeds).
    public static var preview: SignaAppViewModel {
        let vm = SignaAppViewModel(
            signingEngine: PreviewSigningEngine(),
            keychainStore: InMemoryKeychainStore(),
            enablePersistence: false
        )
        vm.hasCompletedOnboarding = true
        let dummyURL = URL(fileURLWithPath: "/dev/null")
        let fullProfile = ProvisioningProfile(
            uuid: "preview-full-001",
            name: "North Studio Full",
            appIDName: "North Studio Explicit",
            teamIdentifiers: ["DEMO7K2Q9X"],
            teamName: "North Studio",
            creationDate: Date().addingTimeInterval(-86400 * 30),
            expirationDate: Date().addingTimeInterval(86400 * 180),
            provisionedDevices: ["00000000-A1B2C3D4E5F60708"],
            provisionsAllDevices: false,
            developerCertificates: [Data("preview-cert".utf8)],
            applicationIdentifier: "DEMO7K2Q9X.app.demo.ridge",
            bundleIdentifierPattern: "app.demo.ridge",
            entitlementKeys: [
                "application-identifier",
                "com.apple.security.application-groups",
                "aps-environment",
                "com.apple.developer.kernel.increased-memory-limit",
                "com.apple.developer.ubiquity-kvstore-identifier",
                "keychain-access-groups",
            ],
            rawEntitlementsPlist: Data("<plist/>".utf8)
        )
        let wildcardProfile = ProvisioningProfile(
            uuid: "preview-wild-002",
            name: "North Studio Wildcard",
            appIDName: "North Studio Wildcard",
            teamIdentifiers: ["DEMO7K2Q9X"],
            teamName: "North Studio",
            creationDate: Date().addingTimeInterval(-86400 * 30),
            expirationDate: Date().addingTimeInterval(86400 * 180),
            provisionedDevices: ["00000000-A1B2C3D4E5F60708"],
            provisionsAllDevices: false,
            developerCertificates: [Data("preview-cert".utf8)],
            applicationIdentifier: "DEMO7K2Q9X.*",
            bundleIdentifierPattern: "*",
            entitlementKeys: [
                "application-identifier",
                "keychain-access-groups",
            ],
            rawEntitlementsPlist: Data("<plist/>".utf8)
        )
        let certHash = SHA256.hash(data: Data("preview-cert".utf8))
            .map { String(format: "%02x", $0) }.joined()
        let certSHA1 = Insecure.SHA1.hash(data: Data("preview-cert".utf8))
            .map { String(format: "%02x", $0) }.joined()
        vm.identities = [
            CertificateIdentity(
                commonName: "Apple Distribution: North Studio",
                teamID: "DEMO7K2Q9X",
                sha1Fingerprint: certSHA1,
                sha256Fingerprint: certHash,
                notBefore: Date().addingTimeInterval(-86400 * 30),
                notAfter: Date().addingTimeInterval(86400 * 180),
                ocspResponderURLs: [],
                ocspStatus: .active,
                ocspCheckedAt: Date(),
                profiles: [fullProfile, wildcardProfile],
                defaultProfileUUID: fullProfile.uuid
            ),
        ]
        vm.selectedIdentityID = certHash
        vm.selectedProfileUUID = fullProfile.uuid
        vm.boundOrderUDID = "00000000-A1B2C3D4E5F60708"
        vm.apps = [
            ImportedAppItem(
                displayName: "Ridge",
                bundleIdentifier: "app.demo.ridge",
                version: "2.4.1",
                fileSizeBytes: 24_800_000,
                ipaURL: dummyURL,
                extensions: [
                    AppExtensionInfo(
                        relativePath: "PlugIns/RidgeWidget.appex",
                        displayName: "Ridge Widget",
                        bundleIdentifier: "app.demo.ridge.widget",
                        extensionPointIdentifier: "com.apple.widgetkit-extension",
                        kind: .widget
                    ),
                    AppExtensionInfo(
                        relativePath: "PlugIns/RidgeShare.appex",
                        displayName: "Share to Ridge",
                        bundleIdentifier: "app.demo.ridge.share",
                        extensionPointIdentifier: "com.apple.share-services",
                        kind: .share
                    ),
                ],
                sourceHostname: "ridge.example",
                sourceVersion: "2.4.1"
            ),
            ImportedAppItem(
                displayName: "Folio",
                bundleIdentifier: "app.demo.folio",
                version: "1.8",
                fileSizeBytes: 14_200_000,
                ipaURL: dummyURL
            ),
            ImportedAppItem(
                displayName: "Dusk",
                bundleIdentifier: "app.demo.dusk",
                version: "3.0",
                fileSizeBytes: 19_500_000,
                ipaURL: dummyURL
            ),
        ]
        let northURL = URL(string: "https://ridge.example/apps.json")!
        let orbitURL = URL(string: "https://orbit.example/feed.json")!
        let northFeed = ParsedSourceFeed(
            sourceURL: northURL,
            sourceHostname: "ridge.example",
            name: "North Studio",
            subtitle: "First-party releases",
            iconURL: nil,
            detectedFormat: .altStoreV2,
            compatibility: .full,
            apps: [
                SourceAppEntry(
                    name: "Ridge",
                    bundleIdentifier: "app.demo.ridge",
                    version: "2.5.0",
                    versionDate: "2026-12-20",
                    sizeBytes: 24_000_000,
                    downloadURL: URL(string: "https://cdn.ridge.example/ridge-2.5.0.ipa")!,
                    iconURL: nil,
                    developerName: "North Studio",
                    subtitle: "Field notes & maps",
                    localizedDescription: "Synthetic preview entry.",
                    versionDescription: "Faster sync.",
                    sourceURL: northURL,
                    sourceHostname: "ridge.example",
                    sourceName: "North Studio"
                ),
            ],
            dylibs: [],
            tintColorHex: "#2447C5"
        )
        let orbitFeed = ParsedSourceFeed(
            sourceURL: orbitURL,
            sourceHostname: "orbit.example",
            name: "Orbit Lab",
            subtitle: "Community mirror",
            iconURL: nil,
            detectedFormat: .communityCompat,
            compatibility: .partial(skippedCount: 1, reasons: ["Insecure HTTP item skipped"]),
            apps: [
                SourceAppEntry(
                    name: "Ridge",
                    bundleIdentifier: "app.demo.ridge",
                    version: "2.6.0",
                    versionDate: "2026-12-21",
                    sizeBytes: 25_100_000,
                    downloadURL: URL(string: "https://orbit.example/ridge-2.6.0.ipa")!,
                    iconURL: nil,
                    developerName: "Orbit Lab",
                    subtitle: "Community build",
                    localizedDescription: "Synthetic conflict preview entry.",
                    versionDescription: "Experimental patch.",
                    sourceURL: orbitURL,
                    sourceHostname: "orbit.example",
                    sourceName: "Orbit Lab"
                ),
            ],
            dylibs: []
        )
        vm.sources = [
            SubscribedSource(
                feedURL: northURL,
                hostname: "ridge.example",
                name: "North Studio",
                subtitle: northFeed.subtitle,
                lastRefreshedAt: Date(),
                feed: northFeed
            ),
            SubscribedSource(
                feedURL: orbitURL,
                hostname: "orbit.example",
                name: "Orbit Lab",
                subtitle: orbitFeed.subtitle,
                lastRefreshedAt: Date().addingTimeInterval(-3600),
                feed: orbitFeed
            ),
        ]
        vm.storageBreakdown = StorageUsageBreakdown(
            libraryBytes: 239_100_000,
            signedBytes: 62_200_000,
            tempCacheBytes: 18_700_000
        )
        vm.cacheSizeBytes = 18_700_000
        return vm
    }
}

private struct PreviewSigningEngine: SignaSigningEngineProtocol {
    func sign(
        _ request: SigningRequest,
        onProgress: @escaping @Sendable (SigningJobSnapshot) -> Void
    ) async throws -> SigningJobSnapshot {
        try await sign(request, jobID: UUID(), onProgress: onProgress)
    }

    func sign(
        _ request: SigningRequest,
        jobID: UUID,
        onProgress: @escaping @Sendable (SigningJobSnapshot) -> Void
    ) async throws -> SigningJobSnapshot {
        let report = VerificationReport(checks: [
            VerificationCheck(kind: .embeddedProfile, outcome: .passed(detail: request.profile.name)),
            VerificationCheck(kind: .teamAndCertificate, outcome: .passed(detail: "Team \(request.identity.teamID)")),
            VerificationCheck(kind: .codeSignature, outcome: .passed(detail: "CodeResources & LC_CODE_SIGNATURE present")),
            VerificationCheck(kind: .profileValidity, outcome: .passed(detail: "Active")),
            VerificationCheck(kind: .bundleIdentifierMatch, outcome: .passed(detail: request.bundleIdentifier)),
            VerificationCheck(kind: .extensionsIntegrity, outcome: .passed(detail: "Verified")),
            VerificationCheck(kind: .deviceEligibility, outcome: .passed(detail: "Authorized")),
        ])
        let snap = SigningJobSnapshot(
            jobID: jobID,
            appName: request.displayName,
            bundleIdentifier: request.bundleIdentifier,
            version: request.version,
            fileSizeBytes: request.app.fileSizeBytes,
            phase: .verify,
            fractionCompleted: 1.0,
            canCancel: false,
            verificationReport: report,
            signedIPAURL: request.app.ipaURL,
            transportUsed: .localZeroUpload
        )
        onProgress(snap)
        return snap
    }

    func cancel(jobID: UUID) async {}
}
