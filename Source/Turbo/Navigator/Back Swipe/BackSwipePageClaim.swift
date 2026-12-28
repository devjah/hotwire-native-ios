import UIKit
import WebKit

/// A page's own word that a sideways swipe is not for going back.
///
/// What scrolls inside a page is a scroll view `BackSwipeRules` can see. What
/// a script moves is not: a map, a zoomable chart, a picture viewer. Those
/// listen for the wheel and call `preventDefault`, which is also what stops a
/// browser from going back, so a script in every frame reports it. A slider is
/// reported as well.
final class BackSwipePageClaim: NSObject, WKScriptMessageHandler {
    static let shared = BackSwipePageClaim()

    private static let world = WKContentWorld.world(name: "HotwireBackSwipe")
    private static let handlerName = "hotwireBackSwipe"

    private let claims = NSMapTable<WKWebView, NSNumber>.weakToStrongObjects()
    /// Called when a page claims the swipe under way.
    var onClaim: ((WKWebView) -> Void)?

    static func install(on webView: WKWebView) {
        let scripts = webView.configuration.userContentController
        // Web views can share a configuration, and a handler added twice throws.
        guard !scripts.userScripts.contains(where: { $0.source == script }) else { return }
        scripts.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
        scripts.add(shared, contentWorld: world, name: handlerName)
    }

    func hasClaim(on webView: WKWebView, since time: CFTimeInterval) -> Bool {
        guard let claimed = claims.object(forKey: webView)?.doubleValue else { return false }
        return claimed >= time
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let webView = message.webView else { return }
        claims.setObject(NSNumber(value: CACurrentMediaTime()), forKey: webView)
        onClaim?(webView)
    }

    /// Read a task later than the event, once every listener has had it.
    static let script = """
    (function () {
      window.addEventListener("wheel", function (event) {
        if (Math.abs(event.deltaX) <= Math.abs(event.deltaY)) return;
        var target = event.composedPath()[0];
        var slider = target && target.closest && target.closest("input[type=range], [role=slider]");
        setTimeout(function () {
          if (slider || event.defaultPrevented) window.webkit.messageHandlers.\(handlerName).postMessage(true);
        }, 0);
      }, { capture: true, passive: true });
    })();
    """
}
