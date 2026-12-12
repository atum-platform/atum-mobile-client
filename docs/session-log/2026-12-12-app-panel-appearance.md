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

## Round 2: panel home, native bar backing, cache identity

Closes the gaps found before assembly. Same branch, same frozen fixtures, no
producer.

- **Panel home before page selection** (v1.3 Rendering 1, "go straight to the app
  default"). `ResolvedAppPanelLook.home` (`ResolvedAppPanelHome`, `ResolvedLook.swift`)
  is the declared default's tone, never a route value (a route ID named `home` is a
  route, not the panel home). `AppPanelLookScope` (`ChatLookViews.swift`) applies it
  to the whole panel: the bar (`toolbarColorScheme`, Kit ink tint), the × and Back
  (`lookPanelControlsTone`, read by `AppPanelBarScope`), the app's name and every row
  (`colorScheme`), and the pushed native pages. This includes packs with no art.
- **Backing on the home.** The art stays when its tone matches the declared tone
  (`keepsArt`). Otherwise (no art, or art in the other tone) the panel's
  `presentationBackground` is an opaque Atum ground in the declared tone. The home's
  name, capsules and tiles are clear rows standing directly on the ground, so
  conflicting art cannot be kept under them safely. Page capsules take the material
  of what they stand on (`lookPanelTone`, only with art). No art keeps the Kit's
  secondary and primary buttons. With no declared default, every legacy path is
  byte-for-byte the same branch as before. Dark host with a light app, and the
  inverse, both resolve to the app's tone on a matching Atum ground.
- **Direct launches** from the chat (`ChatScreen.appPageSheet`) pass
  `appliesHome: false`: there is no panel home, and the browser resolves its route.
- **Web content and outer theme untouched.** `ResolvedAppPageSurfaces.contentTone`
  (legacy page tone, else the legacy ground tone, else outer) feeds the web view's
  scheme. The home's declared tone, inherited by the page sheet as `scheme`, never
  reaches it. The picker keeps the window's scheme and ground.
- **Native toolbar backing.** The zero-height view behind the bar is gone. In a
  conflict (`backsControls`), a background carrier sets
  `toolbarBackground(<Atum ground>, .visible)` on the navigation bar. It is a
  background, so adding or removing it never changes the web view's identity.
  `tests/test_scroll_edge_seam.py` forbids opaque bars app-wide (the ledge). It now
  allows exactly this one line, and a new check asserts the line stays gated by
  `if backsControls {`.
- **Module dependencies checked.** `SafariView.swift` and `ChatLookViews.swift` are
  compiled only by the `AtumMobile` target (one `PBXBuildFile` each, in its Sources
  phase). That target's `packageProductDependencies` include `AtumNativeAPI`
  (`project.yml` too), so the new `import AtumNativeAPI` resolves. `LookAppearance`
  is defined once (`AtumNativeAPI/LookPack.swift`) and `.colorScheme` is the
  App-side extension in `ChatLookViews.swift`, in the same target. No pbxproj change.
- **Cache identity, removal and account switches, verified.**
  `AppWorkspaceReads.look(for:)` returns the catalog projection when the descriptor
  carries `look` (a replacement changes the descriptor, and `look: null` is a
  removal). Otherwise it returns the workspace snapshot keyed by app ID, version and
  slug, else the account-generation disk snapshot. `updateCatalog` drops
  workspaces outside the catalog. `bindDisplayCache` with a new account generation
  and `reset()` clear everything. The returned pack carries its pack ID, version and
  digest. Resolution is synchronous per frame, so there is no async result to go
  stale. Covered by `testDeclarationFollowsCatalogAndWorkspaceIdentity`.

New and extended tests (`ios/Tests/LookPanelAppearanceTests.swift`):
`testPanelHomeTakesTheDefaultBeforeAPageIsSelected`,
`testPanelHomeOppositeHostAndAppTones`,
`testPanelHomeKeepsMatchingArtAndBacksConflictingArt`,
`testDeclarationFollowsCatalogAndWorkspaceIdentity`, and `testNavigationSequence`
now also checks the home on the fixture's route-less `open` step.

Round 2 verification (lightweight only, as briefed: no native build, no package
compile, no simulator): `xcrun swiftc -parse` on every changed Swift file;
`python3 scripts/design_lint.py` OK; `python3 -m unittest
tests.test_scroll_edge_seam tests.test_design_lint tests.test_ios_project_sources`
OK (24 tests). Not run: the package tests. Exact selectors:

- `swift test --package-path ios --filter AtumDesignTests.LookPanelAppearanceTests`
- `swift test --package-path ios --filter AtumDesignTests.LookPackTests`
- `swift test --package-path ios --filter AtumDesignTests.NativeDisplaySnapshotsTests`

## Deferred and known risks

- On a conflict, the home drops the art and uses an opaque Atum ground. Keeping the
  art behind opaque row cards would need per-row backing across the shared panel
  list. Revisit if owners want art kept under an opposite declaration.
- The bar's native toolbar background, set from a background carrier, and its
  possible hairline under Liquid Glass need a device check in both conflict
  directions.
- `.tint(nil)` is relied on to keep the presenter's tint when there is no page look,
  which is the legacy path. Confirm on device.
- No producer is activated. Platform publication stays off until the platform lane
  ships it.
- Review fixes: retained a single content identity across look replacement/removal. The inline title explicitly uses the resolved Atum ink even with a transparent navigation bar. Web view and scroll view fills follow the legacy content surface and update in place. Six scroll-edge tests pass.

## Hosted Home relaunch failure

The only failed UI case on f3bda51c (run 48958230160, shard 3) stopped
before opening New Assistant after the paid fixture relaunch. The xcresult
shows a tap at (352,71), centered on the 44 pt Create control, followed by
15 seconds on Home. It does not identify why presentation failed. The test
now waits for termination between fixtures, checks foreground and hittability
before acting, and includes the hierarchy if the transition fails. It still
requires a single tap and all original checkout and hiring assertions.
No runtime change. Swift parse, design lint, six scroll-edge tests and
fixture hashes passed. Hosted verification on the revised head is pending.

## Route-level Back

The earlier v1.3 test supplied the destination ID directly on Back, while the
browser could only traverse WebKit history above its current floor. The native
Back button now uses safe within-page WebKit history first, then requests a
fresh signed launch of the previous committed route. The stack holds route IDs
only for this presentation and authority. It never stores signed URLs or
launch parameters. Reload and repeated document commits do not add entries.
The WebKit history floor and the existing account and mint checks stay in force.

The pinned navigation test now derives the Back destination from the same
history model and verifies the return from chat to reports-reader in dark Atum.
The new history test covers WebKit precedence, repeated commits, uncommitted
routes and a changed account generation. The filtered Swift package run passed
19 appearance and 65 browser tests. Swift parse, design lint, diff checks and
six scroll-edge tests passed. Full native build and device navigation remain
unverified on this revision.
