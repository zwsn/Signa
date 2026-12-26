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

    @Environment(SignaAppViewModel.self) var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: SigningDraft
    @State private var pickedIcon: PhotosPickerItem?
    @State private var processingIcon = false
    @State var activeSheet: ActiveSheet?
    @State var stagedDylibDirectories: [URL] = []
    @State private var showingProgress = false
    @State private var startingGlobalOptions: SigningOptions = SigningOptions()
    @State private var didSnapshotGlobalOptions = false
    @State var embeddedDylibs: [EmbeddedDylibInfo] = []
    @State private var iconError: LocalizedStringKey?
    @State var dylibError: LocalizedStringKey?
    @FocusState var focus: Field?
    @Environment(\.colorSchemeContrast) private var contrast

    enum Field { case name, bundle }
    enum ActiveSheet: String, Identifiable {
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

    private func cleanupStagedDylibsIfIdle() {
        guard !model.isSigningInProgress else { return }
        let fm = FileManager.default
        for dir in stagedDylibDirectories {
            try? fm.removeItem(at: dir)
        }
        stagedDylibDirectories.removeAll()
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
