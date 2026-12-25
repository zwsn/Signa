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
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var descriptionExpanded = false
    @State private var confirmRemove = false
    @State private var versionPickerEntry: SourceAppEntry?
    @State private var copiedDownloadTrigger = 0

    @State private var isSearching = false
    @State private var searchQuery = ""
    @FocusState private var searchFocused: Bool
    @Namespace private var searchMorphNamespace

    @State private var chromeState = SourceDetailChromeState()
    @State private var activeMediaSourceID: String?
    @State private var loadedHeaderURL: URL?
    @State private var headerImage: UIImage?
    @State private var blurredHeaderImage: UIImage?
    @State private var loadedIconURL: URL?
    @State private var iconImage: UIImage?
    @State private var ambientBloomImage: UIImage?
    @State private var iconLoadFailed = false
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

    // MARK: - Search Results Layer

    private func filteredMatches(in apps: [SourceAppEntry]) -> [(entry: SourceAppEntry, bundleIDOnly: Bool)] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return apps.map { ($0, false) }
        }
        let needle = trimmed.lowercased()
        return apps.compactMap { entry in
            let nameHit = entry.name.lowercased().contains(needle)
            let idHit = entry.bundleIdentifier.lowercased().contains(needle)
            guard nameHit || idHit else { return nil }
            return (entry, !nameHit && idHit)
        }
    }

    private func searchOverlay(source: SubscribedSource, apps: [SourceAppEntry]) -> some View {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = filteredMatches(in: apps)

        return ZStack(alignment: .top) {
            SignaPaperBackground()

            ScrollView {
                VStack(spacing: 12) {
                    if !trimmed.isEmpty && matches.isEmpty {
                        noMatchesView(sourceName: source.name)
                            .padding(.top, 20)
                    } else {
                        LazyVStack(spacing: 10) {
                            ForEach(matches, id: \.entry.id) { item in
                                SourceDetailAppRow(
                                    entry: item.entry,
                                    highlightBundleID: item.bundleIDOnly,
                                    onSelectApp: onSelectApp,
                                    onShowVersions: { versionPickerEntry = $0 },
                                    onCopyDownloadURL: { url in
                                        #if canImport(UIKit)
                                        UIPasteboard.general.string = url.absoluteString
                                        #endif
                                        copiedDownloadTrigger += 1
                                    }
                                )
                            }
                        }
                        if !trimmed.isEmpty {
                            HStack(spacing: 5) {
                                Text(verbatim: source.name)
                                Text(verbatim: "·")
                                Text("\(matches.count) results")
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(SignaTheme.quiet)
                            .padding(.top, 4)
                        }
                    }
                }
                .padding(.horizontal, SignaTheme.outerPadding)
                .padding(.top, 64)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)

            Color.clear
                .frame(height: 60)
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
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func noMatchesView(sourceName: String) -> some View {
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
                Text("No matches in \(sourceName)")
                    .font(.headline)
                    .foregroundStyle(SignaTheme.primary)
                    .multilineTextAlignment(.center)
                Text("Try another app name or Bundle ID.")
                    .font(.subheadline)
                    .foregroundStyle(SignaTheme.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Browse Content (P20–P22)

    private func sourceIdentityBlock(source: SubscribedSource, feed: ParsedSourceFeed?) -> some View {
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

    private func featuredRail(_ apps: [SourceAppEntry]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Featured")
                .font(.title3.bold())
                .foregroundStyle(SignaTheme.primary)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(apps) { entry in
                        let appTint = Color(signaHex: entry.tintColorHex) ?? SignaTheme.ink
                        Button {
                            onSelectApp(SourceAppNavigationTarget(entry: entry))
                        } label: {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 12) {
                                    SignaRemoteImage(url: entry.iconURL, fallbackAsset: "v2-app")
                                        .frame(width: 54, height: 54)
                                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.name)
                                            .font(.headline)
                                            .foregroundStyle(SignaTheme.primary)
                                            .lineLimit(1)
                                        Text(entry.developerName ?? entry.sourceHostname)
                                            .font(.caption)
                                            .foregroundStyle(SignaTheme.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                                if let sub = entry.subtitle, !sub.isEmpty {
                                    Text(sub)
                                        .font(.footnote)
                                        .foregroundStyle(SignaTheme.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .padding(16)
                            .frame(width: 248, alignment: .leading)
                            .background(
                                LinearGradient(
                                    colors: [appTint.opacity(0.18), SignaTheme.group],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                in: RoundedRectangle(cornerRadius: 24, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 24, style: .continuous)
                                    .strokeBorder(appTint.opacity(0.24), lineWidth: 0.75)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func newsStrip(_ items: [SourceNewsItem], feedApps: [SourceAppEntry]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("News")
                .font(.title3.bold())
                .foregroundStyle(SignaTheme.primary)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(items) { item in
                        let cardTint = Color(signaHex: item.tintColorHex) ?? SignaTheme.ink
                        Button {
                            if let appID = item.appID,
                               let match = feedApps.first(where: { $0.bundleIdentifier == appID }) {
                                onSelectApp(SourceAppNavigationTarget(entry: match))
                            } else if let url = item.url {
                                openURL(url)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                if item.imageURL != nil {
                                    SignaRemoteImage(url: item.imageURL, fallbackAsset: "v2-missing")
                                        .frame(width: 240, height: 112)
                                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                                Text(item.title)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(SignaTheme.primary)
                                    .lineLimit(2)
                                if let caption = item.caption, !caption.isEmpty {
                                    Text(caption)
                                        .font(.caption)
                                        .foregroundStyle(SignaTheme.secondary)
                                        .lineLimit(2)
                                }
                                if let date = item.date, !date.isEmpty {
                                    LTRIsolated(date, monospaced: false, singleLine: true)
                                        .font(.caption2)
                                        .foregroundStyle(SignaTheme.quiet)
                                }
                            }
                            .padding(12)
                            .frame(width: 264, alignment: .leading)
                            .background(
                                LinearGradient(
                                    colors: [cardTint.opacity(0.14), SignaTheme.group],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func allAppsSection(_ apps: [SourceAppEntry]) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("All apps")
                .font(.title3.bold())
                .foregroundStyle(SignaTheme.primary)
            LazyVStack(spacing: 10) {
                ForEach(apps) { entry in
                    SourceDetailAppRow(
                        entry: entry,
                        onSelectApp: onSelectApp,
                        onShowVersions: { versionPickerEntry = $0 },
                        onCopyDownloadURL: { url in
                            #if canImport(UIKit)
                            UIPasteboard.general.string = url.absoluteString
                            #endif
                            copiedDownloadTrigger += 1
                        }
                    )
                }
            }
        }
    }
}

/// Isolated row component so download progress ticks only re-render the affected app row.
private struct SourceDetailAppRow: View {
    let entry: SourceAppEntry
    var highlightBundleID: Bool = false
    let onSelectApp: (SourceAppNavigationTarget) -> Void
    let onShowVersions: (SourceAppEntry) -> Void
    let onCopyDownloadURL: (URL) -> Void

    @Environment(SignaAppViewModel.self) private var model

    var body: some View {
        let match = model.libraryMatch(for: entry)
        SignaCard(cornerRadius: 22, padding: 12) {
            HStack(spacing: 12) {
                Button {
                    onSelectApp(SourceAppNavigationTarget(entry: entry))
                } label: {
                    HStack(spacing: 12) {
                        SignaRemoteImage(url: entry.iconURL, fallbackAsset: "v2-app")
                            .frame(width: 52, height: 52)
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.name)
                                .font(.headline)
                                .foregroundStyle(SignaTheme.primary)
                                .lineLimit(1)
                            if highlightBundleID {
                                LTRIsolated(entry.bundleIdentifier, monospaced: true, singleLine: true, truncation: .middle)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(SignaTheme.ink)
                            } else if let subtitle = entry.subtitle, !subtitle.isEmpty {
                                Text(subtitle)
                                    .font(.caption)
                                    .foregroundStyle(SignaTheme.secondary)
                                    .lineLimit(1)
                            }
                            HStack(spacing: 6) {
                                LTRIsolated("v\(entry.version)", monospaced: false, singleLine: true)
                                if let size = entry.sizeBytes, size > 0 {
                                    Text(verbatim: "·")
                                    Text(size, format: .byteCount(style: .file))
                                }
                                if case .inLibrary = match {
                                    Text(verbatim: "·")
                                    Text("In Library")
                                        .foregroundStyle(SignaTheme.pass)
                                        .fontWeight(.semibold)
                                }
                            }
                            .font(.caption2)
                            .foregroundStyle(SignaTheme.quiet)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                SignaDownloadRingButton(
                    match: match,
                    download: model.activeDownload(for: entry),
                    onGet: { model.startSourceDownload(entry: entry) },
                    onCancel: { model.cancelSourceDownload(key: $0) },
                    onOpenInApps: {
                        model.libraryFilter = .library
                        model.selectedTab = .apps
                    }
                )
            }
        }
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contextMenu {
            switch match {
            case .inLibrary:
                Button {
                    model.libraryFilter = .library
                    model.selectedTab = .apps
                } label: {
                    Label("Open in Apps", systemImage: "app.badge.checkmark")
                }
            case .updateAvailable:
                Button {
                    model.startSourceDownload(entry: entry)
                } label: {
                    Label("Update", systemImage: "arrow.down.circle")
                }
            case .notDownloaded:
                Button {
                    model.startSourceDownload(entry: entry)
                } label: {
                    Label("Get", systemImage: "arrow.down.circle")
                }
            }

            if entry.versions.count > 1 {
                Button {
                    onShowVersions(entry)
                } label: {
                    Label("Versions", systemImage: "clock.arrow.circlepath")
                }
            }

            Button {
                onCopyDownloadURL(entry.downloadURL)
            } label: {
                Label("Copy Download URL", systemImage: "doc.on.doc")
            }
        }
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
private struct SourceDetailFloatingTopBar: View {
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
    let onRequestRemove: () -> Void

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
                Button(role: .destructive, action: onRequestRemove) {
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
