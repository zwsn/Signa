import SignaCore
import SwiftUI

/// UI V2.3 Rev 2 Option A「海豹小笺」: entire tinted rounded strip opens external Safari (`openURL`).
struct SignaSealPurchaseNote: View {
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

struct PasteSyncLinkSheet: View {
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

extension ImportByOrderView {
    func statusBanner(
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
}

struct OrderImportSpinnerArc: View {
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
