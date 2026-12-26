import SignaCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// V2 Sources Home (S10, S13–S16): compact 72 pt single-row cards, zero bottom error banners,
/// trailing 30 pt spinner / crimson `!` / amber clock retry icons in independent 44x44 pt hit targets.
struct SourcesTabView: View {
    @Environment(SignaAppViewModel.self) var model
    @State private var showingAdd = false
    @State private var selectedSourceID: String?
    @State private var selectedPendingError: PendingSourceAdd?
    @State var pendingDeleteSource: SubscribedSource?
    @State private var compareGroup: CompareSelection?
    @State var path = NavigationPath()
    @State private var isRefreshingAll = false
    @State var copiedSourceTrigger = 0
    @State private var isSearching = false
    @FocusState private var searchFocused: Bool
    @Namespace private var searchMorphNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var searchTransitionAnimation: Animation {
        reduceMotion
            ? .easeInOut(duration: 0.12)
            : .timingCurve(0.22, 1, 0.36, 1, duration: 0.32)
    }

    private func enterSearch() {
        model.sourceSearchQuery = ""
        withAnimation(searchTransitionAnimation) {
            isSearching = true
        }
        searchFocused = true
    }

    private func dismissSearch() {
        searchFocused = false
        withAnimation(searchTransitionAnimation) {
            isSearching = false
            model.sourceSearchQuery = ""
        }
    }

    private var hasAnySources: Bool {
        !model.sources.isEmpty || !model.pendingSourceAdds.isEmpty
    }

    private var isRefreshingSources: Bool {
        isRefreshingAll || !model.refreshingSourceIDs.isEmpty
    }

    var body: some View {
        @Bindable var model = model
        let updates = model.availableUpdates
        NavigationStack(path: $path) {
            ZStack(alignment: .top) {
                SignaPaperBackground()
                // Keep browse hierarchy mounted behind search so vertical & Updates horizontal offsets stay intact.
                Group {
                    if !hasAnySources {
                        emptyState
                            .padding(.top, 64)
                    } else {
                        List {
                            Section {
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
                                    subscribedSourceRow(source)
                                }
                            }
                        }
                        .listStyle(.plain)
                        .listSectionSpacing(0)
                        .scrollContentBackground(.hidden)
                        .contentMargins(.top, 64, for: .scrollContent)
                        .contentMargins(.top, 64, for: .scrollIndicators)
                        .contentMargins(.bottom, 96, for: .scrollContent)
                        .refreshable {
                            await model.refreshAllSources()
                        }
                    }
                }
                .opacity(isSearching ? 0 : 1)
                .allowsHitTesting(!isSearching)
                .accessibilityHidden(isSearching)

                if isSearching {
                    searchOverlay
                        .signaBackSwipeDismiss(enabled: isSearching && path.isEmpty) {
                            dismissSearch()
                        }
                        .transition(.opacity)
                }

                SignaRootExpandableSearchHeader(
                    title: "Sources",
                    prompt: "Search sources and apps",
                    canSearch: !model.sources.isEmpty,
                    isSearching: isSearching,
                    query: $model.sourceSearchQuery,
                    searchFocused: $searchFocused,
                    morphID: "sources-search-pill",
                    namespace: searchMorphNamespace,
                    onDismissSearch: dismissSearch,
                    restingTrailingReservedWidth: !model.sources.isEmpty ? 156 : 60,
                    restingCapsuleContent: {
                        sourcesHeaderCapsuleButtons
                    },
                    emptyTrailing: {
                        addSourceCircleButton
                    }
                )
            }
            .onChange(of: model.sources.isEmpty) { _, isEmpty in
                if isEmpty && isSearching {
                    dismissSearch()
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(isSearching ? .hidden : .visible, for: .tabBar)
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

    private var sourcesHeaderCapsuleButtons: some View {
        HStack(spacing: 0) {
            Button(action: enterSearch) {
                SignaGlyph(name: "search", size: 18)
                    .foregroundStyle(SignaTheme.primary)
                    .frame(width: 46, height: 46)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Search")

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

    private var addSourceCircleButton: some View {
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

    func searchAppResultCard(
        entry: SourceAppEntry,
        match: SourceLibraryMatch,
        hasConflict: Bool,
        candidates: [SourceAppCandidate]?,
        bundleIDOnlyHit: Bool
    ) -> some View {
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
                            if bundleIDOnlyHit {
                                LTRIsolated(entry.bundleIdentifier, monospaced: true, singleLine: true, truncation: .middle)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(SignaTheme.ink)
                            }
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

                if hasConflict, let candidates {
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
