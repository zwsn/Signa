import Foundation
import os
import SignaCore

/// Serialized, thread-safe on-device signing engine built on MIT `zsign`, Apache-2.0 OpenSSL 3.6, and fast zlib `minizip`.
public actor SignaSigningEngine: SignaSigningEngineProtocol {
    public typealias ProfileDataLoader = @Sendable (_ identity: CertificateIdentity, _ profile: ProvisioningProfile) throws -> Data

    private let keychainStore: KeychainStoreProtocol
    private let profileDataLoader: ProfileDataLoader
    private let substrateShimProvider: @Sendable () -> URL?
    private let signedOutputDirectory: URL
    private let deviceUDIDProvider: @Sendable () -> String?
    // sign() stays serialized. Cancellation must not queue behind its synchronous native work.
    private nonisolated let runningJob = OSAllocatedUnfairLock<UUID?>(initialState: nil)

    public init(
        keychainStore: KeychainStoreProtocol = KeychainCertificateStore(),
        signedOutputDirectory: URL? = nil,
        deviceUDIDProvider: @escaping @Sendable () -> String? = { nil },
        profileDataLoader: ProfileDataLoader? = nil,
        substrateShimProvider: @escaping @Sendable () -> URL? = { nil }
    ) {
        self.keychainStore = keychainStore
        self.deviceUDIDProvider = deviceUDIDProvider
        self.substrateShimProvider = substrateShimProvider

        if let signedOutputDirectory {
            self.signedOutputDirectory = signedOutputDirectory
        } else {
            let docs = (try? FileManager.default.url(
                for: .documentDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )) ?? FileManager.default.temporaryDirectory
            self.signedOutputDirectory = docs.appendingPathComponent("Signed", isDirectory: true)
        }

        if let profileDataLoader {
            self.profileDataLoader = profileDataLoader
        } else {
            self.profileDataLoader = { identity, profile in
                guard ProvisioningProfile.isSafeStorageUUID(identity.materialKey),
                      ProvisioningProfile.isSafeStorageUUID(profile.uuid) else {
                    throw SigningEngineError.failed("Invalid provisioning profile UUID.")
                }
                let appSupport = try FileManager.default.url(
                    for: .applicationSupportDirectory,
                    in: .userDomainMask,
                    appropriateFor: nil,
                    create: true
                )
                let url = appSupport
                    .appendingPathComponent("Signa/Profiles/\(identity.materialKey)", isDirectory: true)
                    .appendingPathComponent("\(profile.uuid).mobileprovision")
                return try Data(contentsOf: url)
            }
        }
    }

    public nonisolated func cancel(jobID: UUID) async {
        runningJob.withLock { if $0 == jobID { $0 = nil } }
    }

    public func sign(
        _ request: SigningRequest,
        onProgress: @escaping @Sendable (SigningJobSnapshot) -> Void
    ) async throws -> SigningJobSnapshot {
        try await sign(request, jobID: UUID(), onProgress: onProgress)
    }

    public func sign(
        _ request: SigningRequest,
        jobID: UUID,
        onProgress: @escaping @Sendable (SigningJobSnapshot) -> Void
    ) async throws -> SigningJobSnapshot {
        try Task.checkCancellation()
        runningJob.withLock { $0 = jobID }
        defer { runningJob.withLock { $0 = nil } }

        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("SignaWork-\(jobID.uuidString)", isDirectory: true)
        let unpackDir = workDir.appendingPathComponent("unpack", isDirectory: true)
        let secretsDir = workDir.appendingPathComponent("secrets", isDirectory: true)
        defer { try? fm.removeItem(at: workDir) }

        try fm.createDirectory(at: unpackDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: secretsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: signedOutputDirectory, withIntermediateDirectories: true)

        @Sendable func snapshot(
            phase: SigningPhase,
            fraction: Double,
            canCancel: Bool = true,
            report: VerificationReport? = nil,
            signedURL: URL? = nil,
            error: String? = nil
        ) -> SigningJobSnapshot {
            SigningJobSnapshot(
                jobID: jobID,
                appName: request.displayName,
                bundleIdentifier: request.bundleIdentifier,
                version: request.version,
                fileSizeBytes: request.app.fileSizeBytes,
                phase: phase,
                fractionCompleted: fraction,
                canCancel: canCancel,
                verificationReport: report,
                signedIPAURL: signedURL,
                transportUsed: .localZeroUpload,
                sentToiOS: false,
                errorMessage: error
            )
        }

        let currentJob = runningJob
        func ensureNotCancelled() throws {
            if Task.isCancelled || currentJob.withLock({ $0 != jobID }) {
                throw SigningEngineError.cancelled
            }
        }

        // Phase 1: Unpack IPA
        onProgress(snapshot(phase: .unpack, fraction: 0.05))
        try ensureNotCancelled()
        guard fm.fileExists(atPath: request.app.ipaURL.path) else {
            throw SigningEngineError.preSignValidationFailed(.missingIPAFile)
        }
        // Prepare read-only frameworks for zsign's O_RDWR during extraction, not in a separate tree scan.
        try FastIPAArchive.extract(
            zipURL: request.app.ipaURL, to: unpackDir, writableForSigning: true,
            progressInterval: 25, checkCancellation: ensureNotCancelled
        ) { processed, total in
            try ensureNotCancelled()
            guard total > 0 else { return }
            let p = 0.05 + 0.25 * (Double(processed) / Double(total))
            onProgress(snapshot(phase: .unpack, fraction: min(p, 0.30)))
        }

        // Phase 2: Prepare credentials, profile, icon, and locate Payload/*.app
        try ensureNotCancelled()
        onProgress(snapshot(phase: .prepare, fraction: 0.34))

        let payloadDir = unpackDir.appendingPathComponent("Payload", isDirectory: true)
        guard let appBundleURL = try findMainAppBundle(in: payloadDir) else {
            throw SigningEngineError.preSignValidationFailed(.invalidAppBundle)
        }
        try ensureNotCancelled()

        let materialKey = request.identity.materialKey
        guard let p12Data = try keychainStore.loadSecret(account: "\(materialKey).p12") else {
            throw SigningEngineError.failed("Signing certificate private key (.p12) was not found in Keychain.")
        }
        let passwordData = try keychainStore.loadSecret(account: "\(materialKey).password")
        let password = passwordData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let profileData = try profileDataLoader(request.identity, request.profile)
        try ensureNotCancelled()

        let p12URL = secretsDir.appendingPathComponent("cert.p12")
        let provURL = secretsDir.appendingPathComponent("embedded.mobileprovision")
        try p12Data.write(to: p12URL, options: .atomic)
        try profileData.write(to: provURL, options: .atomic)

        var iconURL: URL?
        if let customIcon = request.customIconData {
            let url = secretsDir.appendingPathComponent("icon.png")
            try customIcon.write(to: url, options: .atomic)
            iconURL = url
        }

        // Ensure extension & Watch app handling is deterministic before zsign runs.
        if request.extensionPolicy == .removeAll {
            for folderName in ["PlugIns", "Extensions", "Watch"] {
                try ensureNotCancelled()
                let extDir = appBundleURL.appendingPathComponent(folderName, isDirectory: true)
                if fm.fileExists(atPath: extDir.path) {
                    try fm.removeItem(at: extDir)
                    if fm.fileExists(atPath: extDir.path) {
                        throw SigningEngineError.failed("Unable to remove embedded extensions directory '\(folderName)'.")
                    }
                }
            }
        } else {
            // Embed the matching provisioning profile inside every retained .appex BEFORE zsign signs
            // and generates _CodeSignature/CodeResources so both the extension seal and integrity check pass.
            // The inspector already covers PlugIns, Extensions and Watch. A second
            // Extensions scan would replace the same profile and its directory entry twice.
            for ext in try AppexInspector.inspectAppBundle(at: appBundleURL) {
                try ensureNotCancelled()
                let extURL = appBundleURL.appendingPathComponent(ext.relativePath, isDirectory: true)
                try profileData.write(to: extURL.appendingPathComponent("embedded.mobileprovision"), options: .atomic)
            }
        }

        // Pre-sign IPA validation (FairPlay encryption, arm64, Simulator, bundle integrity, injected dylibs)
        // Runs after extension removal so stripped encrypted .appex bundles do not false-positive.
        try ensureNotCancelled()
        do {
            try PreSignIPAValidator.validate(
                appBundleURL: appBundleURL,
                injectedDylibURLs: request.injectedDylibURLs
            )
        } catch let issue as PreSignValidationIssue {
            throw SigningEngineError.preSignValidationFailed(issue)
        }

        // Apply per-signing / default plist & Mach-O options before zsign computes CodeResources.
        try ensureNotCancelled()
        try SigningOptionsPatcher.apply(request.signingOptions, toAppBundleAt: appBundleURL)

        // A defaulted display name is not a rename. Leave both the base plist
        // and any localized overrides alone unless the user changed the name.
        let proposedName = request.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let originalName = request.app.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let rename = proposedName.isEmpty || proposedName == originalName ? nil : proposedName
        if let rename {
            try LocalizedAppNamePatcher.apply(rename, toAppBundleAt: appBundleURL, checkCancellation: ensureNotCancelled)
        }

        // Resolve Substrate/ElleKit/Substitute dependencies on temporary copies before sealing.
        try ensureNotCancelled()
        let resolvedDylibURLs = try SubstrateDependencyResolver.prepareInjectedDylibs(
            request.injectedDylibURLs,
            forAppBundleAt: appBundleURL,
            workDir: workDir,
            substrateShimProvider: substrateShimProvider,
            checkCancellation: ensureNotCancelled
        )

        // Phase 3: Sign via MIT zsign + OpenSSL 3.6
        try ensureNotCancelled()
        onProgress(snapshot(phase: .sign, fraction: 0.48))

        let invocation = ZSignInvocation(
            appFolderURL: appBundleURL,
            p12URL: p12URL,
            p12Password: password,
            mobileProvisionURL: provURL,
            bundleID: request.bundleIdentifier,
            displayName: rename,
            bundleVersion: request.version,
            iconURL: iconURL,
            dylibURLs: resolvedDylibURLs,
            removeDylibLoadPaths: request.removedDylibLoadPaths,
            weakInject: false,
            removeExtensions: request.extensionPolicy == .removeAll,
            removeWatchApp: request.extensionPolicy == .removeAll,
            forceSign: true
        )
        do {
            try ZSignBridge.signFolder(invocation, checkCancellation: ensureNotCancelled) { fraction in
                // The phase-entry snapshot already reported zero before credential loading.
                guard fraction > 0 else { return }
                onProgress(snapshot(phase: .sign, fraction: 0.48 + 0.25 * fraction))
            }
        } catch SigningEngineError.cancelled {
            throw SigningEngineError.cancelled
        } catch {
            throw SigningEngineError.failed(error.localizedDescription)
        }

        // Phase 4: Mandatory Post-Sign Pre-Install Integrity Verification (anti-0xe8008015)
        try ensureNotCancelled()
        onProgress(snapshot(phase: .verify, fraction: 0.74, canCancel: false))

        let report = SignatureIntegrityVerifier.verify(
            appBundleURL: appBundleURL,
            signingCertSHA1: request.identity.sha1Fingerprint,
            signingCertSHA256: request.identity.sha256Fingerprint,
            expectedTeamID: request.identity.teamID,
            ocspStatus: request.identity.ocspStatus,
            deviceUDID: deviceUDIDProvider()
        )
        try ensureNotCancelled()
        onProgress(snapshot(phase: .verify, fraction: 0.84, canCancel: false, report: report))

        guard report.isVerified else {
            throw SigningEngineError.verificationFailed(report)
        }

        // Phase 5: Fast Repack (Store level 0 for Mode 1 local zero-upload OTA; Deflate level 6 for export)
        onProgress(snapshot(phase: .package, fraction: 0.86, canCancel: false, report: report))
        let compression: FastArchiveCompression = (request.compressionMode == .fastLocalOTA) ? .store : .standard
        let safeBase = sanitizeFilename(request.displayName)
        let outURL = signedOutputDirectory.appendingPathComponent("\(safeBase)-\(jobID.uuidString.prefix(8)).ipa")

        // Both directories belong to this job. Rename instead of cloning the entire
        // verified tree (or copying it on volumes without APFS clone support).
        let archiveStage = workDir.appendingPathComponent("stage", isDirectory: true)
        try fm.createDirectory(at: archiveStage, withIntermediateDirectories: true)
        let stagedPayload = archiveStage.appendingPathComponent("Payload", isDirectory: true)
        try fm.moveItem(at: payloadDir, to: stagedPayload)

        try Self.publishArchive(to: outURL, jobID: jobID) { partialURL in
            try FastIPAArchive.archive(
                directory: archiveStage, to: partialURL, compression: compression,
                progressInterval: 25, checkCancellation: ensureNotCancelled
            ) { processed, total in
                try ensureNotCancelled()
                guard total > 0 else { return }
                let p = 0.86 + 0.14 * (Double(processed) / Double(total))
                onProgress(snapshot(phase: .package, fraction: min(p, 1.0), canCancel: false, report: report))
            }
            try ensureNotCancelled()
        }

        let finalSnap = snapshot(
            phase: .package,
            fraction: 1.0,
            canCancel: false,
            report: report,
            signedURL: outURL
        )
        onProgress(finalSnap)
        return finalSnap
    }

    /// The final filename becomes visible only after ZIP finalization. Keep the
    /// temporary file on the output volume so publishing never copies IPA bytes.
    static func publishArchive(to destination: URL, jobID: UUID, write: (URL) throws -> Void) throws {
        let partial = destination.deletingLastPathComponent().appendingPathComponent(".\(jobID.uuidString).partial")
        do {
            try write(partial)
            try FileManager.default.moveItem(at: partial, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
    }

    private func findMainAppBundle(in payloadURL: URL) throws -> URL? {
        let items = try FileManager.default.contentsOfDirectory(
            at: payloadURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        return items.first { $0.pathExtension.lowercased() == "app" }
    }

    private func sanitizeFilename(_ raw: String) -> String {
        let cleaned = raw.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        let trimmed = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return trimmed.isEmpty ? "SignaApp" : trimmed
    }
}
