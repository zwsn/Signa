import SignaCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

extension SourceDetailView {
    // MARK: - Browse Content (P20–P22)

    func sourceIdentityBlock(source: SubscribedSource, feed: ParsedSourceFeed?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                SourceIconSlotImage(
                    image: iconImage,
                    hasURL: feed?.iconURL != nil,
                    loadFailed: iconLoadFailed
                )
                .frame(width: 68, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 17, style: .continuous)
                        .strokeBorder(SignaTheme.base, lineWidth: 3)
                }
                .padding(.top, -34)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(source.name)
                            .font(.system(size: 27, weight: .bold))
                            .foregroundStyle(SignaTheme.primary)
                            .lineLimit(2)
                        if feed?.isNSFW == true {
                            Text("NSFW")
                                .font(.caption2.bold())
                                .foregroundStyle(SignaTheme.caution)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(SignaTheme.cautionBg, in: Capsule())
                        }
                    }
                    .background {
                        GeometryReader { proxy in
                            let extra = max(0, proxy.size.height - 34)
                            Color.clear
                                .onAppear { chromeState.titleExtraHeight = extra }
                                .onChange(of: extra) { _, next in
                                    chromeState.titleExtraHeight = next
                                }
                        }
                    }

                    LTRIsolated(source.hostname, monospaced: false, singleLine: true)
                        .font(.subheadline)
                        .foregroundStyle(SignaTheme.secondary)
                }
                .padding(.top, 6)
            }

            if let subtitle = source.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(SignaTheme.primary)
            }

            if let desc = feed?.descriptionText, !desc.isEmpty, desc != source.subtitle {
                Text(desc)
                    .font(.subheadline)
                    .foregroundStyle(SignaTheme.secondary)
                    .lineLimit(descriptionExpanded ? nil : 2)
                    .onTapGesture { descriptionExpanded.toggle() }
            }

            HStack(spacing: 8) {
                if let website = feed?.websiteURL {
                    Button {
                        openURL(website)
                    } label: {
                        HStack(spacing: 6) {
                            SignaGlyph(name: "globe", size: 14)
                            LTRIsolated(website.host ?? "Website", monospaced: false, singleLine: true)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SignaTheme.ink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(SignaTheme.tint, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                if let count = feed?.apps.count {
                    Text("\(count) apps")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SignaTheme.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(SignaTheme.group, in: Capsule())
                }
            }
        }
        .padding(.horizontal, SignaTheme.outerPadding)
    }
}

/// Icon-slot renderer strictly isolating fallback artwork (`v2-source` / `v2-missing`) from the hero surface.
private struct SourceIconSlotImage: View {
    let image: UIImage?
    let hasURL: Bool
    let loadFailed: Bool

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if hasURL && loadFailed {
                Image("v2-missing")
                    .resizable()
                    .scaledToFill()
            } else {
                Image("v2-source")
                    .resizable()
                    .scaledToFill()
            }
        }
        .clipped()
    }
}

/// Isolated floating top bar owning `chromeState` tracking so scrolling never re-renders the source feed list.
struct SourceDetailFloatingTopBar: View {
    let source: SubscribedSource
    let iconImage: UIImage?
    let iconHasURL: Bool
    let iconLoadFailed: Bool
    let isRefreshing: Bool
    let isSearching: Bool
    @Binding var searchQuery: String
    var searchFocused: FocusState<Bool>.Binding
    let searchMorphNamespace: Namespace.ID
    let chromeState: SourceDetailChromeState
    let scheme: ColorScheme
    let reduceMotion: Bool
    let reduceTransparency: Bool
    let onBack: () -> Void
    let onEnterSearch: () -> Void
    let onDismissSearch: () -> Void
    let onRefresh: () -> Void
    let onOpenWebsite: (URL) -> Void
    @Binding var confirmRemove: Bool
    let onConfirmRemove: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            topLegibilityScrim

            Group {
                if #available(iOS 26, *) {
                    GlassEffectContainer(spacing: 8) {
                        topBarRow(usesLiquidGlass: true)
                    }
                } else {
                    topBarRow(usesLiquidGlass: false)
                }
            }
            .padding(.horizontal, 17)
            .padding(.top, 4)
        }
    }

    private var topLegibilityScrim: some View {
        let opacity = isSearching ? 0 : chromeState.topScrimProgress
        return LinearGradient(
            stops: [
                .init(color: SignaTheme.base.opacity(scheme == .dark ? 0.92 : 0.94), location: 0),
                .init(color: SignaTheme.base.opacity(scheme == .dark ? 0.72 : 0.76), location: 0.65),
                .init(color: .clear, location: 1.0),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: 118)
        .ignoresSafeArea(edges: .top)
        .opacity(opacity)
        .animation(reduceMotion ? .easeInOut(duration: 0.11) : .easeOut(duration: 0.086), value: isSearching)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func topBarRow(usesLiquidGlass: Bool) -> some View {
        HStack(spacing: 8) {
            if isSearching {
                activeSearchCapsule(usesLiquidGlass: usesLiquidGlass)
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
                .transition(.opacity)
            } else {
                backCircleButton(usesLiquidGlass: usesLiquidGlass)
                    .transition(.opacity)
                Spacer(minLength: 0)
                restTrailingCapsule(usesLiquidGlass: usesLiquidGlass)
            }
        }
        .frame(height: 48)
        .overlay(alignment: .center) {
            compactLogoSlot
        }
    }

    /// True-centered scrolled source logo matching the optical height of the 48 pt floating glass controls.
    private var compactLogoSlot: some View {
        let progress = isSearching ? 0 : chromeState.compactProgress
        let scale: CGFloat = reduceMotion ? 1 : (0.88 + 0.12 * progress)
        return SourceIconSlotImage(
            image: iconImage,
            hasURL: iconHasURL,
            loadFailed: iconLoadFailed
        )
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    scheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.08),
                    lineWidth: 0.75
                )
        }
        .shadow(
            color: Color.black.opacity(scheme == .dark ? 0.30 : 0.12),
            radius: 8,
            x: 0,
            y: 2
        )
        .scaleEffect(scale)
        .opacity(progress)
        .offset(y: (1 - progress) * (reduceMotion ? 0 : 4))
        .animation(reduceMotion ? .easeInOut(duration: 0.11) : nil, value: chromeState.compactProgress)
        .animation(reduceMotion ? .easeInOut(duration: 0.11) : .easeOut(duration: 0.086), value: isSearching)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func backCircleButton(usesLiquidGlass: Bool) -> some View {
        Button(action: onBack) {
            SignaGlyph(name: "back", size: 18, mirrorsInRTL: true)
                .foregroundStyle(SignaTheme.primary)
                .frame(width: 48, height: 48)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(SignaFloatingGlassSurface(
            shape: Circle(),
            usesLiquidGlass: usesLiquidGlass,
            reduceTransparency: reduceTransparency,
            scheme: scheme,
            morphID: nil,
            namespace: searchMorphNamespace,
            animateMorph: false
        ))
        .accessibilityLabel("Back")
    }

    private func restTrailingCapsule(usesLiquidGlass: Bool) -> some View {
        HStack(spacing: 0) {
            Button(action: onEnterSearch) {
                SignaGlyph(name: "search", size: 18)
                    .foregroundStyle(SignaTheme.primary)
                    .frame(width: 46, height: 46)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Search")

            Button(action: onRefresh) {
                Group {
                    if isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        SignaGlyph(name: "refresh", size: 20)
                            .foregroundStyle(SignaTheme.primary)
                    }
                }
                .frame(width: 46, height: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Refresh")

            Menu {
                if let website = source.feed?.websiteURL {
                    Button {
                        onOpenWebsite(website)
                    } label: {
                        Label("Open Website", systemImage: "safari")
                    }
                }
                Button(role: .destructive) {
                    confirmRemove = true
                } label: {
                    Label("Remove Source", systemImage: "trash")
                }
            } label: {
                SignaGlyph(name: "more", size: 18)
                    .foregroundStyle(SignaTheme.primary)
                    .frame(width: 46, height: 46)
                    .contentShape(Rectangle())
            }
            .tint(SignaTheme.primary)
            .accessibilityLabel("More")
            .confirmationDialog("Remove this source?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove Source", role: .destructive, action: onConfirmRemove)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Apps you already downloaded stay safely in your Library.")
            }
        }
        .padding(.horizontal, 3)
        .frame(height: 48)
        .modifier(SignaFloatingGlassSurface(
            shape: Capsule(),
            usesLiquidGlass: usesLiquidGlass,
            reduceTransparency: reduceTransparency,
            scheme: scheme,
            morphID: "source-search-pill",
            namespace: searchMorphNamespace,
            animateMorph: !reduceMotion
        ))
    }

    private func activeSearchCapsule(usesLiquidGlass: Bool) -> some View {
        HStack(spacing: 8) {
            SignaGlyph(name: "search", size: 18)
                .foregroundStyle(SignaTheme.primary.opacity(0.8))
                .padding(.leading, 14)
                .accessibilityHidden(true)

            TextField(String(localized: "Search in \(source.name)"), text: $searchQuery)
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
                .accessibilityLabel(String(localized: "Search in \(source.name)"))

            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                    searchFocused.wrappedValue = true
                } label: {
                    SignaGlyph(name: "close", size: 14)
                        .foregroundStyle(SignaTheme.secondary)
                        .frame(width: 44, height: 46)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            } else {
                Spacer(minLength: 8)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .modifier(SignaFloatingGlassSurface(
            shape: Capsule(),
            usesLiquidGlass: usesLiquidGlass,
            reduceTransparency: reduceTransparency,
            scheme: scheme,
            morphID: "source-search-pill",
            namespace: searchMorphNamespace,
            animateMorph: !reduceMotion
        ))
    }
}

private struct SignaFloatingGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let usesLiquidGlass: Bool
    let reduceTransparency: Bool
    let scheme: ColorScheme
    let morphID: String?
    let namespace: Namespace.ID
    let animateMorph: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, *), usesLiquidGlass {
            if let morphID, animateMorph {
                content
                    .glassEffect(.regular.interactive(), in: shape)
                    .glassEffectID(morphID, in: namespace)
            } else {
                content
                    .glassEffect(.regular.interactive(), in: shape)
            }
        } else {
            legacyBody(content: content)
        }
    }

    @ViewBuilder
    private func legacyBody(content: Content) -> some View {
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
        if let morphID, animateMorph {
            styled.matchedGeometryEffect(id: morphID, in: namespace)
        } else {
            styled
        }
    }
}
