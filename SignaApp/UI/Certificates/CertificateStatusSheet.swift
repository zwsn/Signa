import SignaCore
import SwiftUI

/// V2 Certificate Status & Live OCSP Detail Sheet (B41).
struct CertificateStatusSheet: View {
    let identityID: String
    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var refreshing = false
    @State private var confirmDelete = false

    private var identity: CertificateIdentity? {
        model.identities.first { $0.id == identityID }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                SignaPaperBackground()
                if let identity {
                    ScrollView {
                        VStack(spacing: 14) {
                            SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 16) {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("Common Name")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(SignaTheme.quiet)
                                    Text(verbatim: identity.commonName)
                                        .font(.headline.bold())
                                        .foregroundStyle(SignaTheme.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Divider()
                                    HStack {
                                        Text("Team ID")
                                            .font(.subheadline)
                                            .foregroundStyle(SignaTheme.secondary)
                                        Spacer()
                                        LTRIsolated(identity.teamID, monospaced: true, singleLine: true)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(SignaTheme.primary)
                                    }
                                    if let end = identity.notAfter {
                                        HStack {
                                            Text("Expires")
                                                .font(.subheadline)
                                                .foregroundStyle(SignaTheme.secondary)
                                            Spacer()
                                            Text(end, style: .date)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(end <= .now ? SignaTheme.block : SignaTheme.primary)
                                        }
                                    }
                                }
                            }

                            SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 16) {
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        Text("Revocation Status (OCSP)")
                                            .font(.headline)
                                            .foregroundStyle(SignaTheme.primary)
                                        Spacer()
                                        CertificateStatusBadge(identity: identity)
                                    }
                                    Text(statusExplanation(identity))
                                        .font(.footnote)
                                        .foregroundStyle(SignaTheme.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if let checked = identity.ocspCheckedAt {
                                        Text("Checked \(checked.formatted(date: .abbreviated, time: .shortened))")
                                            .font(.caption2)
                                            .foregroundStyle(SignaTheme.quiet)
                                    }
                                    Button {
                                        guard !refreshing else { return }
                                        refreshing = true
                                        Task { @MainActor in
                                            await model.refreshOCSPStatus(forIdentityID: identity.id)
                                            refreshing = false
                                        }
                                    } label: {
                                        if refreshing {
                                            ProgressView().tint(SignaTheme.ink)
                                        } else {
                                            Text("Refresh Status")
                                        }
                                    }
                                    .buttonStyle(SignaTintedPillButtonStyle())
                                    .disabled(refreshing)
                                }
                            }

                            Button(role: .destructive) {
                                confirmDelete = true
                            } label: {
                                Text("Remove Certificate")
                                    .font(.headline)
                                    .foregroundStyle(SignaTheme.block)
                                    .frame(maxWidth: .infinity, minHeight: 48)
                                    .background(SignaTheme.blockBg, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .confirmationDialog("Remove certificate?", isPresented: $confirmDelete, titleVisibility: .visible) {
                                Button("Remove Certificate", role: .destructive) {
                                    model.removeIdentity(id: identityID)
                                    dismiss()
                                }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("This deletes the stored key and profiles from this iPhone.")
                            }
                        }
                        .padding(SignaTheme.outerPadding)
                    }
                }
            }
            .navigationTitle("Certificate Status")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func statusExplanation(_ identity: CertificateIdentity) -> LocalizedStringKey {
        if let end = identity.notAfter, end <= .now {
            return "This certificate has expired and cannot be used for signing."
        }
        switch identity.ocspStatus {
        case .active:
            return "The issuer confirmed this certificate has not been revoked."
        case .revoked:
            return "The issuer revoked this certificate. Signing is blocked."
        case .expired:
            return "This certificate has expired and cannot be used for signing."
        case .offline:
            return "Could not reach the issuer responder while offline."
        case .unknown:
            return "No conclusive issuer response was available."
        }
    }
}
