import SignaCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// V2 Sources Home (S10, S13–S16): compact 72 pt single-row cards, zero bottom error banners,
/// trailing 30 pt spinner / crimson `!` / amber clock retry icons in independent 44x44 pt hit targets.
struct SourcesTabView: View {
    @Environment(SignaAppViewModel.self) private var model
    @State private var showingAdd = false
    @State private var selectedSourceID: String?
    @State private var selectedPendingError: PendingSourceAdd?
    @State private var pendingDeleteSource: SubscribedSource?
    @State private var compareGroup: CompareSelection?
    @State private var path = NavigationPath()
    @State private var isRefreshingAll = false
    @State private var copiedSourceTrigger = 0
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isSearchActive: Bool {
        searchFocused || !model.sourceSearchQuery.isEmpty
    }

    private func dismissSearch() {
        searchFocused = false
        withAnimation(SignaTheme.Motion.selection(reduceMotion: reduceMotion)) {
            model.sourceSearchQuery = ""
        }
    }

    private var hasAnySources: Bool {
        !model.sources.isEmpty || !model.pendingSourceAdds.isEmpty
    }

    private var isRefreshingSources: Bool {
        isRefreshingAll || !model.refreshingSourceIDs.isEmpty
    }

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

    var body: some View {
        @Bindable var model = model
        let updates = model.availableUpdates
        NavigationStack(path: $path) {
            ZStack {
                SignaPaperBackground()
                if !hasAnySources {
                    VStack(spacing: 0) {
                        sourcesRootHeader
                            .padding(.horizontal, SignaTheme.outerPadding)
                            .padding(.top, 10)
                            .padding(.bottom, 6)
                        emptyState
                    }
                } else {
                    List {
                        Section {
                            sourcesRootHeader
                                .listRowInsets(EdgeInsets(top: 10, leading: SignaTheme.outerPadding, bottom: 6, trailing: SignaTheme.outerPadding))
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)

                            searchBar
                                .listRowInsets(EdgeInsets(top: 8, leading: SignaTheme.outerPadding, bottom: 10, trailing: SignaTheme.outerPadding))
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)

                            if query.isEmpty {
                                if !updates.isEmpty {
                                    updatesRail(updates)
                                        .listRowInsets(EdgeInsets(top: 8, leading: SignaTheme.outerPadding, bottom: 10, trailing: SignaTheme.outerPadding))
                                        .listRowBackground(Color.clear)
                                        .listRowSeparator(.hidden)
                                }
                                sourcesHeaderRow
                                    .listRowInsets(EdgeInsets(top: 10, leading: SignaTheme.outerPadding, bottom: 6, trailing: SignaTheme.outerPadding))
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                            }
                        }

                        if query.isEmpty {
                            Section {
                                ForEach(model.pendingSourceAdds) { pending in
                                    pendingSourceCard(pending)
                                        .padding(.horizontal, SignaTheme.outerPadding)
                                        .padding(.vertical, 5)
                                        .listRowInsets(EdgeInsets())
                                        .listRowBackground(Color.clear)
                                        .listRowSeparator(.hidden)
                                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                            Button(role: .destructive) {
                                                model.removePendingSourceAdd(id: pending.id)
                                            } label: {
                                                Label("Remove", systemImage: "trash")
                                            }
                                            .tint(.red)
                                        }
                                }

                                ForEach(model.sources) { source in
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
                            }
                        } else {
                            searchResultsRows
                        }
                    }
                    .listStyle(.plain)
                    .listSectionSpacing(0)
                    .scrollContentBackground(.hidden)
                    .contentMargins(.bottom, 96, for: .scrollContent)
                    .scrollDismissesKeyboard(.interactively)
                    .refreshable {
                        await model.refreshAllSources()
                    }
                }
            }
            .signaBackSwipeDismiss(enabled: isSearchActive && path.isEmpty) {
                dismissSearch()
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showingAdd) {
                AddSourceSheet { existingID in
                    path.append(existingID)
                }
            }
            .sheet(item: $compareGroup) { selection in
                SourceCompareSheet(
                    bundleIdentifier: selection.bundleIdentifier,
                    candidates: selection.candidates
                ) { chosen in
                    compareGroup = nil
                    path.append(chosen)
                }
            }
            .alert(
                "Couldn’t add source",
                isPresented: Binding(
                    get: { selectedPendingError != nil },
                    set: { if !$0 { selectedPendingError = nil } }
                ),
                presenting: selectedPendingError
            ) { pending in
                Button("Retry") {
                    model.retryPendingSourceAdd(id: pending.id)
                    selectedPendingError = nil
                }
                Button("Remove", role: .destructive) {
                    model.removePendingSourceAdd(id: pending.id)
                    selectedPendingError = nil
                }
                Button("Cancel", role: .cancel) {
                    selectedPendingError = nil
                }
            } message: { pending in
                if case .failed(let reason) = pending.status {
                    Text(verbatim: "\(pending.hostname)\n\(reason)")
                } else {
                    Text(verbatim: pending.hostname)
                }
            }
            .sensoryFeedback(.success, trigger: copiedSourceTrigger)
            .navigationDestination(for: String.self) { sourceID in
                SourceDetailView(sourceID: sourceID) { appEntry in
                    path.append(appEntry)
                }
            }
            .navigationDestination(for: SourceAppNavigationTarget.self) { target in
                SourceAppDetailView(entry: target.entry)
            }
        }
    }

    private var sourcesRootHeader: some View {
        SignaRootTabHeader(title: "Sources") {
            if !model.sources.isEmpty {
                SignaRootGlassCapsule {
                    HStack(spacing: 0) {
                        Button {
                            guard !isRefreshingSources else { return }
                            isRefreshingAll = true
                            Task {
                                await model.refreshAllSources()
                                isRefreshingAll = false
                            }
                        } label: {
                            SignaGlyph(name: "refresh", size: 21)
                                .foregroundStyle(SignaTheme.primary)
                                .rotationEffect(.degrees(isRefreshingSources && !reduceMotion ? 360 : 0))
                                .animation(
                                    isRefreshingSources && !reduceMotion
                                        ? .linear(duration: 0.9).repeatForever(autoreverses: false)
                                        : .default,
                                    value: isRefreshingSources
                                )
                                .frame(width: 46, height: 46)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Refresh All")

                        Button {
                            showingAdd = true
                        } label: {
                            SignaGlyph(name: "plus", size: 19)
                                .foregroundStyle(SignaTheme.primary)
                                .frame(width: 46, height: 46)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Add Source")
                    }
                }
            } else {
                Button {
                    showingAdd = true
                } label: {
                    SignaRootGlassCircle {
                        SignaGlyph(name: "plus", size: 19)
                            .foregroundStyle(SignaTheme.primary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add Source")
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 20) {
            Spacer(minLength: 20)
            Image("v2-sources")
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 220)
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text("No sources yet")
                    .font(.title2.bold())
                    .foregroundStyle(SignaTheme.primary)
                Text("Add a community HTTPS source to browse apps and updates.")
                    .font(.subheadline)
                    .foregroundStyle(SignaTheme.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
            Button {
                showingAdd = true
            } label: {
                Text("Add Source")
            }
            .buttonStyle(SignaPrimaryCapsuleButtonStyle())
            .padding(.horizontal, 28)
            Spacer(minLength: 40)
        }
        .padding(.horizontal, SignaTheme.outerPadding)
    }

    private var searchBar: some View {
        @Bindable var model = model
        return HStack(spacing: 10) {
            SignaGlyph(name: "search", size: 17)
                .foregroundStyle(SignaTheme.quiet)
            TextField("Search sources and apps", text: $model.sourceSearchQuery)
                .font(.subheadline)
                .foregroundStyle(SignaTheme.primary)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit {
                    searchFocused = false
                }
            if !model.sourceSearchQuery.isEmpty {
                Button {
                    model.sourceSearchQuery = ""
                } label: {
                    SignaGlyph(name: "close", size: 15)
                        .foregroundStyle(SignaTheme.quiet)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .background(SignaTheme.group, in: Capsule())
        .overlay(Capsule().strokeBorder(SignaTheme.secondary.opacity(0.14), lineWidth: 0.75))
    }

    private func updatesRail(_ updates: [(entry: SourceAppEntry, existing: ImportedAppItem)]) -> some View {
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

    private var sourcesHeaderRow: some View {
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

    /// S13: exact 72 pt single-row height — zero bottom banner!
    private func pendingSourceCard(_ pending: PendingSourceAdd) -> some View {
        let isFailed: Bool = {
            if case .failed = pending.status { return true }
            return false
        }()
        return SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 12) {
            HStack(spacing: 12) {
                Image("v2-source")
                    .resizable()
                    .scaledToFill()
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(isFailed ? LocalizedStringKey("Couldn’t add source") : "Adding source…")
                        .font(.headline)
                        .foregroundStyle(SignaTheme.primary)
                        .lineLimit(1)
                    LTRIsolated(pending.hostname, monospaced: false, singleLine: true, truncation: .middle)
                        .font(.subheadline)
                        .foregroundStyle(SignaTheme.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    if isFailed { selectedPendingError = pending }
                }

                SignaSourceStatusButton(
                    mode: isFailed ? .failedAdd : .loading,
                    accessibilityLabel: isFailed ? "Retry" : "Adding source…",
                    action: {
                        if isFailed {
                            model.retryPendingSourceAdd(id: pending.id)
                        }
                    }
                )
            }
            .frame(minHeight: 48)
        }
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: SignaTheme.cardRadius, style: .continuous))
        .contextMenu {
            if isFailed {
                Button("Retry") { model.retryPendingSourceAdd(id: pending.id) }
            }
            Button("Remove", role: .destructive) { model.removePendingSourceAdd(id: pending.id) }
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

    @ViewBuilder
    private var searchResultsRows: some View {
        let matchedSources = filteredSources
        let matchedApps = model.searchableSourceApps
        let conflicts = model.sourceConflicts

        if !matchedSources.isEmpty {
            Section {
                Text("Your sources")
                    .font(.headline)
                    .foregroundStyle(SignaTheme.secondary)
                    .listRowInsets(EdgeInsets(top: 10, leading: SignaTheme.outerPadding, bottom: 4, trailing: SignaTheme.outerPadding))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                ForEach(matchedSources) { source in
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
            }
        }

        if !matchedApps.isEmpty {
            Section {
                Text("Apps")
                    .font(.headline)
                    .foregroundStyle(SignaTheme.secondary)
                    .listRowInsets(EdgeInsets(top: 12, leading: SignaTheme.outerPadding, bottom: 4, trailing: SignaTheme.outerPadding))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                ForEach(matchedApps) { entry in
                    let match = model.libraryMatch(for: entry)
                    let hasConflict = (conflicts[entry.bundleIdentifier]?.count ?? 0) > 1
                    SignaCard(cornerRadius: 20, padding: 12) {
                        HStack(spacing: 12) {
                            Button {
                                path.append(SourceAppNavigationTarget(entry: entry))
                            } label: {
                                HStack(spacing: 12) {
                                    SignaRemoteImage(url: entry.iconURL, fallbackAsset: "v2-app")
                                        .frame(width: 48, height: 48)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.name)
                                            .font(.headline)
                                            .foregroundStyle(SignaTheme.primary)
                                            .lineLimit(1)
                                        HStack(spacing: 4) {
                                            LTRIsolated("v\(entry.version)", monospaced: false, singleLine: true)
                                            Text(verbatim: "·")
                                            LTRIsolated(entry.sourceHostname, monospaced: false, singleLine: true, truncation: .middle)
                                        }
                                        .font(.caption)
                                        .foregroundStyle(SignaTheme.secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if hasConflict, let candidates = conflicts[entry.bundleIdentifier] {
                                Button("Compare") {
                                    compareGroup = CompareSelection(
                                        bundleIdentifier: entry.bundleIdentifier,
                                        candidates: candidates
                                    )
                                }
                                .buttonStyle(SignaTintedPillButtonStyle(
                                    foreground: SignaTheme.caution,
                                    background: SignaTheme.cautionBg
                                ))
                            } else {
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
                    }
                    .listRowInsets(EdgeInsets(top: 5, leading: SignaTheme.outerPadding, bottom: 5, trailing: SignaTheme.outerPadding))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
        }

        if matchedSources.isEmpty && matchedApps.isEmpty {
            SignaCard(cornerRadius: 20, padding: 20) {
                VStack(spacing: 6) {
                    Text("No matches")
                        .font(.headline)
                        .foregroundStyle(SignaTheme.primary)
                    Text("Try a different app name, Bundle ID, or source hostname.")
                        .font(.footnote)
                        .foregroundStyle(SignaTheme.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
            }
            .listRowInsets(EdgeInsets(top: 8, leading: SignaTheme.outerPadding, bottom: 8, trailing: SignaTheme.outerPadding))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }
}

struct SourceAppNavigationTarget: Hashable {
    let entry: SourceAppEntry

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry.id == rhs.entry.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(entry.id)
    }
}

private struct CompareSelection: Identifiable {
    var id: String { bundleIdentifier }
    let bundleIdentifier: String
    let candidates: [SourceAppCandidate]
}
