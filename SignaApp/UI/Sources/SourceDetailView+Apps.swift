import SignaCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

extension SourceDetailView {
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

    func searchOverlay(source: SubscribedSource, apps: [SourceAppEntry]) -> some View {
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

    func featuredRail(_ apps: [SourceAppEntry]) -> some View {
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

    func newsStrip(_ items: [SourceNewsItem], feedApps: [SourceAppEntry]) -> some View {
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

    func allAppsSection(_ apps: [SourceAppEntry]) -> some View {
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
