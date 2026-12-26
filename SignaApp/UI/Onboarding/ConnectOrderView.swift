import SignaCore
import SwiftUI

/// Vendor-neutral preset metadata for external Safari certificate acquisition and order lookup.
struct CertSyncProviderPreset {
    let origin: URL
    let displayHost: String
    let ordersURL: URL
    let defaultPurchaseURL: URL
    let arabicPurchaseURL: URL

    func purchaseURL(for locale: Locale) -> URL {
        if locale.language.languageCode?.identifier.lowercased() == "ar" {
            return arabicPurchaseURL
        }
        return defaultPurchaseURL
    }

    static let udidSign = CertSyncProviderPreset(
        origin: URL(string: "https://udidsign.com")!,
        displayHost: "udidsign.com",
        ordersURL: URL(string: "https://udidsign.com/orders")!,
        defaultPurchaseURL: URL(string: "https://udidsign.com/p12-certificate#order")!,
        arabicPurchaseURL: URL(string: "https://udidsign.com/ar/p12-certificate")!
    )
}

/// V2.4 Rev 2 F03–F04 Order Connect flow, shared by First-Launch Onboarding, Certificates Add Sheet, and Settings.
/// F03 keeps exactly 3 cards (1. Import with Order ID, 2. Scan QR Code, 3. Paste Sync Link) + Option A「海豹小笺」.
/// Purchase guidance strictly never appears on F04 (Confirm Provider), inside the QR scanner, or on ImportByOrderView.
struct ConnectOrderView: View {
    var incoming: CertSyncDeepLink? = nil
    let onComplete: () -> Void

    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.locale) private var locale
    @State private var offer: CertSyncDeepLink?
    @State private var scanning = false
    @State private var showingLinkSheet = false
    @State private var showingOrderImport = false
    @State private var busy = false
    @State private var failure: LocalizedStringKey?
    @State private var consumed = false

    private static let providerPreset = CertSyncProviderPreset.udidSign

    var body: some View {
        ZStack {
            SignaPaperBackground()
            ScrollView {
                VStack(spacing: 20) {
                    if let link = incoming ?? offer {
                        confirmProviderContent(link)
                    } else {
                        chooseMethodContent
                    }
                    if busy {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Please wait…")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(SignaTheme.secondary)
                        }
                        .padding(.top, 4)
                    }
                    if let failure {
                        HStack(spacing: 8) {
                            SignaGlyph(name: "alert", size: 18)
                            Text(failure)
                                .font(.subheadline.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(SignaTheme.block)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(SignaTheme.blockBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
                .padding(.horizontal, SignaTheme.outerPadding)
                .padding(.vertical, 16)
            }
        }
        .navigationTitle(incoming != nil || offer != nil ? LocalizedStringKey("Review Provider") : "Connect Your Order")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(busy)
        .disabled(busy || model.isSyncingCertificate)
        .fullScreenCover(isPresented: $scanning) {
            ProviderQRScanner(receive: reviewOffer)
        }
        .sheet(isPresented: $showingLinkSheet) {
            PasteSyncLinkSheet { link in
                showingLinkSheet = false
                reviewOffer(link)
            }
            .presentationDetents([.medium])
        }
        .navigationDestination(isPresented: $showingOrderImport) {
            ImportByOrderView(preset: Self.providerPreset, onComplete: onComplete)
        }
        .onChange(of: model.pendingProviderDeepLink, initial: true) {
            guard incoming == nil, offer == nil, !scanning, !busy,
                  let link = model.pendingProviderDeepLink else { return }
            model.pendingProviderDeepLink = nil
            showingOrderImport = false
            showingLinkSheet = false
            reviewOffer(link)
        }
    }

    private var chooseMethodContent: some View {
        VStack(spacing: 18) {
            Image("v2-scan")
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 168)
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("Bind your certificate order")
                    .font(.title2.bold())
                    .foregroundStyle(SignaTheme.primary)
                    .multilineTextAlignment(.center)
                Text("Use an Order ID, QR code, or sync link to import your certificate and profiles.")
                    .font(.subheadline)
                    .foregroundStyle(SignaTheme.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 12) {
                Button {
                    failure = nil
                    showingOrderImport = true
                } label: {
                    methodRow(
                        title: "Import with Order ID",
                        subtitle: "Enter your P12- order number directly",
                        icon: { SignaGlyph(name: "hash", size: 22).foregroundStyle(SignaTheme.ink) }
                    )
                }
                .buttonStyle(.plain)

                Button {
                    failure = nil
                    scanning = true
                } label: {
                    methodRow(
                        title: "Scan QR Code",
                        subtitle: "Use the camera or choose a QR image from Photos",
                        icon: { SignaGlyph(name: "scan", size: 22).foregroundStyle(SignaTheme.ink) }
                    )
                }
                .buttonStyle(.plain)

                Button {
                    failure = nil
                    showingLinkSheet = true
                } label: {
                    methodRow(
                        title: "Paste Sync Link",
                        subtitle: "Paste a one-time signa:// import link",
                        icon: { SignaGlyph(name: "link", size: 22).foregroundStyle(SignaTheme.ink) }
                    )
                }
                .buttonStyle(.plain)
            }

            // UI V2.3 Rev 2 Option A「海豹小笺」— 21 pt gap after Paste Sync Link, external Safari only.
            SignaSealPurchaseNote(host: Self.providerPreset.displayHost) {
                openURL(Self.providerPreset.purchaseURL(for: locale))
            }
            .padding(.top, 3)
        }
    }

    private func methodRow<IconView: View>(
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        @ViewBuilder icon: @escaping () -> IconView
    ) -> some View {
        SignaCard(cornerRadius: 20, padding: 14) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(SignaTheme.tint)
                        .frame(width: 44, height: 44)
                    icon()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(SignaTheme.primary)
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(SignaTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                SignaGlyph(name: "next", size: 16, mirrorsInRTL: true)
                    .foregroundStyle(SignaTheme.quiet)
            }
            .frame(minHeight: SignaTheme.minimumTarget)
        }
    }

    private func confirmProviderContent(_ link: CertSyncDeepLink) -> some View {
        VStack(spacing: 20) {
            Image("v2-connect")
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 176)
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text("Confirm certificate provider")
                    .font(.title2.bold())
                    .foregroundStyle(SignaTheme.primary)
                    .multilineTextAlignment(.center)
                Text("Continue only if you trust this HTTPS provider. Signa will exchange the one-time token and store your certificate in Keychain.")
                    .font(.subheadline)
                    .foregroundStyle(SignaTheme.secondary)
                    .multilineTextAlignment(.center)
            }

            SignaCard(cornerRadius: 20, padding: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Provider")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SignaTheme.secondary)
                    LTRIsolated(link.providerOrigin.host ?? link.providerOrigin.absoluteString, monospaced: true)
                        .font(.headline)
                        .foregroundStyle(SignaTheme.primary)
                    LTRIsolated(link.providerOrigin.absoluteString, monospaced: true)
                        .font(.caption)
                        .foregroundStyle(SignaTheme.quiet)
                }
            }

            if !consumed {
                Button {
                    consumed = true
                    busy = true
                    failure = nil
                    Task { @MainActor in
                        defer { busy = false }
                        do {
                            try await model.exchangeProviderSyncToken(
                                providerOrigin: link.providerOrigin,
                                token: link.token
                            )
                            onComplete()
                        } catch {
                            consumed = false
                            failure = "Sync failed. Check your connection or request a new code or link."
                        }
                    }
                } label: {
                    Text("Confirm and Import")
                }
                .buttonStyle(SignaPrimaryCapsuleButtonStyle())
            }

            Button {
                if incoming != nil {
                    onComplete()
                } else {
                    offer = nil
                    failure = nil
                    consumed = false
                }
            } label: {
                Text(incoming != nil ? LocalizedStringKey("Cancel") : "Choose another method")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(SignaTheme.secondary)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
        }
    }

    private func reviewOffer(_ link: CertSyncDeepLink) {
        failure = nil
        consumed = false
        offer = link
    }
}
