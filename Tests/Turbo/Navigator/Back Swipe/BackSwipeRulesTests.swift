import AVKit
@testable import HotwireNative
import UIKit
import XCTest

@MainActor
final class BackSwipeRulesTests: XCTestCase {
    private let page = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))

    // MARK: What the fingers are doing

    func test_heading_waitsUntilTheFingersHaveMoved() {
        XCTAssertEqual(BackSwipeRules.heading(moved: CGPoint(x: 5, y: 0)), .undecided)
        XCTAssertEqual(BackSwipeRules.heading(moved: CGPoint(x: 6, y: 0)), .back)
    }

    func test_heading_leavesAMostlyVerticalScrollAlone() {
        XCTAssertEqual(BackSwipeRules.heading(moved: CGPoint(x: 6, y: 20)), .elsewhere)
        XCTAssertEqual(BackSwipeRules.heading(moved: CGPoint(x: 10, y: 6)), .elsewhere)
    }

    func test_heading_leavesASwipeOnAlone() {
        XCTAssertEqual(BackSwipeRules.heading(moved: CGPoint(x: -20, y: 0)), .elsewhere)
    }

    // MARK: Letting go

    func test_goesBack_pastAThirdOfThePage() {
        XCTAssertFalse(BackSwipeRules.goesBack(moved: 120, speed: 0, width: 400))
        XCTAssertTrue(BackSwipeRules.goesBack(moved: 140, speed: 0, width: 400))
    }

    func test_goesBack_whenFlung_butNotWhenFlungTheOtherWay() {
        XCTAssertTrue(BackSwipeRules.goesBack(moved: 40, speed: 900, width: 400))
        XCTAssertFalse(BackSwipeRules.goesBack(moved: 10, speed: 900, width: 400))
        XCTAssertFalse(BackSwipeRules.goesBack(moved: 300, speed: -500, width: 400))
    }

    func test_give_staysSmall() {
        XCTAssertEqual(BackSwipeRules.give(moved: 0), 0)
        XCTAssertGreaterThan(BackSwipeRules.give(moved: 100), 5)
        XCTAssertLessThan(BackSwipeRules.give(moved: 5000), 48)
    }

    // MARK: Who owns it

    func test_plainContent_leavesTheSwipeToBack() {
        XCTAssertFalse(isTaken(from: add(UIView())))
    }

    func test_somethingWide_ownsTheSwipeOnlyAwayFromItsLeftEdge() {
        let table = addScroll(contentWidth: 1200)
        XCTAssertFalse(isTaken(from: table))

        table.contentOffset.x = 80
        XCTAssertTrue(isTaken(from: table))
        XCTAssertTrue(isTaken(from: add(UIView(), to: table)), "what is inside it counts too")
    }

    func test_somethingWide_countsItsInset() {
        let table = addScroll(contentWidth: 1200)
        table.contentInset.left = 20
        table.contentOffset.x = -20
        XCTAssertFalse(isTaken(from: table))

        table.contentOffset.x = 0
        XCTAssertTrue(isTaken(from: table))
    }

    func test_aPageThatOnlyScrollsDown_leavesTheSwipeToBack() {
        let list = addScroll(contentWidth: 400)
        list.contentOffset.y = 300
        XCTAssertFalse(isTaken(from: list))
    }

    func test_aTableInsideAScrolledOne_leavesItToTheOuterOne() {
        let outer = addScroll(contentWidth: 1200)
        outer.contentOffset.x = 80
        let inner = UIScrollView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        inner.contentSize = CGSize(width: 600, height: 100)
        outer.addSubview(inner)
        XCTAssertTrue(isTaken(from: inner))
    }

    func test_rightToLeft_measuresFromTheOtherEdge() {
        let table = addScroll(contentWidth: 1200)
        table.contentOffset.x = 800
        XCTAssertFalse(isTaken(from: table, rightToLeft: true))

        table.contentOffset.x = 700
        XCTAssertTrue(isTaken(from: table, rightToLeft: true))
    }

    func test_aSlider_ownsTheSwipe() {
        XCTAssertTrue(isTaken(from: add(UISlider())))
    }

    func test_aPagerWithItsOwnTrackpadPan_ownsTheSwipe() {
        let pager = add(UIView())
        let pan = UIPanGestureRecognizer()
        pager.addGestureRecognizer(pan)
        XCTAssertFalse(isTaken(from: pager), "a pan for touches alone never hears the trackpad")

        pan.allowedScrollTypesMask = .continuous
        XCTAssertTrue(isTaken(from: pager))

        pan.isEnabled = false
        XCTAssertFalse(isTaken(from: pager))
    }

    func test_theSystemsVideoPlayer_leavesTheSwipeToBack() {
        let player = AVPlayerViewController()
        add(player.view)
        let pan = UIPanGestureRecognizer()
        pan.allowedScrollTypesMask = .continuous
        player.view.addGestureRecognizer(pan)
        XCTAssertFalse(isTaken(from: player.view))
    }

    func test_whatIsOnTheContainerItself_isNotAsked() {
        let pan = UIPanGestureRecognizer()
        pan.allowedScrollTypesMask = .continuous
        page.addGestureRecognizer(pan)
        XCTAssertFalse(isTaken(from: add(UIView())))
    }

    // MARK: The Mac's setting

    func test_theMacsSetting_isOnUntilTurnedOff() throws {
        let suite = "BackSwipeRulesTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(BackSwipeRules.isAllowedBySystem(defaults))

        defaults.set(false, forKey: "AppleEnableSwipeNavigateWithScrolls")
        XCTAssertFalse(BackSwipeRules.isAllowedBySystem(defaults))

        defaults.set(true, forKey: "AppleEnableSwipeNavigateWithScrolls")
        XCTAssertTrue(BackSwipeRules.isAllowedBySystem(defaults))
    }

    // MARK: Helpers

    private func isTaken(from view: UIView, rightToLeft: Bool = false) -> Bool {
        BackSwipeRules.isTaken(from: view, upTo: page, rightToLeft: rightToLeft)
    }

    @discardableResult
    private func add<View: UIView>(_ view: View, to parent: UIView? = nil) -> View {
        (parent ?? page).addSubview(view)
        return view
    }

    private func addScroll(contentWidth: CGFloat) -> UIScrollView {
        let scroll = add(UIScrollView(frame: page.bounds))
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.contentSize = CGSize(width: contentWidth, height: 2000)
        return scroll
    }
}
