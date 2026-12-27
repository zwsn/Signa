import SwiftUI
#if canImport(UIKit)
import UIKit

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
        guard isEnabled else { return }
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
