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
