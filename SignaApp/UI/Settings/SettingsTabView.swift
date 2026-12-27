import SignaCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// V2 Settings Tab (B50–B53):
/// 1. Install Service (single Worker default + custom override)
/// 2. Bound Order UDID (tap-to-copy + honest 1-line subtitle)
/// 3. Storage Breakdown Bar (`Library` / `Signed` / `Temp Cache` + Clear Cache)
/// 4. 2x2 Language Grid (`System` / `English` / `简体中文` / `العربية`) + B1 About & GPL-3.0
struct SettingsTabView: View {
    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var copiedTick = 0
    @State private var showCopied = false
    @State private var confirmingClearCache = false
    @State private var showingConnectOrder = false

    private var isCustomWorker: Bool {
        !model.customManifestWorkerURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ZStack {
                SignaPaperBackground()
                ScrollView {
                    VStack(spacing: 14) {
                        SignaRootTabHeader(title: "Settings")
                        installServiceCard
                        signingOptionsCard
                        orderUDIDCard
                        storageCard
                        languageAndAboutCard
                    }
                    .padding(.horizontal, SignaTheme.outerPadding)
                    .padding(.top, 10)
                    .padding(.bottom, 100)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .sensoryFeedback(.impact(flexibility: .soft), trigger: copiedTick)
            .task { model.refreshStorageUsage() }
            .sheet(isPresented: $showingConnectOrder) {
                NavigationStack {
                    ConnectOrderView {
                        showingConnectOrder = false
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showingConnectOrder = false }
                        }
                    }
                }
            }
        }
    }

    private var installServiceCard: some View {
        NavigationLink {
            WorkerSettingsView()
        } label: {
            SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 14) {
                HStack(spacing: 12) {
                    Image("v2-worker")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 44, height: 44)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text("Install Service")
                                .font(.headline)
                                .foregroundStyle(SignaTheme.primary)
                            Text(isCustomWorker ? LocalizedStringKey("Custom") : "Built-in")
                                .font(.caption2.bold())
                                .foregroundStyle(SignaTheme.ink)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(SignaTheme.tint, in: Capsule())
                        }
                        LTRIsolated(model.effectiveManifestWorkerURLString, monospaced: false, singleLine: true, truncation: .middle)
                            .font(.caption)
                            .foregroundStyle(SignaTheme.secondary)
                    }
                    Spacer(minLength: 6)
                    SignaGlyph(name: "next", size: 15, mirrorsInRTL: true)
                        .foregroundStyle(SignaTheme.quiet)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var signingOptionsCard: some View {
        let enabledCount = model.defaultSigningOptions.enabledCount
        let isDefault = enabledCount == 0
        let mutedBg = scheme == .dark
            ? Color(red: 0x29 / 255, green: 0x37 / 255, blue: 0x55 / 255)
            : Color(red: 0xED / 255, green: 0xF1 / 255, blue: 0xF8 / 255)

        return NavigationLink {
            SigningOptionsSettingsView()
        } label: {
            SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 14) {
                HStack(spacing: 12) {
                    Image("v2-signing-options")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 44, height: 44)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text("Signing Options")
                                .font(.headline)
                                .foregroundStyle(SignaTheme.primary)
                            Text(isDefault ? LocalizedStringKey("Default") : "\(enabledCount) on")
                                .font(.caption2.bold())
                                .monospacedDigit()
                                .foregroundStyle(isDefault ? SignaTheme.secondary : SignaTheme.ink)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(isDefault ? mutedBg : SignaTheme.tint, in: Capsule())
                        }
                        Text("Default flags for new signings")
                            .font(.caption)
                            .foregroundStyle(SignaTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    SignaGlyph(name: "next", size: 15, mirrorsInRTL: true)
                        .foregroundStyle(SignaTheme.quiet)
                }
                .frame(minHeight: 48)
            }
        }
        .buttonStyle(.plain)
    }

    private var orderUDIDCard: some View {
        SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    HStack(spacing: 8) {
                        Text("Order UDID")
                            .font(.headline)
                            .foregroundStyle(SignaTheme.primary)
                        if model.boundOrderUDID != nil {
                            Text("Bound")
                                .font(.caption2.bold())
                                .foregroundStyle(SignaTheme.pass)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(SignaTheme.passBg, in: Capsule())
                        }
                    }
                    Spacer()
                    if let udid = model.boundOrderUDID, !udid.isEmpty {
                        Button {
                            #if canImport(UIKit)
                            UIPasteboard.general.string = udid
                            #endif
                            copiedTick += 1
                            showCopied = true
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(1.8))
                                showCopied = false
                            }
                        } label: {
                            HStack(spacing: 5) {
                                SignaGlyph(name: showCopied ? "check" : "copy", size: 14)
                                Text(showCopied ? LocalizedStringKey("Copied") : "Copy")
                            }
                        }
                        .buttonStyle(SignaTintedPillButtonStyle(
                            foreground: showCopied ? SignaTheme.pass : SignaTheme.ink,
                            background: showCopied ? SignaTheme.passBg : SignaTheme.tint
                        ))
                    } else {
                        Button("Connect Order") {
                            showingConnectOrder = true
                        }
                        .buttonStyle(SignaTintedPillButtonStyle())
                    }
                }

                if let udid = model.boundOrderUDID, !udid.isEmpty {
                    LTRIsolated(udid, monospaced: true, singleLine: true, truncation: .middle)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(SignaTheme.primary)
                }

                Text("From your UDIDSign order, not device hardware.")
                    .font(.caption)
                    .foregroundStyle(SignaTheme.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var storageCard: some View {
        let b = model.storageBreakdown
        let total = max(1, b.totalBytes)
        let libRatio = Double(b.libraryBytes) / Double(total)
        let signedRatio = Double(b.signedBytes) / Double(total)
        let cacheRatio = Double(b.tempCacheBytes) / Double(total)

        return SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Storage")
                            .font(.headline)
                            .foregroundStyle(SignaTheme.primary)
                        Text(b.totalBytes, format: .byteCount(style: .file))
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(SignaTheme.secondary)
                    }
                    Spacer()
                    Button("Clear Cache") {
                        confirmingClearCache = true
                    }
                    .buttonStyle(SignaTintedPillButtonStyle())
                    .disabled(b.tempCacheBytes <= 0 || model.isImportingIPA || model.isSigningInProgress)
                    .confirmationDialog("Clear Cache?", isPresented: $confirmingClearCache, titleVisibility: .visible) {
                        Button("Clear Cache", role: .destructive) {
                            model.clearCache()
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Clearing temporary cache keeps your Library, Signed apps, and certificates safe.")
                    }
                }

                GeometryReader { proxy in
                    let width = proxy.size.width
                    HStack(spacing: 2) {
                        if b.totalBytes == 0 {
                            Capsule().fill(SignaTheme.base)
                        } else {
                            if b.libraryBytes > 0 {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(SignaTheme.ink)
                                    .frame(width: max(6, width * libRatio))
                            }
                            if b.signedBytes > 0 {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(SignaTheme.pass)
                                    .frame(width: max(6, width * signedRatio))
                            }
                            if b.tempCacheBytes > 0 {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(SignaTheme.caution)
                                    .frame(width: max(6, width * cacheRatio))
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
                .frame(height: 12)
                .background(SignaTheme.base, in: Capsule())
                .clipShape(Capsule())

                HStack(spacing: 12) {
                    storageLegend(color: SignaTheme.ink, title: "Library", bytes: b.libraryBytes)
                    storageLegend(color: SignaTheme.pass, title: "Signed", bytes: b.signedBytes)
                    storageLegend(color: SignaTheme.caution, title: "Temp Cache", bytes: b.tempCacheBytes)
                }
            }
        }
    }

    private func storageLegend(color: Color, title: LocalizedStringKey, bytes: Int64) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(SignaTheme.secondary)
                    .lineLimit(1)
            }
            Text(bytes, format: .byteCount(style: .file))
                .font(.caption.bold())
                .monospacedDigit()
                .foregroundStyle(SignaTheme.primary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var languageAndAboutCard: some View {
        SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Language & About")
                    .font(.headline)
                    .foregroundStyle(SignaTheme.primary)

                // Balanced 2x2 explicit selector (roomy at 375 pt & Arabic RTL).
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    languageTile(.system, title: "System")
                    languageTile(.english, verbatim: "English")
                    languageTile(.simplifiedChinese, verbatim: "简体中文")
                    languageTile(.arabic, verbatim: "العربية")
                }

                Divider()

                HStack(spacing: 12) {
                    Image("v2-brand")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "Signa")
                            .font(.headline)
                            .foregroundStyle(SignaTheme.primary)
                        LTRIsolated("v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0")", monospaced: false, singleLine: true)
                            .font(.caption)
                            .foregroundStyle(SignaTheme.quiet)
                    }
                    Spacer()
                    Link(destination: URL(string: "https://www.gnu.org/licenses/gpl-3.0.html")!) {
                        HStack(spacing: 5) {
                            Text(verbatim: "GPL-3.0")
                            SignaGlyph(name: "out", size: 13, mirrorsInRTL: true)
                        }
                        .font(.caption.bold())
                        .foregroundStyle(SignaTheme.ink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(SignaTheme.tint, in: Capsule())
                        .frame(minHeight: 36)
                    }
                }
            }
        }
    }

    private func languageTile(_ option: AppLanguagePreference, title: LocalizedStringKey) -> some View {
        let selected = model.languagePreference == option
        return Button {
            model.languagePreference = option
        } label: {
            HStack(spacing: 6) {
                if selected {
                    SignaGlyph(name: "check", size: 14)
                        .foregroundStyle(SignaTheme.ink)
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(selected ? SignaTheme.ink : SignaTheme.primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: SignaTheme.minimumTarget)
            .background(selected ? SignaTheme.tint : SignaTheme.base, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? SignaTheme.ink : SignaTheme.secondary.opacity(0.16), lineWidth: selected ? 1.5 : 0.75)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func languageTile(_ option: AppLanguagePreference, verbatim: String) -> some View {
        let selected = model.languagePreference == option
        return Button {
            model.languagePreference = option
        } label: {
            HStack(spacing: 6) {
                if selected {
                    SignaGlyph(name: "check", size: 14)
                        .foregroundStyle(SignaTheme.ink)
                }
                Text(verbatim: verbatim)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(selected ? SignaTheme.ink : SignaTheme.primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: SignaTheme.minimumTarget)
            .background(selected ? SignaTheme.tint : SignaTheme.base, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? SignaTheme.ink : SignaTheme.secondary.opacity(0.16), lineWidth: selected ? 1.5 : 0.75)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
