import SignaCore
import SwiftUI

extension SignAppView {
    /// V2.1 Symmetric Plugins card (U02L / U02D): mark embedded dylibs for removal w/ Undo + inject new `.dylib` pills.
    var pluginsCard: some View {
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

    func handleStagedDylibSelection(stagedURLs: [URL], stagingDir: URL) {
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
}

/// Locked UI V2.6 Rev 2 · S26-SignGear per-signing sheet:
/// Edits apply only to this signing draft; Cancel / swipe-dismiss discards edits including any pending restore.
struct SigningOptionsOverrideSheet: View {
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
