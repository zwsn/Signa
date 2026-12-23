import SignaCore
import SignaInstall
import SwiftUI

/// V2 Single-Mode Install Service Worker Editor (B51):
/// Built-in default `https://signa-ota.udidsign.com` + optional custom HTTPS override.
/// Zero mode picker, zero Temporary Relay, zero Diagnostics.
struct WorkerSettingsView: View {
    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var draftCustomURL = ""
    @State private var testing = false
    @State private var statusMessage: LocalizedStringKey?
    @State private var statusIsError = false
    @FocusState private var focused: Bool

    private var trimmedDraft: String {
        draftCustomURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var effectiveCandidate: String {
        trimmedDraft.isEmpty ? SignaDefaults.manifestWorkerURL : trimmedDraft
    }

    private var isValidDraft: Bool {
        trimmedDraft.isEmpty || InstallEndpoint.validated(trimmedDraft) != nil
    }

    var body: some View {
        ZStack {
            SignaPaperBackground()
            ScrollView {
                VStack(spacing: 16) {
                    SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 16) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                Image("v2-worker")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 38, height: 38)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Active Worker URL")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(SignaTheme.secondary)
                                    LTRIsolated(effectiveCandidate, monospaced: true, singleLine: true, truncation: .middle)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(SignaTheme.primary)
                                }
                            }
                            Text("Your IPA stays on this iPhone during installation. Only the small manifest XML uses this Worker.")
                                .font(.footnote)
                                .foregroundStyle(SignaTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 16) {
                        VStack(spacing: 12) {
                            SignaRecessedField(
                                label: "Custom Worker URL (optional)",
                                text: $draftCustomURL,
                                placeholder: "https://signa-ota.udidsign.com",
                                isFocused: focused,
                                isTechnical: true,
                                headerTrailing: {
                                    Button {
                                        openURL(SignaDefaults.selfHostWorkerGuideURL)
                                    } label: {
                                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                                            Text("How to self-host?")
                                                .fixedSize(horizontal: false, vertical: true)
                                            SignaGlyph(name: "out", size: 12, mirrorsInRTL: false)
                                        }
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(SignaTheme.ink)
                                        .frame(minWidth: SignaTheme.minimumTarget, minHeight: SignaTheme.minimumTarget, alignment: .trailing)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(.isLink)
                                    .accessibilityHint("Opens in Safari")
                                }
                            )
                            .keyboardType(.URL)
                            .focused($focused)

                            if !isValidDraft {
                                Text("Enter a valid HTTPS origin without query parameters or credentials.")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(SignaTheme.block)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }

                            HStack(spacing: 10) {
                                Button {
                                    testConnection()
                                } label: {
                                    if testing {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Text("Test Connection")
                                    }
                                }
                                .buttonStyle(SignaTintedPillButtonStyle())
                                .disabled(!isValidDraft || testing)

                                Spacer()

                                if !trimmedDraft.isEmpty || !model.customManifestWorkerURLString.isEmpty {
                                    Button("Reset to Default") {
                                        draftCustomURL = ""
                                        statusMessage = nil
                                    }
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(SignaTheme.secondary)
                                }
                            }

                            if let statusMessage {
                                Text(statusMessage)
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(statusIsError ? SignaTheme.block : SignaTheme.pass)
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        statusIsError ? SignaTheme.blockBg : SignaTheme.passBg,
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    )
                            }
                        }
                    }

                    Button("Save") {
                        guard isValidDraft else { return }
                        model.customManifestWorkerURLString = trimmedDraft == SignaDefaults.manifestWorkerURL ? "" : trimmedDraft
                        dismiss()
                    }
                    .buttonStyle(SignaPrimaryCapsuleButtonStyle())
                    .disabled(!isValidDraft)
                }
                .padding(.horizontal, SignaTheme.outerPadding)
                .padding(.vertical, 16)
            }
        }
        .navigationTitle("Install Service")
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
        .onAppear {
            draftCustomURL = model.customManifestWorkerURLString
        }
    }

    private func testConnection() {
        guard isValidDraft, !testing else { return }
        testing = true
        statusMessage = nil
        let target = effectiveCandidate
        Task { @MainActor in
            defer { testing = false }
            do {
                _ = try await model.testWorkerHealth(urlString: target)
                statusIsError = false
                statusMessage = "Worker reachable and healthy."
            } catch {
                statusIsError = true
                statusMessage = "Could not reach Worker. Check the HTTPS URL."
            }
        }
    }
}
