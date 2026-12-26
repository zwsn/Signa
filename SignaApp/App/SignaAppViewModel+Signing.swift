import Foundation
import SignaCore

public struct PendingSigningEngine: SignaSigningEngineProtocol {
    public init() {}

    public func sign(
        _ request: SigningRequest,
        onProgress: @escaping @Sendable (SigningJobSnapshot) -> Void
    ) async throws -> SigningJobSnapshot {
        throw SigningEngineError.engineUnavailable
    }

    public func cancel(jobID: UUID) async {}
}

extension SignaAppViewModel {
    struct SigningWork {
        let task: Task<Void, Never>
        let materialKey: String
        var retireMaterial: (() -> Void)?
    }

    public var isSigningInProgress: Bool {
        signingWork != nil
    }

    public func preflightAdvice(for app: ImportedAppItem, profile: ProvisioningProfile) -> AppexPreflightAdvice {
        let allProfiles = identities.flatMap(\.profiles)
        return SigningPreflightAdvisor.evaluate(
            extensions: app.extensions,
            selectedProfile: profile,
            availableProfiles: allProfiles
        )
    }

    public func startSigning(_ request: SigningRequest) async {
        guard !isSigningInProgress, !Task.isCancelled else { return }
        if loopbackServer != nil { stopLocalServer() }
        lastBannerError = nil
        let jobID = UUID()
        activeSigningJob = SigningJobSnapshot(
            jobID: jobID,
            appName: request.displayName,
            bundleIdentifier: request.bundleIdentifier,
            version: request.version,
            fileSizeBytes: request.app.fileSizeBytes,
            phase: .unpack,
            fractionCompleted: 0.05,
            canCancel: true,
            transportUsed: .localZeroUpload
        )
        let task = Task { await performSigning(request, jobID: jobID) }
        signingWork = SigningWork(task: task, materialKey: request.identity.materialKey)
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func performSigning(_ request: SigningRequest, jobID: UUID) async {
        defer {
            signingWork?.retireMaterial?()
            signingWork = nil
        }
        let accessedDylibs = request.injectedDylibURLs.filter { $0.startAccessingSecurityScopedResource() }
        defer {
            for url in accessedDylibs {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            try Task.checkCancellation()
            var finished = try await signingEngine.sign(request, jobID: jobID) { [weak self] snapshot in
                // The initial state and published result are already delivered by this method.
                guard snapshot.signedIPAURL == nil,
                      snapshot.jobID != jobID || snapshot.phase != .unpack || snapshot.fractionCompleted > 0.05 else { return }
                Task { @MainActor [weak self] in
                    guard let self, let current = self.activeSigningJob,
                          current.jobID == jobID || current.jobID == snapshot.jobID,
                          current.phase.rawValue <= snapshot.phase.rawValue,
                          current.phase != snapshot.phase || current.fractionCompleted <= snapshot.fractionCompleted,
                          self.signingWork?.task.isCancelled == false else { return }
                    self.activeSigningJob = snapshot
                }
            }
            // If publication won the cancellation race, keep the finished artifact indexed.
            if finished.verificationReport?.isVerified == true, let signedURL = finished.signedIPAURL {
                let attrs = try? FileManager.default.attributesOfItem(atPath: signedURL.path)
                let sizeBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? request.app.fileSizeBytes
                // The next OTA may reuse this job. Repacking changes the transfer length.
                finished.fileSizeBytes = sizeBytes
                let signedItem = ImportedAppItem(
                    displayName: request.displayName,
                    bundleIdentifier: request.bundleIdentifier,
                    version: request.version,
                    fileSizeBytes: sizeBytes,
                    ipaURL: signedURL,
                    iconPNGData: request.customIconData ?? request.app.iconPNGData,
                    extensions: request.extensionPolicy == .removeAll ? [] : request.app.extensions,
                    isSigned: true,
                    signedDate: Date(),
                    sourceHostname: request.app.sourceHostname,
                    sourceURL: request.app.sourceURL,
                    sourceVersion: request.app.sourceVersion,
                    lastVerificationReport: finished.verificationReport
                )
                apps.insert(signedItem, at: 0)
                refreshStorageUsage()
            }
            activeSigningJob = finished
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? SigningEngineError) == .cancelled {
                activeSigningJob = nil
                return
            }
            var job = activeSigningJob
            if case SigningEngineError.preSignValidationFailed(let issue) = error {
                job?.phase = issue == .missingIPAFile ? .unpack : .prepare
                job?.preSignIssue = issue
            } else if case SigningEngineError.verificationFailed(let report) = error {
                job?.phase = .verify
                job?.verificationReport = report
            }
            job?.canCancel = false
            job?.errorMessage = error.localizedDescription
            activeSigningJob = job
            lastBannerError = job?.errorMessage
        }
    }

    public func cancelActiveJob() async {
        guard let task = signingWork?.task, let jobID = activeSigningJob?.jobID else { return }
        task.cancel()
        await signingEngine.cancel(jobID: jobID)
        // Keep staged files and security scopes alive until native work has actually stopped.
        await task.value
    }

    public func dismissActiveSigningJob() {
        guard !isSigningInProgress else { return }
        stopLocalServer()
        activeSigningJob = nil
    }
}
