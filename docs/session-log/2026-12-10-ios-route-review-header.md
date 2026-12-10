# iOS reviewed-route header and manifest-bound rich route buttons

- **Branch:** `feat/ios-route-review-header`, from `origin/feat/moon-app-chat-polish`
  (`816e8fca`), which already changes the same launch code.
- **Built by:** Claude Opus 5.5 (implementation sub-agent). Local commit only:
  no push, no PR, no CI, no `xcodebuild`.

## Why

App Store guideline 3.1: until now the phone chose which app pages (routes) may
open with a deny-list (any declared route opens unless it is a commerce id). The
Platform is adding a server-side **positive allow-list** for iOS: when the iOS
client sends a fixed header, the app manifest lists only the routes reviewed for
iOS, and the launch endpoint refuses every other route id. The client sends the
header and closes the one door that bypassed the manifest: a Bot API rich
`route` button whose launch failed opened the bot's `url` fallback page.

## What changed

1. **Header** `Atum-App-Route-Review: ios-non-commerce/1`
   (`AppRouteReviewContract` in `ios/Sources/AtumNativeAPI/AppOnboarding.swift`,
   beside `AppLaunchRequest`; compiled in, never configurable, never derived
   from server data). `NativeDomainClient` sends it on every manifest read
   (`appWorkspace(slug:intakeDispatchGate:)`, with the other negotiation
   headers) and on every signed route launch (`launchApp(slug:value:)`, now via
   the existing `requestWithHeaders`). The transport's per-header allow-list
   (`perform`) admits it only on `GET /apps/{slug}/manifest` and
   `POST /apps/{slug}/launch`, with the exact value.
   Manifest decoding is unchanged; a manifest with an empty `routes` array and a
   launch block decodes and yields no launchable route.
2. **Rich route buttons are bounded by the held manifest.**
   `BotAPIRichMessage.DisplayContext` gains `launchableRouteIDs: Set<String>`
   (default empty, so no manifest held means no route drawn). It is the chips
   gate's set (`AppBotChatChipsRouteGate(workspace:purchaseRouteID:)`: session
   routes of a manifest that supports launch), carried on `AppBotPresentation`
   (built from `appWorkspaceReads.workspace(for:)`, an observed cache, so the
   chat redraws when the manifest read lands) and fed into the context by
   `BotAPIRichTaps`. `opens(_:in:)` replaces `opens(_:purchaseRouteID:)`: the
   route must be the chat's own app's, declared launchable, not a commerce or
   purchase route (unchanged), and its fallback page must pass the link gate
   (kept as a visibility condition only, so a route pointing at a checkout page
   stays held; removing it would loosen the hold). It gates `route` buttons
   (keyboard and card buttons) and `route` card actions alike.
3. **No fallback page for routes.** `BotAPIRichTaps.open` only asks the
   presenter for the signed launch; if it does not start, nothing opens. The
   decoder still requires and validates `fallbackURL` (wire contract unchanged).
   `url` buttons are unchanged.

## Every door to an app route, after this change

- Rich route button / card action: drawn only for a manifest-declared,
  launchable, non-commerce route; tap re-checks and only launches.
- Composer chips: `AppBotChatChipsRouteGate` (unchanged).
- Composer `+` actions, panel pages, notices, chips and rich buttons all open
  through `LiveAppModel.appRoutePage` → `AppPanelPagesPolicy.opensChatRoute`
  (route present in the current manifest) → `launchAppPage` (re-checks the
  manifest route before and after the launch).
- The launch request itself carries the header, so the server refuses any
  route id outside the reviewed list even if a client check were bypassed.

## Verification

- `swiftc -parse -swift-version 6` on every changed Swift file.
- `swift test --filter 'BotAPIRichMessageTests|NativeDomainClientTests|AppBotChatChipsTests|AppPanelPagesTests'`.
- `python3 scripts/design_lint.py`, `python3 -m unittest tests.test_app_review_hygiene`,
  `bash scripts/pre-push-public origin/main HEAD`.
- App-target tests (`AppSidePanelStateTests`, `S4S5StateTests`) updated and
  parse-checked only: no Xcode build on this host (disk).

## Rollout

This build must ship **only after** the Moon catalog version that lists its iOS
routes is live on the Platform. Before that, the header makes the server return
a manifest without reviewed routes, so app pages, chips and rich route buttons
would all disappear for that app.

## Follow-up (coordinator, 2026-12-10)

The launchable route set is empty unless the app bot consent is accepted and the account is linked, matching the chips gate, so a route button is hidden rather than drawn and inert in that state.

## Round 2 (2026-12-10): app-origin URLs bounded by reviewed paths

Review finding: the allow-list covered signed launches only; the same app pages
were still reachable on iOS as plain HTTPS links. Platform now projects, for
this client, reviewed routes plus hold-only routes (the catalog purchase route
and commerce ids), and guarantees reviewed and other paths are disjoint.

- **Reviewed paths, defined once:** `AppWorkspaceSnapshot.reviewedRoutePaths(purchaseRouteID:)`
  (`ios/Sources/AtumNativeAPI/AppOnboarding.swift`): paths of routes not held by
  `LinkPolicy.holdsAppRoute`. Recorded with the origin and commerce paths in
  `LinkPolicy.appOrigins` on every manifest read (`recordCommerceOrigin`, from
  `AppWorkspaceReads.finish`). Unlike origins and commerce paths (add-only),
  a host's reviewed set is **replaced** by its latest manifest, so a route the
  platform stops listing stops opening.
- **Change A, links:** `LinkPolicy.decision(for:)` holds every URL on a
  registered app origin (`appOrigins.contains(host:)`). Every caller inherits
  it: the chat link router (`ChatLinkRouter.open`), Bot API rich `url` buttons,
  card URL actions and link previews (`BotAPIRichMessage.opens`), legacy bot
  URL keyboards (through the router), Shared Links (`linkDecision`) and link
  previews (`LinkPreview`). First-party `atumplatform.com` hosts that are not a
  registered app origin, and every other origin, behave as before.
- **Exceptions (not routed through the held decision):** the app's legal pages
  (`LiveAppModel.openAppTerms`, `NoticeRow` → `AppBotPresenter.openTerms`,
  `AppOnboardingSheet` terms page) open `AppContentBrowser(url:)` directly; the
  app-link flow opens the Platform-issued `authorize_url` in
  `ASWebAuthenticationSession` with the Platform callback
  (`AppOnboardingPolicy.callbackOrigin` + `callbackPathPrefix`); provider-direct
  intake is a native form over the API. No exemption by path pattern or name.
- **Change B, browser:** `AppContentBrowserPolicy` gains `entryPath` (the
  initial URL's path) and, for top-level documents only, requires
  `LinkPolicy.isReviewedAppPage(url, entryPath:)`: on a registered origin the
  path must be a reviewed path or under one by whole segments (`/reader/tarot`
  admits `/reader/tarot/123`, not `/reader/tarot-extra`; a reviewed `/` admits
  only `/`), or the entry path. Query and fragment never take part; commerce
  and hash rules are unchanged. A violation is the existing `.held` state.
  - *Entry decision:* the entry path (any query) is admitted for the policy's
    life, not just once. The launch endpoint is server-gated (one-time code,
    refuses non-reviewed route ids), so a later hit can only land on a reviewed
    route or fail, and a "close after landing" state would race WebKit's URL
    KVO against the redirect's navigation action. Any other path on the launch
    endpoint (`/atum/launch/other`) is held. A route switch mints a new policy
    with its own entry.
  - *Data source:* read live from `LinkPolicy.appOrigins` at each navigation, so
    a manifest re-read while the sheet is open applies to the next navigation.
    This replaces threading a set through `AppContentLaunch`; legal pages opened
    by URL need the same data.
  - *Legal pages by URL* on the app origin keep their own path (the entry) and
    reviewed paths; on any other host the rule does not apply.
- **Change C:** the header rule's GET branch now requires the app path suffix
  to be exactly `manifest`. Typed route notices
  (`AppBotNoticeButtons.Context.launchableRouteIDs`, fed from
  `AppBotPresentation.launchableRouteIDs` in `AppBotNoticeProjection`) draw a
  route button only for a launchable route.
- **Tests whose expectations changed:** `AppCommerceLinkTests`
  (non-commerce pages on a recorded origin, and its root, are now held),
  `AppPanelPagesTests.testRecordingHoldsTheAppsPurchasePathEverywhere` (the
  recorded app's `/readings` link is now held), `AppBotPolicyTests` (route
  notice context now declares its route).
- **Known gaps:** an app origin is registered only once its manifest is read
  (sign-in prefetch covers the catalog); before that, a first-party app link
  opens as before in the pinned browser. Two apps sharing one host would
  replace each other's reviewed set (fails closed). If an app's launch
  redirects through an intermediate path that is neither the entry nor a
  reviewed path, the sheet holds.

## Round 3 (2026-12-10): review-held fixes

1. **Rich route fallback regression.** `BotAPIRichMessage.opens(_:in:)` checks the
   fallback with `LinkPolicy.appContentDecision(for:)` only (valid `https`, no
   payment host, no commerce path or hash route), not with `decision(for:)`,
   so the registered-app-host link hold no longer hides a reviewed route whose
   fallback sits on the app's own host. The fallback is still never opened;
   `url` buttons to the app host stay held.
2. **Entry exemption only for verified callers.** `AppContentBrowserPolicy.Entry`
   is passed in by the caller, never inferred: `.signedLaunch` (the
   `AppContentLaunch` session: launch path, any query), `.legalPage` (the
   `openAppTerms` / notice terms sheet in `AppRoot` and the onboarding terms
   sheet: exactly the declared path and query, any fragment) and `.link`
   (default: chat links via `ChatLinkPage` and the chat link cover, app-chat
   links; no exemption). On a registered app origin a `.link` session's top-level
   documents must be reviewed paths, including its first URL, and a session that
   started before its host registered holds at its next navigation there.
   `LinkPolicy.isReviewedAppPage` no longer takes an entry.
3. **Catalog origins.** `AppDescriptor.webOrigin` decodes the optional catalog
   `web_origin` leniently (`https` with a host, else nil; never fails the
   catalog). `AppCatalogResponse.recordWebOrigins()` registers each with
   `LinkPolicy.appOrigins` (no reviewed paths: `record(... reviewedRoutePaths: nil)`
   leaves a host's reviewed set as it is, so a catalog-only host holds every page
   until its manifest records reviewed paths). `LiveAppModel` calls it in the
   catalog publish step, right before `appsRead.receive`. Ordering limit: the
   Matrix chat list does not wait for the domain catalog read, so a link tapped
   in the window between sign-in/launch and the first catalog response is still
   decided without that origin (first-party hosts open in the origin-pinned
   browser as a `.link` session, which holds at its next navigation once the
   origin registers). Closing that window would mean gating the chat list on the
   catalog read; not done. This only takes effect once Platform ships the field.
4. **Safari first-load redirect.** `SafariView` is the controller's
   `SFSafariViewControllerDelegate` (`@preconcurrency` conformance; the SDK
   protocol is not main-actor annotated). On
   `safariViewController(_:initialLoadDidRedirectTo:)` onto a registered app
   origin it hands off to the page's opener (`SafariRedirectHold`, registered by
   the chat link router and the Shared Links presenter for pages that open in
   Safari), which closes the page and shows the existing held-link line about
   0.45 s later so the alert is not lost to the cover's dismissal. A page with no
   registered opener is only dismissed. **Not covered:** later in-page taps
   inside Safari (pre-existing; the same limit as the commerce hold since 1.0).

Not device-verified: the Safari redirect handoff and the held line's timing, and
the app-target compile of `SafariView.swift`, `SharedCollectionsSection.swift`,
`AppRoot.swift`, `AppOnboardingViews.swift` and `LiveAppModel.swift` (parse-checked
only; no Xcode build on this host).

## Round 3 review and coordinator adjudication (2026-12-10)

Cross-family review R3 (final round): R2 (c) FIXED; R2 (a) FIXED AS SCOPED (first-load Safari redirect; later in-Safari taps are a pre-existing limit shared with the commerce hold); R2 (b) NOT FIXED overall, because catalog origins were recorded only after the whole domain refresh batch (wallet, model bootstrap) returned.

Coordinator fix: origins are now recorded as soon as the catalog read itself returns (`LiveAppModel` refresh, before awaiting the rest of the batch). Recording only ever holds more links, so recording from a batch that is later dropped as stale is harmless.

Residual, waived to the backlog by the coordinator: between sign-in and the first catalog response (one request's latency) a link to an app origin is not yet recognised and can open; a guarded `.link` session holds at its next navigation once the origin registers, a `SFSafariViewController` page does not. Deferring all chat and Shared Links web presentations until the catalog loads was judged out of proportion for this gated build (it would hold every link during cold start and on any catalog outage). Revisit if device testing shows the window is reachable in practice. Also deferred (P2): case-preserving path comparison; clearing reviewed paths on authoritative manifest withdrawal.

Platform contract (atum-platform#1154, head `6afd8ba1d`, not deployed): commerce classification test vectors `top_up`, `TOP_UP`, `TopUp`, `/reader/Top_Up` all classify as commerce in `LinkPolicy.isCommerceRoute` / `isCommercePath` (lowercase, `_` as `-`, segment match). Every published bot's `purchase_route_id` is `chat`, so iOS holds the chat route's path as a commerce path; `/` is never a commerce path.
