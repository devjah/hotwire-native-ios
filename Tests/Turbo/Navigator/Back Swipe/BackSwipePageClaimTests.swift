@testable import HotwireNative
import WebKit
import XCTest

@MainActor
final class BackSwipePageClaimTests: XCTestCase {
    private let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))

    override func setUp() async throws {
        BackSwipePageClaim.install(on: webView)
        let loaded = expectation(description: "loaded")
        let observation = webView.observe(\.isLoading) { webView, _ in
            if !webView.isLoading { loaded.fulfill() }
        }
        loaded.assertForOverFulfill = false
        webView.loadHTMLString("""
        <p id="text">Text</p><input id="slider" type="range"><div id="map">Map</div>
        <script>map.addEventListener("wheel", event => event.preventDefault())</script>
        """, baseURL: nil)
        await fulfillment(of: [loaded], timeout: 20)
        observation.invalidate()
    }

    func test_plainContent_claimsNothing() async throws {
        let claimed = try await claims(wheelOver: "text", x: -20, y: 0)
        XCTAssertFalse(claimed)
    }

    func test_aMapThatTakesTheWheel_claimsASidewaysSwipe() async throws {
        let claimed = try await claims(wheelOver: "map", x: -20, y: 0)
        XCTAssertTrue(claimed)
    }

    func test_aMapThatTakesTheWheel_saysNothingOfAVerticalScroll() async throws {
        let claimed = try await claims(wheelOver: "map", x: 0, y: -20)
        XCTAssertFalse(claimed)
    }

    func test_aSlider_claimsASidewaysSwipe() async throws {
        let claimed = try await claims(wheelOver: "slider", x: -20, y: 0)
        XCTAssertTrue(claimed)
    }

    func test_installingTwice_addsOneScript() {
        BackSwipePageClaim.install(on: webView)
        XCTAssertEqual(webView.configuration.userContentController.userScripts.count, 1)
    }

    private func claims(wheelOver id: String, x: Int, y: Int) async throws -> Bool {
        let start = CACurrentMediaTime()
        // Answers a task after the page's script would have claimed it.
        _ = try await webView.callAsyncJavaScript("""
        document.getElementById("\(id)").dispatchEvent(
            new WheelEvent("wheel", { deltaX: \(x), deltaY: \(y), bubbles: true, cancelable: true, composed: true }))
        await new Promise(done => setTimeout(done, 100))
        """, contentWorld: .page)
        return BackSwipePageClaim.shared.hasClaim(on: webView, since: start)
    }
}
