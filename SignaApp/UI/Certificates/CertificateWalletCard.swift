import SignaCore
import SwiftUI

/// V2 Apple-Wallet Credential Card (B40):
/// Deep cobalt-ink header w/ `v2-wallet-tide` + `v2-mark-reverse`, 1-line Common Name,
/// Team ID chip, expiry countdown, tappable live OCSP badge, and attached Profile Pair selector.
struct CertificateWalletCard: View {
    let identity: CertificateIdentity
    let onInspectStatus: () -> Void

    @Environment(SignaAppViewModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var dotSpace

    private var orderedProfiles: [ProvisioningProfile] {
        CertificatePresentation.profiles(in: identity)
    }

    private var activeProfile: ProvisioningProfile? {
        guard model.selectedIdentityID == identity.id else { return nil }
        return model.selectedProfile
    }

    var body: some View {
        VStack(spacing: 0) {
            walletHeader
            if !orderedProfiles.isEmpty {
                profilePairBody
            }
        }
        .background(SignaTheme.group, in: RoundedRectangle(cornerRadius: SignaTheme.editorialRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: SignaTheme.editorialRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        }
        .clipShape(RoundedRectangle(cornerRadius: SignaTheme.editorialRadius, style: .continuous))
        .shadow(color: Color(red: 0.08, green: 0.16, blue: 0.42).opacity(0.10), radius: 16, x: 0, y: 8)
    }

    private var walletHeader: some View {
        ZStack(alignment: .topTrailing) {
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.16, blue: 0.44),
                    Color(red: 0.14, green: 0.28, blue: 0.77),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image("v2-wallet-tide")
                .resizable()
                .scaledToFill()
                .opacity(0.32)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image("v2-mark-reverse")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 28, height: 28)
                        .accessibilityHidden(true)
                    LTRIsolated(identity.teamID, monospaced: true, singleLine: true)
                        .font(.caption.bold())
                        .foregroundStyle(Color.white.opacity(0.92))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.16), in: Capsule())
                    Spacer()
                    Button(action: onInspectStatus) {
                        walletOCSPBadge
                    }
                    .buttonStyle(.plain)
                }

                // Strictly 1-line Common Name per real-device V2 directive.
                Text(verbatim: identity.commonName)
                    .font(.headline.bold())
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack {
                    if let notAfter = identity.notAfter {
                        let days = Calendar.current.dateComponents([.day], from: .now, to: notAfter).day ?? 0
                        Text(days > 0 ? "\(days) days left" : "Expired")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(days > 14 ? Color.white.opacity(0.88) : Color(red: 1.0, green: 0.84, blue: 0.60))
                    }
                    Spacer()
                    Text("\(orderedProfiles.count) profiles")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.white.opacity(0.75))
                }
            }
            .padding(16)
        }
        .clipped()
    }

    private var walletOCSPBadge: some View {
        let info: (LocalizedStringKey, String, Color, Color) = {
            if let end = identity.notAfter, end <= .now {
                return ("Expired", "clock", Color(red: 1, green: 0.72, blue: 0.77), Color(red: 0.38, green: 0.12, blue: 0.20).opacity(0.88))
            }
            switch identity.ocspStatus {
            case .active:
                return ("Active", "shield", Color(red: 0.56, green: 0.96, blue: 0.80), Color(red: 0.05, green: 0.28, blue: 0.24).opacity(0.88))
            case .revoked:
                return ("Revoked", "alert", Color(red: 1, green: 0.72, blue: 0.77), Color(red: 0.38, green: 0.12, blue: 0.20).opacity(0.88))
            case .expired:
                return ("Expired", "clock", Color(red: 1, green: 0.72, blue: 0.77), Color(red: 0.38, green: 0.12, blue: 0.20).opacity(0.88))
            case .offline:
                return ("Offline", "offline", Color(red: 1, green: 0.84, blue: 0.60), Color(red: 0.30, green: 0.20, blue: 0.10).opacity(0.88))
            case .unknown:
                return ("Unknown", "info", Color.white.opacity(0.92), Color.white.opacity(0.20))
            }
        }()
        return HStack(spacing: 5) {
            SignaGlyph(name: info.1, size: 12)
            Text(info.0)
                .font(.caption2.bold())
        }
        .foregroundStyle(info.2)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(info.3, in: Capsule())
    }

    private var profilePairBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(orderedProfiles.enumerated()), id: \.element.uuid) { idx, profile in
                let isSelected = model.selectedIdentityID == identity.id && model.selectedProfileUUID == profile.uuid
                let isFirst = idx == 0
                let isLast = idx == orderedProfiles.count - 1
                Button {
                    withAnimation(SignaTheme.Motion.selection(reduceMotion: reduceMotion)) {
                        model.selectProfile(identityID: identity.id, profileUUID: profile.uuid)
                    }
                } label: {
                    HStack(spacing: 12) {
                        // Single vertical connecting rule linking profile pair choices.
                        VStack(spacing: 0) {
                            Rectangle()
                                .fill(isFirst ? .clear : SignaTheme.secondary.opacity(0.25))
                                .frame(width: 1.5, height: 12)
                            ZStack {
                                Circle()
                                    .strokeBorder(isSelected ? SignaTheme.ink : SignaTheme.secondary.opacity(0.4), lineWidth: 1.5)
                                    .frame(width: 20, height: 20)
                                if isSelected {
                                    Circle()
                                        .fill(SignaTheme.ink)
                                        .frame(width: 11, height: 11)
                                        .matchedGeometryEffect(id: "profileDot", in: dotSpace)
                                }
                            }
                            Rectangle()
                                .fill(isLast ? .clear : SignaTheme.secondary.opacity(0.25))
                                .frame(width: 1.5)
                        }
                        .frame(width: 22)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(CertificatePresentation.kind(profile))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(isSelected ? SignaTheme.ink : SignaTheme.primary)
                                Text("\(profile.entitlementKeys.count) entitlements")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(SignaTheme.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(SignaTheme.base, in: Capsule())
                            }
                            LTRIsolated(profile.bundleIdentifierPattern, monospaced: true, singleLine: true, truncation: .middle)
                                .font(.caption2)
                                .foregroundStyle(SignaTheme.quiet)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 54)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .sensoryFeedback(.selection, trigger: isSelected) { _, new in new }
            }

            if let selected = activeProfile,
               let delta = CertificatePresentation.delta(for: selected, in: identity),
               !delta.lostWhenSwitchingToWildcard.isEmpty {
                Divider().padding(.horizontal, 14)
                HStack(spacing: 6) {
                    SignaGlyph(name: selected.isWildcard ? "alert" : "shield", size: 13)
                    Text(selected.isWildcard
                         ? "Missing vs Full: \(delta.lostWhenSwitchingToWildcard.count) capabilities"
                         : "Adds \(delta.lostWhenSwitchingToWildcard.count) capabilities over Wildcard")
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(selected.isWildcard ? SignaTheme.caution : SignaTheme.pass)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
    }
}
