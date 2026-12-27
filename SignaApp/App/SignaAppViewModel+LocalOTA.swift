import Foundation
import SignaCore
import SignaInstall
#if canImport(UIKit)
import UIKit
#endif

public enum LocalOTAInstallError: LocalizedError, Equatable {
    case unverifiedPackage
    case signingInProgress

    public var errorDescription: String? {
        switch self {
        case .unverifiedPackage:
            "Only signed apps that passed post-sign verification can be installed."
        case .signingInProgress:
            "Wait for the active signing job to finish before installing another app."
        }
    }
}

extension SignaAppViewModel {
    public var effectiveManifestWorkerURLString: String {
        let trimmed = customManifestWorkerURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? SignaDefaults.manifestWorkerURL : trimmed
    }
    public var manifestWorkerURLString: String {
        get { effectiveManifestWorkerURLString }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            customManifestWorkerURLString = (trimmed == SignaDefaults.manifestWorkerURL) ? "" : trimmed
        }
    }

    // MARK: - Install targeting

    public static func isCurrentAppBundleIdentifier(_ bundleIdentifier: String) -> Bool {
        guard let hostID = Bundle.main.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !hostID.isEmpty else {
            return false
        }
        let candidate = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        return !candidate.isEmpty && candidate.caseInsensitiveCompare(hostID) == .orderedSame
    }

    public func resetManifestWorkerToDefault() {
        customManifestWorkerURLString = ""
    }

    public func testWorkerHealth(urlString: String? = nil) async throws -> WorkerHealthStatus {
        let candidate = (urlString ?? effectiveManifestWorkerURLString).trimmingCharacters(in: .whitespacesAndNewlines)
        let target = candidate.isEmpty ? SignaDefaults.manifestWorkerURL : candidate
        guard let url = URL(string: target) else {
            throw OTAManifestError.invalidWorkerURL
        }
        return try await OTAManifestURLBuilder.checkWorkerHealth(workerBaseURL: url)
    }

    @discardableResult
    public func prepareLocalOTAInstall(
        for app: ImportedAppItem,
        loopbackHost: LoopbackHost = .ipv4
    ) async throws -> URL {
        guard !isSigningInProgress else {
            throw LocalOTAInstallError.signingInProgress
        }
        guard app.isSigned, let report = app.lastVerificationReport, report.isVerified else {
            throw LocalOTAInstallError.unverifiedPackage
        }

        let itmsURL = try await prepareLocalOTAInstall(
            ipaURL: app.ipaURL,
            bundleIdentifier: app.bundleIdentifier,
            version: app.version,
            title: app.displayName,
            loopbackHost: loopbackHost,
            expectedFileSize: app.fileSizeBytes,
            signedAt: app.signedDate,
            iconPNGData: app.iconPNGData
        )
        guard lastOTAInstallURL == itmsURL else { throw CancellationError() }
        if activeSigningJob?.signedIPAURL == app.ipaURL {
            if activeSigningJob?.verificationReport != report { activeSigningJob?.verificationReport = report }
        } else {
            activeSigningJob = SigningJobSnapshot(
                appName: app.displayName,
                bundleIdentifier: app.bundleIdentifier,
                version: app.version,
                fileSizeBytes: app.fileSizeBytes,
                phase: .install,
                fractionCompleted: 1.0,
                canCancel: false,
                verificationReport: report,
                signedIPAURL: app.ipaURL,
                transportUsed: .localZeroUpload,
                sentToiOS: false,
                bytesTransferred: 0,
                errorMessage: nil
            )
        }
        return itmsURL
    }

    /// Resending the same IPA can reuse its signing job. Only the install URL
    /// contains the per-session route UUID. Consume each openURL result once.
    func handleInstallOpenResult(for installURL: URL, accepted: Bool) -> Bool {
        guard isServingLocalOTA, lastOTAInstallURL == installURL,
              activeSigningJob?.phase == .install, activeSigningJob?.sentToiOS == false else { return false }
        if accepted {
            activeSigningJob?.sentToiOS = true
        } else {
            stopLocalServer()
        }
        return true
    }

    // MARK: - Background execution

    func beginOTABackgroundTask(sessionToken: UUID) {
        #if canImport(UIKit)
        endOTABackgroundTask()
        UIApplication.shared.isIdleTimerDisabled = true
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "SignaLocalOTA") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.otaSessionToken == sessionToken else { return }
                self.stopLocalServer()
            }
        }
        #endif
    }

    func endOTABackgroundTask() {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = false
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
        #endif
    }
}
