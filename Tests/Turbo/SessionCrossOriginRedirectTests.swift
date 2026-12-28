import Embassy
@testable import HotwireNative
import UIKit
import WebKit
import XCTest

/// A web view's first visit that is sent on to another site.
@MainActor
final class SessionCrossOriginRedirectTests: XCTestCase {
    private var eventLoop: SelectorEventLoop!
    private var server: DefaultHTTPServer!
    private var session: Session!
    private let delegate = RedirectDelegate()

    override func setUp() async throws {
        eventLoop = try SelectorEventLoop(selector: KqueueSelector())
        server = DefaultHTTPServer.turboServer(eventLoop: eventLoop, port: 0)
        try server.start()
        let loop = eventLoop!
        DispatchQueue.global().async { loop.runForever() }
        session = Session(webView: WKWebView())
        session.delegate = delegate
    }

    override func tearDown() async throws {
        session.webView.stopLoading()
        server.stopAndWait()
        eventLoop.stop()
    }

    func test_aPushedScreen_isGivenBackAndNothingFails() async {
        let page = VisitableViewController(url: url)
        let stack = UINavigationController()
        stack.viewControllers = [UIViewController(), page]

        await visit(page)

        XCTAssertEqual(delegate.redirects.map(\.host), ["127.0.0.1"])
        XCTAssertTrue(delegate.proposals.isEmpty)
        XCTAssertEqual(delegate.failures, 0)
    }

    func test_theFirstScreenOfAStack_stillFails() async {
        let page = VisitableViewController(url: url)
        let stack = UINavigationController(rootViewController: page)

        await visit(page)

        XCTAssertEqual(stack.viewControllers, [page])
        XCTAssertTrue(delegate.redirects.isEmpty)
        XCTAssertEqual(delegate.proposals.map(\.host), ["127.0.0.1"])
        XCTAssertEqual(delegate.failures, 1)
    }

    private var url: URL { URL(string: "http://localhost:\(server.listenAddress.port)/elsewhere")! }

    /// Until the request is over, and then as long as WebKit could take to report the refused load.
    private func visit(_ page: VisitableViewController) async {
        let finished = expectation(description: "The request is over")
        delegate.didFinishRequest = { finished.fulfill() }
        session.visit(page)
        await fulfillment(of: [finished], timeout: 15)
        try? await Task.sleep(nanoseconds: 500_000_000)
    }
}

private final class RedirectDelegate: SessionDelegate {
    var redirects: [URL] = [], proposals: [URL] = [], failures = 0
    var didFinishRequest: (() -> Void)?

    func session(_ session: Session, didProposeVisit proposal: VisitProposal) { proposals.append(proposal.url) }
    func session(_ session: Session, didProposeVisitToCrossOriginRedirect location: URL) { redirects.append(location) }
    func session(_ session: Session, didFailRequestForVisitable visitable: Visitable, error: HotwireNativeError) { failures += 1 }
    func sessionDidFinishRequest(_ session: Session) { didFinishRequest?() }
    func session(_ session: Session, decidePolicyFor navigationAction: WKNavigationAction) -> WebViewPolicyManager.Decision { .allow }
    func sessionWebViewProcessDidTerminate(_ session: Session) {}
}
