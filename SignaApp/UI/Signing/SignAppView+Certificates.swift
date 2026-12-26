import SignaCore
import SwiftUI

extension SignAppView {
    func certificateCard(plan current: SigningPlan) -> some View {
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

    func profileAndExtensionsCard(plan current: SigningPlan) -> some View {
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
}

struct SigningCertificatePickerSheet: View {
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
