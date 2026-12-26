import SwiftUI

/// Unified single-row root-tab header placing the large title on the exact same horizontal
/// centerline as trailing single-layer Liquid Glass controls (eliminating the empty nav-bar gap).
struct SignaRootTabHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let trailing: () -> Trailing

    init(
        title: LocalizedStringKey,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .font(.largeTitle.bold())
                .foregroundStyle(SignaTheme.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing()
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
    }
}

/// Single-layer 48x48 circular glass surface for root-tab header actions (zero nested circles).
struct SignaRootGlassCircle<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let base = content()
            .frame(width: 48, height: 48)
            .contentShape(Circle())
        if #available(iOS 26, *) {
            base.glassEffect(.regular.interactive(), in: Circle())
        } else if reduceTransparency {
            base.background(SignaTheme.group, in: Circle())
                .overlay(Circle().strokeBorder(SignaTheme.secondary.opacity(0.28), lineWidth: 1))
        } else {
            base.background(.ultraThinMaterial, in: Circle())
                .overlay(
                    Circle().strokeBorder(
                        scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06),
                        lineWidth: 0.75
                    )
                )
        }
    }
}

/// Single-layer 48 pt capsule glass surface for paired root-tab header actions.
struct SignaRootGlassCapsule<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let base = content()
            .padding(.horizontal, 3)
            .frame(height: 48)
        if #available(iOS 26, *) {
            base.glassEffect(.regular.interactive(), in: Capsule())
        } else if reduceTransparency {
            base.background(SignaTheme.group, in: Capsule())
                .overlay(Capsule().strokeBorder(SignaTheme.secondary.opacity(0.28), lineWidth: 1))
        } else {
            base.background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule().strokeBorder(
                        scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06),
                        lineWidth: 0.75
                    )
                )
        }
    }
}

/// Morphing single-layer glass surface shared by UI V2.8 root-tab expandable search capsules.
struct SignaRootMorphGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let morphID: String
    let namespace: Namespace.ID
    let animateMorph: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, *), !reduceTransparency {
            if animateMorph {
                content
                    .glassEffect(.regular.interactive(), in: shape)
                    .glassEffectID(morphID, in: namespace)
            } else {
                content
                    .glassEffect(.regular.interactive(), in: shape)
            }
        } else {
            let styled = content
                .background {
                    if reduceTransparency {
                        shape
                            .fill(SignaTheme.group)
                            .overlay(shape.strokeBorder(SignaTheme.secondary.opacity(0.28), lineWidth: 1))
                    } else {
                        shape
                            .fill(.ultraThinMaterial)
                            .overlay(
                                shape.strokeBorder(
                                    scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06),
                                    lineWidth: 0.75
                                )
                            )
                    }
                }
            if animateMorph {
                styled.matchedGeometryEffect(id: morphID, in: namespace)
            } else {
                styled
            }
        }
    }
}

/// Locked UI V2.8 root-tab header: morphs the trailing glass capsule into a full-width 48 pt search bar + Cancel.
/// Structured symmetrically inside `ZStack(alignment: .top)` to mirror `SourceDetailView` (S22) 1:1.
struct SignaRootExpandableSearchHeader<RestingCapsuleContent: View, EmptyTrailing: View>: View {
    let title: LocalizedStringKey
    let prompt: LocalizedStringKey
    let canSearch: Bool
    let isSearching: Bool
    @Binding var query: String
    var searchFocused: FocusState<Bool>.Binding
    let morphID: String
    let namespace: Namespace.ID
    let onDismissSearch: () -> Void
    var restingTrailingReservedWidth: CGFloat = 156
    @ViewBuilder let restingCapsuleContent: () -> RestingCapsuleContent
    @ViewBuilder let emptyTrailing: () -> EmptyTrailing

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if canSearch {
                ZStack(alignment: .leading) {
                    Text(title)
                        .font(.largeTitle.bold())
                        .foregroundStyle(SignaTheme.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.trailing, restingTrailingReservedWidth)
                        .accessibilityAddTraits(.isHeader)
                        .opacity(isSearching ? 0 : 1)
                        .animation(
                            reduceMotion
                                ? .easeInOut(duration: 0.08)
                                : (isSearching ? .easeOut(duration: 0.086) : .easeIn(duration: 0.16).delay(0.09)),
                            value: isSearching
                        )
                        .allowsHitTesting(!isSearching)
                        .accessibilityHidden(isSearching)

                    if #available(iOS 26, *) {
                        GlassEffectContainer(spacing: 8) {
                            morphHeaderRow
                        }
                    } else {
                        morphHeaderRow
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    Text(title)
                        .font(.largeTitle.bold())
                        .foregroundStyle(SignaTheme.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    emptyTrailing()
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .padding(.horizontal, SignaTheme.outerPadding)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background {
            SignaPaperBackground()
                .ignoresSafeArea(edges: .top)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.78),
                            .init(color: .clear, location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea(edges: .top)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var morphHeaderRow: some View {
        HStack(alignment: .center, spacing: 8) {
            if isSearching {
                activeSearchCapsule
                Button(action: onDismissSearch) {
                    Text("Cancel")
                        .font(.body.weight(.medium))
                        .foregroundStyle(SignaTheme.ink)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 44, minHeight: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .modifier(SignaStagedRevealModifier(delay: 0.173, duration: 0.102, reduceMotion: reduceMotion))
                .transition(.opacity)
            } else {
                Spacer(minLength: 0)
                restingCapsuleContent()
                    .padding(.horizontal, 3)
                    .frame(height: 48)
                    .modifier(
                        SignaRootMorphGlassSurface(
                            shape: Capsule(),
                            morphID: morphID,
                            namespace: namespace,
                            animateMorph: !reduceMotion
                        )
                    )
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 48)
    }

    private var activeSearchCapsule: some View {
        HStack(spacing: 8) {
            SignaGlyph(name: "search", size: 18)
                .foregroundStyle(SignaTheme.primary.opacity(0.8))
                .padding(.leading, 14)
                .accessibilityHidden(true)

            TextField(prompt, text: $query)
                .font(.body)
                .foregroundStyle(SignaTheme.primary)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .focused(searchFocused)
                .onSubmit {
                    searchFocused.wrappedValue = false
                }
                .frame(maxWidth: .infinity, minHeight: 46)
                .accessibilityLabel(prompt)
                .modifier(SignaStagedRevealModifier(delay: 0.115, duration: 0.138, reduceMotion: reduceMotion))

            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused.wrappedValue = true
                } label: {
                    SignaGlyph(name: "close", size: 14)
                        .foregroundStyle(SignaTheme.secondary)
                        .frame(width: 44, height: 46)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .modifier(SignaStagedRevealModifier(delay: 0.115, duration: 0.138, reduceMotion: reduceMotion))
            } else {
                Spacer(minLength: 8)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .modifier(
            SignaRootMorphGlassSurface(
                shape: Capsule(),
                morphID: morphID,
                namespace: namespace,
                animateMorph: !reduceMotion
            )
        )
    }
}

private struct SignaStagedRevealModifier: ViewModifier {
    let delay: Double
    let duration: Double
    let reduceMotion: Bool
    @State private var revealed = false

    func body(content: Content) -> some View {
        content
            .opacity(revealed ? 1 : 0)
            .onAppear {
                if reduceMotion {
                    revealed = true
                } else {
                    withAnimation(.easeOut(duration: duration).delay(delay)) {
                        revealed = true
                    }
                }
            }
    }
}
