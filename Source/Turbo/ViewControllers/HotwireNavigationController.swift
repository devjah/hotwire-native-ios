import UIKit

/// The `HotwireNavigationController` is a custom subclass of `UINavigationController` designed to enhance the management of `VisitableViewController` instances within a navigation stack.
/// It tracks the reasons why a view controller appears or disappears, which is crucial for handling navigation in Hotwire-powered applications.
/// - Important: If you are using a custom or third-party navigation controller, subclass `HotwireNavigationController` to integrate its behavior.
///
/// ## Usage Notes
///
/// - **Integrating with Custom Navigation Controllers:**
///   If you're using a custom or third-party navigation controller, subclass `HotwireNavigationController` to incorporate the necessary behavior.
///
///   ```swift
///   open class YourCustomNavigationController: HotwireNavigationController {
///       // Make sure to always call super when overriding functions from `HotwireNavigationController`.
///   }
///   ```
///
/// - **Extensibility:**
///   The class is marked as `open`, allowing you to subclass and extend its functionality to suit your specific needs.
///
/// ## Limitations
///
/// - **Other Container Controllers:**
///   The current implementation focuses on `UINavigationController` and includes handling for `UITabBarController`. It does not provide out-of-the-box support for other container controllers like `UISplitViewController`.
///
/// - **Custom Navigation Setups:**
///   For completely custom navigation setups or container controllers, you will need to implement similar logic to manage the `appearReason` and `disappearReason` of `VisitableViewController` instances.
open class HotwireNavigationController: UINavigationController {
    /// Invoked after this navigation controller's view disappears because it was
    /// dismissed from a modal presentation (or an ancestor was).
    ///
    /// `NavigationHierarchyController` uses this to keep stacked modal state in sync
    /// when a stacked modal is dismissed outside of its control — e.g. an interactive
    /// swipe-down or a direct `dismiss(animated:)` call from app code.
    var modalDismissalHandler: (() -> Void)?

    /// Two fingers on a Mac's trackpad (`HotwireConfig.swipesBackOnMac`).
    private(set) var backSwipe: BackSwipe?

    open override func viewDidLoad() {
        super.viewDidLoad()
        #if targetEnvironment(macCatalyst)
        if Hotwire.config.swipesBackOnMac { backSwipe = BackSwipe(of: self) }
        #endif
    }

    /// Goes back once a two-finger swipe has moved the page away, so without
    /// animation. Override it where the app's Back button does more than pop.
    /// Return nil to stay, for example to ask about unsaved text first: the
    /// page then springs back.
    @discardableResult
    open func popFromBackSwipe() -> UIViewController? {
        popViewController(animated: false)
    }

    open override func pushViewController(_ viewController: UIViewController, animated: Bool) {
        if let topViewController { backSwipe?.willCover(topViewController) }

        if let visitableViewController = viewController as? VisitableViewController {
            visitableViewController.appearReason = .pushedOntoNavigationStack
        }

        if let topVisitableViewController = topViewController as? VisitableViewController {
            topVisitableViewController.disappearReason = .coveredByPush
        }

        if Hotwire.config.hideTabBarWhenPushed {
            viewController.hidesBottomBarWhenPushed = (viewControllers.count >= 1)
        }

        super.pushViewController(viewController, animated: animated)
    }

    open override func popViewController(animated: Bool) -> UIViewController? {
        let poppedViewController = super.popViewController(animated: animated)
        if let poppedVisitableViewController = poppedViewController as? VisitableViewController {
            poppedVisitableViewController.disappearReason = .poppedFromNavigationStack
        }

        if let topVisitableViewController = topViewController as? VisitableViewController {
            topVisitableViewController.appearReason = .revealedByPop
        }

        return poppedViewController
    }

    open override func setViewControllers(_ viewControllers: [UIViewController], animated: Bool) {
        if Hotwire.config.hideTabBarWhenPushed {
            for (index, viewController) in viewControllers.enumerated() {
                viewController.hidesBottomBarWhenPushed = (index != 0)
            }
        }

        super.setViewControllers(viewControllers, animated: animated)
    }

    open override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
        if let topVisitableViewController = topViewController as? VisitableViewController {
            topVisitableViewController.appearReason = .revealedByModalDismiss
        }
        super.dismiss(animated: flag, completion: completion)
    }

    open override func present(_ viewControllerToPresent: UIViewController, animated flag: Bool, completion: (() -> Void)? = nil) {
        if let topVisitableViewController = topViewController as? VisitableViewController {
            topVisitableViewController.disappearReason = .coveredByModal
        }
        super.present(viewControllerToPresent, animated: flag, completion: completion)
    }

    open override func viewWillAppear(_ animated: Bool) {
        if let topVisitableViewController = topViewController as? VisitableViewController,
           topVisitableViewController.disappearReason == .tabDeselected {
            topVisitableViewController.appearReason = .tabSelected
        }
        super.viewWillAppear(animated)
    }

    open override func viewWillDisappear(_ animated: Bool) {
        if tabBarController != nil,
           let topVisitableViewController = topViewController as? VisitableViewController {
            topVisitableViewController.disappearReason = .tabDeselected
        }

        super.viewWillDisappear(animated)
    }

    open override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)

        if isBeingDismissed {
            modalDismissalHandler?()
        }
    }
}
