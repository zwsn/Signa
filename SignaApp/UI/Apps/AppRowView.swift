import SignaCore
import SwiftUI

struct AppRowView: View {
    let app: ImportedAppItem
    let onPrimaryAction: () -> Void
    let onDelete: () -> Void

    var body: some View {
        SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 12) {
            HStack(spacing: 12) {
                Button(action: onPrimaryAction) {
                    HStack(spacing: 12) {
                        AppIconView(app: app, size: 52)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(app.displayName)
                                    .font(.headline)
                                    .foregroundStyle(SignaTheme.primary)
                                    .lineLimit(1)
                                if app.isSigned && VerificationSummary(report: app.lastVerificationReport).isVerified {
                                    SignaGlyph(name: "shield", size: 14)
                                        .foregroundStyle(SignaTheme.pass)
                                        .accessibilityLabel("Verified")
                                }
                            }
                            LTRIsolated(app.bundleIdentifier, monospaced: true, singleLine: true, truncation: .middle)
                                .font(.caption)
                                .foregroundStyle(SignaTheme.secondary)
                            HStack(spacing: 6) {
                                LTRIsolated("v\(app.version)", monospaced: false, singleLine: true)
                                Text(verbatim: "·")
                                Text(app.fileSizeBytes, format: .byteCount(style: .file))
                                if !app.extensions.isEmpty && !app.isSigned {
                                    Text(verbatim: "·")
                                    Text("\(app.extensions.count) ext")
                                }
                            }
                            .font(.caption2)
                            .foregroundStyle(SignaTheme.quiet)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if app.isSigned {
                    Button(action: onPrimaryAction) {
                        Text("Install")
                    }
                    .buttonStyle(SignaTintedPillButtonStyle(
                        foreground: SignaTheme.pass,
                        background: SignaTheme.passBg
                    ))
                } else {
                    Button(action: onPrimaryAction) {
                        Text("Sign")
                    }
                    .buttonStyle(SignaTintedPillButtonStyle(
                        foreground: SignaTheme.ink,
                        background: SignaTheme.tint
                    ))
                }
            }
            .frame(minHeight: 52)
        }
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: SignaTheme.cardRadius, style: .continuous))
        .contextMenu {
            ShareLink(item: app.ipaURL) {
                Label("Share IPA", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
        }
    }
}
