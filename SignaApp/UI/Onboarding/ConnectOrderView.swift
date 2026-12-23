import SignaCore
import SwiftUI

/// Vendor-neutral preset metadata for external Safari certificate acquisition and order lookup.
private struct CertSyncProviderPreset {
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

/// UI V2.3 Rev 2 Option A「海豹小笺」: entire tinted rounded strip opens external Safari (`openURL`).
private struct SignaSealPurchaseNote: View {
    let host: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Color.clear
        }
        .buttonStyle(SealNoteButtonStyle(host: host))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Open udidsign.com in Safari to buy a certificate")
        .accessibilityAddTraits(.isLink)
    }
}

private struct SealNoteButtonStyle: ButtonStyle {
    let host: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed
        let isRTL = direction == .rightToLeft
        let arrowX: CGFloat = (isPressed && !reduceMotion) ? (isRTL ? -1.5 : 1.5) : 0
        let arrowY: CGFloat = (isPressed && !reduceMotion) ? -1.5 : 0
        let baseFill = scheme == .dark ? SignaTheme.ink.opacity(0.16) : SignaTheme.tint
        let pressedFill = scheme == .dark ? SignaTheme.ink.opacity(0.24) : SignaTheme.ink.opacity(0.14)
        let borderColor = SignaTheme.ink.opacity(scheme == .dark ? 0.28 : 0.16)

        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(isPressed ? pressedFill : baseFill)

            Image("v2-seal-peek")
                .resizable()
                .scaledToFit()
                .frame(width: 66, height: 66)
                .environment(\.layoutDirection, .leftToRight)
                .offset(x: -4, y: 12)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        Text("No order yet?")
                            .foregroundStyle(SignaTheme.secondary)
                        HStack(spacing: 3) {
                            Text("Buy a certificate")
                                .fontWeight(.semibold)
                            SignaGlyph(name: "out", size: 13, mirrorsInRTL: true)
                                .offset(x: arrowX, y: arrowY)
                        }
                        .foregroundStyle(SignaTheme.ink)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("No order yet?")
                            .foregroundStyle(SignaTheme.secondary)
                        HStack(spacing: 3) {
                            Text("Buy a certificate")
                                .fontWeight(.semibold)
                            SignaGlyph(name: "out", size: 13, mirrorsInRTL: true)
                                .offset(x: arrowX, y: arrowY)
                        }
                        .foregroundStyle(SignaTheme.ink)
                    }
                }
                .font(.subheadline)

                HStack(spacing: 5) {
                    SignaGlyph(name: "globe", size: 13)
                        .foregroundStyle(SignaTheme.secondary)
                    LTRIsolated(host, monospaced: false, singleLine: true)
                        .font(.footnote)
                        .foregroundStyle(SignaTheme.secondary)
                    Text(verbatim: "·")
                        .font(.footnote)
                        .foregroundStyle(SignaTheme.quiet)
                    Text("Safari")
                        .font(.footnote)
                        .foregroundStyle(SignaTheme.secondary)
                }
            }
            .padding(.leading, 72)
            .padding(.trailing, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .leading)
        }
        .frame(maxWidth: .infinity, minHeight: 74)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 0.75)
        }
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .animation(
            reduceMotion ? nil : .easeOut(duration: isPressed ? 0.10 : 0.14),
            value: isPressed
        )
    }
}

private struct PasteSyncLinkSheet: View {
    let onParsed: (CertSyncDeepLink) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var rawLink = ""
    @State private var error: LocalizedStringKey?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ZStack {
                SignaPaperBackground()
                VStack(spacing: 18) {
                    SignaRecessedField(
                        label: "Sync link",
                        text: $rawLink,
                        placeholder: "signa://import-provider?...",
                        isFocused: focused,
                        isTechnical: true
                    )
                    .focused($focused)
                    if let error {
                        Text(error)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(SignaTheme.block)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button("Review Provider") {
                        do {
                            let url = try CertSyncProviderClient.parseDeepLink(
                                URL(string: rawLink.trimmingCharacters(in: .whitespacesAndNewlines)) ?? URL(fileURLWithPath: "/")
                            )
                            onParsed(url)
                        } catch {
                            self.error = "Invalid Signa sync link. Expected signa://import-provider with an HTTPS provider."
                        }
                    }
                    .buttonStyle(SignaPrimaryCapsuleButtonStyle())
                    .disabled(rawLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Spacer()
                }
                .padding(SignaTheme.outerPadding)
            }
            .navigationTitle("Paste Sync Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

private struct ImportByOrderView: View {
    let preset: CertSyncProviderPreset
    let onComplete: () -> Void

    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    @State private var orderText = ""
    @State private var pastedInvalidValue: String?
    @State private var busy = false
    @State private var serverError: OrderImportFailure?
    @State private var notFoundOrderNo: String?
    @FocusState private var fieldFocused: Bool

    private enum OrderImportFailure: Equatable {
        case invalid
        case notFound
        case notReady
        case generic
    }

    private var normalizedInput: String {
        CertSyncProviderClient.normalizeOrderNo(orderText)
    }

    private var isArabicLocale: Bool {
        locale.language.languageCode?.identifier.lowercased() == "ar"
    }

    private var heroMaxHeight: CGFloat {
        if dynamicTypeSize.isAccessibilitySize { return 108 }
        return isArabicLocale ? 140 : 148
    }

    private var hasLocalInvalid: Bool {
        if let pastedInvalidValue, normalizedInput == pastedInvalidValue, !normalizedInput.isEmpty {
            return true
        }
        return !normalizedInput.isEmpty && !CertSyncProviderClient.isPotentialOrderNoPrefix(normalizedInput)
    }

    private var isShowingInvalidAlert: Bool {
        hasLocalInvalid || serverError == .invalid
    }

    private var hasRedFieldBorder: Bool {
        isShowingInvalidAlert || serverError == .notFound
    }

    var body: some View {
        ZStack {
            SignaPaperBackground()
            ScrollView {
                VStack(spacing: 13) {
                    Image("v2-credential")
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: heroMaxHeight)
                        .padding(.bottom, 5)
                        .accessibilityHidden(true)

                    if let deadline = model.orderImportRateLimitUntil {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let remaining = max(0, Int(ceil(deadline.timeIntervalSince(context.date))))
                            mainCard(rateLimitSeconds: remaining)
                        }
                    } else {
                        mainCard(rateLimitSeconds: 0)
                    }

                    recoveryLink
                }
                .padding(.horizontal, SignaTheme.outerPadding)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("Import with Order ID")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(busy)
        .interactiveDismissDisabled(busy)
        .signaInteractivePop(enabled: !busy)
        .onChange(of: orderText) { _, newValue in
            let cleaned = String(newValue.unicodeScalars.filter { !$0.properties.isBidiControl }).uppercased()
            if cleaned != newValue {
                orderText = cleaned
                return
            }
            if let pastedInvalidValue, CertSyncProviderClient.normalizeOrderNo(cleaned) != pastedInvalidValue {
                self.pastedInvalidValue = nil
            }
            if serverError == .invalid {
                serverError = nil
            }
            if serverError == .notFound, normalizedInput != notFoundOrderNo {
                serverError = nil
            }
            if serverError == .notReady || serverError == .generic {
                serverError = nil
            }
        }
        .task(id: model.orderImportRateLimitUntil) {
            guard let deadline = model.orderImportRateLimitUntil else { return }
            let delay = deadline.timeIntervalSinceNow
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, model.orderImportRateLimitUntil == deadline else { return }
            model.orderImportRateLimitUntil = nil
            #if canImport(UIKit)
            UIAccessibility.post(
                notification: .announcement,
                argument: String(localized: "You can try importing again now.")
            )
            #endif
        }
    }

    @ViewBuilder
    private func mainCard(rateLimitSeconds: Int) -> some View {
        let isRateLimited = rateLimitSeconds > 0
        let canSubmit = !busy
            && !isRateLimited
            && CertSyncProviderClient.isValidOrderNo(normalizedInput)
            && !isShowingInvalidAlert
            && normalizedInput != notFoundOrderNo

        SignaCard(cornerRadius: 23, padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    SignaGlyph(name: "globe", size: 17)
                        .foregroundStyle(SignaTheme.secondary)
                    Text("Provider")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(SignaTheme.secondary)
                    Spacer(minLength: 8)
                    LTRIsolated(preset.displayHost, monospaced: true, singleLine: true)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SignaTheme.primary)
                }

                Divider()
                    .opacity(scheme == .dark ? 0.35 : 0.65)

                VStack(alignment: .leading, spacing: 8) {
                    SignaRecessedField(
                        label: "Order ID",
                        text: $orderText,
                        placeholder: "P12-XXXXXXXXXX",
                        isFocused: fieldFocused,
                        isTechnical: true,
                        borderColor: hasRedFieldBorder ? SignaTheme.block : nil,
                        autocapitalization: .characters,
                        minHeight: 52
                    ) {
                        fieldTrailingControl
                    }
                    .privacySensitive()
                    .disabled(busy)
                    .focused($fieldFocused)
                    .submitLabel(.go)
                    .onSubmit {
                        if canSubmit { submitOrder() }
                    }

                    if !isShowingInvalidAlert {
                        Text("Enter the full ID starting with P12-. A device UDID alone won’t work.")
                            .font(.footnote)
                            .foregroundStyle(SignaTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                alertBanner(rateLimitSeconds: rateLimitSeconds)

                submitButton(canSubmit: canSubmit)
            }
        }
    }

    @ViewBuilder
    private var fieldTrailingControl: some View {
        if normalizedInput.isEmpty {
            HStack(spacing: 10) {
                Rectangle()
                    .fill(SignaTheme.secondary.opacity(scheme == .dark ? 0.35 : 0.25))
                    .frame(width: 1, height: 22)
                Button {
                    pasteFromClipboard()
                } label: {
                    Text("Paste")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(SignaTheme.ink)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 46, minHeight: 46)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .padding(.vertical, -10)
                .padding(.trailing, -8)
                .accessibilityLabel("Paste")
            }
        } else {
            Button {
                orderText = ""
                pastedInvalidValue = nil
                serverError = nil
            } label: {
                ZStack {
                    Circle()
                        .fill(SignaTheme.secondary.opacity(scheme == .dark ? 0.36 : 0.72))
                        .frame(width: 22, height: 22)
                    SignaGlyph(name: "close", size: 11)
                        .foregroundStyle(scheme == .dark ? SignaTheme.primary : .white)
                }
                .frame(minWidth: 46, minHeight: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .padding(.vertical, -10)
            .padding(.trailing, -10)
            .accessibilityLabel("Clear")
        }
    }

    @ViewBuilder
    private func alertBanner(rateLimitSeconds: Int) -> some View {
        if isShowingInvalidAlert {
            statusBanner(
                glyph: "alert",
                foreground: SignaTheme.block,
                background: SignaTheme.blockBg,
                title: "Enter a P12- Order ID",
                message: Text("A device UDID can’t replace an Order ID. Tap “Forgot Order ID?” below to look it up in Safari.")
            )
        } else if serverError == .notFound {
            statusBanner(
                glyph: "alert",
                foreground: SignaTheme.block,
                background: SignaTheme.blockBg,
                title: "Order not found",
                message: Text("Check the ID or look it up in Safari.")
            )
        } else if serverError == .notReady {
            statusBanner(
                glyph: "clock",
                foreground: SignaTheme.caution,
                background: SignaTheme.cautionBg,
                title: "Order still processing",
                message: Text("Try again once your certificate has been delivered.")
            )
        } else if rateLimitSeconds > 0 {
            statusBanner(
                glyph: "clock",
                foreground: SignaTheme.caution,
                background: SignaTheme.cautionBg,
                title: "Too many attempts",
                message: Text("Try again in \(rateLimitSeconds) seconds.").monospacedDigit()
            )
        } else if serverError == .generic {
            statusBanner(
                glyph: "alert",
                foreground: SignaTheme.block,
                background: SignaTheme.blockBg,
                title: "Import failed",
                message: Text("Check your connection and try again.")
            )
        }
    }

    private func statusBanner(
        glyph: String,
        foreground: Color,
        background: Color,
        title: LocalizedStringKey,
        message: Text
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            SignaGlyph(name: glyph, size: 19)
                .foregroundStyle(foreground)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(foreground)
                message
                    .font(.footnote)
                    .foregroundStyle(foreground.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func submitButton(canSubmit: Bool) -> some View {
        Group {
            if busy {
                HStack(spacing: 10) {
                    OrderImportSpinnerArc(color: SignaTheme.primary)
                    Text("Importing certificate…")
                        .font(.headline)
                        .foregroundStyle(SignaTheme.primary)
                }
                .frame(maxWidth: .infinity, minHeight: 52)
                .padding(.horizontal, 20)
                .background(SignaTheme.tint, in: Capsule())
                .accessibilityElement(children: .combine)
            } else {
                Button {
                    submitOrder()
                } label: {
                    Text("Import Certificate")
                }
                .buttonStyle(SignaPrimaryCapsuleButtonStyle(height: 52))
                .disabled(!canSubmit)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.115), value: busy)
    }

    private var recoveryLink: some View {
        Button {
            openURL(preset.ordersURL)
        } label: {
            VStack(spacing: 4) {
                Text("Forgot Order ID?")
                    .font(.subheadline)
                    .foregroundStyle(SignaTheme.secondary)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        HStack(spacing: 3) {
                            Text("Look up on udidsign.com")
                                .fontWeight(.semibold)
                            SignaGlyph(name: "out", size: 13, mirrorsInRTL: true)
                        }
                        .foregroundStyle(SignaTheme.ink)
                        Text(verbatim: "·")
                            .foregroundStyle(SignaTheme.quiet)
                        Text("Safari")
                            .foregroundStyle(SignaTheme.secondary)
                    }
                    VStack(spacing: 2) {
                        HStack(spacing: 3) {
                            Text("Look up on udidsign.com")
                                .fontWeight(.semibold)
                            SignaGlyph(name: "out", size: 13, mirrorsInRTL: true)
                        }
                        .foregroundStyle(SignaTheme.ink)
                        Text("Safari")
                            .foregroundStyle(SignaTheme.secondary)
                    }
                }
                .font(.subheadline)
                if isArabicLocale {
                    Text("Order lookup page is in English")
                        .font(.caption)
                        .foregroundStyle(SignaTheme.quiet)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .opacity(busy ? 0.55 : 1.0)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isLink)
    }

    private func pasteFromClipboard() {
        #if canImport(UIKit)
        guard let raw = UIPasteboard.general.string else { return }
        let normalized = CertSyncProviderClient.normalizeOrderNo(raw)
        guard !normalized.isEmpty else { return }
        serverError = nil
        orderText = normalized
        pastedInvalidValue = CertSyncProviderClient.isValidOrderNo(normalized) ? nil : normalized
        #endif
    }

    private func submitOrder() {
        let candidate = normalizedInput
        guard !busy, !isRateLimitedNow() else { return }
        guard CertSyncProviderClient.isValidOrderNo(candidate) else {
            pastedInvalidValue = candidate
            triggerErrorHaptic()
            return
        }
        fieldFocused = false
        busy = true
        serverError = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                _ = try await model.importCertificateByOrder(
                    providerOrigin: preset.origin,
                    orderNo: candidate
                )
                triggerSuccessHaptic()
                onComplete()
            } catch let error as CertSyncError {
                triggerErrorHaptic()
                switch error {
                case .invalidOrderNumber:
                    serverError = .invalid
                case .apiError(let statusCode, let detail):
                    if statusCode == 400 || detail.code == "ORDER_INVALID" {
                        serverError = .invalid
                    } else if statusCode == 404 || detail.code == "ORDER_NOT_FOUND" {
                        notFoundOrderNo = candidate
                        serverError = .notFound
                    } else if statusCode == 409 || detail.code == "ORDER_NOT_READY" {
                        serverError = .notReady
                    } else if statusCode == 429 || detail.code == "RATE_LIMITED" {
                        serverError = nil
                    } else {
                        serverError = .generic
                    }
                default:
                    serverError = .generic
                }
            } catch {
                triggerErrorHaptic()
                serverError = .generic
            }
        }
    }

    private func isRateLimitedNow() -> Bool {
        guard let deadline = model.orderImportRateLimitUntil else { return false }
        return deadline > Date()
    }

    private func triggerSuccessHaptic() {
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }

    private func triggerErrorHaptic() {
        #if canImport(UIKit)
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        #endif
    }
}

private struct OrderImportSpinnerArc: View {
    let color: Color
    @State private var spinning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle()
                .stroke(color.opacity(0.24), lineWidth: 2.2)
            Circle()
                .trim(from: 0, to: 0.28)
                .stroke(color, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                .rotationEffect(.degrees(spinning && !reduceMotion ? 360 : -90))
        }
        .frame(width: 18, height: 18)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 1.05).repeatForever(autoreverses: false)) {
                spinning = true
            }
        }
        .onDisappear {
            spinning = false
        }
    }
}
