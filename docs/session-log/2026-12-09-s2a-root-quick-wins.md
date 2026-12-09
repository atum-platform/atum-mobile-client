# S2a: root quick wins (`REQ-MOBILE-SMOOTHNESS-LEAN-01`, v1.0.12)

Branch `perf/v1012-s2a-root-quick-wins`, base `main` (`f97017b3`). Not pushed; the coordinator
assembles, reviews and opens the PR. `MARKETING_VERSION` and `project.pbxproj` are untouched.

## Why

The owner reported jagged scrolling and typing. The audit found that every room-list publication
re-runs the whole signed-in shell (`AppRoot.body`). S2a removes four costs that pass paid every
time, without changing who observes the roster (that is S3).

## What changed

### 1. The Store is built only where it is drawn

- `LiveAppModel.presentation()` no longer builds the Store, and `LiveProductPresentation` has no
  `store` field. `storePresentation(rooms:)` is callable on its own.
- `AppRoot` wraps the Store tab and the Account sheet in `StoreTabHost` and `AccountSheetHost`.
  Each host's body calls `storePresentation(rooms:)`, so the catalog, wallet and app reads are
  tracked by the host, and the shelf is built, only once that tab or sheet has been shown.
- The hosts take the rows the shell already built for the pass, so the roster is not built a third
  time.

Limit: a host holds a closure, so once the Store tab has been opened in a session its body runs
again on each shell pass. A session that never opens the Store or Settings pays nothing. S3 stops
the shell passes themselves.

### 2. `MicroProtonFormat` without a `NumberFormatter` per call

- `balance` and `string` use `FormatStyle` (`IntegerFormatStyle`, `Decimal.FormatStyle` with
  `precision(.fractionLength(0...6))`). Foundation reuses its ICU formatter per locale. Measured on
  macOS: 29 µs per call before, 3.8 µs after.
- The signed form keeps a literal `+`. The style's own sign strategy adds bidi marks in
  right-to-left locales, which the old strings never had (63 locale identifiers differed), so the
  plan's sign strategy was not used. With the literal `+` no locale differs, so no cached
  `NumberFormatter` fallback was needed.

### 3. Tab bar: cached images, and a bridge that works only on change

- `AtumBrandTile.cachedHeroMedallion` draws the hero once per `(side, dark, solid, scale)`.
  `RootTabs` passes the environment's `displayScale`; `heroMedallion` gained an optional `scale`.
- `RootTabIcons` configures each tab glyph once per `(name, point size)`. The same `UIImage`
  instance each pass also means UIKit sees no change to its bar items.
- `TabBarItemIdentifiers` now takes one `Inputs` value (identifiers, hero index, hidden flag,
  selected tab). A shell pass or a layout pass runs `apply()` only when the inputs changed or the
  bar is not as `apply()` last left it. That second check is a `Signature` of the bar's item
  objects, delegate identity, whether this bridge is in the selected tab, whether the bar is
  hidden, and the hero item's traits. The hero action closure is still refreshed on every pass.
- The selected tab is an input because a tab switch moves the bar-visibility fallback to the
  bridge inside the newly selected tab.

### 4. Chat-list snapshot written off the main actor

- `ChatListSnapshotSession.schedule(_:for:)` keeps the newest rows in memory and hands the JSON
  encode and the file write to one serial background lane, at most one write per second, of the
  newest rows. `LiveAppModel.saveChatListSnapshot` still sets `savedChatList` synchronously.
- `flush()` writes waiting rows on the caller. `LiveAppModel.sceneEnteredBackground()` calls it
  through `flushChatListSnapshot()`.
- Fence: each write carries its `Scope`, whose private generation is new on every `begin`.
  `ChatListSnapshotDisk` checks it against the live scope under the same lock that covers the file
  change. `retire()` and an account switch replace the live scope under that lock and drop waiting
  rows. A write queued before a sign-out or an account switch is refused, and one already writing
  finishes before the file is removed.
- A write sequence stops an older queued write from replacing rows that a `flush` or `save` wrote
  while it waited.
- `retire(clear: false)` (session replacement for the same account, which reloads the file) writes
  waiting rows first, so the reloaded list is never older than the one in memory.

Accepted trade: a crash or kill within the one-second window loses the last roster change on disk.
The next launch paints the previous snapshot until the live room list answers. Entering the
background flushes, so an ordinary app switch or a swipe-away loses nothing.

## Files

`ios/App/AppRoot.swift`, `ios/App/LiveAppModel.swift`, `ios/App/Product/LiveProductModels.swift`,
`ios/App/Shell/RootTabs.swift`, `ios/App/DesignSystem/ProviderMark.swift`,
`ios/Sources/AtumChat/ChatListSnapshot.swift`, `ios/Sources/AtumNativeAPI/NativeAPI.swift`.
Tests: `ios/Tests/StoreCommerceTests.swift`, `ios/Tests/AtumChat/ChatListSnapshotSessionTests.swift`,
`ios/AppTests/ChatViewsOptimizationTests.swift`. No new files under `ios/App` or `ios/AppTests`.

`LiveProductModels.swift` is outside the lane's listed files. The only edit there removes the
`store` field, which would otherwise have stayed as an always-unavailable value.

## Verification

| Check | Result | Notes |
| --- | --- | --- |
| `swift test --package-path ios -j 2` | PASS | 2,903 tests, 0 failures: `AtumDesignTests` 1592, `AtumChatTests` 1223, `AtumDriveTests` 51, `AtumVoiceNoteTests` 21, `AtumTelemetryTests` 16 |
| `MicroProtonFormatParityTests` | PASS | Hard-coded goldens for `en`, `vi`, `ja`, `zh`, `zh-Hant`, and parity with the old `NumberFormatter` code for every system locale (about 1,080 identifiers, 15 amounts, 3 forms) |
| `ChatListSnapshotSessionTests` (7 new) | PASS | Burst of 50 becomes one write; real timer; queued write refused after sign-out; waiting rows dropped by sign-out; account switch; background flush outranks an older queued write; session replacement keeps the newest rows |
| Mutation check of the writer | PASS | Removing the scope check, the sequence check, or the sign-out drop each fails a test; restored afterwards |
| `swiftc -parse -swift-version 6` on all 10 changed Swift files | PASS | |
| iOS simulator typecheck of `AtumChat` and `AtumNativeAPI` (`swiftc`, iOS 26 simulator target) | PASS | Whole modules |
| iOS simulator Swift 6 typecheck of the changed app code | PASS | Standalone harness: the medallion extension, `RootTabIcons`, `TabBarItemIdentifiers`, the fallback and delegate, both hosts and the three new app tests, with stubs for unrelated app types |
| The same app code run as a Mac Catalyst executable | PASS | Cache identity, `receive`, and against a real `UITabBarController`: apply settles, a replaced delegate, new items and a bar shown again each make it dirty and are repaired |
| `python3 scripts/design_lint.py` | PASS | No new raw values |
| `python3 -m unittest tests.test_design_lint tests.test_copy_keys_in_pin tests.test_scroll_edge_seam tests.test_ios_project_sources` | PASS | 31 tests |
| `python3 -m unittest discover -s scripts/tests` | PASS | 13 tests |
| `bash scripts/pre-push-public origin/main HEAD`, `git diff --check` | PASS | |
| `xcodebuild`, `AtumMobileTests`, UI tests | NOT RUN | Not run on the MacBook Air by policy. The app target has not been compiled as a whole, and the three new tests in `ChatViewsOptimizationTests` have not run in the app host |

## For the reviewer and the next lane

- The first whole-app compile happens on CI or the Mac mini. The edits in `LiveAppModel.swift` and
  `AppRoot.swift` were parsed and reviewed but not typechecked against the real app types.
- The tab bar bridge has no UI-test run yet. The `phone.tab.*` identifiers and the pushed-chat bar
  hiding (`Home -> Team Space -> Home -> chat`) are the flows to watch.
- Not measured: no Instruments or body-count numbers exist for this slice (plan §4.2 and §4.3 run
  on the Mac mini).
- S3 owns `AppRoot.swift` next. It can give the two hosts stable inputs so they stop re-running on
  shell passes.
