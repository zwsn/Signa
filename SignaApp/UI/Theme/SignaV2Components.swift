import SignaCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Unified custom V2 24 pt template glyph from `Assets.xcassets/V2`.
struct SignaGlyph: View {
    let name: String
    var size: CGFloat = 20
    var mirrorsInRTL: Bool = false
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        Image("v2-glyph-\(name)")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .scaleEffect(x: (mirrorsInRTL && direction == .rightToLeft) ? -1 : 1, y: 1)
    }
}

/// Cool-paper / deep-ink-night V2 backdrop with a restrained atmospheric cobalt top wash.
struct SignaPaperBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            SignaTheme.base.ignoresSafeArea()
            if !reduceTransparency && contrast != .increased {
                RadialGradient(
                    colors: [
                        (scheme == .dark
                            ? Color(red: 0.14, green: 0.27, blue: 0.65).opacity(0.26)
                            : Color(red: 0.56, green: 0.69, blue: 0.98).opacity(0.28)),
                        Color.clear,
                    ],
                    center: .top,
                    startRadius: 20,
                    endRadius: 520
                )
                .ignoresSafeArea()
            }
        }
    }
}

/// Elevated spatial V2 card surface with subtle hairline edge and cool contact shadow.
struct SignaCard<Content: View>: View {
    var cornerRadius: CGFloat = SignaTheme.cardRadius
    var padding: CGFloat = SignaTheme.cardInset
    var backgroundColor: Color = SignaTheme.group
    var strokeColor: Color? = nil
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let edgeColor = strokeColor ?? (
            contrast == .increased
                ? SignaTheme.secondary.opacity(0.55)
                : (scheme == .dark ? Color.white.opacity(0.08) : Color(red: 0.12, green: 0.22, blue: 0.48).opacity(0.07))
        )
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(edgeColor, lineWidth: contrast == .increased ? 1.2 : 0.75)
            }
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .shadow(
                color: scheme == .dark ? .clear : Color(red: 0.08, green: 0.16, blue: 0.42).opacity(0.065),
                radius: 14,
                x: 0,
                y: 6
            )
    }
}

/// Full-width 54 pt cobalt capsule CTA.
struct SignaPrimaryCapsuleButtonStyle: ButtonStyle {
    var height: CGFloat = SignaTheme.capsuleHeight
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(isEnabled ? SignaTheme.onInk : SignaTheme.quiet)
            .frame(maxWidth: .infinity, minHeight: height)
            .padding(.horizontal, 20)
            .background(
                isEnabled ? SignaTheme.primaryCapsule : SignaTheme.group.opacity(0.85),
                in: Capsule()
            )
            .overlay {
                if !isEnabled {
                    Capsule().strokeBorder(SignaTheme.secondary.opacity(0.25), lineWidth: 1)
                }
            }
            .scaleEffect((configuration.isPressed && !reduceMotion) ? 0.985 : 1.0)
            .opacity(configuration.isPressed ? 0.9 : 1.0)
            .animation(SignaTheme.Motion.cardSpring(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

/// Compact cobalt-on-tint action pill (Sign / Install / Get / Update / Copy) with >=44 pt hit target.
struct SignaTintedPillButtonStyle: ButtonStyle {
    var foreground: Color = SignaTheme.ink
    var background: Color = SignaTheme.tint
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(foreground)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(background, in: Capsule())
            .frame(minWidth: SignaTheme.minimumTarget, minHeight: SignaTheme.minimumTarget)
            .contentShape(Rectangle())
            .scaleEffect((configuration.isPressed && !reduceMotion) ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.85 : 1.0)
    }
}

/// Keep alias for any shared caller.
struct InkPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SignaPrimaryCapsuleButtonStyle().makeBody(configuration: configuration)
    }
}

struct InkRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SignaTintedPillButtonStyle().makeBody(configuration: configuration)
    }
}

/// Native-first toolbar button for dynamic or animated icons (e.g. rotating refresh / progress).
/// On iOS 26+, lets `.toolbar` render a single native Liquid Glass circle/capsule without nesting custom glass.
struct SignaCircularGlassButton<LabelContent: View>: View {
    let action: () -> Void
    let accessibilityLabel: LocalizedStringKey
    @ViewBuilder let label: () -> LabelContent
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if #available(iOS 26, *) {
            Button(action: action) {
                label()
                    .foregroundStyle(SignaTheme.primary)
            }
            .tint(SignaTheme.primary)
            .accessibilityLabel(accessibilityLabel)
        } else {
            Button(action: action) {
                ZStack {
                    legacyCircle
                    label()
                        .foregroundStyle(SignaTheme.primary)
                }
                .frame(width: 40, height: 40)
                .frame(minWidth: SignaTheme.minimumTarget, minHeight: SignaTheme.minimumTarget)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityLabel)
        }
    }

    @ViewBuilder private var legacyCircle: some View {
        if reduceTransparency {
            Circle()
                .fill(SignaTheme.group)
                .overlay(Circle().strokeBorder(SignaTheme.secondary.opacity(0.28), lineWidth: 1))
        } else {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(
                    Circle().strokeBorder(
                        scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06),
                        lineWidth: 0.75
                    )
                )
        }
    }
}

/// Native-first static glyph button for `.toolbar` items (back, plus, close).
/// Uses a bare template `Image` on iOS 26+ so UIKit renders a crisp single circular Liquid Glass button.
struct SignaToolbarIconButton: View {
    let glyph: String
    var size: CGFloat = 19
    var mirrorsInRTL: Bool = false
    let accessibilityLabel: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        if #available(iOS 26, *) {
            Button(action: action) {
                Image("v2-glyph-\(glyph)")
                    .renderingMode(.template)
                    .flipsForRightToLeftLayoutDirection(mirrorsInRTL)
            }
            .tint(SignaTheme.primary)
            .accessibilityLabel(accessibilityLabel)
        } else {
            SignaCircularGlassButton(action: action, accessibilityLabel: accessibilityLabel) {
                SignaGlyph(name: glyph, size: size, mirrorsInRTL: mirrorsInRTL)
            }
        }
    }
}

/// Native-first glyph label for `Menu` controls placed inside `.toolbar`.
/// Returns a bare template `Image` on iOS 26+ so UIKit uses the native circular/capsule Liquid Glass chrome.
struct SignaToolbarMenuIcon: View {
    let glyph: String
    var size: CGFloat = 19
    var mirrorsInRTL: Bool = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if #available(iOS 26, *) {
            Image("v2-glyph-\(glyph)")
                .renderingMode(.template)
                .flipsForRightToLeftLayoutDirection(mirrorsInRTL)
        } else {
            ZStack {
                legacyCircle
                SignaGlyph(name: glyph, size: size, mirrorsInRTL: mirrorsInRTL)
                    .foregroundStyle(SignaTheme.primary)
            }
            .frame(width: 40, height: 40)
            .frame(minWidth: SignaTheme.minimumTarget, minHeight: SignaTheme.minimumTarget)
            .contentShape(Circle())
        }
    }

    @ViewBuilder private var legacyCircle: some View {
        if reduceTransparency {
            Circle()
                .fill(SignaTheme.group)
                .overlay(Circle().strokeBorder(SignaTheme.secondary.opacity(0.28), lineWidth: 1))
        } else {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(
                    Circle().strokeBorder(
                        scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06),
                        lineWidth: 0.75
                    )
                )
        }
    }
}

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

/// Exact 30 pt trailing source status disk inside an independent 44x44 pt hit target (S13 / S14 / S15).
struct SignaSourceStatusButton: View {
    enum Mode {
        case loading
        case failedAdd
        case failedRefresh
    }

    let mode: Mode
    let accessibilityLabel: LocalizedStringKey
    let action: () -> Void
    @State private var spinning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Group {
                switch mode {
                case .loading:
                    Image("v2-loading")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 30, height: 30)
                        .rotationEffect(.degrees(spinning && !reduceMotion ? 360 : 0))
                        .animation(
                            reduceMotion ? nil : .linear(duration: 0.95).repeatForever(autoreverses: false),
                            value: spinning
                        )
                        .onAppear { spinning = true }
                        .onDisappear { spinning = false }
                case .failedAdd:
                    Image("v2-retry-block")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 30, height: 30)
                case .failedRefresh:
                    Image("v2-retry-stale")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 30, height: 30)
                }
            }
            .frame(width: SignaTheme.minimumTarget, height: SignaTheme.minimumTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isButton)
    }
}

/// Morphing source download action (`Get` / `Update` / live ring + cancel / `Open in Apps`).
struct SignaDownloadRingButton: View {
    let match: SourceLibraryMatch
    let download: SourceDownloadState?
    let onGet: () -> Void
    let onCancel: (String) -> Void
    let onOpenInApps: () -> Void
    @State private var spinning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let download {
            Button {
                onCancel(download.key)
            } label: {
                ZStack {
                    Circle()
                        .stroke(SignaTheme.tint, lineWidth: 3)
                    if let fraction = download.fractionCompleted {
                        Circle()
                            .trim(from: 0, to: max(0.06, min(fraction, 1)))
                            .stroke(SignaTheme.ink, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    } else {
                        Circle()
                            .trim(from: 0, to: 0.28)
                            .stroke(SignaTheme.ink, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(spinning && !reduceMotion ? 360 : -90))
                            .animation(
                                reduceMotion ? nil : .linear(duration: 0.9).repeatForever(autoreverses: false),
                                value: spinning
                            )
                            .onAppear { spinning = true }
                            .onDisappear { spinning = false }
                    }
                    RoundedRectangle(cornerRadius: 2)
                        .fill(SignaTheme.ink)
                        .frame(width: 8.5, height: 8.5)
                }
                .frame(width: 32, height: 32)
                .frame(minWidth: SignaTheme.minimumTarget, minHeight: SignaTheme.minimumTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel")
        } else {
            switch match {
            case .inLibrary:
                Button(action: onOpenInApps) {
                    Text("Open")
                }
                .buttonStyle(SignaTintedPillButtonStyle(foreground: SignaTheme.pass, background: SignaTheme.passBg))
            case .updateAvailable:
                Button(action: onGet) {
                    Text("Update")
                }
                .buttonStyle(SignaTintedPillButtonStyle(foreground: SignaTheme.ink, background: SignaTheme.tint))
            case .notDownloaded:
                Button(action: onGet) {
                    Text("Get")
                }
                .buttonStyle(SignaTintedPillButtonStyle(foreground: SignaTheme.ink, background: SignaTheme.tint))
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

#if canImport(UIKit)
/// Persistent delegate attached per `UINavigationController` so interactive edge pop
/// never leaves `delegate == nil` or freezes touches on pop back to root.
@MainActor
private final class SignaNavInteractivePopCoordinator: NSObject, UIGestureRecognizerDelegate {
    private static var associatedKey: UInt8 = 0
    private weak var navigationController: UINavigationController?
    private let perControllerEnabled = NSMapTable<UIViewController, NSNumber>.weakToStrongObjects()

    init(navigationController: UINavigationController) {
        self.navigationController = navigationController
        super.init()
    }

    static func install(on nav: UINavigationController) -> SignaNavInteractivePopCoordinator {
        if let existing = objc_getAssociatedObject(nav, &associatedKey) as? SignaNavInteractivePopCoordinator {
            nav.interactivePopGestureRecognizer?.isEnabled = true
            if nav.interactivePopGestureRecognizer?.delegate !== existing {
                nav.interactivePopGestureRecognizer?.delegate = existing
            }
            return existing
        }
        let coordinator = SignaNavInteractivePopCoordinator(navigationController: nav)
        objc_setAssociatedObject(
            nav,
            &associatedKey,
            coordinator,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
        nav.interactivePopGestureRecognizer?.isEnabled = true
        nav.interactivePopGestureRecognizer?.delegate = coordinator
        return coordinator
    }

    func setEnabled(_ enabled: Bool, for viewController: UIViewController) {
        perControllerEnabled.setObject(NSNumber(value: enabled), forKey: viewController)
        if viewController === navigationController?.topViewController {
            if #available(iOS 26, *) {
                navigationController?.interactiveContentPopGestureRecognizer?.isEnabled = enabled
            }
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let nav = navigationController,
              nav.viewControllers.count > 1,
              nav.transitionCoordinator == nil,
              let top = nav.topViewController else {
            return false
        }
        if let flag = perControllerEnabled.object(forKey: top) {
            return flag.boolValue
        }
        return true
    }
}

/// Restores UIKit's native edge interactive pop gesture for pushed SwiftUI screens that hide the system back button.
private final class InteractivePopHelperController: UIViewController {
    var isPopEnabled: Bool = true
    private weak var registeredHostVC: UIViewController?

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        applyConfiguration()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyConfiguration()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applyConfiguration()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent || isBeingDismissed {
            restoreContentPopIfNeeded()
        }
    }

    func applyConfiguration() {
        guard let nav = navigationController else { return }
        let coordinator = SignaNavInteractivePopCoordinator.install(on: nav)
        if let host = resolveHostViewController(in: nav) {
            registeredHostVC = host
            coordinator.setEnabled(isPopEnabled, for: host)
        }
    }

    private func restoreContentPopIfNeeded() {
        guard let nav = navigationController else { return }
        if #available(iOS 26, *) {
            nav.interactiveContentPopGestureRecognizer?.isEnabled = true
        }
    }

    private func resolveHostViewController(in nav: UINavigationController) -> UIViewController? {
        var current: UIViewController? = self
        while let candidate = current {
            if candidate.parent === nav {
                return candidate
            }
            current = candidate.parent
        }
        return registeredHostVC ?? nav.topViewController
    }
}

private struct SignaInteractivePopConfigurator: UIViewControllerRepresentable {
    let enabled: Bool

    func makeUIViewController(context: Context) -> InteractivePopHelperController {
        let controller = InteractivePopHelperController()
        controller.isPopEnabled = enabled
        return controller
    }

    func updateUIViewController(_ uiViewController: InteractivePopHelperController, context: Context) {
        uiViewController.isPopEnabled = enabled
        uiViewController.applyConfiguration()
    }
}

/// Recognizes a leading-to-trailing horizontal back-swipe anywhere below the top bar / text inputs
/// to step back one in-app state (e.g. exit search mode) consistently with navigation stack pop.
private final class BackSwipeDismissController: UIViewController, UIGestureRecognizerDelegate {
    var isEnabled: Bool = true
    var isRTL: Bool = false
    var onDismiss: (() -> Void)?

    private weak var attachedView: UIView?
    private weak var panRecognizer: UIPanGestureRecognizer?
    private var didTrigger = false

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        attachIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        attachIfNeeded()
    }

    func detach() {
        if let attachedView, let panRecognizer {
            attachedView.removeGestureRecognizer(panRecognizer)
        }
        attachedView = nil
        panRecognizer = nil
        didTrigger = false
    }

    func attachIfNeeded() {
        guard let targetView = resolveTargetView() else { return }
        if attachedView === targetView, panRecognizer != nil {
            return
        }
        detach()

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.cancelsTouchesInView = false
        pan.delegate = self
        targetView.addGestureRecognizer(pan)

        attachedView = targetView
        panRecognizer = pan
    }

    private func resolveTargetView() -> UIView? {
        var current: UIView? = view.superview
        while let candidate = current {
            if candidate is UIWindow {
                break
            }
            if candidate.bounds.width > 10 && candidate.bounds.height > 10 {
                return candidate
            }
            current = candidate.superview
        }
        return nil
    }

    private func isInsideTextInput(hit: UIView?, stoppingAt root: UIView) -> Bool {
        var current = hit
        while let candidate = current {
            if candidate is UITextField || candidate is UITextView {
                return true
            }
            if candidate === root {
                break
            }
            current = candidate.superview
        }
        return false
    }

    private func isInsideHorizontalScrollView(hit: UIView?, stoppingAt root: UIView) -> Bool {
        var current = hit
        while let candidate = current {
            if let scrollView = candidate as? UIScrollView,
               scrollView.contentSize.width > scrollView.bounds.width + 1 {
                return true
            }
            if candidate === root {
                break
            }
            current = candidate.superview
        }
        return false
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            didTrigger = false
        case .changed, .ended:
            guard !didTrigger, isEnabled, let targetView = pan.view else { return }
            let dx = isRTL ? -pan.translation(in: targetView).x : pan.translation(in: targetView).x
            let vx = isRTL ? -pan.velocity(in: targetView).x : pan.velocity(in: targetView).x
            if dx >= 56 || (pan.state == .ended && dx >= 28 && vx >= 260) {
                didTrigger = true
                pan.isEnabled = false
                pan.isEnabled = true
                SignaHaptics.selection()
                onDismiss?()
            }
        case .cancelled, .failed:
            didTrigger = false
        default:
            break
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard isEnabled,
              let pan = gestureRecognizer as? UIPanGestureRecognizer,
              let targetView = pan.view else {
            return false
        }
        let point = pan.location(in: targetView)
        if point.y < targetView.safeAreaInsets.top + 64 {
            return false
        }
        let hit = targetView.hitTest(point, with: nil)
        if isInsideTextInput(hit: hit, stoppingAt: targetView) {
            return false
        }
        if isInsideHorizontalScrollView(hit: hit, stoppingAt: targetView) {
            return false
        }
        let vel = pan.velocity(in: targetView)
        let forwardVel = isRTL ? -vel.x : vel.x
        return forwardVel > 60 && abs(vel.x) > abs(vel.y) * 1.4
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

private struct SignaBackSwipeDismissConfigurator: UIViewControllerRepresentable {
    let enabled: Bool
    let isRTL: Bool
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> BackSwipeDismissController {
        let controller = BackSwipeDismissController()
        controller.isEnabled = enabled
        controller.isRTL = isRTL
        controller.onDismiss = onDismiss
        return controller
    }

    func updateUIViewController(_ uiViewController: BackSwipeDismissController, context: Context) {
        uiViewController.isEnabled = enabled
        uiViewController.isRTL = isRTL
        uiViewController.onDismiss = onDismiss
        uiViewController.attachIfNeeded()
    }

    static func dismantleUIViewController(_ uiViewController: BackSwipeDismissController, coordinator: ()) {
        uiViewController.detach()
    }
}

private struct SignaBackSwipeDismissModifier: ViewModifier {
    @Environment(\.layoutDirection) private var layoutDirection
    let enabled: Bool
    let onDismiss: () -> Void

    func body(content: Content) -> some View {
        content.background(
            SignaBackSwipeDismissConfigurator(
                enabled: enabled,
                isRTL: layoutDirection == .rightToLeft,
                onDismiss: onDismiss
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        )
    }
}
#endif

extension View {
    func signaInteractivePop(enabled: Bool = true) -> some View {
        #if canImport(UIKit)
        background(
            SignaInteractivePopConfigurator(enabled: enabled)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        )
        #else
        self
        #endif
    }

    /// Steps back one in-app state (e.g. cancels active search) on a leading-to-trailing horizontal back-swipe.
    func signaBackSwipeDismiss(enabled: Bool, onDismiss: @escaping () -> Void) -> some View {
        #if canImport(UIKit)
        modifier(SignaBackSwipeDismissModifier(enabled: enabled, onDismiss: onDismiss))
        #else
        self
        #endif
    }

    /// Enables horizontal left/right swipes on blank space or non-row sections of a `List`
    /// while leaving card row swipes (e.g. swipe-to-delete) untouched.
    func signaBlankAreaHorizontalSwipe(
        enabled: Bool = true,
        hasRowSection: Bool,
        rowSectionIndex: Int = 1,
        onSwipeLeft: @escaping () -> Void,
        onSwipeRight: @escaping () -> Void
    ) -> some View {
        #if canImport(UIKit)
        background(
            SignaBlankAreaSwipeConfigurator(
                enabled: enabled,
                hasRowSection: hasRowSection,
                rowSectionIndex: rowSectionIndex,
                onSwipeLeft: onSwipeLeft,
                onSwipeRight: onSwipeRight
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        )
        #else
        self
        #endif
    }
}

#if canImport(UIKit)
/// Centralized tactile haptics for downloads, imports, and segmented switches.
@MainActor
enum SignaHaptics {
    static func downloadStarted() {
        let gen = UIImpactFeedbackGenerator(style: .medium)
        gen.prepare()
        gen.impactOccurred(intensity: 0.85)
    }

    static func downloadCompleted() {
        let gen = UINotificationFeedbackGenerator()
        gen.prepare()
        gen.notificationOccurred(.success)
    }

    static func downloadFailed() {
        let gen = UINotificationFeedbackGenerator()
        gen.prepare()
        gen.notificationOccurred(.error)
    }

    static func downloadCancelled() {
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.prepare()
        gen.impactOccurred(intensity: 0.7)
    }

    static func selection() {
        let gen = UISelectionFeedbackGenerator()
        gen.prepare()
        gen.selectionChanged()
    }
}

private final class BlankAreaSwipeController: UIViewController, UIGestureRecognizerDelegate {
    var isEnabled: Bool = true
    var hasRowSection: Bool = false
    var rowSectionIndex: Int = 1
    var onSwipeLeft: (() -> Void)?
    var onSwipeRight: (() -> Void)?

    private weak var attachedCollectionView: UICollectionView?
    private weak var leftRecognizer: UISwipeGestureRecognizer?
    private weak var rightRecognizer: UISwipeGestureRecognizer?

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        attachIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        attachIfNeeded()
    }

    func detach() {
        if let cv = attachedCollectionView {
            if let l = leftRecognizer { cv.removeGestureRecognizer(l) }
            if let r = rightRecognizer { cv.removeGestureRecognizer(r) }
        }
        attachedCollectionView = nil
        leftRecognizer = nil
        rightRecognizer = nil
    }

    func attachIfNeeded() {
        guard let collectionView = findNearbyCollectionView() else { return }
        if attachedCollectionView === collectionView, leftRecognizer != nil, rightRecognizer != nil {
            return
        }
        if let prev = attachedCollectionView {
            if let l = leftRecognizer { prev.removeGestureRecognizer(l) }
            if let r = rightRecognizer { prev.removeGestureRecognizer(r) }
        }

        let left = UISwipeGestureRecognizer(target: self, action: #selector(handleLeft))
        left.direction = .left
        left.delegate = self
        left.cancelsTouchesInView = false

        let right = UISwipeGestureRecognizer(target: self, action: #selector(handleRight))
        right.direction = .right
        right.delegate = self
        right.cancelsTouchesInView = false

        collectionView.addGestureRecognizer(left)
        collectionView.addGestureRecognizer(right)

        attachedCollectionView = collectionView
        leftRecognizer = left
        rightRecognizer = right
    }

    private func findNearbyCollectionView() -> UICollectionView? {
        var current: UIView? = view
        while let candidate = current {
            if let cv = candidate as? UICollectionView {
                return cv
            }
            if let found = findDescendantCollectionView(in: candidate) {
                return found
            }
            current = candidate.superview
            // Stay bounded within the nearest SwiftUI list host container.
            if current is UIWindow { break }
        }
        return nil
    }

    private func findDescendantCollectionView(in root: UIView) -> UICollectionView? {
        for sub in root.subviews {
            if let cv = sub as? UICollectionView {
                return cv
            }
            if let nested = findDescendantCollectionView(in: sub) {
                return nested
            }
        }
        return nil
    }

    @objc private func handleLeft() {
        onSwipeLeft?()
    }

    @objc private func handleRight() {
        onSwipeRight?()
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard isEnabled, let collectionView = attachedCollectionView else { return false }
        let point = gestureRecognizer.location(in: collectionView)
        // Never hijack typing/selection inside search fields.
        if let hit = collectionView.hitTest(point, with: nil), hit is UITextField || hit.superview is UITextField {
            return false
        }
        // Let actual app card rows own horizontal swipes exclusively (swipe-to-delete).
        if hasRowSection,
           let indexPath = collectionView.indexPathForItem(at: point),
           indexPath.section == rowSectionIndex {
            return false
        }
        return true
    }
}

private struct SignaBlankAreaSwipeConfigurator: UIViewControllerRepresentable {
    let enabled: Bool
    let hasRowSection: Bool
    let rowSectionIndex: Int
    let onSwipeLeft: () -> Void
    let onSwipeRight: () -> Void

    func makeUIViewController(context: Context) -> BlankAreaSwipeController {
        let controller = BlankAreaSwipeController()
        controller.isEnabled = enabled
        controller.hasRowSection = hasRowSection
        controller.rowSectionIndex = rowSectionIndex
        controller.onSwipeLeft = onSwipeLeft
        controller.onSwipeRight = onSwipeRight
        return controller
    }

    func updateUIViewController(_ uiViewController: BlankAreaSwipeController, context: Context) {
        uiViewController.isEnabled = enabled
        uiViewController.hasRowSection = hasRowSection
        uiViewController.rowSectionIndex = rowSectionIndex
        uiViewController.onSwipeLeft = onSwipeLeft
        uiViewController.onSwipeRight = onSwipeRight
        uiViewController.attachIfNeeded()
    }

    static func dismantleUIViewController(_ uiViewController: BlankAreaSwipeController, coordinator: ()) {
        uiViewController.detach()
    }
}
#endif

/// V2.1 Expandable multi-line text with accurate truncation detection (collapsed to `collapsedLineLimit` lines).
struct SignaExpandableText: View {
    let text: String
    var collapsedLineLimit: Int = 4
    var font: Font = .subheadline
    var color: Color = SignaTheme.secondary

    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var clampedHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isTruncated: Bool {
        fullHeight > clampedHeight + 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(expanded ? nil : collapsedLineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .background {
                    GeometryReader { geo in
                        Color.clear
                            .preference(key: ClampedTextHeightKey.self, value: geo.size.height)
                    }
                }
                .background {
                    Text(text)
                        .font(font)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .background {
                            GeometryReader { geo in
                                Color.clear
                                    .preference(key: FullTextHeightKey.self, value: geo.size.height)
                            }
                        }
                }
                .onPreferenceChange(ClampedTextHeightKey.self) { value in
                    if !expanded && abs(clampedHeight - value) > 0.5 {
                        clampedHeight = value
                    }
                }
                .onPreferenceChange(FullTextHeightKey.self) { value in
                    if abs(fullHeight - value) > 0.5 {
                        fullHeight = value
                    }
                }

            if isTruncated || expanded {
                Button(expanded ? "Show less" : "Show more") {
                    withAnimation(SignaTheme.Motion.cardSpring(reduceMotion: reduceMotion)) {
                        expanded.toggle()
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(SignaTheme.ink)
                .padding(.top, 2)
                .buttonStyle(.plain)
            }
        }
    }
}

private struct ClampedTextHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct FullTextHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// RTL-safe wrapping layout for permission chips and plugin pills.
struct SignaFlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if rowWidth > 0 && rowWidth + spacing + size.width > maxWidth {
                totalHeight += rowHeight + lineSpacing
                maxRowWidth = max(maxRowWidth, rowWidth)
                rowWidth = size.width
                rowHeight = size.height
            } else {
                rowWidth += (rowWidth > 0 ? spacing : 0) + size.width
                rowHeight = max(rowHeight, size.height)
            }
        }
        totalHeight += rowHeight
        maxRowWidth = max(maxRowWidth, rowWidth)
        return CGSize(width: min(maxWidth, maxRowWidth), height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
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

/// Unified single-row root-tab header placing the large title on the exact same horizontal
/// centerline as trailing single-layer Liquid Glass controls (eliminating the empty nav-bar gap).
struct SignaRootTabHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let trailing: () -> Trailing

    init(
        title: LocalizedStringKey,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .font(.largeTitle.bold())
                .foregroundStyle(SignaTheme.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing()
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
    }
}

/// Single-layer 48x48 circular glass surface for root-tab header actions (zero nested circles).
struct SignaRootGlassCircle<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let base = content()
            .frame(width: 48, height: 48)
            .contentShape(Circle())
        if #available(iOS 26, *) {
            base.glassEffect(.regular.interactive(), in: Circle())
        } else if reduceTransparency {
            base.background(SignaTheme.group, in: Circle())
                .overlay(Circle().strokeBorder(SignaTheme.secondary.opacity(0.28), lineWidth: 1))
        } else {
            base.background(.ultraThinMaterial, in: Circle())
                .overlay(
                    Circle().strokeBorder(
                        scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06),
                        lineWidth: 0.75
                    )
                )
        }
    }
}

/// Single-layer 48 pt capsule glass surface for paired root-tab header actions.
struct SignaRootGlassCapsule<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let base = content()
            .padding(.horizontal, 3)
            .frame(height: 48)
        if #available(iOS 26, *) {
            base.glassEffect(.regular.interactive(), in: Capsule())
        } else if reduceTransparency {
            base.background(SignaTheme.group, in: Capsule())
                .overlay(Capsule().strokeBorder(SignaTheme.secondary.opacity(0.28), lineWidth: 1))
        } else {
            base.background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule().strokeBorder(
                        scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06),
                        lineWidth: 0.75
                    )
                )
        }
    }
}

/// Morphing single-layer glass surface shared by UI V2.8 root-tab expandable search capsules.
struct SignaRootMorphGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let morphID: String
    let namespace: Namespace.ID
    let animateMorph: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, *), !reduceTransparency {
            if animateMorph {
                content
                    .glassEffect(.regular.interactive(), in: shape)
                    .glassEffectID(morphID, in: namespace)
            } else {
                content
                    .glassEffect(.regular.interactive(), in: shape)
            }
        } else {
            let styled = content
                .background {
                    if reduceTransparency {
                        shape
                            .fill(SignaTheme.group)
                            .overlay(shape.strokeBorder(SignaTheme.secondary.opacity(0.28), lineWidth: 1))
                    } else {
                        shape
                            .fill(.ultraThinMaterial)
                            .overlay(
                                shape.strokeBorder(
                                    scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06),
                                    lineWidth: 0.75
                                )
                            )
                    }
                }
            if animateMorph {
                styled.matchedGeometryEffect(id: morphID, in: namespace)
            } else {
                styled
            }
        }
    }
}

/// Locked UI V2.8 root-tab header: morphs the trailing glass capsule into a full-width 48 pt search bar + Cancel.
/// Structured symmetrically inside `ZStack(alignment: .top)` to mirror `SourceDetailView` (S22) 1:1.
struct SignaRootExpandableSearchHeader<RestingCapsuleContent: View, EmptyTrailing: View>: View {
    let title: LocalizedStringKey
    let prompt: LocalizedStringKey
    let canSearch: Bool
    let isSearching: Bool
    @Binding var query: String
    var searchFocused: FocusState<Bool>.Binding
    let morphID: String
    let namespace: Namespace.ID
    let onDismissSearch: () -> Void
    var restingTrailingReservedWidth: CGFloat = 156
    @ViewBuilder let restingCapsuleContent: () -> RestingCapsuleContent
    @ViewBuilder let emptyTrailing: () -> EmptyTrailing

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if canSearch {
                ZStack(alignment: .leading) {
                    Text(title)
                        .font(.largeTitle.bold())
                        .foregroundStyle(SignaTheme.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.trailing, restingTrailingReservedWidth)
                        .accessibilityAddTraits(.isHeader)
                        .opacity(isSearching ? 0 : 1)
                        .animation(
                            reduceMotion
                                ? .easeInOut(duration: 0.08)
                                : (isSearching ? .easeOut(duration: 0.086) : .easeIn(duration: 0.16).delay(0.09)),
                            value: isSearching
                        )
                        .allowsHitTesting(!isSearching)
                        .accessibilityHidden(isSearching)

                    if #available(iOS 26, *) {
                        GlassEffectContainer(spacing: 8) {
                            morphHeaderRow
                        }
                    } else {
                        morphHeaderRow
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    Text(title)
                        .font(.largeTitle.bold())
                        .foregroundStyle(SignaTheme.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    emptyTrailing()
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .padding(.horizontal, SignaTheme.outerPadding)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background {
            SignaPaperBackground()
                .ignoresSafeArea(edges: .top)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.78),
                            .init(color: .clear, location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea(edges: .top)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var morphHeaderRow: some View {
        HStack(alignment: .center, spacing: 8) {
            if isSearching {
                activeSearchCapsule
                Button(action: onDismissSearch) {
                    Text("Cancel")
                        .font(.body.weight(.medium))
                        .foregroundStyle(SignaTheme.ink)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 44, minHeight: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .modifier(SignaStagedRevealModifier(delay: 0.173, duration: 0.102, reduceMotion: reduceMotion))
                .transition(.opacity)
            } else {
                Spacer(minLength: 0)
                restingCapsuleContent()
                    .padding(.horizontal, 3)
                    .frame(height: 48)
                    .modifier(
                        SignaRootMorphGlassSurface(
                            shape: Capsule(),
                            morphID: morphID,
                            namespace: namespace,
                            animateMorph: !reduceMotion
                        )
                    )
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 48)
    }

    private var activeSearchCapsule: some View {
        HStack(spacing: 8) {
            SignaGlyph(name: "search", size: 18)
                .foregroundStyle(SignaTheme.primary.opacity(0.8))
                .padding(.leading, 14)
                .accessibilityHidden(true)

            TextField(prompt, text: $query)
                .font(.body)
                .foregroundStyle(SignaTheme.primary)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .focused(searchFocused)
                .onSubmit {
                    searchFocused.wrappedValue = false
                }
                .frame(maxWidth: .infinity, minHeight: 46)
                .accessibilityLabel(prompt)
                .modifier(SignaStagedRevealModifier(delay: 0.115, duration: 0.138, reduceMotion: reduceMotion))

            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused.wrappedValue = true
                } label: {
                    SignaGlyph(name: "close", size: 14)
                        .foregroundStyle(SignaTheme.secondary)
                        .frame(width: 44, height: 46)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .modifier(SignaStagedRevealModifier(delay: 0.115, duration: 0.138, reduceMotion: reduceMotion))
            } else {
                Spacer(minLength: 8)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .modifier(
            SignaRootMorphGlassSurface(
                shape: Capsule(),
                morphID: morphID,
                namespace: namespace,
                animateMorph: !reduceMotion
            )
        )
    }
}

private struct SignaStagedRevealModifier: ViewModifier {
    let delay: Double
    let duration: Double
    let reduceMotion: Bool
    @State private var revealed = false

    func body(content: Content) -> some View {
        content
            .opacity(revealed ? 1 : 0)
            .onAppear {
                if reduceMotion {
                    revealed = true
                } else {
                    withAnimation(.easeOut(duration: duration).delay(delay)) {
                        revealed = true
                    }
                }
            }
    }
}

/// Shared Baby Seal + loupe empty state for search views across Sources, Source Detail, and Apps.
struct SignaSearchEmptyStateView: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(SignaTheme.tint)
                    .frame(width: 72, height: 72)
                BabySealMarkShape()
                    .fill(SignaTheme.ink, style: FillStyle(eoFill: true))
                    .frame(width: 46, height: 46)
                    .environment(\.layoutDirection, .leftToRight)
                ZStack {
                    Circle()
                        .fill(SignaTheme.group)
                        .frame(width: 26, height: 26)
                        .overlay {
                            Circle().strokeBorder(SignaTheme.ink.opacity(0.25), lineWidth: 1)
                        }
                    SignaGlyph(name: "search", size: 13)
                        .foregroundStyle(SignaTheme.ink)
                }
                .offset(x: 24, y: 22)
            }
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(SignaTheme.primary)
                    .multilineTextAlignment(.center)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(SignaTheme.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
    }
}
