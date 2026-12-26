import SignaCore
import SwiftUI

/// Full-width 54 pt cobalt capsule CTA.
struct SignaPrimaryCapsuleButtonStyle: ButtonStyle {
    var height: CGFloat = SignaTheme.capsuleHeight
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(isEnabled ? SignaTheme.onInk : SignaTheme.quiet)
            .frame(maxWidth: .infinity, minHeight: height)
            .padding(.horizontal, 20)
            .background(
                isEnabled ? SignaTheme.primaryCapsule : SignaTheme.group.opacity(0.85),
                in: Capsule()
            )
            .overlay {
                if !isEnabled {
                    Capsule().strokeBorder(SignaTheme.secondary.opacity(0.25), lineWidth: 1)
                }
            }
            .scaleEffect((configuration.isPressed && !reduceMotion) ? 0.985 : 1.0)
            .opacity(configuration.isPressed ? 0.9 : 1.0)
            .animation(SignaTheme.Motion.cardSpring(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

/// Compact cobalt-on-tint action pill (Sign / Install / Get / Update / Copy) with >=44 pt hit target.
struct SignaTintedPillButtonStyle: ButtonStyle {
    var foreground: Color = SignaTheme.ink
    var background: Color = SignaTheme.tint
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(foreground)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(background, in: Capsule())
            .frame(minWidth: SignaTheme.minimumTarget, minHeight: SignaTheme.minimumTarget)
            .contentShape(Rectangle())
            .scaleEffect((configuration.isPressed && !reduceMotion) ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.85 : 1.0)
    }
}

/// Keep alias for any shared caller.
struct InkPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SignaPrimaryCapsuleButtonStyle().makeBody(configuration: configuration)
    }
}

struct InkRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SignaTintedPillButtonStyle().makeBody(configuration: configuration)
    }
}

/// Native-first toolbar button for dynamic or animated icons (e.g. rotating refresh / progress).
/// On iOS 26+, lets `.toolbar` render a single native Liquid Glass circle/capsule without nesting custom glass.
struct SignaCircularGlassButton<LabelContent: View>: View {
    let action: () -> Void
    let accessibilityLabel: LocalizedStringKey
    @ViewBuilder let label: () -> LabelContent
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if #available(iOS 26, *) {
            Button(action: action) {
                label()
                    .foregroundStyle(SignaTheme.primary)
            }
            .tint(SignaTheme.primary)
            .accessibilityLabel(accessibilityLabel)
        } else {
            Button(action: action) {
                ZStack {
                    legacyCircle
                    label()
                        .foregroundStyle(SignaTheme.primary)
                }
                .frame(width: 40, height: 40)
                .frame(minWidth: SignaTheme.minimumTarget, minHeight: SignaTheme.minimumTarget)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityLabel)
        }
    }

    @ViewBuilder private var legacyCircle: some View {
        if reduceTransparency {
            Circle()
                .fill(SignaTheme.group)
                .overlay(Circle().strokeBorder(SignaTheme.secondary.opacity(0.28), lineWidth: 1))
        } else {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(
                    Circle().strokeBorder(
                        scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06),
                        lineWidth: 0.75
                    )
                )
        }
    }
}

/// Native-first static glyph button for `.toolbar` items (back, plus, close).
/// Uses a bare template `Image` on iOS 26+ so UIKit renders a crisp single circular Liquid Glass button.
struct SignaToolbarIconButton: View {
    let glyph: String
    var size: CGFloat = 19
    var mirrorsInRTL: Bool = false
    let accessibilityLabel: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        if #available(iOS 26, *) {
            Button(action: action) {
                Image("v2-glyph-\(glyph)")
                    .renderingMode(.template)
                    .flipsForRightToLeftLayoutDirection(mirrorsInRTL)
            }
            .tint(SignaTheme.primary)
            .accessibilityLabel(accessibilityLabel)
        } else {
            SignaCircularGlassButton(action: action, accessibilityLabel: accessibilityLabel) {
                SignaGlyph(name: glyph, size: size, mirrorsInRTL: mirrorsInRTL)
            }
        }
    }
}

/// Native-first glyph label for `Menu` controls placed inside `.toolbar`.
/// Returns a bare template `Image` on iOS 26+ so UIKit uses the native circular/capsule Liquid Glass chrome.
struct SignaToolbarMenuIcon: View {
    let glyph: String
    var size: CGFloat = 19
    var mirrorsInRTL: Bool = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if #available(iOS 26, *) {
            Image("v2-glyph-\(glyph)")
                .renderingMode(.template)
                .flipsForRightToLeftLayoutDirection(mirrorsInRTL)
        } else {
            ZStack {
                legacyCircle
                SignaGlyph(name: glyph, size: size, mirrorsInRTL: mirrorsInRTL)
                    .foregroundStyle(SignaTheme.primary)
            }
            .frame(width: 40, height: 40)
            .frame(minWidth: SignaTheme.minimumTarget, minHeight: SignaTheme.minimumTarget)
            .contentShape(Circle())
        }
    }

    @ViewBuilder private var legacyCircle: some View {
        if reduceTransparency {
            Circle()
                .fill(SignaTheme.group)
                .overlay(Circle().strokeBorder(SignaTheme.secondary.opacity(0.28), lineWidth: 1))
        } else {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(
                    Circle().strokeBorder(
                        scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06),
                        lineWidth: 0.75
                    )
                )
        }
    }
}

/// Exact 30 pt trailing source status disk inside an independent 44x44 pt hit target (S13 / S14 / S15).
struct SignaSourceStatusButton: View {
    enum Mode {
        case loading
        case failedAdd
        case failedRefresh
    }

    let mode: Mode
    let accessibilityLabel: LocalizedStringKey
    let action: () -> Void
    @State private var spinning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Group {
                switch mode {
                case .loading:
                    Image("v2-loading")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 30, height: 30)
                        .rotationEffect(.degrees(spinning && !reduceMotion ? 360 : 0))
                        .animation(
                            reduceMotion ? nil : .linear(duration: 0.95).repeatForever(autoreverses: false),
                            value: spinning
                        )
                        .onAppear { spinning = true }
                        .onDisappear { spinning = false }
                case .failedAdd:
                    Image("v2-retry-block")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 30, height: 30)
                case .failedRefresh:
                    Image("v2-retry-stale")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 30, height: 30)
                }
            }
            .frame(width: SignaTheme.minimumTarget, height: SignaTheme.minimumTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isButton)
    }
}

/// Morphing source download action (`Get` / `Update` / live ring + cancel / `Open in Apps`).
struct SignaDownloadRingButton: View {
    let match: SourceLibraryMatch
    let download: SourceDownloadState?
    let onGet: () -> Void
    let onCancel: (String) -> Void
    let onOpenInApps: () -> Void
    @State private var spinning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let download {
            Button {
                onCancel(download.key)
            } label: {
                ZStack {
                    Circle()
                        .stroke(SignaTheme.tint, lineWidth: 3)
                    if let fraction = download.fractionCompleted {
                        Circle()
                            .trim(from: 0, to: max(0.06, min(fraction, 1)))
                            .stroke(SignaTheme.ink, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    } else {
                        Circle()
                            .trim(from: 0, to: 0.28)
                            .stroke(SignaTheme.ink, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(spinning && !reduceMotion ? 360 : -90))
                            .animation(
                                reduceMotion ? nil : .linear(duration: 0.9).repeatForever(autoreverses: false),
                                value: spinning
                            )
                            .onAppear { spinning = true }
                            .onDisappear { spinning = false }
                    }
                    RoundedRectangle(cornerRadius: 2)
                        .fill(SignaTheme.ink)
                        .frame(width: 8.5, height: 8.5)
                }
                .frame(width: 32, height: 32)
                .frame(minWidth: SignaTheme.minimumTarget, minHeight: SignaTheme.minimumTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel")
        } else {
            switch match {
            case .inLibrary:
                Button(action: onOpenInApps) {
                    Text("Open")
                }
                .buttonStyle(SignaTintedPillButtonStyle(foreground: SignaTheme.pass, background: SignaTheme.passBg))
            case .updateAvailable:
                Button(action: onGet) {
                    Text("Update")
                }
                .buttonStyle(SignaTintedPillButtonStyle(foreground: SignaTheme.ink, background: SignaTheme.tint))
            case .notDownloaded:
                Button(action: onGet) {
                    Text("Get")
                }
                .buttonStyle(SignaTintedPillButtonStyle(foreground: SignaTheme.ink, background: SignaTheme.tint))
            }
        }
    }
}
