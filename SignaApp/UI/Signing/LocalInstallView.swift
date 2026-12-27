import SignaCore
import SwiftUI

/// V2 Single-Mode Local Zero-Upload Install View (B34–B35, S27-SelfUpdate).
/// Never falsely claims "Installed" — transitions to "Sent to iOS" only after `openURL` accepts.
struct LocalInstallView: View {
    let app: ImportedAppItem

    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var preparing = false
    @State private var sentToiOS = false
    @State private var errorMessage: InstallErrorText?

    private enum InstallErrorText {
        case localized(LocalizedStringKey)
        case raw(String)

        var text: Text {
            switch self {
            case .localized(let key): Text(key)
            case .raw(let message): Text(verbatim: message)
            }
        }
    }

    private var isSelfUpdate: Bool {
        SignaAppViewModel.isCurrentAppBundleIdentifier(app.bundleIdentifier)
    }

    private var currentBytesTransferred: Int64 {
        guard sentToiOS,
              let job = model.activeSigningJob,
              job.signedIPAURL == app.ipaURL else {
            return 0
        }
        if app.fileSizeBytes > 0 {
            return min(max(job.bytesTransferred, 0), app.fileSizeBytes)
        }
        return max(job.bytesTransferred, 0)
    }

    private var transferCompleted: Bool {
        sentToiOS
            && model.activeSigningJob?.signedIPAURL == app.ipaURL
            && app.fileSizeBytes > 0
            && currentBytesTransferred >= app.fileSizeBytes
    }

    private var isActivelyTransferringSelfUpdate: Bool {
        isSelfUpdate
            && sentToiOS
            && !transferCompleted
            && currentBytesTransferred > 0
            && model.isServingLocalOTA
    }

    private var progressFraction: Double {
        guard app.fileSizeBytes > 0 else { return 0 }
        return min(max(Double(currentBytesTransferred) / Double(app.fileSizeBytes), 0), 1)
    }

    private var selfUpdateStatusKey: LocalizedStringKey {
        if transferCompleted { return "Delivered" }
        return currentBytesTransferred > 0 ? "Transferring" : "Waiting for iOS"
    }

    var body: some View {
        ZStack {
            SignaPaperBackground()
            ScrollView {
                VStack(spacing: 20) {
                    Image(sentToiOS ? "v2-dispatch" : "v2-transfer")
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 196)
                        .accessibilityHidden(true)

                    VStack(spacing: 6) {
                        Text(headerTitleKey)
                            .font(.title.bold())
                            .foregroundStyle(SignaTheme.primary)
                            .multilineTextAlignment(.center)
                        if !(isSelfUpdate && sentToiOS) {
                            Text(
                                transferCompleted
                                    ? LocalizedStringKey("iOS received the full package. Return to your Home Screen to check the installed app.")
                                    : (sentToiOS
                                        ? LocalizedStringKey("Tap Install in the system prompt, then return to your Home Screen to watch the app install.")
                                        : "Your IPA stays on this iPhone. Only the install manifest uses the Worker.")
                            )
                            .font(.subheadline)
                            .foregroundStyle(SignaTheme.secondary)
                            .multilineTextAlignment(.center)
                        }
                    }

                    if sentToiOS {
                        if isSelfUpdate {
                            selfUpdateBanner
                        } else {
                            standardSentBanner
                        }
                    }

                    SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 14) {
                        VStack(spacing: 12) {
                            HStack(spacing: 12) {
                                AppIconView(app: app, size: 52)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(app.displayName)
                                        .font(.headline)
                                        .foregroundStyle(SignaTheme.primary)
                                        .lineLimit(1)
                                    LTRIsolated(app.bundleIdentifier, monospaced: true, singleLine: true, truncation: .middle)
                                        .font(.caption)
                                        .foregroundStyle(SignaTheme.secondary)
                                    HStack(spacing: 6) {
                                        Text("Local Zero-Upload")
                                            .foregroundStyle(SignaTheme.pass)
                                            .fontWeight(.semibold)
                                        if !(isSelfUpdate && sentToiOS) {
                                            Text(verbatim: "·")
                                            Text(app.fileSizeBytes, format: .byteCount(style: .file))
                                        }
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(SignaTheme.quiet)
                                }
                            }

                            if isSelfUpdate && sentToiOS {
                                Divider()
                                selfUpdateProgressSection
                            }
                        }
                    }

                    if let errorMessage {
                        errorMessage.text
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(SignaTheme.block)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(SignaTheme.blockBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    actionButtons
                }
                .padding(.horizontal, SignaTheme.outerPadding)
                .padding(.vertical, 16)
            }
        }
        .sensoryFeedback(.success, trigger: transferCompleted) { _, new in new }
        .navigationTitle("Install")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .signaInteractivePop()
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                SignaToolbarIconButton(
                    glyph: "back",
                    size: 18,
                    mirrorsInRTL: true,
                    accessibilityLabel: "Back"
                ) {
                    dismiss()
                }
            }
        }
    }

    private var headerTitleKey: LocalizedStringKey {
        if isSelfUpdate && sentToiOS {
            return transferCompleted ? "Transfer complete" : "Updating Signa"
        }
        if transferCompleted {
            return "Package sent to Home Screen"
        }
        return sentToiOS ? "Sent to iOS" : "Ready to install"
    }

    private var standardSentBanner: some View {
        HStack(spacing: 10) {
            SignaGlyph(name: transferCompleted ? "shield" : "info", size: 17)
            Text(
                transferCompleted
                    ? LocalizedStringKey("Transfer complete. Go to your Home Screen to view or open the app.")
                    : "Keep Signa open briefly until iOS starts installing, then check your Home Screen."
            )
            .font(.footnote.weight(.medium))
            .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(transferCompleted ? SignaTheme.pass : SignaTheme.ink)
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            transferCompleted ? SignaTheme.passBg : SignaTheme.tint,
            in: RoundedRectangle(cornerRadius: 15, style: .continuous)
        )
    }

    private var selfUpdateBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            SignaGlyph(name: transferCompleted ? "shield" : "alert", size: 17)
                .padding(.top, 1)
            Text(
                transferCompleted
                    ? LocalizedStringKey("iOS received the update package. **Signa will close automatically** to finish installing the update.")
                    : LocalizedStringKey("Tap Install in the system prompt. **Stay on this screen until the transfer finishes.** Don’t switch apps or force quit Signa.")
            )
            .font(.footnote.weight(.medium))
            .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(transferCompleted ? SignaTheme.pass : SignaTheme.caution)
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            transferCompleted ? SignaTheme.passBg : SignaTheme.cautionBg,
            in: RoundedRectangle(cornerRadius: 15, style: .continuous)
        )
    }

    private var selfUpdateProgressSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(selfUpdateStatusKey)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(transferCompleted ? SignaTheme.pass : SignaTheme.ink)
                    if app.fileSizeBytes > 0 {
                        selfUpdateBytePair
                    }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(selfUpdateStatusKey)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(transferCompleted ? SignaTheme.pass : SignaTheme.ink)
                    Spacer(minLength: 8)
                    if app.fileSizeBytes > 0 {
                        selfUpdateBytePair
                    }
                }
            }

            if app.fileSizeBytes > 0 {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(SignaTheme.tint)
                            .frame(height: 6)
                        Capsule()
                            .fill(transferCompleted ? SignaTheme.pass : SignaTheme.ink)
                            .frame(width: max(0, proxy.size.width * progressFraction), height: 6)
                            .animation(reduceMotion ? nil : .linear(duration: 0.125), value: progressFraction)
                    }
                }
                .frame(height: 6)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(selfUpdateStatusKey)
                .accessibilityValue(Text(verbatim: "\(Int((progressFraction * 100).rounded()))%"))
            } else {
                ProgressView()
                    .tint(SignaTheme.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var selfUpdateBytePair: some View {
        let currentText = formattedDecimalMB(
            currentBytesTransferred,
            clampBelow: transferCompleted ? nil : app.fileSizeBytes
        )
        let totalText = formattedDecimalMB(app.fileSizeBytes)
        return LTRIsolated("\(currentText) / \(totalText)", monospaced: false, singleLine: true)
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(SignaTheme.primary)
    }

    private var actionButtons: some View {
        VStack(spacing: 10) {
            if transferCompleted {
                Button("Done") { dismiss() }
                    .buttonStyle(SignaPrimaryCapsuleButtonStyle())

                Button {
                    launchInstall()
                } label: {
                    if preparing {
                        ProgressView().tint(SignaTheme.ink)
                    } else {
                        Text("Send Again")
                            .font(.headline)
                            .foregroundStyle(SignaTheme.ink)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(SignaTheme.tint, in: Capsule())
                    }
                }
                .buttonStyle(.plain)
                .disabled(preparing)
            } else if isSelfUpdate && sentToiOS {
                Button {
                    launchInstall()
                } label: {
                    if preparing {
                        ProgressView().tint(SignaTheme.ink)
                    } else {
                        Text("Send Again")
                            .font(.headline)
                            .foregroundStyle(SignaTheme.ink)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(SignaTheme.tint, in: Capsule())
                    }
                }
                .buttonStyle(.plain)
                .disabled(preparing || isActivelyTransferringSelfUpdate)
                .opacity(isActivelyTransferringSelfUpdate ? 0.45 : 1.0)
            } else {
                Button {
                    launchInstall()
                } label: {
                    if preparing {
                        ProgressView().tint(SignaTheme.onInk)
                    } else {
                        Text(sentToiOS ? LocalizedStringKey("Send Again") : "Install on this iPhone")
                    }
                }
                .buttonStyle(SignaPrimaryCapsuleButtonStyle())
                .disabled(preparing)
            }

            ShareLink(item: app.ipaURL) {
                Text("Export IPA")
                    .font(.headline)
                    .foregroundStyle(SignaTheme.ink)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(SignaTheme.tint, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isActivelyTransferringSelfUpdate)
            .opacity(isActivelyTransferringSelfUpdate ? 0.45 : 1.0)
        }
    }

    private func formattedDecimalMB(_ bytes: Int64, clampBelow total: Int64? = nil) -> String {
        var tenths = Int((Double(max(0, bytes)) / 100_000.0).rounded())
        if let total, bytes < total {
            let totalTenths = Int((Double(max(0, total)) / 100_000.0).rounded())
            if tenths >= totalTenths && totalTenths > 0 {
                tenths = totalTenths - 1
            }
        }
        return "\(tenths / 10).\(tenths % 10) MB"
    }

    private func launchInstall() {
        guard !preparing else { return }
        preparing = true
        sentToiOS = false
        errorMessage = nil
        Task { @MainActor in
            defer { preparing = false }
            do {
                let itmsURL = try await model.prepareLocalOTAInstall(for: app)
                guard model.lastOTAInstallURL == itmsURL else { return }
                openURL(itmsURL) { accepted in
                    guard model.handleInstallOpenResult(for: itmsURL, accepted: accepted) else { return }
                    if accepted {
                        sentToiOS = true
                    } else {
                        errorMessage = .localized("iOS did not accept the install request.")
                    }
                }
            } catch is CancellationError {
                // The request was stopped or replaced before iOS could be contacted.
                return
            } catch {
                errorMessage = .raw(error.localizedDescription)
            }
        }
    }
}
