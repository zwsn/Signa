import SignaCore
import SwiftUI

extension SourceAppDetailView {
    var heroSection: some View {
        HStack(alignment: .center, spacing: 16) {
            SignaRemoteImage(url: entry.iconURL, fallbackAsset: "v2-app")
                .frame(width: 78, height: 78)
                .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 19, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name)
                    .font(.system(size: 27, weight: .bold))
                    .foregroundStyle(SignaTheme.primary)
                    .lineLimit(2)
                Text(entry.developerName ?? entry.sourceName)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(SignaTheme.ink)
                    .lineLimit(1)
                if let sub = entry.subtitle, !sub.isEmpty {
                    Text(sub)
                        .font(.footnote)
                        .foregroundStyle(SignaTheme.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
    }

    func metaPill(label: LocalizedStringKey, value: String, technical: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(SignaTheme.quiet)
            LTRIsolated(value, monospaced: false, singleLine: true)
                .font(.caption.weight(.bold))
                .foregroundStyle(SignaTheme.primary)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(SignaTheme.group, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(SignaTheme.secondary.opacity(0.14), lineWidth: 0.75)
        }
    }

    var screenshotsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Preview")
                .font(.title3.bold())
                .foregroundStyle(SignaTheme.primary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(entry.screenshotURLs, id: \.absoluteString) { url in
                        SignaRemoteImage(url: url, fallbackAsset: "v2-missing", showRetryOnFailure: true)
                            .frame(width: 210, height: 372)
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                            }
                    }
                }
            }
        }
    }

    func aboutCard(_ text: String) -> some View {
        SignaCard(cornerRadius: SignaTheme.cardRadius, padding: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("About")
                    .font(.headline)
                    .foregroundStyle(SignaTheme.primary)
                SignaExpandableText(text: text, collapsedLineLimit: 4)
            }
        }
    }

    var identifierCard: some View {
        SignaCard(cornerRadius: 18, padding: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Bundle ID")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SignaTheme.quiet)
                LTRIsolated(entry.bundleIdentifier, monospaced: true)
                    .font(.footnote)
                    .foregroundStyle(SignaTheme.secondary)
            }
        }
    }
}

struct VersionPickerSheet: View {
    let versions: [SourceAppVersion]
    let selected: SourceAppVersion?
    let onPick: (SourceAppVersion) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                SignaPaperBackground()
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(versions) { ver in
                            let isSelected = ver.id == selected?.id
                            Button {
                                onPick(ver)
                            } label: {
                                SignaCard(
                                    cornerRadius: 20,
                                    padding: 14,
                                    strokeColor: isSelected ? SignaTheme.ink : nil
                                ) {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 4) {
                                            HStack(spacing: 8) {
                                                LTRIsolated("v\(ver.version)", monospaced: false, singleLine: true)
                                                    .font(.headline)
                                                    .foregroundStyle(SignaTheme.primary)
                                                if let build = ver.buildVersion, !build.isEmpty {
                                                    LTRIsolated("(\(build))", monospaced: true, singleLine: true)
                                                        .font(.caption)
                                                        .foregroundStyle(SignaTheme.quiet)
                                                }
                                            }
                                            HStack(spacing: 6) {
                                                if let date = ver.date {
                                                    LTRIsolated(date, monospaced: false, singleLine: true)
                                                }
                                                if let size = ver.sizeBytes, size > 0 {
                                                    Text(verbatim: "·")
                                                    Text(size, format: .byteCount(style: .file))
                                                }
                                                if let minOS = ver.minOSVersion {
                                                    Text(verbatim: "·")
                                                    LTRIsolated("iOS \(minOS)+", monospaced: false, singleLine: true)
                                                }
                                            }
                                            .font(.caption)
                                            .foregroundStyle(SignaTheme.secondary)
                                        }
                                        Spacer()
                                        if isSelected {
                                            SignaGlyph(name: "check", size: 18)
                                                .foregroundStyle(SignaTheme.ink)
                                        }
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(SignaTheme.outerPadding)
                }
            }
            .navigationTitle("Versions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
