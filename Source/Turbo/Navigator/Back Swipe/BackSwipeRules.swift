import AVKit
import UIKit

/// Who a two-finger swipe belongs to, and what letting go of it does. Kept
/// apart from the gesture so the rules can be tested without a trackpad.
enum BackSwipeRules {
    /// How far the fingers move before it is told what they are doing.
    static let decisionDistance: CGFloat = 6

    enum Heading {
        case undecided
        case back
        /// Up, down, on, or something that moves sideways itself.
        case elsewhere
    }

    /// The Mac's own "Swipe between pages" setting for the trackpad (System
    /// Settings, Trackpad). The key is missing until someone changes it, and
    /// the Mac then has it on. Read each time: it can change while the app runs.
    static func isAllowedBySystem(_ defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: "AppleEnableSwipeNavigateWithScrolls") != nil else { return true }
        return defaults.bool(forKey: "AppleEnableSwipeNavigateWithScrolls")
    }

    /// `moved` has its x toward "back": to the right, or to the left where the
    /// app reads right to left.
    static func heading(moved: CGPoint) -> Heading {
        guard max(abs(moved.x), abs(moved.y)) >= decisionDistance else { return .undecided }
        return moved.x > abs(moved.y) * 2 ? .back : .elsewhere
    }

    /// Whether letting go here goes back: past a third of the page, or flung
    /// that way. A flick toward the start position always stays.
    static func goesBack(moved: CGFloat, speed: CGFloat, width: CGFloat) -> Bool {
        if speed < -200 { return false }
        return moved > width / 3 || (speed > 500 && moved > 20)
    }

    /// How far a page with nothing before it gives, which is never far.
    static func give(moved: CGFloat, limit: CGFloat = 48) -> CGFloat {
        guard moved > 0 else { return 0 }
        return limit * (1 - 1 / (moved * 0.3 / limit + 1))
    }

    /// Whether anything between `view` and `container` keeps a sideways swipe
    /// for itself. Asked as the swipe begins, before anything has scrolled.
    static func isTaken(from view: UIView?, upTo container: UIView, rightToLeft: Bool) -> Bool {
        var next = view
        while let view = next, view !== container {
            if view is UISlider || hasRoomToGoBack(view, rightToLeft: rightToLeft) || pansWithTrackpad(view) {
                return true
            }
            next = view.superview
        }
        return false
    }

    /// Something scrolled sideways, away from the edge a swipe back pulls at:
    /// a wide table, a carousel, a picture zoomed in. Web pages count too.
    /// WebKit gives every scrolling element a scroll view of its own, one
    /// inside a frame from another site included.
    private static func hasRoomToGoBack(_ view: UIView, rightToLeft: Bool) -> Bool {
        guard let scroll = view as? UIScrollView, scroll.isScrollEnabled else { return false }
        let inset = scroll.adjustedContentInset
        let first = -inset.left
        let last = scroll.contentSize.width + inset.right - scroll.bounds.width
        guard last > first + 1 else { return false }
        return rightToLeft ? scroll.contentOffset.x < last - 1 : scroll.contentOffset.x > first + 1
    }

    /// A pager or a map with a trackpad pan of its own. The system's video
    /// player has some as well, wherever it is touched, and would leave a page
    /// that is all video with no way back.
    private static func pansWithTrackpad(_ view: UIView) -> Bool {
        let own = (view as? UIScrollView)?.panGestureRecognizer
        return trackpadPans(of: view).contains { $0 !== own } && !isInPlayer(view)
    }

    static func trackpadPans(of view: UIView) -> [UIPanGestureRecognizer] {
        (view.gestureRecognizers ?? []).compactMap { $0 as? UIPanGestureRecognizer }
            .filter { $0.isEnabled && $0.allowedScrollTypesMask.contains(.continuous) }
    }

    private static func isInPlayer(_ view: UIView) -> Bool {
        let owner = sequence(first: view as UIResponder, next: \.next).first { $0 is UIViewController }
        return owner is AVPlayerViewController
    }
}
