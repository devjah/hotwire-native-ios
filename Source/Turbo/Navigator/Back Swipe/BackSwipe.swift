import UIKit
import WebKit

/// Two fingers to the right on a Mac's trackpad go back, as in a browser.
///
/// The page is moved by hand and the screen popped only once the swipe has
/// gone back, rather than started as an interactive pop. A pop begins the
/// revealed page's visit straight away, on the one web view both pages share:
/// a swipe let go halfway would load the page it never left again, and a
/// framed report with it. Here such a swipe touches nothing.
///
/// Under the moving page is a picture of the one before, taken as it was
/// covered. The web view is still on the page being left.
final class BackSwipe: NSObject, UIGestureRecognizerDelegate {
    let pan = UIPanGestureRecognizer()

    private unowned let navigation: HotwireNavigationController
    private let pictures = NSMapTable<UIViewController, Picture>.weakToStrongObjects()
    private var phase = Phase.idle

    private enum Phase {
        case idle
        case undecided(taken: Bool, began: CFTimeInterval)
        case moving(Move)
        case settling
        /// Somebody else's until the fingers lift.
        case leftAlone
    }

    init(of navigation: HotwireNavigationController) {
        self.navigation = navigation
        super.init()
        pan.allowedScrollTypesMask = .continuous
        // Only the trackpad: a drag with the mouse selects text.
        pan.allowedTouchTypes = []
        pan.delegate = self
        pan.addTarget(self, action: #selector(panned))
        navigation.view.addGestureRecognizer(pan)
        silenceUIKit()
    }

    /// UIKit's own back gestures hear a Mac's trackpad too, wherever a
    /// navigation bar shows: every sheet. They know nothing of the page's
    /// sliders or of the Mac's setting, and begin the pop at once, so they keep
    /// to touches.
    private func silenceUIKit() {
        var recognizers = [navigation.interactivePopGestureRecognizer]
        if #available(iOS 26.0, *) { recognizers.append(navigation.interactiveContentPopGestureRecognizer) }
        for case let recognizer as UIPanGestureRecognizer in recognizers {
            recognizer.allowedScrollTypesMask = []
        }
    }

    // MARK: Pictures

    /// Keep what `screen` looks like for the swipe that comes back to it. By
    /// now its web view is with the next page, so this draws what is still on
    /// the display (`afterScreenUpdates: false`).
    func willCover(_ screen: UIViewController) {
        guard let view = screen.viewIfLoaded, view.window != nil, !view.bounds.isEmpty else { return }
        let format = UIGraphicsImageRendererFormat(for: view.traitCollection)
        format.opaque = true
        var isDrawn = false
        let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
            isDrawn = view.drawHierarchy(in: view.bounds, afterScreenUpdates: false)
        }
        guard isDrawn else { return }
        pictures.setObject(Picture(image: image, style: view.traitCollection.userInterfaceStyle), forKey: screen)
    }

    // MARK: The gesture

    /// It is asked to begin before the fingers have moved, so it listens beside
    /// every scroll view and tells by itself what is a scroll.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard case .idle = phase else { return false }
        return BackSwipeRules.isAllowedBySystem()
            && navigation.transitionCoordinator == nil
            && navigation.presentedViewController == nil
    }

    private var isRightToLeft: Bool {
        navigation.view.effectiveUserInterfaceLayoutDirection == .rightToLeft
    }

    private func towardBack(_ point: CGPoint) -> CGPoint {
        isRightToLeft ? CGPoint(x: -point.x, y: point.y) : point
    }

    @objc private func panned() {
        guard let view = navigation.view else { return }
        switch pan.state {
        case .began:
            let touched = view.hitTest(pan.location(in: view), with: nil)
            let taken = BackSwipeRules.isTaken(from: touched, upTo: view, rightToLeft: isRightToLeft)
            phase = .undecided(taken: taken, began: CACurrentMediaTime())
            follow(touched: touched)
        case .changed:
            follow(touched: nil)
        case .ended:
            follow(touched: nil)
            letGo(speed: towardBack(pan.velocity(in: view)).x)
        case .cancelled, .failed:
            letGo(speed: nil)
        default:
            break
        }
    }

    private func follow(touched: UIView?) {
        let moved = towardBack(pan.translation(in: navigation.view))
        switch phase {
        case let .undecided(taken, began):
            switch BackSwipeRules.heading(moved: moved) {
            case .undecided: break
            case .elsewhere: phase = .leftAlone
            case .back:
                // The page has the first event just before the pan begins.
                let claimed = webView.map { BackSwipePageClaim.shared.hasClaim(on: $0, since: began - 0.1) } ?? false
                phase = taken || claimed ? .leftAlone : begin()
                follow(touched: nil)
            }
        case let .moving(move):
            guard move.screen === navigation.topViewController else { return abandon(move) }
            move.follow(moved.x)
        case .idle, .settling, .leftAlone:
            break
        }
    }

    private var webView: WKWebView? {
        (navigation.topViewController as? Visitable)?.visitableView.webView
    }

    private func begin() -> Phase {
        let screens = navigation.viewControllers
        guard let screen = screens.last, screen.viewIfLoaded?.superview != nil else { return .leftAlone }
        let previous = screens.dropLast().last
        let move = Move(screen: screen, goesBack: previous != nil,
                        picture: previous.flatMap { pictures.object(forKey: $0) }, isRightToLeft: isRightToLeft)
        // A page can say it wanted the swipe a moment after it has begun.
        BackSwipePageClaim.shared.onClaim = { [weak self] claimed in
            guard let self, claimed === self.webView, case let .moving(move) = self.phase else { return }
            self.springBack(move, thenLeaveAlone: true)
        }
        return .moving(move)
    }

    private func letGo(speed: CGFloat?) {
        guard case let .moving(move) = phase else {
            if case .settling = phase { return }
            phase = .idle
            return
        }
        guard move.screen === navigation.topViewController else { return abandon(move) }
        if let speed, move.goesBack,
           BackSwipeRules.goesBack(moved: move.moved, speed: speed, width: move.width) {
            goBack(move, speed: speed)
        } else {
            springBack(move)
        }
    }

    // MARK: Letting go

    private func goBack(_ move: Move, speed: CGFloat) {
        phase = .settling
        let left = max(move.width - move.moved, 0)
        let duration = min(max(TimeInterval(left / max(speed, 1200)), 0.12), 0.3)
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut]) {
            move.follow(move.width)
        } completion: { [self] _ in
            phase = .idle
            guard move.screen === navigation.topViewController else { return move.end() }
            // Refused by the app, which has something to ask first.
            guard navigation.popFromBackSwipe() != nil else { return springBack(move) }
            navigation.view.layoutIfNeeded()
            move.end(under: navigation.topViewController)
        }
    }

    private func springBack(_ move: Move, thenLeaveAlone: Bool = false) {
        phase = .settling
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                       options: [.allowUserInteraction]) {
            move.follow(0)
        } completion: { [self] _ in
            move.end()
            let fingersDown = pan.state == .began || pan.state == .changed
            phase = thenLeaveAlone && fingersDown ? .leftAlone : .idle
        }
    }

    /// Another page opened, or this one left, under the fingers.
    private func abandon(_ move: Move) {
        move.end()
        phase = pan.state == .changed ? .leftAlone : .idle
    }
}

extension BackSwipe {
    /// What a covered screen looked like, and in which appearance.
    private final class Picture {
        let image: UIImage
        let style: UIUserInterfaceStyle

        init(image: UIImage, style: UIUserInterfaceStyle) {
            self.image = image
            self.style = style
        }
    }

    /// The page under the fingers, over the picture of the one before it.
    private final class Move {
        let screen: UIViewController
        let goesBack: Bool
        private(set) var moved: CGFloat = 0
        var width: CGFloat { page.bounds.width }

        private let page: UIView
        private let under = UIView()
        private let picture: UIImageView?
        private let shade = UIView()
        private let direction: CGFloat
        /// Held still, so a page sliding sideways doesn't also scroll.
        private let otherPans: [UIPanGestureRecognizer]

        init(screen: UIViewController, goesBack: Bool, picture: Picture?, isRightToLeft: Bool) {
            self.screen = screen
            self.goesBack = goesBack
            page = screen.view
            direction = isRightToLeft ? -1 : 1
            let style = page.traitCollection.userInterfaceStyle
            self.picture = picture.flatMap { $0.style == style ? UIImageView(image: $0.image) : nil }
            otherPans = Self.trackpadPans(in: page)

            under.frame = page.frame
            under.clipsToBounds = true
            under.backgroundColor = page.backgroundColor ?? .systemBackground
            under.isUserInteractionEnabled = false
            if goesBack {
                if let picture = self.picture {
                    picture.center.x = under.bounds.midX
                    picture.frame.origin.y = 0
                    under.addSubview(picture)
                }
                shade.frame = under.bounds
                shade.backgroundColor = .black
                under.addSubview(shade)
            }
            page.superview?.insertSubview(under, belowSubview: page)

            page.layer.shadowColor = UIColor.black.cgColor
            page.layer.shadowOpacity = 0.2
            page.layer.shadowRadius = 8
            page.layer.shadowPath = UIBezierPath(rect: page.bounds).cgPath
            otherPans.forEach { $0.isEnabled = false }
            follow(0)
        }

        func follow(_ distance: CGFloat) {
            moved = min(max(distance, 0), width)
            let offset = goesBack ? moved : BackSwipeRules.give(moved: moved)
            let progress = width > 0 ? moved / width : 0
            page.transform = CGAffineTransform(translationX: offset * direction, y: 0)
            picture?.transform = CGAffineTransform(translationX: -(1 - progress) * width * 0.3 * direction, y: 0)
            shade.alpha = 0.12 * (1 - progress)
        }

        /// With `revealed`, the page before is back: its picture stays over it
        /// until the web view, just moved there, has drawn.
        func end(under revealed: UIViewController? = nil) {
            if let revealed, picture != nil, let container = revealed.viewIfLoaded?.superview {
                container.addSubview(under)
                uncover(revealed, by: CACurrentMediaTime() + 0.5)
            } else {
                under.removeFromSuperview()
            }
            page.transform = .identity
            page.layer.shadowOpacity = 0
            page.layer.shadowPath = nil
            otherPans.forEach { $0.isEnabled = true }
        }

        private func uncover(_ revealed: UIViewController, by deadline: CFTimeInterval) {
            guard let page = (revealed as? Visitable)?.visitableView, let webView = page.webView,
                  CACurrentMediaTime() < deadline else { return under.removeFromSuperview() }
            guard page.isShowingScreenshot else {
                let pixel = WKSnapshotConfiguration()
                pixel.rect = CGRect(x: 0, y: 0, width: 1, height: 1)
                // Answers once the web view has next drawn.
                return webView.takeSnapshot(with: pixel) { [under] _, _ in under.removeFromSuperview() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { self.uncover(revealed, by: deadline) }
        }

        private static func trackpadPans(in view: UIView) -> [UIPanGestureRecognizer] {
            BackSwipeRules.trackpadPans(of: view) + view.subviews.flatMap(trackpadPans(in:))
        }
    }
}
