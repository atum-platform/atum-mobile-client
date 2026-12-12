# Integrated app pages: light, dark and automatic controls (Look Pack v1.3)

Owner-approved integrated-app appearance. Branch `t3/ios-app-appearance-rendering`,
base `main` `e76b9c7a`. No version bump and no `project.pbxproj` change (no new app
files; one new package test file and one new package fixture folder).

## Contract

Platform `spec/look-pack/v1.3` (branch `feat/app-panel-appearance`, hashes pinned in
`ios/Tests/Fixtures/look-pack-v1.3/PINNED-SHA256`). It is additive on the existing
`atum.look-pack/1` profile and `X-Atum-Look-Pack: 1` negotiation:
`apps[].look.panel_appearance` (catalog) and `descriptor.look.panel_appearance`
(workspace), a top-level sibling of `panel`, so a pack without art can carry it.

```json
{"panel_appearance":{"default":"dark","routes":{"home":"light","chat":"automatic"}}}
```

Valid exact route > valid default > legacy. `automatic` at either level follows
Atum's outer appearance, including over a fixed default. Light means dark Atum ink;
dark means light ink. The preference sets the tone of Atum's controls (bar, menus,
progress, loading, errors, hold). It keeps the page base and never touches web
content or the outer theme.

## Change

- `LookPack.panelAppearance` (`LookPanelAppearance`, `LookPanelAppearanceMode`) in
  `ios/Sources/AtumNativeAPI/LookPack.swift`. It decodes lossily: unknown fields, each
  invalid route entry (a bad value, a non-`AppRouteIdSchema` key such as a path or
  URL) and a malformed or oversized (over 128) route map are each ignored on their
  own. A non-object is absent. Gallery (`atum`) publishers ignore the extension. It
  is encoded with the pack (`LookAssets.swift`), so the account-scoped disk snapshot
  restores it for a cold start's first frame.
- `ResolvedAppPanelLook.pages` (`ResolvedAppPageSurfaces`) in `ResolvedLook.swift`:
  the outer appearance, the legacy page (base plus its own tone) and the preference.
  `surface(route:)` returns the page base (kept), the controls' tone and
  `backsControls` when the base reads in the other tone. Example: page-base `home`
  is dark controls over a white page.
- `AppPanelLookScope` publishes `\.appPageSurfaces` for every app look, including a
  look with no panel ground. This fixes the gap where a `page_base` without a ground
  was dropped.
- `AppContentBrowser` resolves the current `session.routeID` on every frame: the
  first frame, a `⋯` switch, Back and an outer change, with no read. The bar
  (`toolbarColorScheme`, Kit ink tint), progress hairline, failure notice and hold
  take the controls' tone, not the panel ground's inherited scheme. This fixes
  direct launches from the composer `+`, chips and notices, and the toolbar,
  progress and error colours. When `backsControls` is set, an opaque Atum ground in
  the controls' tone stands behind the bar's safe area, the hairline, the failure
  notice and the hold. The web view keeps the legacy page tone. Every new modifier
  is branch-free, so a route switch never changes the `WKWebView`'s identity (no
  reload). A plain link (no launch) keeps the legacy page.
- Removed the now-unused `AppPanelPageHost`.

## Cache and invalidation

No new cache and no new request. The preference comes from the same validated pack
`AppWorkspaceReads.look(for:)` returns synchronously: the live catalog or workspace
projection, then the per-account disk snapshot, keyed by app ID, version and slug.
That pack carries its own pack ID, version and digest. A replacement, removal or
account reset changes what `look(for:)` returns, and the next frame resolves again.
There is no async result to go stale.

## Verification

- `xcrun swiftc -parse` on every changed Swift file.
- `AtumChat` plus `AtumNativeAPI` compiled as modules (macOS, `-enable-testing`). A
  scratch harness outside the repo ran the pinned `navigation.json` (12 steps) and
  `fallback.json` (11 cases), plus encode/decode round trips of the three published
  packs: 0 failures.
- `python3 scripts/design_lint.py`: OK. `python3 -m unittest tests.test_scroll_edge_seam
  tests.test_design_lint tests.test_ios_project_sources`: OK.
- Not run here (no heavy build or simulator in this lane): the package test target and
  the app build. Exact selectors:
  `swift test --package-path ios --filter AtumDesignTests.LookPanelAppearanceTests`
  and `swift test --package-path ios --filter AtumDesignTests.LookPackTests`.

## Deferred and known risks

- The panel home keeps its existing ground rules. `panel_appearance` applies to open
  app pages (routes) only.
- `.tint(nil)` is relied on to keep the presenter's tint when there is no page look,
  which is the legacy path. Confirm on device.
- No producer is activated. Platform publication stays off until the platform lane
  ships it.
