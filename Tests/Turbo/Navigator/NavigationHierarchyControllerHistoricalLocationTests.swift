@testable import HotwireNative
import XCTest

@MainActor
final class NavigationHierarchyControllerHistoricalLocationTests: XCTestCase {
    override func setUp() {
        session = SessionSpy(webView: Hotwire.config.makeWebView())
        modalSession = Session(webView: Hotwire.config.makeWebView())
        navigationController = TestableNavigationController()
        modalNavigationController = TestableNavigationController()

        navigator = Navigator(
            session: session,
            modalSession: modalSession,
            configuration: .init(
                name: "test",
                startLocation: URL(string: "https://example.com/default_one")!
            )
        )
        hierarchyController = NavigationHierarchyController(
            delegate: navigator,
            navigationController: navigationController,
            modalNavigationController: modalNavigationController
        )
        navigator.hierarchyController = hierarchyController

        loadNavigationControllerInWindow()
    }

    override func tearDown() {
        window.rootViewController = nil
        navigator = nil
        hierarchyController = nil
        navigationController = nil
        modalNavigationController = nil
        session = nil
        modalSession = nil
    }

    // Resume behaviour:
    // 1. Dismiss the modal view controller.
    // 2. Arrive back at the view controller on the "default" stack.
    func test_resumeHistoricalLocation() async throws {
        let defaultOne = VisitProposal(path: "/default_one", context: .default)
        navigator.route(defaultOne)

        let defaultTwo = VisitProposal(path: "/default_two", context: .default)
        navigator.route(defaultTwo)

        XCTAssertEqual(navigationController.viewControllers.count, 2)

        let modalOne = VisitProposal(path: "/modal_one", context: .modal)
        navigator.route(modalOne)

        XCTAssertEqual(modalNavigationController.viewControllers.count, 1)

        // Reset spy's properties.
        session.visitWasCalled = false
        session.visitAction = nil

        let resumeHistoricalLocationProposal = VisitProposal(
            path: PathRule.resumeHistoricalLocation.patterns.first!,
            additionalProperties: PathRule.resumeHistoricalLocation.properties
        )
        navigator.route(resumeHistoricalLocationProposal)

        XCTAssertNil(navigationController.presentedViewController)
        XCTAssertEqual(navigationController.viewControllers.count, 2)
        XCTAssertEqual(navigator.session.activeVisitable?.initialVisitableURL, defaultTwo.url)
        XCTAssertFalse(session.visitWasCalled)
    }

    // Refresh behaviour:
    // 1. Dismiss the modal view controller.
    // 2. Arrive back at the view controller on the "default" stack.
    // 3. Refresh the view controller on the "default" stack by revisiting the location.
    func test_refreshHistoricalLocation() async throws {
        let defaultOne = VisitProposal(path: "/default_one", context: .default)
        navigator.route(defaultOne)

        XCTAssertEqual(navigationController.viewControllers.count, 1)

        let modalOne = VisitProposal(path: "/modal_one", context: .modal)
        navigator.route(modalOne)

        XCTAssertEqual(modalNavigationController.viewControllers.count, 1)

        // Reset spy's properties.
        session.visitWasCalled = false
        session.visitAction = nil

        let refreshHistoricalLocationProposal = VisitProposal(
            path: PathRule.refreshHistoricalLocation.patterns.first!,
            additionalProperties: PathRule.refreshHistoricalLocation.properties
        )
        navigator.route(refreshHistoricalLocationProposal)

        XCTAssertNil(navigationController.presentedViewController)
        XCTAssertEqual(navigationController.viewControllers.count, 1)
        XCTAssertEqual(navigator.session.activeVisitable?.initialVisitableURL, defaultOne.url)
        XCTAssertTrue(session.visitWasCalled)
        XCTAssertEqual(session.visitAction, .replace)
    }

    // Recede behaviour, from a sheet:
    // 1. Dismiss the modal view controller.
    // 2. Arrive back at the view controller on the "default" stack, and stay there.
    func test_recedeHistoricalLocation_fromModal_keepsTheCoveredScreen() {
        routeSheet(over: ["/default_one", "/default_two"])

        navigator.route(recede())

        XCTAssertNil(navigationController.presentedViewController)
        XCTAssertEqual(mainPaths, ["/default_one", "/default_two"])
    }

    /// The form's own answer: a redirect the modal session proposes.
    func test_recedeHistoricalLocation_asAFormsRedirect_keepsTheCoveredScreen() {
        routeSheet(over: ["/default_one", "/default_two"])

        navigator.session(modalSession, didProposeVisit: recede(redirected: true))

        XCTAssertNil(navigationController.presentedViewController)
        XCTAssertEqual(mainPaths, ["/default_one", "/default_two"])
    }

    /// The reader closed the sheet while the form was still being sent.
    func test_recedeHistoricalLocation_afterTheSheetWasClosed_keepsTheScreen() {
        routeSheet(over: ["/default_one", "/default_two"])
        navigationController.dismiss(animated: false)

        navigator.session(modalSession, didProposeVisit: recede(redirected: true))

        XCTAssertEqual(mainPaths, ["/default_one", "/default_two"])
    }

    /// A record deleted from a sheet over its own page goes back to its list,
    /// whatever filters the list carries.
    func test_recedeHistoricalLocation_toTheScreenBelow_popsTheCoveredScreen() {
        for redirected in [false, true] {
            navigationController.setViewControllers([], animated: false)
            routeSheet(over: ["/plants", "/plants/1"])

            let proposal = recede(to: "https://example.com/plants?filter=indoor", redirected: redirected)
            if redirected {
                navigator.session(modalSession, didProposeVisit: proposal)
            } else {
                navigator.route(proposal)
            }

            XCTAssertNil(navigationController.presentedViewController)
            XCTAssertEqual(mainPaths, ["/plants"])
        }
    }

    func test_recedeHistoricalLocation_toTheCoveredScreen_keepsIt() {
        routeSheet(over: ["/settings", "/routines"])

        navigator.route(recede(to: "/routines"))

        XCTAssertEqual(mainPaths, ["/settings", "/routines"])
    }

    // With no sheet up, a recede goes back one screen.
    func test_recedeHistoricalLocation_withoutModal_popsOneScreen() {
        navigator.route(VisitProposal(path: "/default_one", context: .default))
        navigator.route(VisitProposal(path: "/default_two", context: .default))

        navigator.route(recede())

        XCTAssertEqual(mainPaths, ["/default_one"])
    }

    private var mainPaths: [String?] {
        navigationController.viewControllers.map { $0.routedLocation?.path }
    }

    private func routeSheet(over paths: [String]) {
        paths.forEach { navigator.route(VisitProposal(path: $0, context: .default)) }
        navigator.route(VisitProposal(path: "/modal_one", context: .modal))
        XCTAssertEqual(mainPaths, paths)
        XCTAssertIdentical(navigationController.presentedViewController, modalNavigationController)
    }

    private func recede(to destination: String? = nil, redirected: Bool = false) -> VisitProposal {
        VisitProposal(
            path: PathRule.recedeHistoricalLocation.patterns.first!,
            queryItems: destination.map { [URLQueryItem(name: "to", value: $0)] },
            action: redirected ? .replace : .advance,
            redirected: redirected,
            additionalProperties: PathRule.recedeHistoricalLocation.properties
        )
    }

    private var session: SessionSpy!
    private var modalSession: Session!

    private var navigator: Navigator!
    private var hierarchyController: NavigationHierarchyController!
    private var navigationController: TestableNavigationController!
    private var modalNavigationController: TestableNavigationController!

    private let window = UIWindow()

    // Simulate a "real" app so presenting view controllers works under test.
    private func loadNavigationControllerInWindow() {
        window.rootViewController = navigationController
        window.makeKeyAndVisible()
        navigationController.loadViewIfNeeded()
    }
}
