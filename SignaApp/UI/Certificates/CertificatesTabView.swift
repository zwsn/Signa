import SignaCore
import SwiftUI

/// V2 Certificates Tab (B40–B43): Apple-Wallet credential cards + automatic live OCSP refresh.
struct CertificatesTabView: View {
    @Environment(SignaAppViewModel.self) private var model
    @State private var showingImport = false
    @State private var showingConnectOrder = false
    @State private var inspectingIdentity: CertificateIdentity?

    var body: some View {
        NavigationStack {
            ZStack {
                SignaPaperBackground()
                if model.identities.isEmpty {
                    VStack(spacing: 0) {
                        certificatesRootHeader
                            .padding(.horizontal, SignaTheme.outerPadding)
                            .padding(.top, 10)
                            .padding(.bottom, 6)
                        emptyState
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 16) {
                            certificatesRootHeader
                                .padding(.bottom, -2)
                            ForEach(model.identities) { identity in
                                CertificateWalletCard(identity: identity) {
                                    inspectingIdentity = identity
                                }
                            }
                            Button {
                                showingImport = true
                            } label: {
                                HStack(spacing: 8) {
                                    SignaGlyph(name: "plus", size: 17)
                                    Text("Add Certificate")
                                }
                                .font(.headline)
                                .foregroundStyle(SignaTheme.ink)
                                .frame(maxWidth: .infinity, minHeight: 50)
                                .background(SignaTheme.tint, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, SignaTheme.outerPadding)
                        .padding(.top, 10)
                        .padding(.bottom, 100)
                    }
                    .refreshable {
                        for id in model.identities.map(\.id) {
                            await model.refreshOCSPStatus(forIdentityID: id)
                        }
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showingImport) {
                CertificateImportSheet()
            }
            .sheet(
                isPresented: $showingConnectOrder,
                onDismiss: {
                    model.pendingProviderDeepLink = nil
                }
            ) {
                NavigationStack {
                    ConnectOrderView(incoming: model.pendingProviderDeepLink) {
                        model.pendingProviderDeepLink = nil
                        showingConnectOrder = false
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") {
                                model.pendingProviderDeepLink = nil
                                showingConnectOrder = false
                            }
                        }
                    }
                }
            }
            .sheet(item: $inspectingIdentity) { identity in
                CertificateStatusSheet(identityID: identity.id)
            }
            .onChange(of: model.pendingProviderDeepLink, initial: true) { _, newLink in
                if newLink != nil {
                    showingImport = false
                    inspectingIdentity = nil
                    showingConnectOrder = true
                }
            }
            .task {
                let staleThreshold = Date().addingTimeInterval(-600)
                for identity in model.identities {
                    if identity.ocspCheckedAt == nil || (identity.ocspCheckedAt ?? .distantPast) < staleThreshold {
                        await model.refreshOCSPStatus(forIdentityID: identity.id)
                    }
                }
            }
        }
    }

    private var certificatesRootHeader: some View {
        SignaRootTabHeader(title: "Certificates") {
            Button {
                showingImport = true
            } label: {
                SignaRootGlassCircle {
                    SignaGlyph(name: "plus", size: 19)
                        .foregroundStyle(SignaTheme.primary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add Certificate")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 20) {
            Spacer(minLength: 20)
            Image("v2-certificates")
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 220)
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text("No certificates yet")
                    .font(.title2.bold())
                    .foregroundStyle(SignaTheme.primary)
                Text("Import your .p12 and provisioning profiles, or connect a UDIDSign order.")
                    .font(.subheadline)
                    .foregroundStyle(SignaTheme.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
            Button {
                showingImport = true
            } label: {
                Text("Add Certificate")
            }
            .buttonStyle(SignaPrimaryCapsuleButtonStyle())
            .padding(.horizontal, 28)
            Spacer(minLength: 40)
        }
        .padding(.horizontal, SignaTheme.outerPadding)
    }
}
