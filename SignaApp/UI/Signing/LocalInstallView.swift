import SignaCore
import SwiftUI

/// V2 Single-Mode Local Zero-Upload Install View (B34–B35).
/// Never falsely claims "Installed" — transitions to "Sent to iOS" only after `openURL` accepts.
struct LocalInstallView: View {
    let app: ImportedAppItem

    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var preparing = false
    @State private var sentToiOS = false
    @State private var errorMessage: String?

    private var transferCompleted: Bool {
        sentToiOS
            && model.activeSigningJob?.signedIPAURL == app.ipaURL
            && app.fileSizeBytes > 0
            && (model.activeSigningJob?.bytesTransferred ?? 0) >= app.fileSizeBytes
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
                        Text(
                            transferCompleted
                                ? LocalizedStringKey("Package sent to Home Screen")
                                : (sentToiOS ? LocalizedStringKey("Sent to iOS") : "Ready to install")
                        )
                        .font(.title.bold())
                        .foregroundStyle(SignaTheme.primary)
                        .multilineTextAlignment(.center)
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

                    if sentToiOS {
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

                    SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 14) {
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
                                    Text(verbatim: "·")
                                    Text(app.fileSizeBytes, format: .byteCount(style: .file))
                                }
                                .font(.caption2)
                                .foregroundStyle(SignaTheme.quiet)
                            }
                        }
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(SignaTheme.block)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(SignaTheme.blockBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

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
                    }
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

    private func launchInstall() {
        guard !preparing else { return }
        preparing = true
        errorMessage = nil
        Task { @MainActor in
            defer { preparing = false }
            do {
                let itmsURL = try await model.prepareLocalOTAInstall(for: app)
                openURL(itmsURL) { accepted in
                    if accepted {
                        model.markInstallHandedOffToiOS()
                        sentToiOS = true
                    } else {
                        model.stopLocalServer()
                        errorMessage = "iOS did not accept the install request."
                    }
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
