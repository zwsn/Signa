import SignaCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// V2 AltStore v2 Source Detail Page (P20–P22) + UI V2.2 expanding top-bar search (S22).
/// Tab bar is strictly hidden from entry to exit with floating single-layer glass controls.
struct SourceDetailView: View {
    let sourceID: String
    let onSelectApp: (SourceAppNavigationTarget) -> Void

    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) var openURL
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State var descriptionExpanded = false
    @State private var confirmRemove = false
    @State var versionPickerEntry: SourceAppEntry?
    @State var copiedDownloadTrigger = 0

    @State private var isSearching = false
    @State var searchQuery = ""
    @FocusState private var searchFocused: Bool
    @Namespace private var searchMorphNamespace

    @State var chromeState = SourceDetailChromeState()
    @State private var activeMediaSourceID: String?
    @State private var loadedHeaderURL: URL?
    @State private var headerImage: UIImage?
    @State private var blurredHeaderImage: UIImage?
    @State private var loadedIconURL: URL?
    @State var iconImage: UIImage?
    @State private var ambientBloomImage: UIImage?
    @State var iconLoadFailed = false
    @State private var pendingRecoveredHeader: (sourceID: String, url: URL, image: UIImage, blurred: UIImage?)?

    private static let scrollCoordinateSpace = "sourceDetailScroll"

    private var source: SubscribedSource? {
        model.sources.first { $0.id == sourceID }
    }

    private var mediaTaskKey: String {
        let header = source?.feed?.headerURL?.absoluteString ?? ""
        let icon = source?.feed?.iconURL?.absoluteString ?? ""
        return "\(sourceID)::\(header)::\(icon)"
    }

    private var searchTransitionAnimation: Animation {
        reduceMotion
            ? .easeInOut(duration: 0.12)
            : .timingCurve(0.22, 1, 0.36, 1, duration: 0.32)
    }

    var body: some View {
        ZStack(alignment: .top) {
            SignaPaperBackground()
            if let source {
                let feed = source.feed
                let isRefreshing = model.refreshingSourceIDs.contains(source.id)

                // Keep browse scroll hierarchy alive behind search so Cancel restores exact scroll & shelf offsets.
                browseScrollView(source: source, feed: feed, isRefreshing: isRefreshing)
                    .opacity(isSearching ? 0 : 1)
                    .allowsHitTesting(!isSearching)
                    .accessibilityHidden(isSearching)

                if isSearching {
                    searchOverlay(source: source, apps: feed?.apps ?? [])
                        .signaBackSwipeDismiss(enabled: isSearching) {
                            dismissSearch()
                        }
                        .transition(.opacity)
                }

                SourceDetailFloatingTopBar(
                    source: source,
                    iconImage: iconImage,
                    iconHasURL: feed?.iconURL != nil,
                    iconLoadFailed: iconLoadFailed,
                    isRefreshing: isRefreshing,
                    isSearching: isSearching,
                    searchQuery: $searchQuery,
                    searchFocused: $searchFocused,
                    searchMorphNamespace: searchMorphNamespace,
                    chromeState: chromeState,
                    scheme: scheme,
                    reduceMotion: reduceMotion,
                    reduceTransparency: reduceTransparency,
                    onBack: { dismiss() },
                    onEnterSearch: { enterSearch() },
                    onDismissSearch: { dismissSearch() },
                    onRefresh: { Task { await refreshSourceAndMedia(sourceID: source.id) } },
                    onOpenWebsite: { openURL($0) },
                    onRequestRemove: { confirmRemove = true }
                )
            } else {
                VStack(spacing: 12) {
                    Text("Source removed")
                        .font(.headline)
                        .foregroundStyle(SignaTheme.primary)
                    Button("Back") { dismiss() }
                        .buttonStyle(SignaTintedPillButtonStyle())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .signaInteractivePop(enabled: !isSearching)
        .task(id: mediaTaskKey) {
            await loadHeroMediaIfNeeded()
        }
        .onChange(of: isSearching) { _, searching in
            if !searching {
                applyPendingRecoveredHeaderIfPossible()
            }
        }
        .onChange(of: source == nil) { _, removed in
            if removed {
                searchFocused = false
                isSearching = false
            }
        }
        .confirmationDialog("Remove this source?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove Source", role: .destructive) {
                model.removeSource(id: sourceID)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Apps you already downloaded stay safely in your Library.")
        }
        .sheet(item: $versionPickerEntry) { entry in
            VersionPickerSheet(
                versions: entry.versions,
                selected: entry.versions.first
            ) { picked in
                versionPickerEntry = nil
                model.startSourceDownload(entry: entry, version: picked)
            }
            .presentationDetents([.medium, .large])
        }
        .sensoryFeedback(.success, trigger: copiedDownloadTrigger)
    }

    @ViewBuilder
    private func browseScrollView(source: SubscribedSource, feed: ParsedSourceFeed?, isRefreshing: Bool) -> some View {
        let baseScroll = ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SourceDetailHeroArtwork(
                    headerImage: headerImage,
                    blurredHeaderImage: blurredHeaderImage,
                    ambientBloomImage: ambientBloomImage,
                    tintHex: feed?.tintColorHex,
                    scrollCoordinateSpace: Self.scrollCoordinateSpace,
                    reduceMotion: reduceMotion,
                    scheme: scheme
                )
                .overlay(alignment: .top) {
                    if #unavailable(iOS 18) {
                        GeometryReader { proxy in
                            let displacement = proxy.frame(in: .named(Self.scrollCoordinateSpace)).minY
                            Color.clear
                                .onAppear {
                                    chromeState.update(
                                        displacementY: displacement,
                                        isSearching: isSearching,
                                        reduceMotion: reduceMotion
                                    )
                                }
                                .onChange(of: displacement) { _, next in
                                    chromeState.update(
                                        displacementY: next,
                                        isSearching: isSearching,
                                        reduceMotion: reduceMotion
                                    )
                                }
                        }
                        .frame(height: 0)
                    }
                }
                .zIndex(0)

                VStack(alignment: .leading, spacing: 20) {
                    sourceIdentityBlock(source: source, feed: feed)

                    VStack(alignment: .leading, spacing: 20) {
                        if let lastError = source.lastError, !isRefreshing {
                            staleCacheBanner(error: lastError, sourceID: source.id)
                        }
                        if let feed, case .partial(let skipped, _) = feed.compatibility {
                            compatibilityBadge(skippedCount: skipped)
                        }
                        if let feed {
                            let featured = resolvedFeatured(in: feed)
                            if !featured.isEmpty {
                                featuredRail(featured)
                            }
                            if !feed.news.isEmpty {
                                newsStrip(feed.news, feedApps: feed.apps)
                            }
                            allAppsSection(feed.apps)
                        } else {
                            SignaCard(cornerRadius: 20, padding: 18) {
                                Text("No cached apps available yet. Tap refresh to load.")
                                    .font(.subheadline)
                                    .foregroundStyle(SignaTheme.secondary)
                            }
                        }
                    }
                    .padding(.horizontal, SignaTheme.outerPadding)
                    .padding(.bottom, 40)
                }
                .background(SignaTheme.base)
                .zIndex(1)
            }
            .containerRelativeFrame(.horizontal)
        }
        .coordinateSpace(name: Self.scrollCoordinateSpace)
        .ignoresSafeArea(edges: .top)

        if #available(iOS 18, *) {
            baseScroll.onScrollGeometryChange(for: CGFloat.self) { geo in
                -(geo.contentOffset.y + geo.contentInsets.top)
            } action: { _, displacement in
                chromeState.update(
                    displacementY: displacement,
                    isSearching: isSearching,
                    reduceMotion: reduceMotion
                )
            }
        } else {
            baseScroll
        }
    }

    // MARK: - Quiet Hero Media Loading & Silent Recovery (S25-Hero Option A)

    private func loadHeroMediaIfNeeded() async {
        guard let currentSource = source else { return }
        let targetSourceID = currentSource.id
        let targetHeaderURL = currentSource.feed?.headerURL
        let targetIconURL = currentSource.feed?.iconURL

        if activeMediaSourceID != targetSourceID {
            activeMediaSourceID = targetSourceID
            loadedHeaderURL = nil
            headerImage = nil
            blurredHeaderImage = nil
            loadedIconURL = nil
            iconImage = nil
            ambientBloomImage = nil
            iconLoadFailed = false
            pendingRecoveredHeader = nil
        }

        if targetIconURL != loadedIconURL {
            if let targetIconURL {
                await fetchIcon(url: targetIconURL, forSourceID: targetSourceID)
            } else {
                loadedIconURL = nil
                iconImage = nil
                ambientBloomImage = nil
                iconLoadFailed = false
            }
        }

        if targetHeaderURL != loadedHeaderURL {
            if let targetHeaderURL {
                await fetchHeader(url: targetHeaderURL, forSourceID: targetSourceID, crossfade: false)
            } else {
                loadedHeaderURL = nil
                headerImage = nil
                blurredHeaderImage = nil
                pendingRecoveredHeader = nil
            }
        }
    }

    private func refreshSourceAndMedia(sourceID: String) async {
        await model.refreshSource(id: sourceID)
        guard !Task.isCancelled,
              let refreshed = model.sources.first(where: { $0.id == sourceID }) else { return }
        if let targetIconURL = refreshed.feed?.iconURL,
           (iconImage == nil || loadedIconURL != targetIconURL) {
            await fetchIcon(url: targetIconURL, forSourceID: sourceID)
        }
        if let targetHeaderURL = refreshed.feed?.headerURL,
           (headerImage == nil || loadedHeaderURL != targetHeaderURL) {
            await fetchHeader(url: targetHeaderURL, forSourceID: sourceID, crossfade: true)
        }
    }

    private func fetchIcon(url: URL, forSourceID targetSourceID: String) async {
        do {
            let loaded = try await SignaImageCache.shared.loadImage(from: url)
            let bloom = await Task.detached(priority: .userInitiated) {
                SourceHeroImageProcessor.makeAmbientIconBloom(from: loaded)
            }.value
            guard !Task.isCancelled,
                  activeMediaSourceID == targetSourceID,
                  source?.feed?.iconURL == url else { return }
            loadedIconURL = url
            iconImage = loaded
            ambientBloomImage = bloom
            iconLoadFailed = false
        } catch {
            guard !Task.isCancelled,
                  activeMediaSourceID == targetSourceID,
                  source?.feed?.iconURL == url else { return }
            if iconImage == nil || loadedIconURL != url {
                iconLoadFailed = true
            }
        }
    }

    private func fetchHeader(url: URL, forSourceID targetSourceID: String, crossfade: Bool) async {
        do {
            let loaded = try await SignaImageCache.shared.loadImage(from: url)
            let blurred = await Task.detached(priority: .userInitiated) {
                SourceHeroImageProcessor.makeBlurredHeaderPlate(from: loaded)
            }.value
            guard !Task.isCancelled,
                  activeMediaSourceID == targetSourceID,
                  source?.feed?.headerURL == url else { return }
            if isSearching {
                pendingRecoveredHeader = (sourceID: targetSourceID, url: url, image: loaded, blurred: blurred)
                return
            }
            applyHeader(url: url, image: loaded, blurred: blurred, crossfade: crossfade)
        } catch {
            // Option A: retain any previously usable artwork and never show a hero error plate.
        }
    }

    private func applyPendingRecoveredHeaderIfPossible() {
        guard let pending = pendingRecoveredHeader,
              pending.sourceID == activeMediaSourceID,
              source?.feed?.headerURL == pending.url else {
            pendingRecoveredHeader = nil
            return
        }
        pendingRecoveredHeader = nil
        applyHeader(url: pending.url, image: pending.image, blurred: pending.blurred, crossfade: true)
    }

    private func applyHeader(url: URL, image: UIImage, blurred: UIImage?, crossfade: Bool) {
        let shouldAnimate = crossfade || (headerImage == nil && loadedHeaderURL == nil && activeMediaSourceID != nil)
        loadedHeaderURL = url
        blurredHeaderImage = blurred
        if shouldAnimate {
            withAnimation(reduceMotion ? .easeInOut(duration: 0.12) : .easeInOut(duration: 0.30)) {
                headerImage = image
            }
        } else {
            headerImage = image
        }
    }

    private func enterSearch() {
        searchQuery = ""
        withAnimation(searchTransitionAnimation) {
            isSearching = true
        }
        searchFocused = true
    }

    private func dismissSearch() {
        searchFocused = false
        withAnimation(searchTransitionAnimation) {
            isSearching = false
            searchQuery = ""
        }
    }

    private func staleCacheBanner(error: String, sourceID: String) -> some View {
        HStack(spacing: 10) {
            SignaGlyph(name: "clock", size: 17)
            Text("Refresh failed. Showing saved apps.")
                .font(.footnote.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Retry") {
                Task { await model.refreshSource(id: sourceID) }
            }
            .font(.footnote.bold())
        }
        .foregroundStyle(SignaTheme.caution)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(SignaTheme.cautionBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func compatibilityBadge(skippedCount: Int) -> some View {
        HStack(spacing: 8) {
            SignaGlyph(name: "info", size: 15)
            Text("Partially supported · \(skippedCount) skipped")
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(SignaTheme.caution)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(SignaTheme.cautionBg, in: Capsule())
    }

    private func resolvedFeatured(in feed: ParsedSourceFeed) -> [SourceAppEntry] {
        feed.featuredAppIDs.compactMap { id in
            feed.apps.first { $0.bundleIdentifier == id }
        }
    }
}
