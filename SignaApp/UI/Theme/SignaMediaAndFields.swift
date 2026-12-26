import SignaCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 3-state HTTPS-only cached remote image honoring DESIGN.md §1:
/// `url == nil` -> `fallbackAsset` (`v2-source` or `v2-app`); load failed -> `v2-missing` (Day/Night eclipse).
struct SignaRemoteImage: View {
    let url: URL?
    let fallbackAsset: String
    var contentMode: ContentMode = .fill
    var showRetryOnFailure: Bool = false
    @State private var loadedImage: UIImage?
    @State private var failed = false
    @State private var retrySeed = 0

    var body: some View {
        ZStack {
            if url == nil {
                Image(fallbackAsset)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if let loadedImage {
                Image(uiImage: loadedImage)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if failed {
                ZStack {
                    Image("v2-missing")
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                    if showRetryOnFailure {
                        Button {
                            failed = false
                            retrySeed += 1
                        } label: {
                            Label("Retry", systemImage: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(SignaTheme.group.opacity(0.92), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                SignaTheme.tint.opacity(0.55)
            }
        }
        .clipped()
        .task(id: "\(url?.absoluteString ?? "nil")::\(retrySeed)") {
            guard let url else {
                loadedImage = nil
                failed = false
                return
            }
            if let cached = await SignaImageCache.shared.cachedImage(for: url) {
                loadedImage = cached
                failed = false
                return
            }
            do {
                let image = try await SignaImageCache.shared.loadImage(from: url)
                guard !Task.isCancelled else { return }
                loadedImage = image
                failed = false
            } catch {
                guard !Task.isCancelled else { return }
                loadedImage = nil
                failed = true
            }
        }
    }
}

/// V2.1 Variant B editable recessed text well: persistent label sits cleanly above the rounded input box.
struct SignaRecessedField<Trailing: View, HeaderTrailing: View>: View {
    let label: LocalizedStringKey
    @Binding var text: String
    var placeholder: LocalizedStringKey = ""
    var isFocused: Bool = false
    var isTechnical: Bool = false
    var borderColor: Color? = nil
    var autocapitalization: TextInputAutocapitalization? = nil
    var minHeight: CGFloat = 48
    @ViewBuilder let headerTrailing: () -> HeaderTrailing
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var direction

    init(
        label: LocalizedStringKey,
        text: Binding<String>,
        placeholder: LocalizedStringKey = "",
        isFocused: Bool = false,
        isTechnical: Bool = false,
        borderColor: Color? = nil,
        autocapitalization: TextInputAutocapitalization? = nil,
        minHeight: CGFloat = 48,
        @ViewBuilder headerTrailing: @escaping () -> HeaderTrailing,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.label = label
        self._text = text
        self.placeholder = placeholder
        self.isFocused = isFocused
        self.isTechnical = isTechnical
        self.borderColor = borderColor
        self.autocapitalization = autocapitalization
        self.minHeight = minHeight
        self.headerTrailing = headerTrailing
        self.trailing = trailing
    }

    init(
        label: LocalizedStringKey,
        text: Binding<String>,
        placeholder: LocalizedStringKey = "",
        isFocused: Bool = false,
        isTechnical: Bool = false,
        borderColor: Color? = nil,
        autocapitalization: TextInputAutocapitalization? = nil,
        minHeight: CGFloat = 48,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) where HeaderTrailing == EmptyView {
        self.init(
            label: label,
            text: text,
            placeholder: placeholder,
            isFocused: isFocused,
            isTechnical: isTechnical,
            borderColor: borderColor,
            autocapitalization: autocapitalization,
            minHeight: minHeight,
            headerTrailing: { EmptyView() },
            trailing: trailing
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(borderColor != nil ? borderColor! : (isFocused ? SignaTheme.ink : SignaTheme.secondary))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                headerTrailing()
            }
            .padding(.horizontal, 2)
            HStack(spacing: 10) {
                TextField(placeholder, text: $text)
                    .font(isTechnical ? .system(.subheadline, design: .monospaced) : .body.weight(.medium))
                    .foregroundStyle(SignaTheme.primary)
                    .textInputAutocapitalization(autocapitalization ?? (isTechnical ? .never : .sentences))
                    .autocorrectionDisabled(isTechnical)
                    .keyboardType(isTechnical ? .asciiCapable : .default)
                    .environment(\.layoutDirection, isTechnical ? .leftToRight : direction)
                    .frame(minHeight: 24)
                trailing()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: minHeight)
            .background(
                scheme == .dark ? Color.white.opacity(0.055) : SignaTheme.base.opacity(0.85),
                in: RoundedRectangle(cornerRadius: 15, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(
                        borderColor ?? (isFocused ? SignaTheme.ink : SignaTheme.secondary.opacity(scheme == .dark ? 0.28 : 0.22)),
                        lineWidth: (borderColor != nil || isFocused) ? 1.8 : 1.0
                    )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Renders an app's embedded PNG icon or V2 Day/Night `v2-app` parcel placeholder.
struct AppIconView: View {
    let app: ImportedAppItem
    var size: CGFloat = SignaTheme.appIconSize
    var overrideIcon: Data? = nil

    var body: some View {
        let radius = size * 0.24
        let raw = overrideIcon ?? app.iconPNGData
        Group {
            if let raw, let image = UIImage(data: raw) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image("v2-app")
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }
}
