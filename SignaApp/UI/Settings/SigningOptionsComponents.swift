import SignaCore
import SwiftUI

/// Locked UI V2.6 Rev 3 scope banner shared by Settings (cobalt) and Sign App gear sheet (teal).
struct SigningOptionsScopeBanner: View {
    enum Scope {
        case defaultConfiguration
        case thisSigningOnly
    }

    let scope: Scope
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let isDefault = (scope == .defaultConfiguration)
        let titleKey: LocalizedStringKey = isDefault ? "Default Configuration" : "This Signing Only"
        let bodyKey: LocalizedStringKey = isDefault
            ? "These defaults apply to all future signings. If you aren’t sure what an option does, leave it off."
            : "Changes here only apply to this signing and won’t alter your defaults in Settings."
        let imageName = isDefault ? "v2-signing-options" : "v2-signing-once"

        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 9) {
                    Image(imageName)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 44, height: 44)
                        .accessibilityHidden(true)
                    copy(titleKey: titleKey, bodyKey: bodyKey, isDefault: isDefault)
                }
            } else {
                HStack(alignment: .top, spacing: 11) {
                    Image(imageName)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 44, height: 44)
                        .accessibilityHidden(true)
                    copy(titleKey: titleKey, bodyKey: bodyKey, isDefault: isDefault)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(backgroundView(isDefault: isDefault))
        .clipShape(RoundedRectangle(cornerRadius: SignaTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: SignaTheme.cardRadius, style: .continuous)
                .strokeBorder(borderColor(isDefault: isDefault), lineWidth: contrast == .increased ? 1.15 : 0.75)
        }
    }

    private func copy(titleKey: LocalizedStringKey, bodyKey: LocalizedStringKey, isDefault: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(titleKey)
                .font(.system(size: 17.5, weight: .bold))
                .foregroundStyle(titleColor(isDefault: isDefault))
                .fixedSize(horizontal: false, vertical: true)
            Text(bodyKey)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(bodyColor(isDefault: isDefault))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func backgroundView(isDefault: Bool) -> some View {
        if isDefault {
            if scheme == .dark {
                ZStack {
                    LinearGradient(
                        colors: [Color(red: 0x1A / 255, green: 0x31 / 255, blue: 0x5D / 255), Color(red: 0x19 / 255, green: 0x2C / 255, blue: 0x50 / 255)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    RadialGradient(
                        colors: [Color(red: 0x2B / 255, green: 0x4D / 255, blue: 0x8A / 255).opacity(0.85), .clear],
                        center: .topTrailing,
                        startRadius: 12,
                        endRadius: 210
                    )
                }
            } else {
                ZStack {
                    LinearGradient(
                        colors: [Color(red: 0xDD / 255, green: 0xE7 / 255, blue: 1), Color(red: 0xE5 / 255, green: 0xEF / 255, blue: 1)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    RadialGradient(
                        colors: [Color(red: 0xCA / 255, green: 0xDC / 255, blue: 1).opacity(0.95), .clear],
                        center: .topTrailing,
                        startRadius: 12,
                        endRadius: 200
                    )
                }
            }
        } else {
            if scheme == .dark {
                ZStack {
                    LinearGradient(
                        colors: [Color(red: 0x12 / 255, green: 0x3F / 255, blue: 0x45 / 255), Color(red: 0x14 / 255, green: 0x2F / 255, blue: 0x41 / 255)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    RadialGradient(
                        colors: [Color(red: 0x15 / 255, green: 0x55 / 255, blue: 0x5E / 255).opacity(0.88), .clear],
                        center: .topTrailing,
                        startRadius: 10,
                        endRadius: 220
                    )
                }
            } else {
                ZStack {
                    LinearGradient(
                        colors: [Color(red: 0xD1 / 255, green: 0xF6 / 255, blue: 0xF1 / 255), Color(red: 0xE6 / 255, green: 0xF2 / 255, blue: 0xFC / 255)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    RadialGradient(
                        colors: [Color(red: 0xC3 / 255, green: 0xF2 / 255, blue: 0xE7 / 255).opacity(0.95), .clear],
                        center: .topTrailing,
                        startRadius: 10,
                        endRadius: 220
                    )
                }
            }
        }
    }

    private func titleColor(isDefault: Bool) -> Color {
        if isDefault {
            return SignaTheme.ink
        }
        return scheme == .dark
            ? Color(red: 0x89 / 255, green: 0xEF / 255, blue: 0xD3 / 255)
            : Color(red: 0x07 / 255, green: 0x67 / 255, blue: 0x57 / 255)
    }

    private func bodyColor(isDefault: Bool) -> Color {
        if contrast == .increased {
            return SignaTheme.primary
        }
        if isDefault {
            return scheme == .dark
                ? Color(red: 0xD7 / 255, green: 0xE5 / 255, blue: 0xFE / 255)
                : Color(red: 0x31 / 255, green: 0x4D / 255, blue: 0x78 / 255)
        }
        return scheme == .dark
            ? Color(red: 0xCC / 255, green: 0xEC / 255, blue: 0xEC / 255)
            : Color(red: 0x21 / 255, green: 0x50 / 255, blue: 0x64 / 255)
    }

    private func borderColor(isDefault: Bool) -> Color {
        if contrast == .increased {
            return SignaTheme.secondary.opacity(0.6)
        }
        if isDefault {
            return scheme == .dark
                ? Color(red: 0x82 / 255, green: 0xA7 / 255, blue: 1).opacity(0.16)
                : Color(red: 0x73 / 255, green: 0x91 / 255, blue: 0xD9 / 255).opacity(0.22)
        }
        return scheme == .dark
            ? Color(red: 0x89 / 255, green: 0xDE / 255, blue: 0xC8 / 255).opacity(0.20)
            : Color(red: 0x2A / 255, green: 0x8D / 255, blue: 0x8B / 255).opacity(0.22)
    }
}

/// Shared 5 + 1 two-card opaque layout in exact locked UI V2.6 Rev 3 order.
/// When `baseline` is provided (Sign App per-signing sheet), all 6 rows reserve a fixed-height
/// `Modified` pill slot below the switch so toggling never causes vertical displacement.
struct SigningOptionsCard: View {
    @Binding var options: SigningOptions
    var baseline: SigningOptions? = nil
    @Environment(\.colorSchemeContrast) private var contrast

    private static let liquidGlassFooterKey: LocalizedStringKey = "Forces iOS 26 Liquid Glass for apps that haven’t adopted it. Depending on the app’s UI framework, this may have no effect and older apps may show layout issues."

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 0) {
                VStack(spacing: 0) {
                    SigningOptionRow(
                        isOn: $options.enableFileSharing,
                        title: "Enable File Sharing",
                        helper: "Show app documents in Files.",
                        minHeight: 68,
                        baselineValue: baseline?.enableFileSharing
                    )
                    rowDivider
                    SigningOptionRow(
                        isOn: $options.removeURLSchemes,
                        title: "Remove URL Schemes",
                        helper: "Keep links with the original app.",
                        minHeight: 68,
                        baselineValue: baseline?.removeURLSchemes
                    )
                    rowDivider
                    SigningOptionRow(
                        isOn: $options.allowProMotion,
                        title: "Allow 120Hz ProMotion",
                        helper: "Lift the 60Hz limit on devices that support ProMotion.",
                        minHeight: 68,
                        baselineValue: baseline?.allowProMotion
                    )
                    rowDivider
                    SigningOptionRow(
                        isOn: $options.enableGameMode,
                        title: "Enable Game Mode",
                        helper: "Let iOS recognize this app as a game and turn on Game Mode on launch.",
                        minHeight: 68,
                        baselineValue: baseline?.enableGameMode
                    )
                    rowDivider
                    SigningOptionRow(
                        isOn: $options.enableIPadFullscreen,
                        title: "iPad Fullscreen",
                        helper: "Run iPhone apps full screen on iPad without black borders.",
                        minHeight: 68,
                        baselineValue: baseline?.enableIPadFullscreen
                    )
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 0) {
                    SigningOptionRow(
                        isOn: $options.enableLiquidGlass,
                        title: "Force Liquid Glass (iOS 26+)",
                        helper: nil,
                        minHeight: 64,
                        baselineValue: baseline?.enableLiquidGlass,
                        accessibilityHintKey: Self.liquidGlassFooterKey
                    )
                }

                Text(Self.liquidGlassFooterKey)
                    .font(.system(size: 13.2, weight: .regular))
                    .foregroundStyle(contrast == .increased ? SignaTheme.secondary : SignaTheme.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 15)
                    .accessibilityHidden(true)
            }
        }
        .sensoryFeedback(.selection, trigger: options)
    }

    private var rowDivider: some View {
        Divider()
            .padding(.horizontal, 15)
    }
}

private struct SigningOptionRow: View {
    @Binding var isOn: Bool
    let title: LocalizedStringKey
    let helper: LocalizedStringKey?
    var minHeight: CGFloat = 68
    let baselineValue: Bool?
    var accessibilityHintKey: LocalizedStringKey? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isModified: Bool {
        guard let baselineValue else { return false }
        return isOn != baselineValue
    }

    private var switchAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.18)
    }

    private var tagAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.10) : .easeOut(duration: 0.15)
    }

    var body: some View {
        Button {
            withAnimation(switchAnimation) {
                isOn.toggle()
            }
        } label: {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 10) {
                        copyStack
                        HStack(spacing: 10) {
                            switchCapsule
                            if baselineValue != nil {
                                modifiedPill
                            }
                            Spacer(minLength: 0)
                        }
                    }
                } else {
                    HStack(alignment: .center, spacing: 12) {
                        copyStack
                            .frame(maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .trailing, spacing: 4) {
                            switchCapsule
                            if baselineValue != nil {
                                modifiedPill
                            }
                        }
                        .frame(minWidth: baselineValue != nil ? 61 : 51, minHeight: baselineValue != nil ? 56 : 31, alignment: .trailing)
                    }
                }
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityRemoveTraits(.isButton)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(accessibilityValueText)
        .accessibilityHint(accessibilityHintKey.map { Text($0) } ?? Text(verbatim: ""))
    }

    private var copyStack: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundStyle(SignaTheme.primary)
                .fixedSize(horizontal: false, vertical: true)
            if let helper {
                Text(helper)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(SignaTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var modifiedPill: some View {
        Text("Modified")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(SignaTheme.ink)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .frame(minHeight: 18)
            .background(SignaTheme.tint, in: Capsule())
            .overlay {
                if contrast == .increased {
                    Capsule().strokeBorder(SignaTheme.secondary.opacity(0.65), lineWidth: 1)
                }
            }
            .opacity(isModified ? 1 : 0)
            .animation(tagAnimation, value: isModified)
            .accessibilityHidden(true)
    }

    private var switchCapsule: some View {
        let trackColor = isOn ? onTrackColor : offTrackColor
        return Capsule()
            .fill(trackColor)
            .frame(width: 51, height: 31)
            .overlay {
                if contrast == .increased {
                    Capsule().strokeBorder(SignaTheme.secondary.opacity(0.85), lineWidth: 1)
                }
            }
            .overlay(alignment: isOn ? .trailing : .leading) {
                if contrast == .increased {
                    Group {
                        if isOn {
                            RoundedRectangle(cornerRadius: 1)
                                .fill(Color.white)
                                .frame(width: 2, height: 9)
                                .padding(.leading, 9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Circle()
                                .strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5)
                                .frame(width: 8, height: 8)
                                .padding(.trailing, 9)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(Color.white)
                    .frame(width: 27, height: 27)
                    .shadow(color: Color.black.opacity(scheme == .dark ? 0.35 : 0.16), radius: 2, x: 0, y: 1)
                    .padding(2)
            }
            .animation(switchAnimation, value: isOn)
            .accessibilityHidden(true)
    }

    private var offTrackColor: Color {
        if contrast == .increased {
            return scheme == .dark
                ? Color(red: 0x6B / 255, green: 0x7F / 255, blue: 0xA1 / 255)
                : Color(red: 0x74 / 255, green: 0x7E / 255, blue: 0x94 / 255)
        }
        return scheme == .dark
            ? Color(red: 0x48 / 255, green: 0x5A / 255, blue: 0x79 / 255)
            : Color(red: 0xC4 / 255, green: 0xCE / 255, blue: 0xDE / 255)
    }

    private var onTrackColor: Color {
        if contrast == .increased {
            return scheme == .dark
                ? Color(red: 0x11 / 255, green: 0x89 / 255, blue: 0x76 / 255)
                : Color(red: 0x00 / 255, green: 0x67 / 255, blue: 0x53 / 255)
        }
        return scheme == .dark
            ? Color(red: 0x22 / 255, green: 0x97 / 255, blue: 0x83 / 255)
            : Color(red: 0x10 / 255, green: 0x84 / 255, blue: 0x74 / 255)
    }

    private var accessibilityValueText: Text {
        if let baselineValue, isOn != baselineValue {
            return baselineValue
                ? Text("Modified · Default On")
                : Text("Modified · Default Off")
        }
        return isOn ? Text("On") : Text("Off")
    }
}
