import SignaCore
import SwiftUI

struct ImportByOrderView: View {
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
