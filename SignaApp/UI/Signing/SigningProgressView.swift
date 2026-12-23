import SignaCore
import SwiftUI

/// V2 Signing Progress and Step 4 Verification Failed (B33) with
/// 5-stage `.soft` haptic ticks, 180 ms step pulse, `.success` haptic directly into Install, and `.error` failure haptic.
struct SigningProgressView: View {
    let app: ImportedAppItem
    let onChooseProfile: () -> Void
    let onInstallVerified: (ImportedAppItem) -> Void
    let onBackToApps: () -> Void

    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmCancel = false
    @State private var seenPhaseKeys: Set<String> = []
    @State private var phaseTickCounter = 0
    @State private var pulsingPhase: SigningPhase?
    @State private var firedOutcomeJobIDs: Set<UUID> = []
    @State private var verifiedRevealTick = 0
    @State private var failureRevealTick = 0
    @State private var advancingToInstall = false

    private var job: SigningJobSnapshot? { model.activeSigningJob }

    private var isFailed: Bool {
        guard let job else { return false }
        if job.errorMessage != nil { return true }
        if let report = job.verificationReport, !report.isVerified { return true }
        return false
    }

    private var verifiedCopy: ImportedAppItem? {
        guard let job else { return nil }
        return job.finishedCopy(in: model.apps)
    }

    private var isVerifiedComplete: Bool {
        !isFailed && verifiedCopy != nil
    }

    var body: some View {
        ZStack {
            SignaPaperBackground()
            Group {
                if let job {
                    if isFailed {
                        verificationFailedContent(job: job)
                    } else {
                        workingContent(job: job, completed: isVerifiedComplete)
                    }
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Preparing…")
                            .font(.subheadline)
                            .foregroundStyle(SignaTheme.secondary)
                    }
                }
            }
        }
        .navigationTitle(isFailed ? LocalizedStringKey("Verification failed") : "Signing")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .signaInteractivePop(enabled: isFailed)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if isFailed {
                    SignaToolbarIconButton(
                        glyph: "close",
                        size: 17,
                        accessibilityLabel: "Done",
                        action: onBackToApps
                    )
                }
            }
        }
        .sensoryFeedback(.impact(flexibility: .soft), trigger: phaseTickCounter)
        .sensoryFeedback(.success, trigger: verifiedRevealTick)
        .sensoryFeedback(.error, trigger: failureRevealTick)
        .onChange(of: job?.phase, initial: true) { _, newPhase in
            guard let job, let newPhase, (1...5).contains(newPhase.rawValue) else { return }
            let key = "\(job.jobID.uuidString)::\(newPhase.rawValue)"
            guard seenPhaseKeys.insert(key).inserted else { return }
            phaseTickCounter += 1
            if !reduceMotion {
                withAnimation(SignaTheme.Motion.stepPulse(reduceMotion: false)) {
                    pulsingPhase = newPhase
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(180))
                    if pulsingPhase == newPhase {
                        withAnimation(.easeOut(duration: 0.12)) {
                            pulsingPhase = nil
                        }
                    }
                }
            }
        }
        .onChange(of: isVerifiedComplete, initial: true) { _, complete in
            guard complete,
                  let job,
                  let signedCopy = verifiedCopy,
                  firedOutcomeJobIDs.insert(job.jobID).inserted
            else { return }
            verifiedRevealTick += 1
            Task { @MainActor in
                if !reduceMotion {
                    try? await Task.sleep(for: .milliseconds(120))
                }
                guard !Task.isCancelled, model.activeSigningJob?.jobID == job.jobID else { return }
                advancingToInstall = true
                onInstallVerified(signedCopy)
            }
        }
        .onChange(of: isFailed, initial: true) { _, failed in
            guard failed, let job, firedOutcomeJobIDs.insert(job.jobID).inserted else { return }
            failureRevealTick += 1
        }
        .confirmationDialog("Cancel signing?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Cancel Signing", role: .destructive) {
                Task {
                    await model.cancelActiveJob()
                    onBackToApps()
                }
            }
            Button("Keep Signing", role: .cancel) {}
        } message: {
            Text("Your original app will stay untouched in Library.")
        }
        .onDisappear {
            if !advancingToInstall && !model.isSigningInProgress {
                model.dismissActiveSigningJob()
            }
        }
    }

    private func workingContent(job: SigningJobSnapshot, completed: Bool) -> some View {
        let summary = VerificationSummary(report: job.verificationReport)
        let displayProgress = completed ? 1.0 : job.progressValue
        return VStack(spacing: 26) {
            Spacer(minLength: 10)

            ZStack {
                Circle()
                    .stroke(SignaTheme.tint, lineWidth: 14)
                Circle()
                    .trim(from: 0, to: max(0.05, displayProgress))
                    .stroke(
                        SignaTheme.ink,
                        style: StrokeStyle(lineWidth: 14, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: displayProgress)

                VStack(spacing: 6) {
                    if !completed && job.phase == .verify {
                        Text("\(summary.passedRows) / 4")
                            .font(.system(size: 40, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(SignaTheme.primary)
                        Text("checks")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(SignaTheme.secondary)
                    } else {
                        Text(displayProgress, format: .percent.precision(.fractionLength(0)))
                            .font(.system(size: 44, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(SignaTheme.primary)
                        Text(completed ? SigningPhase.package.v2Label : job.phase.v2Label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(SignaTheme.ink)
                    }
                }
            }
            .frame(width: 224, height: 224)

            fivePhaseRail(activePhase: job.phase, completed: completed)

            VStack(spacing: 4) {
                Text(job.appName)
                    .font(.headline)
                    .foregroundStyle(SignaTheme.primary)
                LTRIsolated(job.bundleIdentifier, monospaced: true, singleLine: true, truncation: .middle)
                    .font(.caption)
                    .foregroundStyle(SignaTheme.secondary)
            }

            Spacer(minLength: 10)

            if !completed && job.canCancel {
                Button("Cancel") { confirmCancel = true }
                    .buttonStyle(SignaTintedPillButtonStyle(
                        foreground: SignaTheme.block,
                        background: SignaTheme.blockBg
                    ))
            }
        }
        .padding(.horizontal, SignaTheme.outerPadding)
        .padding(.bottom, 28)
    }

    private func fivePhaseRail(activePhase: SigningPhase, completed: Bool) -> some View {
        let phases: [SigningPhase] = [.unpack, .prepare, .sign, .verify, .package]
        return HStack(spacing: 0) {
            ForEach(phases, id: \.self) { phase in
                let isDone = completed || phase.rawValue < activePhase.rawValue
                let isCurrent = !completed && phase == activePhase
                let isPulsing = pulsingPhase == phase
                VStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .fill(isDone ? SignaTheme.pass : (isCurrent ? SignaTheme.ink : SignaTheme.tint))
                            .frame(width: 28, height: 28)
                            .scaleEffect(isPulsing ? 1.12 : 1.0)
                        if isDone {
                            SignaGlyph(name: "check", size: 13)
                                .foregroundStyle(Color.white)
                        } else {
                            Text(verbatim: "\(phase.rawValue)")
                                .font(.caption.bold())
                                .foregroundStyle(isCurrent ? SignaTheme.onInk : SignaTheme.quiet)
                        }
                    }
                    Text(phase.shortLabel)
                        .font(.caption2.weight(isCurrent ? .bold : .medium))
                        .foregroundStyle(isCurrent ? SignaTheme.primary : SignaTheme.quiet)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 4)
    }

    /// B33: Step 4 Verify failure — strictly BEFORE Install!
    private func verificationFailedContent(job: SigningJobSnapshot) -> some View {
        let summary = VerificationSummary(report: job.verificationReport)
        let failedChecks = job.verificationReport?.checks.compactMap { check -> (VerificationCheckKind, String, String)? in
            if case .failed(let reason, let repair) = check.outcome {
                return (check.kind, reason, repair)
            }
            return nil
        } ?? []

        return ScrollView {
            VStack(spacing: 18) {
                Text("Step 4 · Verify")
                    .font(.caption.bold())
                    .foregroundStyle(SignaTheme.caution)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(SignaTheme.cautionBg, in: Capsule())

                Image("v2-repair")
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 168)
                    .accessibilityHidden(true)

                VStack(spacing: 6) {
                    Text(summary.missingProfile ? LocalizedStringKey("Missing provisioning profile") : "Verification failed")
                        .font(.title2.bold())
                        .foregroundStyle(SignaTheme.primary)
                        .multilineTextAlignment(.center)
                    Text("No install request was sent to iOS.")
                        .font(.subheadline)
                        .foregroundStyle(SignaTheme.secondary)
                }

                SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            HStack(spacing: 6) {
                                SignaGlyph(name: "alert", size: 16)
                                Text("Signing stopped")
                                    .font(.subheadline.bold())
                            }
                            Spacer()
                            if summary.missingProfile {
                                LTRIsolated("0xe8008015", monospaced: true, singleLine: true)
                                    .font(.caption.bold())
                            }
                        }
                        .foregroundStyle(SignaTheme.block)
                        .padding(11)
                        .background(SignaTheme.blockBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        if let first = failedChecks.first {
                            Text(first.1)
                                .font(.subheadline)
                                .foregroundStyle(SignaTheme.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("How to fix")
                                .font(.caption.bold())
                                .foregroundStyle(SignaTheme.secondary)
                            Text(first.2)
                                .font(.footnote)
                                .foregroundStyle(SignaTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if let msg = job.errorMessage {
                            Text(msg)
                                .font(.subheadline)
                                .foregroundStyle(SignaTheme.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                VStack(spacing: 10) {
                    Button("Choose Profile", action: onChooseProfile)
                        .buttonStyle(SignaPrimaryCapsuleButtonStyle())

                    Button("Back to Apps", action: onBackToApps)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SignaTheme.secondary)
                        .frame(minHeight: 44)
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, SignaTheme.outerPadding)
            .padding(.vertical, 16)
        }
    }
}

private extension SigningPhase {
    var v2Label: LocalizedStringKey {
        switch self {
        case .download: "Downloading"
        case .unpack: "Unpacking"
        case .prepare: "Preparing"
        case .sign: "Signing"
        case .verify: "Verifying"
        case .package: "Packaging"
        case .install: "Install"
        }
    }

    var shortLabel: LocalizedStringKey {
        switch self {
        case .download: "Download"
        case .unpack: "Unpack"
        case .prepare: "Prepare"
        case .sign: "Sign"
        case .verify: "Verify"
        case .package: "Package"
        case .install: "Install"
        }
    }
}
