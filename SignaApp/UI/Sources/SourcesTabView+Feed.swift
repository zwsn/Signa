import SignaCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

extension SourcesTabView {
    private var query: String {
        model.sourceSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredSources: [SubscribedSource] {
        guard !query.isEmpty else { return model.sources }
        let q = query.lowercased()
        return model.sources.filter {
            $0.name.lowercased().contains(q) || $0.hostname.lowercased().contains(q)
        }
    }

    private var failedAddCount: Int {
        model.pendingSourceAdds.filter {
            if case .failed = $0.status { return true }
            return false
        }.count
    }

    func subscribedSourceRow(_ source: SubscribedSource) -> some View {
        subscribedSourceCard(source)
            .padding(.horizontal, SignaTheme.outerPadding)
            .padding(.vertical, 5)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button {
                    pendingDeleteSource = source
                } label: {
                    Label("Remove", systemImage: "trash")
                }
                .tint(.red)
            }
            .confirmationDialog(
                "Remove this source?",
                isPresented: Binding(
                    get: { pendingDeleteSource?.id == source.id },
                    set: { if !$0 && pendingDeleteSource?.id == source.id { pendingDeleteSource = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Remove Source", role: .destructive) {
                    model.removeSource(id: source.id)
                    pendingDeleteSource = nil
                }
                Button("Cancel", role: .cancel) {
                    pendingDeleteSource = nil
                }
            } message: {
                Text("Apps you already downloaded stay safely in your Library.")
            }
    }

    private func searchSourceRow(_ source: SubscribedSource) -> some View {
        subscribedSourceCard(source)
            .confirmationDialog(
                "Remove this source?",
                isPresented: Binding(
                    get: { pendingDeleteSource?.id == source.id },
                    set: { if !$0 && pendingDeleteSource?.id == source.id { pendingDeleteSource = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Remove Source", role: .destructive) {
                    model.removeSource(id: source.id)
                    pendingDeleteSource = nil
                }
                Button("Cancel", role: .cancel) {
                    pendingDeleteSource = nil
                }
            } message: {
                Text("Apps you already downloaded stay safely in your Library.")
            }
    }

    var searchOverlay: some View {
        let needle = query.lowercased()
        let matchedSources = filteredSources
        let matchedApps = model.searchableSourceApps
        let conflicts = model.sourceConflicts

        return ZStack(alignment: .top) {
            SignaPaperBackground()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if query.isEmpty {
                        sourcesHeaderRow
                            .padding(.bottom, 2)
                        ForEach(model.sources) { source in
                            searchSourceRow(source)
                        }
                    } else if matchedSources.isEmpty && matchedApps.isEmpty {
                        SignaSearchEmptyStateView(
                            title: "No matches",
                            subtitle: "Try a different app name, Bundle ID, or source hostname."
                        )
                        .padding(.top, 20)
                    } else {
                        if !matchedSources.isEmpty {
                            HStack(spacing: 8) {
                                Text("Your sources")
                                    .font(.headline)
                                    .foregroundStyle(SignaTheme.secondary)
                                Text(verbatim: "\(matchedSources.count)")
                                    .font(.caption.bold())
                                    .foregroundStyle(SignaTheme.ink)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(SignaTheme.tint, in: Capsule())
                            }
                            .padding(.bottom, 2)

                            ForEach(matchedSources) { source in
                                searchSourceRow(source)
                            }
                        }

                        if !matchedApps.isEmpty {
                            HStack(spacing: 8) {
                                Text("Apps")
                                    .font(.headline)
                                    .foregroundStyle(SignaTheme.secondary)
                                Text(verbatim: "\(matchedApps.count)")
                                    .font(.caption.bold())
                                    .foregroundStyle(SignaTheme.ink)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(SignaTheme.tint, in: Capsule())
                            }
                            .padding(.top, matchedSources.isEmpty ? 0 : 8)
                            .padding(.bottom, 2)

                            ForEach(matchedApps) { entry in
                                let match = model.libraryMatch(for: entry)
                                let hasConflict = (conflicts[entry.bundleIdentifier]?.count ?? 0) > 1
                                let bundleIDOnlyHit = !needle.isEmpty
                                    && !entry.name.lowercased().contains(needle)
                                    && entry.bundleIdentifier.lowercased().contains(needle)
                                searchAppResultCard(
                                    entry: entry,
                                    match: match,
                                    hasConflict: hasConflict,
                                    candidates: conflicts[entry.bundleIdentifier],
                                    bundleIDOnlyHit: bundleIDOnlyHit
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, SignaTheme.outerPadding)
                .padding(.top, 74)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    func updatesRail(_ updates: [(entry: SourceAppEntry, existing: ImportedAppItem)]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Updates")
                    .font(.title3.bold())
                    .foregroundStyle(SignaTheme.primary)
                Text(verbatim: "\(updates.count)")
                    .font(.caption.bold())
                    .foregroundStyle(SignaTheme.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(SignaTheme.tint, in: Capsule())
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(updates, id: \.entry.id) { item in
                        let entry = item.entry
                        let tintColor = Color(signaHex: entry.tintColorHex) ?? SignaTheme.ink
                        Button {
                            path.append(SourceAppNavigationTarget(entry: entry))
                        } label: {
                            HStack(spacing: 11) {
                                SignaRemoteImage(url: entry.iconURL, fallbackAsset: "v2-app")
                                    .frame(width: 44, height: 44)
                                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(SignaTheme.primary)
                                        .lineLimit(1)
                                    LTRIsolated("v\(entry.version)", monospaced: false, singleLine: true)
                                        .font(.caption)
                                        .foregroundStyle(SignaTheme.secondary)
                                }
                                .frame(minWidth: 56, alignment: .leading)
                                SignaDownloadRingButton(
                                    match: .updateAvailable(existing: item.existing),
                                    download: model.activeDownload(for: entry),
                                    onGet: { model.startSourceDownload(entry: entry) },
                                    onCancel: { model.cancelSourceDownload(key: $0) },
                                    onOpenInApps: {
                                        model.libraryFilter = .library
                                        model.selectedTab = .apps
                                    }
                                )
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                LinearGradient(
                                    colors: [tintColor.opacity(0.14), SignaTheme.group],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .strokeBorder(tintColor.opacity(0.20), lineWidth: 0.75)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    var sourcesHeaderRow: some View {
        HStack(alignment: .center) {
            HStack(spacing: 8) {
                Text("Your sources")
                    .font(.title3.bold())
                    .foregroundStyle(SignaTheme.primary)
                if failedAddCount == 0 {
                    Text(verbatim: "\(model.sources.count)")
                        .font(.caption.bold())
                        .foregroundStyle(SignaTheme.ink)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(SignaTheme.tint, in: Capsule())
                }
            }
            Spacer()
            if failedAddCount > 0 {
                Text("\(model.sources.count) saved · \(failedAddCount) failed")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SignaTheme.quiet)
            }
        }
    }

    /// S14 / S15: exact 72 pt single-row height, NO "Last updated", ZERO bottom error banner!
    private func subscribedSourceCard(_ source: SubscribedSource) -> some View {
        let appCount = source.feed?.apps.count ?? 0
        let isRefreshing = model.refreshingSourceIDs.contains(source.id)
        let hasError = source.lastError != nil && !isRefreshing

        return SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 12) {
            HStack(spacing: 12) {
                Button {
                    path.append(source.id)
                } label: {
                    HStack(spacing: 12) {
                        SignaRemoteImage(url: source.feed?.iconURL, fallbackAsset: "v2-source")
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                        VStack(alignment: .leading, spacing: 3) {
                            Text(source.name)
                                .font(.headline)
                                .foregroundStyle(SignaTheme.primary)
                                .lineLimit(1)
                            if isRefreshing || hasError {
                                HStack(spacing: 4) {
                                    LTRIsolated(source.hostname, monospaced: false, singleLine: true, truncation: .middle)
                                    Text(verbatim: "·")
                                    Text("\(appCount) apps")
                                        .lineLimit(1)
                                }
                                .font(.subheadline)
                                .foregroundStyle(SignaTheme.secondary)
                            } else {
                                LTRIsolated(source.hostname, monospaced: false, singleLine: true, truncation: .middle)
                                    .font(.subheadline)
                                    .foregroundStyle(SignaTheme.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isRefreshing {
                    SignaSourceStatusButton(
                        mode: .loading,
                        accessibilityLabel: "Refreshing…",
                        action: {}
                    )
                    .allowsHitTesting(false)
                } else if hasError {
                    SignaSourceStatusButton(
                        mode: .failedRefresh,
                        accessibilityLabel: "Retry refresh",
                        action: {
                            Task { await model.refreshSource(id: source.id) }
                        }
                    )
                } else {
                    Button {
                        path.append(source.id)
                    } label: {
                        HStack(spacing: 8) {
                            Text("\(appCount) apps")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(SignaTheme.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(SignaTheme.base, in: Capsule())
                                .lineLimit(1)
                            SignaGlyph(name: "next", size: 14, mirrorsInRTL: true)
                                .foregroundStyle(SignaTheme.quiet)
                        }
                        .frame(minHeight: SignaTheme.minimumTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(minHeight: 48)
        }
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: SignaTheme.cardRadius, style: .continuous))
        .contextMenu {
            Button {
                #if canImport(UIKit)
                UIPasteboard.general.string = source.feedURL.absoluteString
                #endif
                copiedSourceTrigger += 1
            } label: {
                Label("Copy Source URL", systemImage: "doc.on.doc")
            }
            Button(role: .destructive) {
                pendingDeleteSource = source
            } label: {
                Label("Remove Source", systemImage: "trash")
            }
        }
    }
}
