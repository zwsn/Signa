import SignaCore
import SwiftUI

/// V2 Source App Detail Page (A30–A36): editorial layout, morphing 4-state action,
/// screenshots with `v2-missing` placeholder, version switcher, plain-text About, and App Permissions.
struct SourceAppDetailView: View {
    let entry: SourceAppEntry

    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selectedVersion: SourceAppVersion?
    @State private var showingVersions = false
    @State private var showingCompare = false
    @State private var selectedPermission: PermissionDetailItem?

    private var activeVersion: SourceAppVersion? {
        selectedVersion ?? entry.versions.first
    }

    private var displayVersion: String {
        activeVersion?.version ?? entry.version
    }

    private var displaySize: Int64? {
        activeVersion?.sizeBytes ?? entry.sizeBytes
    }

    private var displayMinOS: String? {
        activeVersion?.minOSVersion ?? entry.minOSVersion
    }

    private var displayNotes: String? {
        activeVersion?.localizedDescription ?? entry.versionDescription
    }

    private var downloadState: SourceDownloadState? {
        model.activeDownload(for: entry, version: displayVersion)
    }

    private var libraryMatch: SourceLibraryMatch {
        model.libraryMatch(for: entry)
    }

    private var conflictCandidates: [SourceAppCandidate] {
        model.sourceConflicts[entry.bundleIdentifier] ?? []
    }

    private var accentTint: Color {
        Color(signaHex: entry.tintColorHex) ?? SignaTheme.ink
    }

    var body: some View {
        ZStack {
            SignaPaperBackground()
            LinearGradient(
                colors: [accentTint.opacity(0.16), .clear],
                startPoint: .top,
                endPoint: .center
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    heroSection
                    primaryActionButton
                    metadataPills
                    if !entry.screenshotURLs.isEmpty {
                        screenshotsSection
                    }
                    if let notes = displayNotes, !notes.isEmpty {
                        whatsNewCard(notes)
                    } else if entry.versions.count > 1 {
                        versionSelectorCard
                    }
                    if let about = entry.localizedDescription, !about.isEmpty {
                        aboutCard(about)
                    }
                    if let perms = entry.permissions, !perms.isEmpty {
                        permissionsCard(perms)
                    }
                    identifierCard
                }
                .padding(.horizontal, SignaTheme.outerPadding)
                .padding(.top, 12)
                .padding(.bottom, 40)
            }
        }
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
                    dismiss()
                }
            }
            if conflictCandidates.count > 1 {
                ToolbarItem(placement: .topBarTrailing) {
                    if #available(iOS 26, *) {
                        Button("Compare") { showingCompare = true }
                            .font(.subheadline.weight(.semibold))
                            .tint(SignaTheme.caution)
                    } else {
                        Button("Compare") { showingCompare = true }
                            .buttonStyle(SignaTintedPillButtonStyle(
                                foreground: SignaTheme.caution,
                                background: SignaTheme.cautionBg
                            ))
                    }
                }
            }
        }
        .sheet(isPresented: $showingVersions) {
            VersionPickerSheet(
                versions: entry.versions,
                selected: activeVersion
            ) { picked in
                selectedVersion = picked
                showingVersions = false
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showingCompare) {
            SourceCompareSheet(
                bundleIdentifier: entry.bundleIdentifier,
                candidates: conflictCandidates
            ) { _ in
                showingCompare = false
            }
        }
        .alert(
            selectedPermission?.title ?? "",
            isPresented: Binding(
                get: { selectedPermission != nil },
                set: { if !$0 { selectedPermission = nil } }
            ),
            presenting: selectedPermission
        ) { _ in
            Button("Done", role: .cancel) { selectedPermission = nil }
        } message: { item in
            Text(item.detail)
        }
    }

    private var primaryActionButton: some View {
        Group {
            if let download = downloadState {
                HStack(spacing: 12) {
                    if let fraction = download.fractionCompleted {
                        ProgressView(value: fraction)
                            .tint(SignaTheme.ink)
                            .frame(maxWidth: .infinity)
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(SignaTheme.primary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    } else {
                        ProgressView()
                            .tint(SignaTheme.ink)
                        Text("Downloading…")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(SignaTheme.primary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                    }
                    Button {
                        model.cancelSourceDownload(key: download.key)
                    } label: {
                        Text("Cancel")
                    }
                    .buttonStyle(SignaTintedPillButtonStyle(
                        foreground: SignaTheme.block,
                        background: SignaTheme.blockBg
                    ))
                    .layoutPriority(1)
                }
                .padding(.leading, 18)
                .padding(.trailing, 8)
                .frame(maxWidth: .infinity, minHeight: SignaTheme.capsuleHeight)
                .background(SignaTheme.group, in: Capsule())
                .overlay(Capsule().strokeBorder(SignaTheme.ink.opacity(0.22), lineWidth: 1))
            } else {
                switch libraryMatch {
                case .inLibrary(let existing):
                    if selectedVersion != nil,
                       existing.version != displayVersion,
                       existing.sourceVersion != displayVersion {
                        Button {
                            model.startSourceDownload(entry: entry, version: activeVersion)
                        } label: {
                            Text("Get \(LTRIsolated.string("v\(displayVersion)"))")
                        }
                        .buttonStyle(SignaPrimaryCapsuleButtonStyle())
                    } else {
                        Button {
                            model.libraryFilter = .library
                            model.selectedTab = .apps
                        } label: {
                            HStack(spacing: 8) {
                                SignaGlyph(name: "check", size: 18)
                                Text("Open in Apps")
                            }
                            .foregroundStyle(SignaTheme.pass)
                            .frame(maxWidth: .infinity, minHeight: SignaTheme.capsuleHeight)
                            .background(SignaTheme.passBg, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                case .updateAvailable:
                    Button {
                        model.startSourceDownload(entry: entry, version: activeVersion)
                    } label: {
                        Text("Update to \(LTRIsolated.string(displayVersion))")
                    }
                    .buttonStyle(SignaPrimaryCapsuleButtonStyle())
                case .notDownloaded:
                    Button {
                        model.startSourceDownload(entry: entry, version: activeVersion)
                    } label: {
                        Text("Get")
                    }
                    .buttonStyle(SignaPrimaryCapsuleButtonStyle())
                }
            }
        }
    }

    private var metadataPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if entry.versions.count > 1 {
                    Button {
                        showingVersions = true
                    } label: {
                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Version")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(SignaTheme.ink.opacity(0.8))
                                LTRIsolated("v\(displayVersion)", monospaced: false, singleLine: true)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(SignaTheme.ink)
                            }
                            SignaGlyph(name: "next", size: 11, mirrorsInRTL: true)
                                .foregroundStyle(SignaTheme.ink.opacity(0.75))
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(SignaTheme.tint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Versions")
                } else {
                    metaPill(label: "Version", value: "v\(displayVersion)", technical: true)
                }
                if let size = displaySize, size > 0 {
                    metaPill(label: "Size", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file), technical: false)
                }
                if let minOS = displayMinOS, !minOS.isEmpty {
                    metaPill(label: "Requires", value: "iOS \(minOS)+", technical: true)
                }
                if let category = entry.category, !category.isEmpty {
                    metaPill(label: "Category", value: category.capitalized, technical: false)
                }
                metaPill(label: "Source", value: entry.sourceHostname, technical: true)
            }
        }
    }

    private func whatsNewCard(_ notes: String) -> some View {
        SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("What’s New")
                        .font(.headline)
                        .foregroundStyle(SignaTheme.primary)
                    Spacer()
                    if entry.versions.count > 1 {
                        Button("Versions") { showingVersions = true }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(SignaTheme.ink)
                    } else if let date = activeVersion?.date ?? entry.versionDate {
                        LTRIsolated(date, monospaced: false, singleLine: true)
                            .font(.caption)
                            .foregroundStyle(SignaTheme.quiet)
                    }
                }
                SignaExpandableText(text: notes, collapsedLineLimit: 4)
                    .id("notes-\(displayVersion)")
                if let sha = activeVersion?.sha256, !sha.isEmpty {
                    HStack(spacing: 6) {
                        SignaGlyph(name: "hash", size: 13)
                        LTRIsolated("SHA-256 \(sha.prefix(12))…", monospaced: true, singleLine: true)
                    }
                    .font(.caption2)
                    .foregroundStyle(SignaTheme.quiet)
                }
            }
        }
    }

    private var versionSelectorCard: some View {
        SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 14) {
            Button {
                showingVersions = true
            } label: {
                HStack {
                    Text("Versions")
                        .font(.headline)
                        .foregroundStyle(SignaTheme.primary)
                    Spacer()
                    LTRIsolated("v\(displayVersion)", monospaced: false, singleLine: true)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(SignaTheme.ink)
                    SignaGlyph(name: "next", size: 14, mirrorsInRTL: true)
                        .foregroundStyle(SignaTheme.quiet)
                }
                .frame(minHeight: 36)
            }
            .buttonStyle(.plain)
        }
    }

    private func permissionsCard(_ permissions: SourceAppPermissions) -> some View {
        SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("App Permissions")
                    .font(.headline)
                    .foregroundStyle(SignaTheme.primary)
                if !permissions.entitlements.isEmpty {
                    Text("Entitlements")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SignaTheme.quiet)
                    SignaFlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach(permissions.entitlements, id: \.self) { key in
                            Button {
                                selectedPermission = PermissionDetailItem(
                                    title: "Entitlement",
                                    detail: key
                                )
                            } label: {
                                LTRIsolated(shortKey(key), monospaced: false, singleLine: true)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(SignaTheme.ink)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(SignaTheme.tint, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if !permissions.privacy.isEmpty {
                    Text("Privacy")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SignaTheme.quiet)
                    SignaFlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach(permissions.privacy.keys.sorted(), id: \.self) { key in
                            Button {
                                selectedPermission = PermissionDetailItem(
                                    title: key,
                                    detail: permissions.privacy[key] ?? ""
                                )
                            } label: {
                                LTRIsolated(shortKey(key), monospaced: false, singleLine: true)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(SignaTheme.primary)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(SignaTheme.base, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func shortKey(_ raw: String) -> String {
        raw.split(separator: ".").last.map(String.init) ?? raw
    }
}

private struct PermissionDetailItem: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
}
