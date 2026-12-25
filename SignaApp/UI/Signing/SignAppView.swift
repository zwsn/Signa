import PhotosUI
import SignaCore
import SwiftUI
import UniformTypeIdentifiers

/// V2 Full-Screen Signing Page (B20–B23):
/// - Pushed full-screen page (tab bar hidden, NO sheet grabber, NO close X).
/// - Bare 72 pt rounded App Icon + compact bottom-trailing camera badge ONLY (NO frame, NO "Change" button).
/// - NO Version field, NO "Advanced" drawer, NO Compression picker, NO "App Details".
/// - Direct Plugins (.dylib) card with empty & removable injected pill states.
struct SignAppView: View {
    let app: ImportedAppItem
    let onVerifiedInstall: (ImportedAppItem) -> Void

    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: SigningDraft
    @State private var pickedIcon: PhotosPickerItem?
    @State private var processingIcon = false
    @State private var activeSheet: ActiveSheet?
    @State private var stagedDylibDirectories: [URL] = []
    @State private var showingProgress = false
    @State private var startingGlobalOptions: SigningOptions = SigningOptions()
    @State private var didSnapshotGlobalOptions = false
    @State private var embeddedDylibs: [EmbeddedDylibInfo] = []
    @State private var iconError: LocalizedStringKey?
    @State private var dylibError: LocalizedStringKey?
    @FocusState private var focus: Field?
    @Environment(\.colorSchemeContrast) private var contrast

    private enum Field { case name, bundle }
    private enum ActiveSheet: String, Identifiable {
        case certPicker
        case addCert
        case signingOptions
        case dylibPicker

        var id: String { rawValue }
    }
    private static let dylibContentTypes: [UTType] = {
        var types: [UTType] = []
        for candidate in [UTType("com.apple.mach-o-dylib"), UTType(filenameExtension: "dylib")] {
            if let candidate, !types.contains(candidate) {
                types.append(candidate)
            }
        }
        return types
    }()

    init(app: ImportedAppItem, onVerifiedInstall: @escaping (ImportedAppItem) -> Void) {
        self.app = app
        self.onVerifiedInstall = onVerifiedInstall
        _draft = State(initialValue: SigningDraft(app: app))
    }

    private var showSigningOptionsDot: Bool {
        draft.signingOptions.enabledCount > 0 || draft.signingOptions != startingGlobalOptions
    }

    private var plan: SigningPlan {
        SigningPlan(
            app: app,
            draft: draft,
            identity: model.selectedIdentity,
            selectedProfile: model.selectedProfile,
            deviceID: model.knownDeviceUDID,
            defaultCompression: model.defaultCompression
        )
    }

    var body: some View {
        let current = plan
        ZStack {
            SignaPaperBackground()
            ScrollView {
                VStack(spacing: 14) {
                    identityEditorCard
                    certificateCard(plan: current)
                    profileAndExtensionsCard(plan: current)
                    pluginsCard
                    if let issue = current.issue {
                        HStack(spacing: 8) {
                            SignaGlyph(name: "alert", size: 16)
                            Text(issue.message)
                                .font(.footnote.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(issue == .missingIdentity || issue == .missingProfile ? SignaTheme.caution : SignaTheme.block)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            (issue == .missingIdentity || issue == .missingProfile ? SignaTheme.cautionBg : SignaTheme.blockBg),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                    }
                    if let iconError {
                        Text(iconError)
                            .font(.footnote)
                            .foregroundStyle(SignaTheme.block)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, SignaTheme.outerPadding)
                .padding(.top, 12)
                .padding(.bottom, 108)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("Sign App")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .signaInteractivePop()
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                SignaToolbarIconButton(
                    glyph: "back",
                    size: 18,
                    mirrorsInRTL: true,
                    accessibilityLabel: "Back"
                ) {
                    cleanupStagedDylibsIfIdle()
                    dismiss()
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                signingOptionsToolbarButton
            }
        }
        .onChange(of: model.selectedIdentityID) { _, _ in
            draft.preferWildcardOverride = nil
            draft.removeExtensionsOverride = nil
        }
        .onChange(of: model.selectedProfileUUID) { _, newUUID in
            guard let newUUID,
                  let identity = model.selectedIdentity,
                  let chosen = identity.profiles.first(where: { $0.uuid == newUUID })
            else { return }
            draft.preferWildcardOverride = chosen.isWildcard
            draft.removeExtensionsOverride = chosen.isWildcard ? false : true
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Button {
                    guard !model.isSigningInProgress,
                          let request = current.makeRequest(compressionMode: model.defaultCompression)
                    else { return }
                    if model.activeSigningJob != nil {
                        model.dismissActiveSigningJob()
                    }
                    focus = nil
                    showingProgress = true
                    Task { await model.startSigning(request) }
                } label: {
                    Text("Sign App")
                }
                .buttonStyle(SignaPrimaryCapsuleButtonStyle())
                .disabled(processingIcon || current.issue != nil || model.isSigningInProgress)
                .padding(.horizontal, SignaTheme.outerPadding)
                .padding(.vertical, 12)
            }
            .background(
                LinearGradient(
                    colors: [SignaTheme.base.opacity(0), SignaTheme.base.opacity(0.95), SignaTheme.base],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .certPicker:
                SigningCertificatePickerSheet()
            case .addCert:
                CertificateImportSheet()
            case .signingOptions:
                SigningOptionsOverrideSheet(
                    appliedOptions: $draft.signingOptions,
                    startingSnapshot: startingGlobalOptions
                )
            case .dylibPicker:
                #if canImport(UIKit)
                SignaDocumentPicker(
                    contentTypes: Self.dylibContentTypes,
                    allowsMultipleSelection: true,
                    stagingPrefix: "SignaDylibPick",
                    onPicked: { stagedURLs, stagingDir in
                        handleStagedDylibSelection(stagedURLs: stagedURLs, stagingDir: stagingDir)
                    },
                    onFailure: { error in
                        if (error as? CocoaError)?.code != .userCancelled {
                            dylibError = "Please choose .dylib plugin files."
                        }
                        activeSheet = nil
                    },
                    onCancel: {
                        activeSheet = nil
                    }
                )
                .ignoresSafeArea()
                #endif
            }
        }
        .navigationDestination(isPresented: $showingProgress) {
            SigningProgressView(
                app: app,
                onChooseProfile: {
                    showingProgress = false
                    model.dismissActiveSigningJob()
                    if model.identities.isEmpty {
                        activeSheet = .addCert
                    } else {
                        activeSheet = .certPicker
                    }
                },
                onInstallVerified: { signedItem in
                    showingProgress = false
                    onVerifiedInstall(signedItem)
                },
                onBackToApps: {
                    showingProgress = false
                    model.dismissActiveSigningJob()
                    cleanupStagedDylibsIfIdle()
                    dismiss()
                },
                onEditSigning: {
                    showingProgress = false
                    model.dismissActiveSigningJob()
                }
            )
        }
        .onAppear {
            if !didSnapshotGlobalOptions {
                let snapshot = model.defaultSigningOptions
                startingGlobalOptions = snapshot
                draft.signingOptions = snapshot
                didSnapshotGlobalOptions = true
            }
            if !showingProgress && !model.isSigningInProgress && !model.isServingLocalOTA {
                model.dismissActiveSigningJob()
            }
        }
        .task(id: pickedIcon) {
            await loadSelectedIcon()
        }
        .task(id: app.id) {
            let url = app.ipaURL
            let found = (try? await Task.detached(priority: .userInitiated) {
                try IPAInspector.inspectEmbeddedDylibs(ipaURL: url)
            }.value) ?? []
            if !Task.isCancelled {
                embeddedDylibs = found
            }
        }
    }

    private var signingOptionsToolbarButton: some View {
        let enabledCount = draft.signingOptions.enabledCount
        let diffCount = draft.signingOptions.differenceCount(from: startingGlobalOptions)
        let showsDot = showSigningOptionsDot

        return Group {
            if #available(iOS 26, *) {
                Button {
                    focus = nil
                    activeSheet = .signingOptions
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image("v2-glyph-gear")
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 24, height: 24)
                        if showsDot {
                            Circle()
                                .fill(SignaTheme.ink)
                                .frame(width: 9, height: 9)
                                .overlay(
                                    Circle()
                                        .strokeBorder(SignaTheme.group, lineWidth: contrast == .increased ? 2.2 : 2)
                                )
                                .offset(x: 3, y: -2)
                        }
                    }
                    .frame(width: 30, height: 30)
                }
                .tint(SignaTheme.primary)
            } else {
                SignaCircularGlassButton(
                    action: {
                        focus = nil
                        activeSheet = .signingOptions
                    },
                    accessibilityLabel: "Signing Options"
                ) {
                    ZStack(alignment: .topTrailing) {
                        SignaGlyph(name: "gear", size: 22)
                        if showsDot {
                            Circle()
                                .fill(SignaTheme.ink)
                                .frame(width: 9, height: 9)
                                .overlay(
                                    Circle()
                                        .strokeBorder(SignaTheme.group, lineWidth: contrast == .increased ? 2.2 : 2)
                                )
                                .offset(x: 3, y: -2)
                        }
                    }
                }
            }
        }
        .accessibilityLabel("Signing Options")
        .accessibilityValue(Text("\(enabledCount) enabled, \(diffCount) modified"))
    }

    /// V2.1 Variant B: Bare rounded 72 pt App Icon + camera badge aligned cleanly beside above-well labeled fields.
    private var identityEditorCard: some View {
        let appItem = app
        let iconOverride = draft.icon
        return SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 14) {
            VStack(spacing: 12) {
                HStack(alignment: .bottom, spacing: 14) {
                    PhotosPicker(selection: $pickedIcon, matching: .images) {
                        ZStack(alignment: .bottomTrailing) {
                            AppIconView(app: appItem, size: 72, overrideIcon: iconOverride)
                            ZStack {
                                Circle()
                                    .fill(SignaTheme.primaryCapsule)
                                    .frame(width: 26, height: 26)
                                    .overlay(Circle().strokeBorder(SignaTheme.group, lineWidth: 2))
                                SignaGlyph(name: "photo", size: 13)
                                    .foregroundStyle(SignaTheme.onInk)
                            }
                            .offset(x: 4, y: 4)
                        }
                        .frame(width: 76, height: 76)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Edit app icon")
                    .contextMenu {
                        if draft.icon != nil {
                            Button("Restore Original Icon") { draft.icon = nil }
                        }
                    }

                    SignaRecessedField(
                        label: "App Name",
                        text: $draft.displayName,
                        placeholder: "App Name",
                        isFocused: focus == .name
                    )
                    .focused($focus, equals: .name)
                    .submitLabel(.next)
                    .onSubmit { focus = .bundle }
                }

                SignaRecessedField(
                    label: "Bundle ID",
                    text: $draft.bundleID,
                    placeholder: "com.example.app",
                    isFocused: focus == .bundle,
                    isTechnical: true
                ) {
                    Button {
                        draft.clone(avoiding: model.apps)
                    } label: {
                        HStack(spacing: 4) {
                            SignaGlyph(name: "copy", size: 13)
                            Text("Clone")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SignaTheme.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(SignaTheme.tint, in: Capsule())
                        .frame(minHeight: 34)
                    }
                    .buttonStyle(.plain)
                }
                .focused($focus, equals: .bundle)
                .submitLabel(.done)
                .onSubmit { focus = nil }
            }
        }
    }

    private func certificateCard(plan current: SigningPlan) -> some View {
        SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 14) {
            Button {
                focus = nil
                if model.identities.isEmpty {
                    activeSheet = .addCert
                } else {
                    activeSheet = .certPicker
                }
            } label: {
                HStack(spacing: 12) {
                    Image("v2-credential")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 40, height: 40)
                        .accessibilityHidden(true)

                    if let identity = model.selectedIdentity {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Certificate")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(SignaTheme.secondary)
                            Text(verbatim: identity.commonName)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(SignaTheme.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if let notAfter = identity.notAfter {
                            let days = max(0, Calendar.current.dateComponents([.day], from: .now, to: notAfter).day ?? 0)
                            Text("\(days) d")
                                .font(.caption.bold())
                                .foregroundStyle(days > 14 ? SignaTheme.pass : SignaTheme.caution)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(days > 14 ? SignaTheme.passBg : SignaTheme.cautionBg, in: Capsule())
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Certificate")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(SignaTheme.secondary)
                            Text("Add Certificate")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(SignaTheme.ink)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    SignaGlyph(name: "next", size: 15, mirrorsInRTL: true)
                        .foregroundStyle(SignaTheme.quiet)
                }
                .frame(minHeight: SignaTheme.minimumTarget)
            }
            .buttonStyle(.plain)
        }
    }

    private func profileAndExtensionsCard(plan current: SigningPlan) -> some View {
        SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Profile")
                        .font(.headline)
                        .foregroundStyle(SignaTheme.primary)
                    Spacer()
                    if let profile = current.effectiveProfile {
                        Text("\(profile.entitlementKeys.count) entitlements")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(SignaTheme.secondary)
                    }
                }

                if current.hasBothProfileKinds {
                    HStack(spacing: 6) {
                        profileSegment(
                            title: "Full Entitlements",
                            selected: current.effectiveProfile?.isWildcard == false
                        ) {
                            draft.preferWildcardOverride = false
                            draft.removeExtensionsOverride = true
                        }
                        profileSegment(
                            title: "Wildcard",
                            selected: current.effectiveProfile?.isWildcard == true
                        ) {
                            draft.preferWildcardOverride = true
                            draft.removeExtensionsOverride = false
                        }
                    }
                    .padding(4)
                    .background(SignaTheme.base, in: Capsule())
                } else if let profile = current.effectiveProfile {
                    HStack(spacing: 8) {
                        Text(CertificatePresentation.kind(profile))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(SignaTheme.ink)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(SignaTheme.tint, in: Capsule())
                        LTRIsolated(profile.bundleIdentifierPattern, monospaced: true, singleLine: true)
                            .font(.caption)
                            .foregroundStyle(SignaTheme.secondary)
                    }
                } else {
                    Button {
                        activeSheet = .addCert
                    } label: {
                        Text("Import Matching Profile")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(SignaTheme.ink)
                    }
                    .buttonStyle(.plain)
                }

                if current.hasExtensions {
                    Divider()
                    if current.isRemovalRequired {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Remove extensions")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(SignaTheme.primary)
                                Text("Removing \(app.extensions.count) extensions (required for this explicit profile).")
                                    .font(.caption)
                                    .foregroundStyle(SignaTheme.secondary)
                            }
                            Spacer()
                            Button("Add Profile") {
                                activeSheet = .addCert
                            }
                            .buttonStyle(SignaTintedPillButtonStyle())
                        }
                    } else {
                        Toggle(
                            isOn: Binding(
                                get: { current.extensionPolicy == .removeAll },
                                set: { remove in
                                    if current.hasBothProfileKinds && !remove {
                                        draft.preferWildcardOverride = true
                                        draft.removeExtensionsOverride = false
                                    } else {
                                        draft.removeExtensionsOverride = remove
                                    }
                                }
                            )
                        ) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Remove extensions")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(SignaTheme.primary)
                                Text(current.extensionPolicy == .removeAll
                                     ? "Removing \(app.extensions.count) extensions."
                                     : "Keeping \(app.extensions.count) extensions.")
                                    .font(.caption)
                                    .foregroundStyle(SignaTheme.secondary)
                            }
                        }
                        .tint(SignaTheme.pass)
                    }

                    if let delta = current.delta, !delta.lostWhenSwitchingToWildcard.isEmpty {
                        let isWild = current.effectiveProfile?.isWildcard == true
                        HStack(spacing: 8) {
                            SignaGlyph(name: isWild ? "alert" : "shield", size: 15)
                            Text(isWild
                                 ? "Unavailable with Wildcard: \(delta.lostWhenSwitchingToWildcard.map(\.plainEnglishSummary).joined(separator: ", "))."
                                 : "Keeps full capabilities including \(delta.lostWhenSwitchingToWildcard.map(\.plainEnglishSummary).joined(separator: ", ")).")
                                .font(.caption.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(isWild ? SignaTheme.caution : SignaTheme.pass)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            isWild ? SignaTheme.cautionBg : SignaTheme.passBg,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: current.effectiveProfile?.uuid)
    }

    private func profileSegment(title: LocalizedStringKey, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? SignaTheme.ink : SignaTheme.secondary)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(selected ? SignaTheme.group : .clear, in: Capsule())
                .overlay {
                    if selected {
                        Capsule().strokeBorder(SignaTheme.ink.opacity(0.65), lineWidth: 1.2)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// V2.1 Symmetric Plugins card (U02L / U02D): mark embedded dylibs for removal w/ Undo + inject new `.dylib` pills.
    private var pluginsCard: some View {
        SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image("v2-plugin")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 28, height: 28)
                        .accessibilityHidden(true)
                    Text("Plugins")
                        .font(.headline)
                        .foregroundStyle(SignaTheme.primary)
                    Spacer()
                    Button {
                        dylibError = nil
                        activeSheet = .dylibPicker
                    } label: {
                        HStack(spacing: 5) {
                            SignaGlyph(name: "plus", size: 14)
                            Text("Add Plugin (.dylib)")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SignaTheme.ink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(SignaTheme.tint, in: Capsule())
                        .frame(minHeight: 38)
                    }
                    .buttonStyle(.plain)
                }

                if !embeddedDylibs.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Embedded in IPA")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(SignaTheme.secondary)
                            .padding(.horizontal, 2)

                        ForEach(embeddedDylibs) { dylib in
                            let marked = draft.removedDylibLoadPaths.contains(dylib.loadPath)
                            HStack(spacing: 10) {
                                LTRIsolated(dylib.fileName, monospaced: true, singleLine: true, truncation: .middle)
                                    .font(.subheadline.weight(.medium))
                                    .strikethrough(marked, color: SignaTheme.block)
                                    .foregroundStyle(marked ? SignaTheme.block : SignaTheme.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                Button {
                                    withAnimation(SignaTheme.Motion.selection(reduceMotion: false)) {
                                        if marked {
                                            draft.removedDylibLoadPaths.remove(dylib.loadPath)
                                        } else {
                                            draft.removedDylibLoadPaths.insert(dylib.loadPath)
                                        }
                                    }
                                } label: {
                                    if marked {
                                        HStack(spacing: 4) {
                                            SignaGlyph(name: "undo", size: 14, mirrorsInRTL: true)
                                            Text("Undo")
                                                .font(.caption.weight(.semibold))
                                        }
                                        .foregroundStyle(SignaTheme.ink)
                                        .padding(.horizontal, 10)
                                        .frame(minHeight: SignaTheme.minimumTarget)
                                        .contentShape(Rectangle())
                                    } else {
                                        SignaGlyph(name: "bin", size: 17)
                                            .foregroundStyle(SignaTheme.secondary)
                                            .frame(width: SignaTheme.minimumTarget, height: SignaTheme.minimumTarget)
                                            .contentShape(Rectangle())
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(
                                    marked
                                        ? Text("Restore \(dylib.fileName)")
                                        : Text("Mark \(dylib.fileName) for removal")
                                )
                            }
                            .padding(.leading, 14)
                            .padding(.trailing, 4)
                            .frame(minHeight: SignaTheme.minimumTarget)
                            .background(
                                marked ? SignaTheme.blockBg : SignaTheme.base.opacity(0.9),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                        }

                        Text("Removed only when signing; original IPA stays unchanged.")
                            .font(.caption)
                            .foregroundStyle(SignaTheme.quiet)
                            .padding(.horizontal, 2)
                    }
                }

                if !embeddedDylibs.isEmpty && !draft.libraries.isEmpty {
                    Divider()
                }

                if !draft.libraries.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Will inject")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(SignaTheme.secondary)
                            .padding(.horizontal, 2)

                        SignaFlowLayout(spacing: 8, lineSpacing: 8) {
                            ForEach(draft.libraries, id: \.self) { libURL in
                                HStack(spacing: 6) {
                                    LTRIsolated(libURL.lastPathComponent, monospaced: true, singleLine: true)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(SignaTheme.ink)
                                    Button {
                                        draft.libraries.removeAll { $0 == libURL }
                                        removeTempDylibFileIfNeeded(libURL)
                                        dylibError = nil
                                    } label: {
                                        SignaGlyph(name: "close", size: 12)
                                            .foregroundStyle(SignaTheme.ink.opacity(0.75))
                                            .frame(width: 24, height: 24)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Remove \(libURL.lastPathComponent)")
                                }
                                .padding(.leading, 12)
                                .padding(.trailing, 6)
                                .padding(.vertical, 6)
                                .background(SignaTheme.tint, in: Capsule())
                            }
                        }
                    }
                }

                if let dylibError {
                    Text(dylibError)
                        .font(.footnote)
                        .foregroundStyle(SignaTheme.block)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(minHeight: SignaTheme.minimumTarget)
        }
    }

    private func loadSelectedIcon() async {
        guard let item = pickedIcon else { return }
        processingIcon = true
        iconError = nil
        defer {
            if pickedIcon == item {
                processingIcon = false
                pickedIcon = nil
            }
        }
        let data = try? await item.loadTransferable(type: Data.self)
        guard !Task.isCancelled else { return }
        if let data, let png = await SigningArtwork.iconPNG(data) {
            if !Task.isCancelled { draft.icon = png }
        } else if !Task.isCancelled {
            iconError = "Couldn’t read this image. Choose another app icon."
        }
    }

    private func handleStagedDylibSelection(stagedURLs: [URL], stagingDir: URL) {
        let fm = FileManager.default
        dylibError = nil
        var rejectedNonDylib = false
        var keptAny = false
        var existingNames = Set(draft.libraries.map { $0.lastPathComponent.lowercased() })

        for url in stagedURLs {
            guard url.pathExtension.lowercased() == "dylib" else {
                try? fm.removeItem(at: url)
                rejectedNonDylib = true
                continue
            }
            let lowerName = url.lastPathComponent.lowercased()
            guard !existingNames.contains(lowerName) else {
                try? fm.removeItem(at: url)
                continue
            }
            draft.libraries.append(url)
            existingNames.insert(lowerName)
            keptAny = true
        }

        if keptAny {
            stagedDylibDirectories.append(stagingDir)
        } else {
            try? fm.removeItem(at: stagingDir)
        }
        if rejectedNonDylib {
            dylibError = "Please choose .dylib plugin files."
        }
        activeSheet = nil
    }

    private func removeTempDylibFileIfNeeded(_ url: URL) {
        let tempRoot = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let candidatePath = url.standardizedFileURL.path
        if candidatePath.hasPrefix(tempRoot) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func cleanupStagedDylibsIfIdle() {
        guard !model.isSigningInProgress else { return }
        let fm = FileManager.default
        for dir in stagedDylibDirectories {
            try? fm.removeItem(at: dir)
        }
        stagedDylibDirectories.removeAll()
    }
}

/// Locked UI V2.6 Rev 2 · S26-SignGear per-signing sheet:
/// Edits apply only to this signing draft; Cancel / swipe-dismiss discards edits including any pending restore.
private struct SigningOptionsOverrideSheet: View {
    @Binding var appliedOptions: SigningOptions
    let startingSnapshot: SigningOptions

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var workingOptions: SigningOptions
    @State private var selectedDetent: PresentationDetent = .large

    init(appliedOptions: Binding<SigningOptions>, startingSnapshot: SigningOptions) {
        self._appliedOptions = appliedOptions
        self.startingSnapshot = startingSnapshot
        self._workingOptions = State(initialValue: appliedOptions.wrappedValue)
    }

    private var hasDifferences: Bool {
        workingOptions != startingSnapshot
    }

    private var sheetBackground: Color {
        scheme == .dark
            ? Color(red: 0x11 / 255, green: 0x1C / 255, blue: 0x32 / 255)
            : Color(red: 0xF6 / 255, green: 0xF8 / 255, blue: 0xFE / 255)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: 14) {
                    SigningOptionsScopeBanner(scope: .thisSigningOnly)
                    SigningOptionsCard(options: $workingOptions, baseline: startingSnapshot)
                    restoreFooter
                }
                .padding(.horizontal, SignaTheme.outerPadding)
                .padding(.top, 10)
                .padding(.bottom, 24)
            }
        }
        .background(sheetBackground.ignoresSafeArea())
        .presentationDetents([.large, .medium], selection: $selectedDetent)
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(SignaTheme.sheetRadius)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button("Cancel") {
                dismiss()
            }
            .font(.system(size: 16.5, weight: .regular))
            .foregroundStyle(SignaTheme.ink)
            .frame(minWidth: 64, minHeight: SignaTheme.minimumTarget, alignment: .leading)
            .contentShape(Rectangle())

            Spacer(minLength: 4)

            Text("signing_options.sheet_title")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(SignaTheme.primary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                appliedOptions = workingOptions
                dismiss()
            } label: {
                Text("Done")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(SignaTheme.onInk)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 36)
                    .background(SignaTheme.primaryCapsule, in: Capsule())
                    .frame(minWidth: 64, minHeight: SignaTheme.minimumTarget, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 8)
    }

    private var restoreFooter: some View {
        Button {
            withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.18)) {
                workingOptions = startingSnapshot
            }
        } label: {
            HStack(spacing: 7) {
                SignaGlyph(name: "undo", size: 15, mirrorsInRTL: true)
                Text("Use Global Defaults")
            }
            .font(.system(size: 15.5, weight: .semibold))
            .foregroundStyle(SignaTheme.ink)
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .background(SignaTheme.tint, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, minHeight: 52)
        .opacity(hasDifferences ? 1 : 0)
        .disabled(!hasDifferences)
        .accessibilityHidden(!hasDifferences)
        .animation(reduceMotion ? .easeOut(duration: 0.10) : .easeOut(duration: 0.15), value: hasDifferences)
    }
}

private struct SigningCertificatePickerSheet: View {
    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var showingImport = false

    var body: some View {
        NavigationStack {
            ZStack {
                SignaPaperBackground()
                ScrollView {
                    VStack(spacing: 14) {
                        ForEach(model.identities) { identity in
                            CertificateWalletCard(identity: identity) {}
                        }
                        Button("Add Certificate") { showingImport = true }
                            .buttonStyle(SignaPrimaryCapsuleButtonStyle())
                    }
                    .padding(SignaTheme.outerPadding)
                }
            }
            .navigationTitle("Certificate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showingImport) {
                CertificateImportSheet()
            }
        }
    }
}

private extension CapabilityKey {
    var plainEnglishSummary: String {
        switch self {
        case .appGroups: "App Groups"
        case .pushNotifications: "Push"
        case .increasedMemoryLimit: "Extra Memory"
        case .vpnNetworkExtensions: "VPN"
        case .iCloud: "iCloud"
        case .associatedDomains: "Associated Domains"
        case .healthKit: "HealthKit"
        case .homeKit: "HomeKit"
        case .nfc: "NFC"
        case .keychainSharing: "Keychain"
        case .wifiInfo: "Wi-Fi Info"
        case .siri: "Siri"
        case .gameCenter: "Game Center"
        case .dataProtection: "Data Protection"
        case .autofillCredentialProvider: "AutoFill"
        case .interAppAudio: "Audio"
        case .appleSignIn: "Apple Sign In"
        }
    }
}

private extension SigningIssue {
    var message: LocalizedStringKey {
        switch self {
        case .name: "Enter an app name of up to 120 characters."
        case .bundle: "Use letters, digits, hyphens, and dots in the Bundle ID."
        case .missingIdentity: "Add a certificate before signing."
        case .missingProfile: "Choose a matching provisioning profile."
        case .invalidCertificate: "Choose an active, unexpired certificate."
        case .invalidProfile: "Choose a profile within its validity period."
        case .profileMismatch: "The profile does not match this certificate and team."
        case .device: "Choose a profile that includes this device."
        case .bundleMismatch: "Change the Bundle ID or choose a matching profile."
        case .extensionMismatch: "Choose a Wildcard profile covering all extensions."
        }
    }
}
