import SwiftUI

/// Unified custom V2 24 pt template glyph from `Assets.xcassets/V2`.
struct SignaGlyph: View {
    let name: String
    var size: CGFloat = 20
    var mirrorsInRTL: Bool = false
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        Image("v2-glyph-\(name)")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .scaleEffect(x: (mirrorsInRTL && direction == .rightToLeft) ? -1 : 1, y: 1)
    }
}

/// Cool-paper / deep-ink-night V2 backdrop with a restrained atmospheric cobalt top wash.
struct SignaPaperBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            SignaTheme.base.ignoresSafeArea()
            if !reduceTransparency && contrast != .increased {
                RadialGradient(
                    colors: [
                        (scheme == .dark
                            ? Color(red: 0.14, green: 0.27, blue: 0.65).opacity(0.26)
                            : Color(red: 0.56, green: 0.69, blue: 0.98).opacity(0.28)),
                        Color.clear,
                    ],
                    center: .top,
                    startRadius: 20,
                    endRadius: 520
                )
                .ignoresSafeArea()
            }
        }
    }
}

/// Elevated spatial V2 card surface with subtle hairline edge and cool contact shadow.
struct SignaCard<Content: View>: View {
    var cornerRadius: CGFloat = SignaTheme.cardRadius
    var padding: CGFloat = SignaTheme.cardInset
    var backgroundColor: Color = SignaTheme.group
    var strokeColor: Color? = nil
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let edgeColor = strokeColor ?? (
            contrast == .increased
                ? SignaTheme.secondary.opacity(0.55)
                : (scheme == .dark ? Color.white.opacity(0.08) : Color(red: 0.12, green: 0.22, blue: 0.48).opacity(0.07))
        )
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(edgeColor, lineWidth: contrast == .increased ? 1.2 : 0.75)
            }
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .shadow(
                color: scheme == .dark ? .clear : Color(red: 0.08, green: 0.16, blue: 0.42).opacity(0.065),
                radius: 14,
                x: 0,
                y: 6
            )
    }
}

/// V2.1 Expandable multi-line text with accurate truncation detection (collapsed to `collapsedLineLimit` lines).
struct SignaExpandableText: View {
    let text: String
    var collapsedLineLimit: Int = 4
    var font: Font = .subheadline
    var color: Color = SignaTheme.secondary

    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var clampedHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isTruncated: Bool {
        fullHeight > clampedHeight + 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(expanded ? nil : collapsedLineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .background {
                    GeometryReader { geo in
                        Color.clear
                            .preference(key: ClampedTextHeightKey.self, value: geo.size.height)
                    }
                }
                .background {
                    Text(text)
                        .font(font)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .background {
                            GeometryReader { geo in
                                Color.clear
                                    .preference(key: FullTextHeightKey.self, value: geo.size.height)
                            }
                        }
                }
                .onPreferenceChange(ClampedTextHeightKey.self) { value in
                    if !expanded && abs(clampedHeight - value) > 0.5 {
                        clampedHeight = value
                    }
                }
                .onPreferenceChange(FullTextHeightKey.self) { value in
                    if abs(fullHeight - value) > 0.5 {
                        fullHeight = value
                    }
                }

            if isTruncated || expanded {
                Button(expanded ? "Show less" : "Show more") {
                    withAnimation(SignaTheme.Motion.cardSpring(reduceMotion: reduceMotion)) {
                        expanded.toggle()
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(SignaTheme.ink)
                .padding(.top, 2)
                .buttonStyle(.plain)
            }
        }
    }
}

private struct ClampedTextHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct FullTextHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// RTL-safe wrapping layout for permission chips and plugin pills.
struct SignaFlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if rowWidth > 0 && rowWidth + spacing + size.width > maxWidth {
                totalHeight += rowHeight + lineSpacing
                maxRowWidth = max(maxRowWidth, rowWidth)
                rowWidth = size.width
                rowHeight = size.height
            } else {
                rowWidth += (rowWidth > 0 ? spacing : 0) + size.width
                rowHeight = max(rowHeight, size.height)
            }
        }
        totalHeight += rowHeight
        maxRowWidth = max(maxRowWidth, rowWidth)
        return CGSize(width: min(maxWidth, maxRowWidth), height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Shared Baby Seal + loupe empty state for search views across Sources, Source Detail, and Apps.
struct SignaSearchEmptyStateView: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(SignaTheme.tint)
                    .frame(width: 72, height: 72)
                BabySealMarkShape()
                    .fill(SignaTheme.ink, style: FillStyle(eoFill: true))
                    .frame(width: 46, height: 46)
                    .environment(\.layoutDirection, .leftToRight)
                ZStack {
                    Circle()
                        .fill(SignaTheme.group)
                        .frame(width: 26, height: 26)
                        .overlay {
                            Circle().strokeBorder(SignaTheme.ink.opacity(0.25), lineWidth: 1)
                        }
                    SignaGlyph(name: "search", size: 13)
                        .foregroundStyle(SignaTheme.ink)
                }
                .offset(x: 24, y: 22)
            }
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(SignaTheme.primary)
                    .multilineTextAlignment(.center)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(SignaTheme.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
    }
}
