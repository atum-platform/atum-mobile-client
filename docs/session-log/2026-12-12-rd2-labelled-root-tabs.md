# RD-2: beta-gated labelled root tabs

- **Plan:** `docs/plans/2026-12-12-ios-redesign-plan.md` (A1, A3, A5, RD-2, T1),
  approved design review of 12 Dec 2026 (Proposed A, D2: icon + label,
  icon-only below 350 pt).
- **Base:** `main` `ecd8dee1` (after #185). Lane A, built by Claude Opus 5.5
  as an implementation sub-agent. Local commit only: no push, PR, CI,
  `xcodebuild`, full SwiftPM run or simulator.
- **State:** built-not-live. Hidden unless the account has beta features;
  nothing new is fetched, approved or mutated.

## What changed

- `ios/Sources/AtumChat/RedesignGate.swift` (new, pure): A1's one availability
  check. A feature is available only when (1) it is in this build's
  compiled-in list (`RedesignGate.releaseFeatures` = `[.labelledBar]`), (2)
  the client implements the negotiated contract (`.labelledBar` is
  client-only; `.work` needs a server contract no version of which this client
  supports), (3) the account and space are eligible, (4) the rollout
  entitlement is granted. Unknown or stale facts are off (`RedesignFact`).
  `drawsWorkTab(teamSpaceTabShown:space:)` encodes A3 (never five
  destinations). `RootBarLayout.showsTitles(labelledBar:width:)` holds the
  350 pt threshold; an unmeasured bar is icon-only.
- `ios/App/Shell/RootTabs.swift`: new defaulted `labelledBar: Bool = false`
  (scripted hosts stay source-compatible). With it, each destination's label
  is `Label { exported title } icon: { same Kit glyph }` at 350 pt and up and
  the bare glyph below; the bar sets `tabBarMinimizeBehavior(.never)`. Without
  it the bar behaves as today (`.automatic`, the system default, and
  icon-only).
  Spoken names (`accessibilityLabel`), values, badges, `phone.tab.*`
  identifiers, slot order, the voice hero, re-tap, per-tab stacks and
  hide-on-push are untouched.
- `ios/App/AppRoot.swift`: `RootShell.redesignGate` beside `teamSpaceGate`;
  T1 entitlement is the signed-in account's `model.betaFeatures`. The root bar
  passes `isAvailable(.labelledBar, space: .personal)`.
- `ios/App/Debug/ScriptedHomeHost.swift` (DEBUG only):
  `-AtumScriptedLabelledBar` feeds the scripted account's beta features to the
  same gate; `-AtumScriptedBarWidth <pt>` lays the shell out at a fixed width
  (320 for the compact bar). Without the flags every existing scripted walk
  keeps today's bar.
- Tests: `ios/Tests/AtumChat/RedesignGateTests.swift` (truth table, unknown
  and stale off, T1 wiring, Work never available or drawn, contract gating,
  350 pt threshold); `ios/UITests/RootBarUITests.swift` (real shell entry).

## Decisions and deferrals

- **No new wording.** Titles are the existing exported `PhoneTabCopy` keys;
  nothing is invented (A13).
- **`Router.Tab.work`, `workPath`, the Work glyph and its switches are
  deferred** to the slice that ships a Work screen and Neon's "Work" title. In
  T1 Work is never drawn, and adding the case now would need either an empty
  screen or invented copy. The gate already models Work as off.
- **Voice hero unchanged.** Spike S1 and RD-3 own the floating mark.
- Large Content Viewer comes from the system bar item as before; checked on
  device in the train's device pass, not in XCUITest.

## Verification (local, Air)

| Check | Result |
| --- | --- |
| `RedesignGateTests` via `swiftc` module + `xctest` (Swift 6 mode) | 9/9 pass |
| SwiftUI API probe (`Tab` label `Label`/image switch, `tabBarMinimizeBehavior`, `onGeometryChange`) `swiftc -typecheck`, iOS 26 simulator SDK | OK |
| Whole `ios/UITests` target `swiftc -typecheck` against an emitted `AtumChat` module (DEBUG) | OK |
| `python3 scripts/design_lint.py` | OK (pre-existing below-baseline notes only) |
| `python3 -m unittest tests.test_design_lint tests.test_ios_project_sources tests.test_copy_keys_in_pin tests.test_info_plist_localization tests.test_phosphor_symbols tests.test_scroll_edge_seam` | OK |
| App target compile, AppTests, UI tests | not run here (no `xcodebuild` on the Air); coordinator on the build host |

## Coordinator hand-off

- Register `ios/UITests/RootBarUITests.swift` in the project (`xcodegen`,
  coordinator-only). No new `ios/App` files.
- UI selectors: `AtumMobileUITests/RootBarUITests`; unit:
  `AtumChatTests.RedesignGateTests`.

## T1 assembly

Combined the labelled tabs with the reviewed header Preferences and Moon
delete/reopen test from 22259dd9 on the post-1.0.19 main line. Registered
RootBarUITests in the generated project, preserving the repository's existing
license references. The suite saves five screenshots for label, compact,
non-beta, large-type and RTL inspection. Missing voice events fail the test
without indexing an empty array. No Work screen or S1 prototype is included.

Project plist lint, Swift parse, design lint, eight project-source tests and
diff checks passed. Native execution and visual inspection remain pending.

## Native verification on iOS 27

10 of 11 selected tests passed on 54a18516, including all three Home tests.
The five screenshots show visible Vietnamese labels on the beta bar,
icon-only controls at 320 pt and without beta, mirrored RTL order and the
large text header with search below its controls. The remaining test failed
before re-tapping. It expected the first row to disappear from accessibility
after two swipes of a short list. Use the existing long roster, target the
exact assistant room and verify that it leaves hit testing and returns to
its original position on re-tap. No production change. Parse and diff
checks passed. Focused simulator recheck pending.
