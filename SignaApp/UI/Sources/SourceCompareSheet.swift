import SignaCore
import SwiftUI

/// V2 Cross-source comparison sheet (A36): starts unselected so Signa never silently chooses a source.
struct SourceCompareSheet: View {
    let bundleIdentifier: String
    let candidates: [SourceAppCandidate]
    let onSelect: (SourceAppNavigationTarget) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var chosenID: String?

    var body: some View {
        NavigationStack {
            ZStack {
                SignaPaperBackground()
                VStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Multiple sources offer this app")
                            .font(.title3.bold())
                            .foregroundStyle(SignaTheme.primary)
                        LTRIsolated(bundleIdentifier, monospaced: true)
                            .font(.caption)
                            .foregroundStyle(SignaTheme.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(candidates, id: \.entry.id) { candidate in
                                let selected = chosenID == candidate.entry.id
                                Button {
                                    chosenID = candidate.entry.id
                                } label: {
                                    SignaCard(
                                        cornerRadius: 20,
                                        padding: 14,
                                        backgroundColor: selected ? SignaTheme.tint : SignaTheme.group,
                                        strokeColor: selected ? SignaTheme.ink : nil
                                    ) {
                                        HStack(spacing: 12) {
                                            SignaRemoteImage(url: candidate.entry.iconURL, fallbackAsset: "v2-app")
                                                .frame(width: 46, height: 46)
                                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(candidate.sourceName)
                                                    .font(.headline)
                                                    .foregroundStyle(SignaTheme.primary)
                                                    .lineLimit(1)
                                                LTRIsolated(candidate.sourceHostname, monospaced: false, singleLine: true)
                                                    .font(.caption)
                                                    .foregroundStyle(SignaTheme.secondary)
                                                HStack(spacing: 6) {
                                                    LTRIsolated("v\(candidate.version)", monospaced: false, singleLine: true)
                                                    if let size = candidate.entry.sizeBytes, size > 0 {
                                                        Text(verbatim: "·")
                                                        Text(size, format: .byteCount(style: .file))
                                                    }
                                                }
                                                .font(.caption2)
                                                .foregroundStyle(SignaTheme.quiet)
                                            }
                                            Spacer()
                                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                                .foregroundStyle(selected ? SignaTheme.ink : SignaTheme.quiet)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Button("Open Selected Source") {
                        guard let chosenID,
                              let picked = candidates.first(where: { $0.entry.id == chosenID }) else { return }
                        onSelect(SourceAppNavigationTarget(entry: picked.entry))
                    }
                    .buttonStyle(SignaPrimaryCapsuleButtonStyle())
                    .disabled(chosenID == nil)
                }
                .padding(SignaTheme.outerPadding)
            }
            .navigationTitle("Compare Sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
