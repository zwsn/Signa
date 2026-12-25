import SignaCore
import SwiftUI
import UniformTypeIdentifiers

/// V2 Apps Tab (B10–B12): strictly disjoint `Library` (unsigned only) vs `Signed` (verified only).
/// Tapping `Sign` pushes full-screen `SignAppView` (tab bar hidden).
struct AppsTabView: View {
    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSearching = false
    @State private var preSearchFilter: AppLibraryFilter?
    @State private var searchQuery = ""
    @State private var activeSheet: ActiveSheet?
    @State private var pendingImportError: ImportAlertMessage?
    @State private var importError: ImportAlertMessage?
    @State private var pendingDeleteApp: ImportedAppItem?
    @State private var path = NavigationPath()
    @FocusState private var searchFocused: Bool
    @Namespace private var searchMorphNamespace

    private var searchTransitionAnimation: Animation {
        reduceMotion
            ? .easeInOut(duration: 0.12)
            : .timingCurve(0.22, 1, 0.36, 1, duration: 0.32)
    }

    private func enterSearch() {
        preSearchFilter = model.libraryFilter
        searchQuery = ""
        withAnimation(searchTransitionAnimation) {
            isSearching = true
        }
        searchFocused = true
    }

    private func dismissSearch() {
        searchFocused = false
        let restoreFilter = preSearchFilter
        preSearchFilter = nil
        withAnimation(searchTransitionAnimation) {
            isSearching = false
            searchQuery = ""
            if let restoreFilter {
                model.libraryFilter = restoreFilter
            }
        }
    }

    private enum ActiveSheet: String, Identifiable {
        case filePicker
        case urlImporter

        var id: String { rawValue }
    }

    private enum ImportAlertMessage {
        case localized(LocalizedStringKey)
        case verbatim(String)
    }

    private static let ipaContentTypes: [UTType] = {
        var types: [UTType] = []
        for candidate in [UTType("com.apple.itunes.ipa"), UTType(filenameExtension: "ipa")] {
            if let candidate, !types.contains(candidate) {
                types.append(candidate)
            }
        }
        return types
    }()

    private var libraryCount: Int {
        model.apps.filter { !$0.isSigned }.count
    }

    private var signedCount: Int {
        model.apps.filter(\.isSigned).count
    }

    private var displayedApps: [ImportedAppItem] {
        let pool = model.filteredApps
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return pool }
        return pool.filter {
            $0.displayName.lowercased().contains(q)
                || $0.bundleIdentifier.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack(alignment: .top) {
                SignaPaperBackground()
                // Keep browse hierarchy mounted behind search so scroll position survives Cancel/back-swipe.
                List {
                    Section {
                        segmentedSwitcher
                            .listRowInsets(EdgeInsets(top: 8, leading: SignaTheme.outerPadding, bottom: 8, trailing: SignaTheme.outerPadding))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)

                        if model.libraryFilter == .library, let activeImport = model.activeIPAImport {
                            SignaImportingIPACard(progress: activeImport) {
                                model.cancelActiveIPAImport()
                            }
                            .listRowInsets(EdgeInsets(top: 8, leading: SignaTheme.outerPadding, bottom: 8, trailing: SignaTheme.outerPadding))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        }

                        if model.filteredApps.isEmpty {
                            AppsEmptyStateView(
                                filter: model.libraryFilter,
                                isImporting: model.libraryFilter == .library && model.activeIPAImport != nil
                            ) {
                                activeSheet = .filePicker
                            }
                            .listRowInsets(EdgeInsets(top: 8, leading: SignaTheme.outerPadding, bottom: 8, trailing: SignaTheme.outerPadding))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        }
                    }

                    if !model.filteredApps.isEmpty {
                        Section {
                            ForEach(model.filteredApps) { app in
                                appRow(app)
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .listSectionSpacing(0)
                .scrollContentBackground(.hidden)
                .contentMargins(.top, 64, for: .scrollContent)
                .contentMargins(.top, 64, for: .scrollIndicators)
                .contentMargins(.bottom, 96, for: .scrollContent)
                .signaBlankAreaHorizontalSwipe(
                    enabled: !isSearching,
                    hasRowSection: !model.filteredApps.isEmpty,
                    rowSectionIndex: 1,
                    onSwipeLeft: {
                        let target: AppLibraryFilter = (layoutDirection == .rightToLeft) ? .library : .signed
                        switchFilter(to: target)
                    },
                    onSwipeRight: {
                        let target: AppLibraryFilter = (layoutDirection == .rightToLeft) ? .signed : .library
                        switchFilter(to: target)
                    }
                )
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
                    title: "Apps",
                    prompt: "Search apps",
                    canSearch: !model.apps.isEmpty,
                    isSearching: isSearching,
                    query: $searchQuery,
                    searchFocused: $searchFocused,
                    morphID: "apps-search-pill",
                    namespace: searchMorphNamespace,
                    onDismissSearch: dismissSearch,
                    restingTrailingReservedWidth: !model.apps.isEmpty ? 110 : 60,
                    restingCapsuleContent: {
                        appsHeaderCapsuleButtons
                    },
                    emptyTrailing: {
                        importCircleMenuButton
                    }
                )
            }
            .onChange(of: model.apps.isEmpty) { _, isEmpty in
                if isEmpty && isSearching {
                    dismissSearch()
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(isSearching ? .hidden : .visible, for: .tabBar)
            .sheet(item: $activeSheet, onDismiss: flushPendingImportError) { sheet in
                switch sheet {
                case .filePicker:
                    #if canImport(UIKit)
                    SignaDocumentPicker(
                        contentTypes: Self.ipaContentTypes,
                        allowsMultipleSelection: false,
                        stagingPrefix: "SignaIPAPick",
                        onPicked: { stagedURLs, stagingDir in
                            handleStagedIPAImport(stagedURLs: stagedURLs, stagingDir: stagingDir)
                        },
                        onFailure: { error in
                            if (error as? CocoaError)?.code != .userCancelled {
                                pendingImportError = .verbatim(error.localizedDescription)
                            }
                            activeSheet = nil
                        },
                        onCancel: {
                            activeSheet = nil
                        }
                    )
                    .ignoresSafeArea()
                    #endif
                case .urlImporter:
                    IPAURLSheet()
                        .presentationDetents([.medium])
                }
            }
            .onChange(of: model.lastIPAImportFailure) { _, failure in
                guard let failure else { return }
                let message: ImportAlertMessage = switch failure {
                case .invalidIPA:
                    .localized("This IPA is invalid or unsupported. Choose a different file.")
                case .downloadFailed:
                    .localized("Couldn’t download this IPA. Check the HTTPS URL and try again.")
                case .fileImportFailed:
                    .localized("Couldn’t import this IPA. Check the file and available storage.")
                }
                if activeSheet != nil {
                    pendingImportError = message
                } else {
                    importError = message
                }
                model.lastIPAImportFailure = nil
            }
            .alert(
                "Import failed",
                isPresented: Binding(
                    get: { importError != nil },
                    set: { if !$0 { importError = nil } }
                )
            ) {
                Button("Done", role: .cancel) { importError = nil }
            } message: {
                switch importError {
                case .localized(let key):
                    Text(key)
                case .verbatim(let text):
                    Text(verbatim: text)
                case nil:
                    Text(verbatim: "")
                }
            }
            .navigationDestination(for: AppsDestination.self) { dest in
                switch dest {
                case .sign(let app):
                    SignAppView(app: app) { signedCopy in
                        model.libraryFilter = .signed
                        path.removeLast(path.count)
                        path.append(AppsDestination.install(signedCopy))
                    }
                case .install(let signedApp):
                    LocalInstallView(app: signedApp)
                }
            }
        }
    }

    private var appsHeaderCapsuleButtons: some View {
        HStack(spacing: 0) {
            Button(action: enterSearch) {
                SignaGlyph(name: "search", size: 18)
                    .foregroundStyle(SignaTheme.primary)
                    .frame(width: 46, height: 46)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Search")

            Menu {
                Button {
                    activeSheet = .filePicker
                } label: {
                    Label("Import from Files", systemImage: "folder")
                }
                Button {
                    activeSheet = .urlImporter
                } label: {
                    Label("Import from HTTPS URL", systemImage: "link")
                }
            } label: {
                SignaGlyph(name: "plus", size: 19)
                    .foregroundStyle(SignaTheme.primary)
                    .frame(width: 46, height: 46)
                    .contentShape(Rectangle())
            }
            .tint(SignaTheme.primary)
            .accessibilityLabel("Import IPA")
        }
    }

    private var importCircleMenuButton: some View {
        Menu {
            Button {
                activeSheet = .filePicker
            } label: {
                Label("Import from Files", systemImage: "folder")
            }
            Button {
                activeSheet = .urlImporter
            } label: {
                Label("Import from HTTPS URL", systemImage: "link")
            }
        } label: {
            SignaRootGlassCircle {
                SignaGlyph(name: "plus", size: 19)
                    .foregroundStyle(SignaTheme.primary)
            }
        }
        .tint(SignaTheme.primary)
        .accessibilityLabel("Import IPA")
    }

    private func appRow(_ app: ImportedAppItem) -> some View {
        AppRowView(
            app: app,
            onPrimaryAction: {
                if app.isSigned {
                    path.append(AppsDestination.install(app))
                } else {
                    path.append(AppsDestination.sign(app))
                }
            },
            onDelete: { pendingDeleteApp = app }
        )
        .padding(.horizontal, SignaTheme.outerPadding)
        .padding(.vertical, 5)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                pendingDeleteApp = app
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .tint(.red)
        }
        .confirmationDialog(
            "Delete this app?",
            isPresented: Binding(
                get: { pendingDeleteApp?.id == app.id },
                set: { if !$0 && pendingDeleteApp?.id == app.id { pendingDeleteApp = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                model.removeApp(id: app.id)
                pendingDeleteApp = nil
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteApp = nil
            }
        } message: {
            Text("This removes the IPA package from Signa.")
        }
    }

    private func searchAppRow(_ app: ImportedAppItem) -> some View {
        AppRowView(
            app: app,
            onPrimaryAction: {
                if app.isSigned {
                    path.append(AppsDestination.install(app))
                } else {
                    path.append(AppsDestination.sign(app))
                }
            },
            onDelete: { pendingDeleteApp = app }
        )
        .confirmationDialog(
            "Delete this app?",
            isPresented: Binding(
                get: { pendingDeleteApp?.id == app.id },
                set: { if !$0 && pendingDeleteApp?.id == app.id { pendingDeleteApp = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                model.removeApp(id: app.id)
                pendingDeleteApp = nil
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteApp = nil
            }
        } message: {
            Text("This removes the IPA package from Signa.")
        }
    }

    private var searchOverlay: some View {
        let hasQuery = !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return ZStack(alignment: .top) {
            SignaPaperBackground()

            ScrollView {
                VStack(spacing: 13) {
                    segmentedSwitcher

                    if displayedApps.isEmpty {
                        if hasQuery {
                            SignaSearchEmptyStateView(
                                title: "No matching apps",
                                subtitle: "Try another app name or Bundle ID."
                            )
                            .padding(.top, 20)
                        } else {
                            AppsEmptyStateView(
                                filter: model.libraryFilter,
                                isImporting: model.libraryFilter == .library && model.activeIPAImport != nil
                            ) {
                                activeSheet = .filePicker
                            }
                        }
                    } else {
                        LazyVStack(spacing: 10) {
                            ForEach(displayedApps) { app in
                                searchAppRow(app)
                            }
                        }
                    }
                }
                .padding(.horizontal, SignaTheme.outerPadding)
                .padding(.top, 72)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private var segmentedSwitcher: some View {
        HStack(spacing: 6) {
            filterSegment(filter: .library, title: "Library", count: libraryCount)
            filterSegment(filter: .signed, title: "Signed", count: signedCount)
        }
        .padding(4)
        .background(SignaTheme.group, in: Capsule())
        .overlay(Capsule().strokeBorder(SignaTheme.secondary.opacity(0.12), lineWidth: 0.75))
    }

    private func switchFilter(to target: AppLibraryFilter) {
        guard model.libraryFilter != target else { return }
        SignaHaptics.selection()
        if isSearching {
            withAnimation(SignaTheme.Motion.selection(reduceMotion: reduceMotion)) {
                model.libraryFilter = target
            }
        } else {
            searchFocused = false
            withAnimation(SignaTheme.Motion.selection(reduceMotion: reduceMotion)) {
                model.libraryFilter = target
                searchQuery = ""
            }
        }
    }

    private func filterSegment(filter: AppLibraryFilter, title: LocalizedStringKey, count: Int) -> some View {
        let selected = model.libraryFilter == filter
        return Button {
            switchFilter(to: filter)
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(verbatim: "\(count)")
                    .font(.caption.bold())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        selected ? SignaTheme.tint : SignaTheme.base,
                        in: Capsule()
                    )
            }
            .foregroundStyle(selected ? SignaTheme.ink : SignaTheme.secondary)
            .frame(maxWidth: .infinity, minHeight: 38)
            .background(selected ? SignaTheme.tint.opacity(0.65) : .clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func handleStagedIPAImport(stagedURLs: [URL], stagingDir: URL) {
        guard let url = stagedURLs.first else {
            try? FileManager.default.removeItem(at: stagingDir)
            activeSheet = nil
            return
        }
        guard url.pathExtension.lowercased() == "ipa" else {
            try? FileManager.default.removeItem(at: stagingDir)
            pendingImportError = .localized("Choose a file with the .ipa extension.")
            activeSheet = nil
            return
        }
        if isSearching {
            searchFocused = false
            preSearchFilter = nil
            withAnimation(searchTransitionAnimation) {
                isSearching = false
                searchQuery = ""
            }
        }
        model.startBackgroundIPAImport(
            from: url,
            moveStagedFile: true,
            cleanupDirectory: stagingDir
        )
        activeSheet = nil
    }

    private func flushPendingImportError() {
        guard let pending = pendingImportError else { return }
        pendingImportError = nil
        importError = pending
    }
}

/// V2.1 Inline Importing IPA Card (U03L / U03D):
/// Live streaming progress during copy/download; hides numeric readout during package inspection.
private struct SignaImportingIPACard: View {
    let progress: IPAImportProgress
    let onCancel: () -> Void
    @State private var spinning = false
    @State private var sweepOffset: CGFloat = -0.35
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let formatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        return f
    }()

    var body: some View {
        SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 14) {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    thumbnailRing
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Importing IPA")
                            .font(.headline)
                            .foregroundStyle(SignaTheme.primary)
                            .lineLimit(1)
                        LTRIsolated(progress.fileName, monospaced: true, singleLine: true, truncation: .middle)
                            .font(.caption)
                            .foregroundStyle(SignaTheme.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if progress.canCancel {
                        Button("Cancel", action: onCancel)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(SignaTheme.ink)
                            .frame(minWidth: SignaTheme.minimumTarget, minHeight: SignaTheme.minimumTarget)
                            .contentShape(Rectangle())
                            .buttonStyle(.plain)
                    }
                }

                VStack(spacing: 6) {
                    HStack {
                        if progress.stage == .inspecting {
                            Text("Inspecting package…")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(SignaTheme.ink)
                            Spacer()
                        } else if let fraction = progress.fractionCompleted {
                            Text("\(Int((fraction * 100).rounded()))%")
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(SignaTheme.ink)
                            Spacer()
                            LTRIsolated(
                                "\(Self.formatter.string(fromByteCount: progress.bytesCompleted)) / \(Self.formatter.string(fromByteCount: progress.totalBytesExpected))",
                                monospaced: false,
                                singleLine: true
                            )
                            .font(.caption.weight(.medium))
                            .foregroundStyle(SignaTheme.secondary)
                        } else {
                            LTRIsolated(
                                Self.formatter.string(fromByteCount: progress.bytesCompleted),
                                monospaced: false,
                                singleLine: true
                            )
                            .font(.caption.weight(.medium))
                            .foregroundStyle(SignaTheme.secondary)
                            Spacer()
                        }
                    }
                    progressBar
                }
            }
            .frame(minHeight: 87)
        }
    }

    private var thumbnailRing: some View {
        ZStack {
            Circle()
                .stroke(
                    SignaTheme.tint,
                    style: (reduceMotion && progress.fractionCompleted == nil)
                        ? StrokeStyle(lineWidth: 3, dash: [4, 4])
                        : StrokeStyle(lineWidth: 3)
                )
            if let fraction = progress.fractionCompleted {
                Circle()
                    .trim(from: 0, to: max(0.05, fraction))
                    .stroke(SignaTheme.ink, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            } else if !reduceMotion {
                Circle()
                    .trim(from: 0, to: 0.30)
                    .stroke(SignaTheme.ink, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(spinning ? 360 : -90))
                    .animation(.linear(duration: 1.75).repeatForever(autoreverses: false), value: spinning)
                    .onAppear { spinning = true }
                    .onDisappear { spinning = false }
            }
            Image("v2-app")
                .resizable()
                .scaledToFill()
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
        }
        .frame(width: 54, height: 54)
    }

    private var progressBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                if reduceMotion && progress.fractionCompleted == nil {
                    Capsule()
                        .stroke(SignaTheme.ink.opacity(0.45), style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                        .frame(height: 6)
                } else {
                    Capsule()
                        .fill(SignaTheme.tint)
                        .frame(height: 6)
                    if let fraction = progress.fractionCompleted {
                        Capsule()
                            .fill(SignaTheme.ink)
                            .frame(width: max(6, geo.size.width * fraction), height: 6)
                    } else if !reduceMotion {
                        Capsule()
                            .fill(SignaTheme.ink)
                            .frame(width: max(36, geo.size.width * 0.34), height: 6)
                            .offset(x: geo.size.width * sweepOffset)
                            .animation(.easeInOut(duration: 1.8).repeatForever(autoreverses: false), value: sweepOffset)
                            .onAppear { sweepOffset = 1.0 }
                            .onDisappear { sweepOffset = -0.35 }
                    }
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 6)
    }
}

enum AppsDestination: Hashable {
    case sign(ImportedAppItem)
    case install(ImportedAppItem)

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.sign(let a), .sign(let b)), (.install(let a), .install(let b)):
            return a.id == b.id
        default:
            return false
        }
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case .sign(let app):
            hasher.combine(0)
            hasher.combine(app.id)
        case .install(let app):
            hasher.combine(1)
            hasher.combine(app.id)
        }
    }
}
