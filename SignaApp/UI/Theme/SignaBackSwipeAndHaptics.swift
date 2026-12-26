#if canImport(UIKit)
import SwiftUI
import UIKit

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

struct SignaBackSwipeDismissModifier: ViewModifier {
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
#endif
