# App pages open in one sheet from every entry point

`REQ-APP-PAGE-UNIFIED-LAUNCH-01` (owner-approved, `[Moon Streamlining]`). Branch
`feat/app-page-unified-launch`, base `main` `c7dc3eb6`. No version bump and no
`project.pbxproj` change (no new Xcode files).

## Problem

In a Moon chat, a page opened from the composer's `+` (for example Nhân Duyên) loaded on
Atum's dark ground, while the same page opened from the side panel loaded on Moon's
light ground. The two entry points used two different paths:

- **Side panel** (`ChatPanelHost.appPageSheet`): `AppContentBrowser(design:launch:)` in a
  sheet presented at once inside `AppPanelLookScope` (so `\.lookPanelPage` was set), with
  the `⋯` page menu and Stage A4-S2I container reuse.
- **Chat** (`+` in `Composer`, `AppBotChatChipsStrip`, `BotAPIRichViews` route buttons,
  `NoticeRow`): `LiveAppModel.openAppRoute` awaited `launchApp`, then set
  `appContentPage`. `AppRoot` showed it as a full-screen `AppContentBrowser(url:design:)`
  outside any look scope. So `lookPage == nil` gave the dark fallback, the sheet only
  appeared after the network answered, there was no `⋯` menu and no container reuse.
  Failures showed a root alert (`appRouteFailed`).

## Change

Every chat entry point now goes through the side panel's path. The custom code is only
the seam between the two.

- `LiveAppModel.appRoutePage(_:routeID:startParam:)` replaces `openAppRoute`. It checks
  the same gate synchronously: catalog `appID` and slug match, accepted consent, linked,
  launchable current manifest, a declared session route, not the purchase route or a
  commerce route, `AppOnboardingPolicy.allowsLaunch`, a valid `AppLaunchRequest`,
  `.signedIn`. The gate is now the pure `AppPanelPagesPolicy.opensChatRoute`, which
  wraps the panel's existing `opens`. It also requires a live
  `AppContentContainerAuthority`. It returns an `AppBotPageRequest` (or nil, in which
  case the caller hands off as before):
  - `actions`: the panel's own `AppPanelActions`, built by a shared
    `appPanelActions(descriptor:roomID:chatRouteID:)`. The panel's
    `appPanelActions(roomID:)` now delegates to it.
  - `look`: `LookResolver.appPanel(pack: appWorkspaceReads.look(for:), appearance:)` for
    the target app, so a notice for app B shown in another chat still gets app B's ground.
- `launchAppPage` takes `menuOnly` and the catalog `appID`. The chat's opening route may
  be a non-menu composer route, but it still passes every other gate before and after the
  launch, including the room, generation, version, link and authority re-checks. `⋯`
  pages keep the menu requirement.
- `AppBotPresenter` keeps `openRoute` / `openRouteWithStartParam`, so the four callers
  are unchanged. They now store `pageRequest` from the model's `routePage`.
  `dismissAll()` (push-tap `dismissPresentationRequest`) clears it, and so does a room or
  account change (`panelScope`). `covers` includes it, so B13 read-gating holds.
- `ChatScreen.appPageSheet` presents `AppContentBrowser(design:launch:isPresented:close:)`
  in `.atumSheet(item:)` with `.presentationDetents([.large])`. It uses
  `ChatPanelHost.launchPages` for the `⋯` menu, wrapped in `AppPanelLookScope` for the
  target app. The scope sets `\.lookPanelPage`, tone, accent and tint exactly as the panel
  does, and its `materialize` is nil because the browser paints the page base over the
  whole sheet.
- `start_param`: `AppContentLaunch.startParam` feeds `AppContentStartParamScope`
  (AtumChat). The opening route's first mint and every Retry load
  `BotAPIRichMessage.launchURL(minted, startParam:)`. The first `⋯` switch to another
  route drops it for the rest of the presentation, including if the person switches back.
  A parameter that cannot be applied fails the mint closed and shows the inline Retry.
- Retired: the `appRouteFailed` flag, its root alert and `dismissAppRouteFailure()`. The
  sheet's inline "Couldn't open this page." with Retry replaces them. `appContentPage` and
  its full-screen browser in `AppRoot` remain, and are used only for `openAppTerms`.

## Judgment calls

- **Authority required at open time.** `appRoutePage` also requires
  `appContentAuthority(slug:) != nil`, which means the app is ready (available, bot
  startable). The old path did not check readiness before the launch request. Without
  authority the sheet can only fail (`beginLaunchIntent` refuses), so refusing up front
  lets the caller's existing fallback run instead: the continue-on-Mac sheet, or a Bot
  API button's declared fallback page.
- **Gate re-checked on every mint.** The open-time gate is checked again by
  `launchAppPage` on every mint (first, Retry, `⋯`).
- **Accessibility prefix.** Chat-opened sheets use the accessibility prefix
  `chat.app.page` (minting, failure and Retry elements), so they never collide with the
  panel's `info.app.page.*` capsule identifiers. The browser's own `app-content.*`
  controls are unchanged.

## Verification

- `git diff --check`: clean.
- `xcrun swiftc -parse -swift-version 6`: run on every modified `.swift` file, all OK.
- Focused `swift test`: `AppContentStartParamScopeTests`, `AppContentBrowserLoadTests`,
  `AppContentContainerReuseTests`, `AppPanelPagesTests`, `LookPackTests`, `BotAPIRich*`, all
  passed. Then the full package: AtumDesignTests 1600, AtumChatTests 1300, AtumDriveTests 51,
  AtumVoiceNoteTests 21 and AtumTelemetryTests 16, with 0 failures. `ios/.build` was removed
  afterwards.
- `python3 scripts/design_lint.py`: OK. Its "fewer than baseline" note is pre-existing,
  in files this change does not touch.
- `python3 -m unittest tests.test_app_review_hygiene`: OK (17 tests).
- `scripts/public_guard.py`: run against the branch head.
- Not run on the MacBook Air, per the two-Mac policy: `xcodebuild`, the AppTests
  (`AppSidePanelStateTests` has the new presenter and terms tests) and the UITests.
  They are left for the Mac mini or CI.

## Follow-ups

- A device pass on the Mac mini: Moon `+` → Nhân Duyên shows Moon's light ground on frame
  1, `⋯` switches pages, and a chip or route button with `start_param` reaches the page.

## 2026-12-10 — assembled for v1.0.14

Merged `main@177dec2f` (v1.0.13, PR #178) into `feat/moon-app-chat-polish` with no conflicts and bumped `MARKETING_VERSION` to 1.0.14 (`ios/project.yml`, `project.pbxproj`). Ships together with `2026-12-10-bot-api-photos-only.md`. Local checks: plist lint, Swift 6 parse of changed files, `design_lint.py`, hygiene tests, `pre-push-public`.
