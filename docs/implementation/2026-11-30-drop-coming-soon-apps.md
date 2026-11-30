# Drop coming-soon app placeholders (iPhone)

Owner request, 30 Nov 2026: "Remove the coming soon placeholders for the
unavailable apps - no longer needed." The Apps list showed the real apps (Moon,
Andy, Skills) and then greyed coming-soon rows (VNeID, VssID, eTax, Thật space).
A parallel desktop lane removes the same rows; the phone matches what desktop
renders.

## Behavior

- A catalog entry with `roster_state: coming_soon` draws no row anywhere:
  - Home roster: `MobileAppRosterPolicy.entries` returns nil for it, whatever the
    person's `io.atum.app_shortcut.<appId>` choice (an explicit `shown` no
    longer brings one back).
  - Store Apps shelf: `LiveAppModel.storeListedApps` filters it out before the
    shelf and its search see it.
  - Home search already excluded these rows; the guard went with the flag.
- Unchanged: the Team Space "Coming soon" page and settings row
  (`TeamSpaceBetaGate`), the Store beta gate's "Coming soon" for hires and
  skills (`StoreBetaGate`), the empty Assistants shelf's "Coming soon", and the
  "Unavailable" reason line for an app that is listed but cannot open.
- The catalog contract still parses `coming_soon` and still refuses an
  incoherent producer (`AppCatalog.swift`); only presentation changed.

## Removed code

- `MobileAppRosterPolicy.Entry.comingSoon`.
- `LiveProductRoom.isComingSoon`, `ChatListSnapshot.Row.isComingSoon`,
  `HomeRow.isComingSoon`, `RosterProjection.App.isPresentationOnly` and the
  roster's placeholder rows.
- `LiveRosterRows.comingSoonCopyKey`, `Input.comingSoonDetail`,
  `LiveAppModel.comingSoonDetail`.
- The coming-soon row's Hide shortcut swipe/menu/VoiceOver action
  (`HomeRowActionPolicy.offersShortcutHide`) and the Store app row's
  Add/Hide shortcut menu (`LiveProductStoreApp.canManageShortcut`,
  `shortcutVisible`, `isComingSoon`, `LiveAppModel.storeShortcutVisibility`).
  Both only ever applied to coming-soon entries.
- With no caller left, the app-layer shortcut write path:
  `LiveAppModel.setAppShortcutVisibility` (with its write-operation and
  mutation-revision bookkeeping and `mergeAppShortcutRefresh`),
  `MatrixLiveRuntime.setAppShortcutVisibility`, and the
  `setAppShortcutVisibility` closures on `HomeActions`, `AccountScreen` and
  `StoreScreen`.
- Debug fixture: `-AtumScriptedDimmedApps` no longer seeds the coming-soon
  "Atlas" app; it keeps the unavailable "Orbit" app.

Kept on purpose: the shortcut *read* path (`refreshAppShortcuts`, now for bot
apps only) still honours a desktop-written hide/show for bot rows. The
package-level `MobileAppShortcutWritePolicy` in `AtumNativeAPI` stays with its
tests as the desktop-compatible contract; the app no longer calls it. Remove it
or rewire a bot-app shortcut control in a follow-up if one is wanted.

Vendored copy keys (`desktop.atum.discover.comingSoon`,
`src.matrix.app-copy.matrixAppCopy.*Shortcut`) stay in the pinned design
export; `atum-design.lock` is untouched.

## Tests

- `NativeDomainClientTests`: roster entries never include the coming-soon
  entry, including with an explicit `shown`.
- `S2PolicyTests`: no placeholder row in the projection.
- `S2StateTests.testComingSoonCatalogAppHasNoRowAndNoStoreListing`: no Home
  row for any shortcut state, and the Store shelf filter drops it.
- `StoreCommercePresentationTests`, `AppSidePanelStateTests`,
  `AccountSettingsStateTests`: updated for the removed flag.
- `StoreCommerceUITests.testDimmedAppRowsSayWhyInPlaceOfTheirSubtitle`: only
  the unavailable row is walked, and it never reads Coming soon.

## Verification (Mac mini, one locked run, 30 Nov 2026)

- `swift test` filtered to NativeDomainClientTests, S2PolicyTests, AppStartTests,
  MobileFounderTests, RosterProjection and ChatListSnapshot suites: all passed.
- Debug simulator `build-for-testing` (iPhone 17): TEST BUILD SUCCEEDED.
- AppTests S2StateTests, StoreCommercePresentationTests, AppSidePanelStateTests,
  AccountSettingsStateTests: 166 tests, 0 failures.
- StoreCommerceUITests: 16 tests. 14 passed, including
  testDimmedAppRowsSayWhyInPlaceOfTheirSubtitle. Two tests failed at launch with
  simulator infrastructure errors (no process ID; `kAXErrorServerNotFound`):
  testClosedCheckoutHidesHeaderTopUpButKeepsBalanceAndPrices and
  testWithoutBetaFeaturesHiresAndSkillsAreComingSoonAndPetsStayForSale. Both
  passed when rerun alone under the lock.
- `python3 scripts/public_guard.py --base 22a70c6c --head HEAD`: exit 0.
