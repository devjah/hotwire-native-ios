import Foundation
import SafariServices
import UIKit
import WebKit

class DefaultNavigatorDelegate: NSObject, NavigatorDelegate {}

/// Handles navigation to new URLs using the following rules:
/// [Navigator Handled Flows](https://native.hotwired.dev/reference/navigation)
public class Navigator {
    public weak var delegate: NavigatorDelegate?

    public var rootViewController: UINavigationController { hierarchyController.navigationController }

    /// The root modal navigation controller. Stacked modals presented via the
    /// `modal_presentation: "stack"` path property are presented on top of it —
    /// see `topmostModalNavigationController` for the one currently visible.
    public var modalRootViewController: UINavigationController { hierarchyController.modalNavigationController }

    /// The navigation controller for the topmost presented modal.
    ///
    /// When stacked modals are presented via the `modal_presentation: "stack"` path
    /// property, returns the most recently presented modal navigation controller;
    /// otherwise returns `modalRootViewController`. Use this to configure the
    /// currently visible modal's presentation, e.g. its `sheetPresentationController`.
    public var topmostModalNavigationController: UINavigationController { hierarchyController.topmostModalNavigationController }

    public var activeNavigationController: UINavigationController { hierarchyController.activeNavigationController }
    public var activeWebView: WKWebView {
        if activeNavigationController == rootViewController {
            return session.webView
        }
        return modalSession.webView
    }
    public private(set) var session: Session
    public private(set) var modalSession: Session
    
    /// Set to handle customize behavior of the `WKUIDelegate`.
    ///
    /// Subclass `WKUIController` to add additional behavior alongside alert/confirm dialogs.
    /// Or, provide a completely custom `WKUIDelegate` implementation.
    public var webkitUIDelegate: WKUIDelegate? {
        didSet {
            session.webView.uiDelegate = webkitUIDelegate
            modalSession.webView.uiDelegate = webkitUIDelegate
        }
    }

    /// Convenience initializer that doesn't require manually creating `Session` instances.
    /// - Parameters:
    ///   - delegate: _optional:_ delegate to handle custom view controllers
    public convenience init(configuration: Navigator.Configuration, delegate: NavigatorDelegate? = nil) {
        let session = Session(webView: Hotwire.config.makeWebView())
        session.pathConfiguration = Hotwire.config.pathConfiguration

        let modalSession = Session(webView: Hotwire.config.makeWebView())
        modalSession.pathConfiguration = Hotwire.config.pathConfiguration

        self.init(session: session, modalSession: modalSession, delegate: delegate, configuration: configuration)
    }

    /// Routes to the start location provided in the `Navigator.Configuration`.
    public func start() {
        guard rootViewController.viewControllers.isEmpty,
        modalRootViewController.viewControllers.isEmpty else {
            logger.warning("Start can only be run when there are no view controllers on the stack.")
            return
        }

        logger.info("Navigator starting at \(configuration.startLocation.absoluteString)")
        route(configuration.startLocation)
    }

    /// Transforms `URL` -> `VisitProposal` -> `UIViewController`.
    /// Convenience function to routing a proposal directly.
    ///
    /// - Parameter url: the URL to visit
    /// - Parameter options: passed options will override default `advance` visit options
    /// - Parameter parameters: provide context relevant to `url`
    public func route(_ url: URL, options: VisitOptions? = VisitOptions(action: .advance), parameters: [String: Any]? = nil) {
        let properties = session.pathConfiguration?.properties(for: url) ?? PathProperties()
        route(VisitProposal(url: url, options: options ?? .init(action: .advance), properties: properties, parameters: parameters))
    }

    /// Transforms `VisitProposal` -> `UIViewController`
    /// Given the `VisitProposal`'s properties, push or present this view controller.
    ///
    /// - Parameter proposal: the proposal to visit
    public func route(_ proposal: VisitProposal) {
        if routeDecision(for: proposal) == .cancel {
            return
        }

        guard let controller = controller(for: proposal) else { return }
        logger.info("Routing \(proposal.url.absoluteString)")
        hierarchyController.route(controller: controller, proposal: proposal)
    }

    /// Pops the top controller on the presented navigation stack.
    /// If a modal is presented with a single controller in the navigation
    /// stack then the modal is dismissed instead.
    /// - Parameter animated: Pass true to animate the presentation;
    /// otherwise, pass false.
    public func pop(animated: Bool = true) {
        hierarchyController.pop(animated: animated)
    }

    /// Dismisses a modally presented controller if present, then pops the
    /// entire navigation stack.
    /// - Parameter animated: Pass true to animate the presentation;
    /// otherwise, pass false.
    public func clearAll(animated: Bool = false) {
        hierarchyController.clearAll(animated: animated)
    }

    /// Reloads the main `Session`, and the modal one while a modal is on screen.
    ///
    /// A dismissed modal's session still holds the last page it showed, so
    /// reloading it regardless fetches that page again for nobody: a form
    /// closed days ago, re-requested on every reload and answered with
    /// whatever the server now says about it.
    public func reload() {
        session.reload()
        if hierarchyController.isModalPresented {
            modalSession.reload()
        }
    }

    // MARK: Internal

    /// Modifies a UINavigationController according to visit proposals.
    lazy var hierarchyController = NavigationHierarchyController(delegate: self)

    /// Internal initializer requiring preconfigured `Session` instances.
    ///
    /// User `init(pathConfiguration:delegate:)` to only provide a `PathConfiguration`.
    /// - Parameters:
    ///   - session: the main `Session`
    ///   - modalSession: the `Session` used for the modal navigation controller
    ///   - delegate: _optional:_ delegate to handle custom view controllers
    ///   - appState: _optional:_ where the app's activity is read from. The
    ///     default asks `UIApplication`; a test passes the state it wants to
    ///     pose, since the recovery rules here turn on being active and a test
    ///     host is active for its whole life.
    init(session: Session,
         modalSession: Session,
         delegate: NavigatorDelegate? = nil,
         configuration: Navigator.Configuration,
         appState: (() -> UIApplication.State)? = nil) {
        self.session = session
        self.modalSession = modalSession
        self.configuration = configuration
        self.appLifecycleObserver = appState.map { AppLifecycleObserver(stateProvider: $0) }
            ?? AppLifecycleObserver()

        self.delegate = delegate ?? navigatorDelegate

        self.session.delegate = self
        self.modalSession.delegate = self
        self.appLifecycleObserver.delegate = self

        self.webkitUIDelegate = WKUIController(delegate: self)
        session.webView.uiDelegate = webkitUIDelegate
        modalSession.webView.uiDelegate = webkitUIDelegate
    }

    // MARK: Private

    /// A default delegate implementation if none is provided.
    private let navigatorDelegate = DefaultNavigatorDelegate()
    /// Sessions whose web content process terminated while the app was in the
    /// background. Drained on the next foreground (`appWillEnterForeground` and
    /// `appDidBecomeActive`). `internal` rather than `private` so tests can seed
    /// and assert the drain.
    var backgroundTerminatedWebViewSessions = [Session]()
    private let configuration: Navigator.Configuration
    private let appLifecycleObserver: AppLifecycleObserver

    private func controller(for proposal: VisitProposal) -> UIViewController? {
        guard let delegate else {
            return nil
        }

        switch delegate.handle(proposal: proposal, from: self) {
        case .accept:
            return Hotwire.config.defaultViewController(proposal.url)
        case .acceptCustom(let customViewController):
            return customViewController
        case .reject:
            return nil
        }
    }

    private func routeDecision(for proposal: VisitProposal) -> Router.Decision {
        return Hotwire.config.router.decideRoute(
            for: proposal,
            configuration: configuration,
            navigator: self
        )
    }
}

// MARK: - SessionDelegate

extension Navigator: SessionDelegate {
    public func session(_ session: Session, didProposeVisit proposal: VisitProposal) {
        if proposal.isRedirect {
            // Turbo re-proposes a followed redirect with a `replace` action (it also
            // performed `history.replaceState` on the web side), so routing the
            // proposal already rewrites the pre-redirect controller in place. We only
            // need to pop that controller when the redirect moves across the
            // default <-> modal boundary, otherwise the
            // controller is orphaned on the stack it was pushed onto.
            let sessionIsModal = session === modalSession
            let proposalIsModal = proposal.context == .modal

            switch (sessionIsModal, proposalIsModal) {
            case (true, false) where proposal.isHistoricalLocation && proposal.presentation == .pop
                && !hierarchyController.isModalPresented:
                // The answer to a form whose sheet was closed while it was being
                // sent. There is no sheet left to go back from, and popping
                // would take the screen the reader is on.
                hierarchyController.popCoveredScreen(for: proposal)
                return
            case (true, false) where proposal.isHistoricalLocation:
                // A recede/resume/refresh after a save in the modal is ABOUT the
                // modal: routing it dismisses the modal itself
                // (`dismissModalIfNeeded`), and the delegate has to see the modal
                // still up to decide what the screen under it gets — closed onto,
                // refreshed, or popped. Dismissed first, it read as a plain pop of
                // the main stack, which threw away the screen the modal covered.
                break
            case (true, false):
                hierarchyController.dismissModal(animated: true) { [weak self] in
                    self?.route(proposal)
                }
                return
            case (false, true):
                pop(animated: false)
            default:
                break
            }
        }
        route(proposal)
    }

    public func session(_ session: Session, didProposeVisitToCrossOriginRedirect location: URL) {
        // Pop the current destination from the backstack since it
        // resulted in a visit failure due to a cross-origin redirect.
        pop(animated: false)
        route(location)
    }

    public func sessionDidStartFormSubmission(_ session: Session) {
        if let url = session.topmostVisitable?.initialVisitableURL {
            delegate?.formSubmissionDidStart(to: url)
        }
    }

    public func sessionDidFinishFormSubmission(_ session: Session) {
        if session == modalSession {
            self.session.markSnapshotCacheAsStale()
        }
        if let url = session.topmostVisitable?.initialVisitableURL {
            delegate?.formSubmissionDidFinish(at: url)
        }
    }

    public func session(_ session: Session, didFailRequestForVisitable visitable: Visitable, error: HotwireNativeError) {
        let retryHandler: (() -> Void)? = {
            if session.topmostVisitable == nil {
                // Preserve reload semantics (force cold boot) when there is no topmost visitable yet.
                session.visit(visitable, reload: true)
            } else {
                session.reload()
            }
        }
        delegate?.visitableDidFailRequest(visitable, error: error, retryHandler: retryHandler)
    }

    public func session(_ session: Session, decidePolicyFor navigationAction: WKNavigationAction) -> WebViewPolicyManager.Decision {
        return Hotwire.config.webViewPolicyManager.decidePolicy(
            for: navigationAction,
            configuration: configuration,
            navigator: self
        )
    }

    public func sessionWebViewProcessDidTerminate(_ session: Session) {
        reloadIfPermitted(session)
    }

    public func session(_ session: Session, didReceiveAuthenticationChallenge challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let delegate else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        delegate.didReceiveAuthenticationChallenge(challenge, completionHandler: completionHandler)
    }

    public func sessionDidFinishRequest(_ session: Session) {
        guard let url = session.activeVisitable?.initialVisitableURL else { return }

        Task { @MainActor in
            let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            HTTPCookieStorage.shared.setCookies(cookies, for: url, mainDocumentURL: url)
            delegate?.requestDidFinish(at: url)
        }
    }

    public func sessionDidLoadWebView(_ session: Session) {
        session.webView.navigationDelegate = session
    }
}

// MARK: - NavigationHierarchyControllerDelegate

extension Navigator: NavigationHierarchyControllerDelegate {
    func visit(_ controller: Visitable, on navigationStack: NavigationHierarchyController.NavigationStackType, with options: VisitOptions) {
        switch navigationStack {
        case .main: session.visit(controller, options: options)
        case .modal: modalSession.visit(controller, options: options)
        }
    }
    
    func refreshVisitable(navigationStack: NavigationHierarchyController.NavigationStackType, newTopmostVisitable: any Visitable) {
        switch navigationStack {
        case .main:
            session.visit(newTopmostVisitable, action: .replace)
        case .modal:
            modalSession.visit(newTopmostVisitable, action: .replace)
        }
    }

    func reactivateVisitable(_ visitable: Visitable, on navigationStack: NavigationHierarchyController.NavigationStackType) {
        let session = navigationStack == .main ? session : modalSession
        guard session.activeVisitable !== visitable else { return }

        session.visit(visitable, action: .restore)
    }

    func deactivateVisitable(_ visitable: Visitable, on navigationStack: NavigationHierarchyController.NavigationStackType) {
        let session = navigationStack == .main ? session : modalSession
        session.visitableViewWillDisappear(visitable)
        session.visitableViewDidDisappear(visitable)
    }
}

extension Navigator: WKUIControllerDelegate {
    public func present(_ alert: UIAlertController, animated: Bool) {
        hierarchyController.activeNavigationController.present(alert, animated: animated)
    }
}

// MARK: - Session and web view reloading

extension Navigator {
    /// **Nothing here starts a visit while the app is not active.**
    ///
    /// Every recovery below ends in a visit — `reload(_:)` or
    /// `recreateWebView(for:)` — and a visit issued while the app is in the
    /// background is not merely wasted, it strands the page it was meant to
    /// heal. `Session.reload` puts an (often empty) screenshot over the web
    /// view and a spinner on top of it, then starts a `ColdBootVisit` whose
    /// `webView.load` lands in a WebContent process the system is about to
    /// suspend: the load never commits, the app is suspended in that state,
    /// and the next time the person looks at that tab it is a blank screen
    /// with a spinner on it. What finally runs the queued load is the web view
    /// re-entering a window — which is why switching tabs and coming back
    /// "refreshes" it, the cure people find by hand.
    ///
    /// Read off an iPhone's own log (2026-09-17, `dotvoz-agency-ios`): a wake
    /// that never became active — a Live Activity update, a tap on the Lock
    /// Screen behind the passcode, an app-switcher snapshot — delivered
    /// `UIApplication.willEnterForegroundNotification`, `inspectAllSessions`
    /// drained a session terminated during the suspension, and the cold boot
    /// it started at 20:42:51 (1.7 s after the scene was back in the
    /// background, 1 ms after `setProcessesShouldSuspend 1`) never committed.
    /// That page sat behind a spinner for 36 minutes, until the next such wake
    /// started the same visit again.
    ///
    /// So the state is checked, not assumed: `willEnterForeground` arrives
    /// while `applicationState` is still `.background` and is *not* the moment
    /// to act — on a real open `didBecomeActive` follows within milliseconds
    /// and does the work, and on a wake nobody sees it never comes, which is
    /// the whole point. Deferring costs nothing: the queue and the
    /// silently-relaunched shapes below are facts about a page, and they keep.
    private func inspectAllSessions() {
        guard appLifecycleObserver.appState == .active else {
            logger.info("Skipping session inspection: app not active")
            return
        }

        logger.info("Inspecting sessions")
        [session, modalSession].forEach { inspect($0) }
    }

    private func reloadIfPermitted(_ session: Session) {
        /// If the web view process is terminated, it leaves the web view with a white screen, so we need to reload it.
        /// However, if the web view is no longer onscreen, such as after visiting a page and going back to a native view,
        /// then reloading will unnecessarily fetch all the content, and on next visit,
        /// it will trigger various bridge messages since the web view will be added to the window and call all the connect() methods.
        ///
        /// We don't want to reload a view controller not on screen, since that can have unwanted
        /// side-effects for the next visit (like showing the wrong bridge components). We can't just
        /// check if the view controller is visible, since it may be further back in the stack of a navigation controller.
        /// Seeing if there is a parent was the best solution I could find.
        guard let viewController = session.activeVisitable?.visitableViewController else {
            logger.info("Skipping session reload: no visitableViewController found")
            return
        }

        guard viewController.parent != nil else {
            logger.info("Skipping session reload: visitableViewController has no parent")
            return
        }

        // Don't reload the web view unless the app is active.
        // Instead, save the session in `backgroundTerminatedWebViewSessions`
        // and reload it when the app is active again.
        // Note: `applicationState` remains `.background` while the app is
        // foregrounding (until it becomes active), so terminations reported
        // during that window land here; so do terminations reported while the
        // app is `.inactive` — behind the passcode screen, mid-transition, or
        // under the app switcher — where a visit is just as stranded as one
        // started in the background (see `inspectAllSessions`).
        if appLifecycleObserver.appState != .active {
            if !backgroundTerminatedWebViewSessions.contains(where: { $0 === session }) {
                logger.info("Skipping session reload: app not active")
                backgroundTerminatedWebViewSessions.append(session)
            }
            return
        }

        reload(session)
    }

    private func reload(_ session: Session) {
        // A dead web view behind a dismissed modal has nothing on screen to
        // heal. Replace it rather than reload its last page, so the next
        // modal starts on a live one.
        guard !isOffscreenModal(session) else {
            recreateWebView(for: session)
            return
        }

        session.reload()
    }

    private func isOffscreenModal(_ session: Session) -> Bool {
        session === modalSession && !hierarchyController.isModalPresented
    }

    /// Inspects the provided session to handle terminated web view process and reloads or recreates the web view accordingly.
    ///
    /// - Parameter session: The session to inspect.
    ///
    /// This method checks if the web view associated with the session has terminated in the background.
    /// If so, it removes the session from the list of background terminated web view processes, reloads the session, and returns.
    /// If the session's topmost visitable URL is not available, the method returns without further action.
    /// If the web view has visited a page but reports no URL (and no load in flight), its process was
    /// silently relaunched into an empty context — it recreates the web view for the session.
    /// If the web view's content process state is non-recoverable/terminated, it recreates the web view for the session.
    private func inspect(_ session: Session) {
        if let index = backgroundTerminatedWebViewSessions.firstIndex(where: { $0 === session }) {
            backgroundTerminatedWebViewSessions.remove(at: index)
            logger.debug("Reloading background terminated web view")
            reload(session)
            return
        }

        guard let _ = session.topmostVisitable?.initialVisitableURL else {
            logger.debug("Skipping inspection: no topmostVisitable found")
            return
        }

        guard !session.webView.isLoading else { return }

        // A session that has visited a page but whose web view reports no URL and
        // no load in flight was silently relaunched into an empty context after
        // its process was reclaimed. `queryWebContentProcessState` can't catch
        // this shape — JS evaluates fine in the fresh context and there is no
        // original `webView.url` left to compare against — so recreate directly.
        if session.webView.url == nil {
            logger.debug("Recreating web view: silently relaunched with no URL")
            recreateWebView(for: session)
            return
        }

        let inspectedVisitable = session.activeVisitable
        session.webView.queryWebContentProcessState { [weak self] state in
            guard case .terminated = state else {
                logger.debug("Skipping web view recreation: process not terminated")
                return
            }
            // Navigation can change while WebKit evaluates the probe. Its
            // result must not replace a new destination or interrupt a load.
            guard session.activeVisitable === inspectedVisitable,
                  !session.webView.isLoading else { return }
            self?.recreateWebView(for: session)
        }
    }

    /// Recreates the web view and session for the given session and performs a `replace` visit.
    ///
    /// - Parameter session: The session to recreate.
    private func recreateWebView(for session: Session) {
        // A second pending probe may finish after the first replaced this
        // session. In particular, an old main session is not a modal session.
        guard session === self.session || session === modalSession else { return }

        // The app can become inactive while the asynchronous probe is running.
        guard appLifecycleObserver.appState == .active else {
            if !backgroundTerminatedWebViewSessions.contains(where: { $0 === session }) {
                backgroundTerminatedWebViewSessions.append(session)
            }
            return
        }

        guard let _ = session.activeVisitable?.visitableViewController,
              let url = session.activeVisitable?.initialVisitableURL else {
            logger.debug("Skipping web view recreation: no initialVisitableURL found")
            return
        }

        let offscreenModal = isOffscreenModal(session)

        logger.debug("Recreating web view for \(url.absoluteString)")
        let newSession = Session(webView: Hotwire.config.makeWebView())
        newSession.pathConfiguration = session.pathConfiguration
        newSession.delegate = self
        newSession.webView.uiDelegate = webkitUIDelegate

        if session == self.session {
            self.session = newSession
        } else {
            modalSession = newSession
        }

        // Routing a dismissed modal's last URL presents that sheet again — on
        // the next foreground after its process was reclaimed, days after it
        // was closed, showing whatever the page answers now. The fresh session
        // is enough: the next modal visit starts on it.
        guard !offscreenModal else { return }

        // Recovery replaces the web view, not the navigation destination.
        // Routing again can dismiss a form over the main session or move a
        // modal to the main stack when its original proposal supplied context.
        guard let visitable = session.activeVisitable else { return }
        // Routing replaced the controller, and its error view went with it. The
        // reused controller still shows the failure this visit is retrying, and
        // a recovered page would render underneath it.
        visitable.visitableViewController.removeErrorViewController()
        session.prepareForReplacement()
        // Earlier pages keep their appearance delegate when recovery preserves
        // the stack. They must restore through the replacement on Back as well.
        let navigationControllers = [hierarchyController.navigationController,
                                     hierarchyController.modalNavigationController]
            + hierarchyController.stackedModalNavigationControllers
        for controller in navigationControllers.flatMap({ $0.viewControllers }) {
            if let retainedVisitable = controller as? Visitable,
               retainedVisitable.visitableDelegate === session {
                retainedVisitable.visitableDelegate = newSession
            }
        }
        newSession.restoreVisitable(visitable)
    }
}

extension Navigator: AppLifecycleObserverDelegate {
    func appDidEnterBackground() {
        // No-op
    }

    /// Kept as a trigger, though it can only act on a page that is already
    /// active: this notification also arrives for wakes nobody is looking at,
    /// and `inspectAllSessions` is what tells the two apart.
    func appWillEnterForeground() {
        inspectAllSessions()
    }

    func appDidBecomeActive() {
        // Web content process terminations are often reported while the app is
        // still foregrounding — `applicationState` is `.background` until the
        // app becomes active — so `reloadIfPermitted` queues those sessions
        // *after* `appWillEnterForeground` has already inspected them, leaving
        // blank web views behind. Inspect again now that the app is active to
        // drain anything queued during that window. Since the inspection is
        // gated on being active, this is also where every deferred wake's work
        // finally lands.
        inspectAllSessions()
    }
}
