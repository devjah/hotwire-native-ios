# Hotwire Native for iOS

![Swift](https://img.shields.io/badge/Swift-5.3-blue)
![iOS](https://img.shields.io/badge/iOS-14+-green)
![Turbo](https://img.shields.io/badge/Turbo-7+-purple)

[Hotwire Native](https://native.hotwired.dev) is a high-level native framework, available for iOS and Android, that provides you with all the tools you need to leverage your web app and build great mobile apps.

This native Swift library integrates with your [Hotwire](https://hotwired.dev) web app by wrapping it in a native iOS shell. It manages a single WKWebView instance across multiple view controllers, giving you native navigation UI with all the client-side performance benefits of Hotwire.

Read more on [native.hotwired.dev](https://native.hotwired.dev).

## Fork additions

### Stacked modals (`modal_presentation: "stack"`)

A modal-context path rule can opt into presenting as a new modal *on top of* the
currently presented modal — mirroring stacked dialog destinations on Android —
instead of pushing onto the modal navigation stack:

```json
{
  "patterns": ["/select_options"],
  "properties": {
    "context": "modal",
    "modal_presentation": "stack"
  }
}
```

- All stacked modals share the modal session's web view; selections handed back via
  `sessionStorage` + `pageshow` keep working unchanged.
- `modal_style` applies per stacked modal (e.g. `medium` for a half-height sheet).
- Navigating back (`history.back()`) from a stacked modal dismisses it; default-context
  navigation dismisses the entire modal chain.
- When no modal is presented, `stack` behaves like `default`. Servers that omit the
  property get the existing push behavior, so the property is safe to roll out
  independently of app releases.
- Requires `Hotwire.config.defaultNavigationController` to return a
  `HotwireNavigationController` (the default) so interactive and app-initiated
  dismissals are detected.

### Fit-content sheets (`modal_style: "fit"`) and undimmed sheets (`modal_dimming: false`)

`modal_style: "fit"` presents a modal as a sheet with a single custom detent
meant to hug the web content's height:

```json
{
  "patterns": ["^/onboarding$"],
  "properties": {
    "context": "modal",
    "modal_style": "fit",
    "modal_dimming": false
  }
}
```

- The sheet opens at a provisional height (40% of the maximum detent). The web
  page reports its actual content height through a `sheet-size` bridge
  component in the host app, which replaces the detent under the public
  `UISheetPresentationController.Detent.Identifier.fitContent` identifier.
- `modal_dimming: false` removes the dimming view and lets touches outside the
  sheet pass through to the presenting screen (Apple Maps-style). It is
  independent of `modal_style` — an undimmed `medium` sheet works too.
- Custom detents need iOS 16; older systems fall back to a large sheet.
  Unknown `modal_style` values already fall back to `large`, and apps without
  this fork ignore both properties, so servers can ship them ahead of app
  updates.

### A recede from a sheet closes the sheet and nothing else

Upstream, `/recede_historical_location` answered to a form in a modal dismisses
the modal *and* pops the screen under it, so a save sent the reader back a page
too far. It also popped that screen when the reader had closed the sheet by hand
before the answer came. Here the sheet is the screen to go back from: it closes,
and the screen it covered stays.

One case does want both: a record deleted from a sheet over its own page. The
server names where it means to land, `/recede_historical_location?to=/plants`
(`recede_or_redirect_to plants_path, native_params: {to: plants_path}`), and the
covered screen is popped when `to` is the screen below it. Only paths are
compared. With no sheet involved, a recede goes back one screen as before.

### Recover web views killed while the app was suspended

iOS reclaims WKWebView WebContent processes from suspended apps; the
terminations are reported while the app is foregrounding, when
`applicationState` is still `.background`. Upstream queues those sessions in
`backgroundTerminatedWebViewSessions` but only drains the queue on
`willEnterForeground` — which has already passed — so the sessions are never
reloaded and their web views stay blank until a manual refresh (WebKit's own
crash auto-reload is disabled whenever the navigation delegate implements
`webViewWebContentProcessDidTerminate`, so nothing else recovers them either).
This fork drains the queue again on `didBecomeActive`.

Terminations are not always reported at all: WebKit can also relaunch a
reclaimed WebContent process silently, leaving a fresh `about:blank` JS
context in which evaluation succeeds while `webView.url` still reports the
original page and the view renders white. Upstream's
`queryWebContentProcessState` treats any successful evaluation as `.active`,
so `inspect()` never recovers those sessions. This fork additionally reports
`.terminated` when the evaluated `location.href` is `about:blank` but
`webView.url` isn't (and no load is in flight).

The silent relaunch can also reset `webView.url` to nil, a shape the JS probe
can't detect at all: evaluation succeeds in the fresh context and there is no
original URL left to compare against. `inspect()` therefore recreates any
session that has visited a page but whose web view reports no URL and no load
in flight, before consulting the probe.

**None of these recoveries run unless the app is active.** Each one ends in a
visit, and a visit started while the app is in the background strands the page
it was meant to heal: `Session.reload` puts a screenshot and a spinner over the
web view, and the `ColdBootVisit` behind them loads into a WebContent process
the system is about to suspend, so it never commits — the app is suspended
showing a spinner, and what finally runs the queued load is the web view
re-entering a window, i.e. the "switch tabs and come back" people do by hand.
`willEnterForeground` is delivered for wakes nobody is looking at (a Live
Activity update, a Lock Screen tap that stops at the passcode, an app-switcher
snapshot) and those never become active, so `inspectAllSessions` checks
`applicationState` rather than trusting the notification; on a real open
`didBecomeActive` arrives milliseconds later and does the work. Measured on an
iPhone's own log (2026-09-17, `dotvoz-agency-ios`): the cold boot such a wake
started landed 1.7 s after the scene was back in the background and never
committed, and that page sat behind a spinner for 36 minutes until the next
wake started the same visit again. For the same reason `reloadIfPermitted`
queues whenever the app is not active, `.inactive` included.

### Web-initiated history restorations propose natively

Upstream, a web-side `history.back()` is handled entirely inside the web view:
Turbo restores the previous page in place while the native screen for the *old*
page stays on top of the stack (a phantom entry). This fork's `turbo.js` adapter
cancels web-initiated restoration visits and forwards them to the native side as
a `restore`-action proposal, so the navigator genuinely pops the pushed screen —
or dismisses stacked modal(s) — down to the screen the web history went back to,
then restores there. Native-initiated visits (including the restore visits the
session issues on pop-back) are unaffected.

### Going back with the keyboard up keeps the revealed page's scroll position

Going back, the session starts the revealed screen's restore visit as the pop
begins, while the shared web view still shows the page being popped. That visit
makes the revealed page Turbo's current history entry before it renders. If an
input on the popped page had the keyboard up, moving the web view off that
screen closes the keyboard, and UIKit clamps the scroll view to the popped
page's range without it. WebKit hands that scroll to the page a frame later, so
Turbo's scroll observer recorded the popped page's offset as the revealed page's
position, and the restore visit scrolled there
([#214](https://github.com/hotwired/hotwire-native-ios/issues/214)). A list
reopened from a chat thread or a form landed wherever the thread or form had
been.

This fork's `turbo.js` adapter records no scroll positions while a native
restore visit is waiting to scroll, so the visit restores the position the page
had when it was covered. Only that one visit counts. Once it has scrolled, been
cancelled (a back swipe abandoned halfway), failed, or been replaced by any
other visit, scrolls record as usual. A reload or a recovery loads a new page
that inherits nothing.

### A first visit that redirects to another site leaves no error behind

A web view's first visit is a `ColdBootVisit`. When it redirected to another
host, upstream proposed that address and refused the load, which WebKit then
reports as a failure: the address opened in Safari, and under it stood a pushed
screen saying the server can't be reached. Later visits never did this, as
Turbo's path pops the screen first. Here a cold boot does the same: the visit is
canceled, the screen popped, and the address routed. The first screen of a stack
has nothing under it, so it still fails, with its retry.

### Upstream PRs carried before they merge

These open upstream PRs are already in this fork. When upstream merges one, the
next upstream merge touches the same lines; resolve as noted.

- [#255](https://github.com/hotwired/hotwire-native-ios/pull/255) same-host
  non-HTTP(S) URLs open via the system. Taken as is.
- [#267](https://github.com/hotwired/hotwire-native-ios/pull/267) iframe error
  responses don't fail a cold boot. Taken as is, plus non-HTTP tests.
- [#268](https://github.com/hotwired/hotwire-native-ios/pull/268) the cached
  snapshot loads before the request is issued. Taken as is, plus a test.
- [#262](https://github.com/hotwired/hotwire-native-ios/pull/262) a late-attaching
  destination answers the bridge's `ready`. Keep ours: upstream's version drops
  `ready` after a reload on the same screen and re-registers on every push and pop.

Three fixes already here cover open upstream PRs, so keep ours there too:
[#263](https://github.com/hotwired/hotwire-native-ios/pull/263) (subframe script
messages), [#270](https://github.com/hotwired/hotwire-native-ios/pull/270)
(reload on an invalidated back navigation) and
[#217](https://github.com/hotwired/hotwire-native-ios/pull/217) (scroll position
lost going back with the keyboard up). #217 keeps the revealed screen's
screenshot up behind a revealed-by-pop flag that stays set, so later reloads and
recoveries of that screen stay frozen.

### Upstream PRs not to take

- [#269](https://github.com/hotwired/hotwire-native-ios/pull/269) (and the older
  [#182](https://github.com/hotwired/hotwire-native-ios/pull/182)) remove the
  native cookies the web view didn't return. On a device the web view and
  `HTTPCookieStorage.shared` persist to the same cookie file, so that delete
  also reaches the web view at its next launch. A cookie a native response had
  just set, before the web view saw it, is erased from both, and our apps sign
  in through native responses (`remember_user_token`). This fork carried it as
  #18 and reverted it in #29 after it signed a user out. If upstream merges it,
  revert it again in the next upstream merge.

## Contributing

Hotwire Native for iOS is open-source software, freely distributable under the terms of an [MIT-style license](LICENSE). The [source code is hosted on GitHub](https://github.com/hotwired/hotwire-native-bridge). Development is sponsored by [37signals](https://37signals.com/).

We welcome contributions in the form of bug reports, pull requests, or thoughtful discussions in the [GitHub issue tracker](https://github.com/hotwired/hotwire-native-bridge/issues).

---------

© 2024 37signals LLC

### Two fingers on a Mac's trackpad go back

In a Mac Catalyst app, two fingers to the right anywhere on a pushed page go
back, as in a browser. The page follows the fingers over a picture of the one
before it, and springs back when let go early. It is on by default. Turn it off
before any navigation controller loads:

```swift
Hotwire.config.swipesBackOnMac = false
```

- **It pops only once the swipe has gone back.** An interactive pop would start
  the revealed page's visit at the first movement, on the web view both pages
  share, so a swipe let go halfway would load the page it never left again.
- **The Mac's "Swipe between pages" setting decides** (System Settings,
  Trackpad). Off there means off here. A Magic Mouse sends the same kind of
  scroll, and UIKit doesn't say which device it came from.
- **What moves sideways keeps its swipes** (`BackSwipeRules`). A wide table, a
  carousel or a zoomed picture gives one up only when it stood at its left edge
  as the swipe began. WebKit makes every scrolling element a scroll view, one in
  a sandboxed frame included, so the same rule covers web pages. A slider, and a
  view with a trackpad pan of its own (`allowedScrollTypesMask`), always keep it. The
  system's video player is the exception: a swipe over it goes back.
- **A page keeps one by calling `preventDefault` on `wheel`,** as it would in a
  browser: a map, a zoomable chart (`BackSwipePageClaim`).
- **A sheet goes back inside itself and never closes.** A first page gives a
  little and stays.
- **Each navigation controller listens for itself,** so side by side, the column
  under the pointer goes back.
- UIKit's own back gestures stop hearing the trackpad while this is on. They
  work only where a navigation bar shows, and follow none of these rules.

An app whose Back button does more than pop overrides
`HotwireNavigationController.popFromBackSwipe()` to do the same. Returning nil
from it keeps the page, for example to ask about unsaved text first.
