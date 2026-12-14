# 2026-12-14 · Company Work M1b UI (Team Space › Work on iPhone)

REQ-SPACE-WORK-SPLIT-01 Phase 2, Mobile `M1b`, stacked on the M1a core (`91f6223a`). New files only:
no Shell, `AppRoot`, `LiveAppModel`, Company space/workspace view or `project.pbxproj` edits. Wiring and
project registration are `M1c` (after RD-7 lands on `main`).

## What landed

- `ios/Sources/AtumChat/CompanyWorkPendingCopy.swift`: the Mobile subset of the 14 Dec 2026 Neon copy lock
  (`copy-space-work-split-phase2-v1-20261214.md`, `src.matrix.company-work-copy.copies.*`). 148 keys × 5
  locales (en, vi, ja, zh, zh-Hant) = 740 strings, 12 parameterized. Generated mechanically from the lock's
  tables (no hand edits), asserted NFC, positional `%N$@` / `%N$lld` only, zero raw braces, and pinned by an
  FNV-1a 64 `lockDigest`. Single-pass positional formatter. Left out on purpose (plan §13): host-Mac
  custody/host-mode words and dialogs, Mac setup, owner/admin spend, Work switch, member authority, Stop run
  and the diff body (`diffSummaryFiles*` counts and `diffDesktopOnlyNotice` are kept).
- `ios/Tests/AtumChat/CompanyWorkPendingCopyTests.swift`: key count, 5 locales, NFC, manifest-exact
  placeholders, lock digest, spot checks, five distinct access answers, Former ≠ Unknown member, no
  out-of-scope keys, single-pass formatting.
- `ios/App/CompanyWork/CompanyWorkCopyResolver.swift`: pinned export first (only when it carries the key
  with the lock's arity, so `LiveDesign.text` can never trap), else the pending table. Same seam as
  `ios/App/Shell/RedesignCopy.swift:12`. Actor names (§6.6), access, statuses, durations and relative times.
- `ios/App/CompanyWork/CompanyWorkRootView.swift`: entry (hidden renders nothing, loading, Work off, no host,
  host listed, denied, error / update required), host card (all 9 states + §4.1 disclosure), project (on
  project, none for you with the admin note, error), thread list (loading, empty, live with a 90 s freshness
  ring, refreshing, unavailable, offline, denied, expired), pull to refresh, background wipe on
  `scenePhase == .background` and reload on return.
- `ios/App/CompanyWork/CompanyWorkThreadDetailView.swift`: detail states (loading, live, refreshing,
  replaced, partial, withdrawn, offline, unavailable, expired), attribution (You, Sent by name, Former
  member, Unknown member + roster-unavailable hint), queued replies with position and withdrawn-before-start,
  request cards for every §14 request state, and a Liquid Glass composer (`LiveGlass`) for every §14 reply
  state, read-only line instead of a field for `read` authority. No diff text, no Stop, no management, no
  Allow once or Answer controls.

## Adopt and reuse

- Store and models: `CompanyWorkStore` (`ios/Sources/AtumNativeAPI/CompanyWorkStore.swift:50`),
  `requestState(for:)` (`:549`), `CompanyWorkRosterLookup` (`:22`), §14 enums (`CompanyWorkModels.swift:961`).
- Copy seam: `RedesignPendingCopy` / `RedesignCopy` (export first, pending fallback), `AtumCopy.text`
  positional formatting (`ios/Sources/AtumDesign/AtumCopy.swift:69`), `LiveDesign.text(_:words:)`
  (`ios/App/LiveDesign.swift:47`).
- Design system: `AtumKit` tokens (space, radius, type, colour roles), `AtumNotice`, `AtumAskCard.textInset`
  (`ios/App/DesignSystem/AtumKitAppSupport.swift:123,190`), `AtumKitButtonStyle` (`.atumSecondary`,
  `.atumDanger`, primary), `atumKitElevation`, `LiveGlass` (`ios/App/LiveDesign.swift:115`), Phosphor
  glyphs via `AtumGlyph`. System `List(.insetGrouped)`, `refreshable`, `confirmationDialog`,
  `ViewThatFits` and `TimelineView` for the rest. Zero Personal Work imports.

## Decisions

- Thread groups: the lock has no group labels. The segmented picker reuses words the pin already carries in
  all five locales (`shared.matrix-settings-revamp-copy.copies.assistantNeedsYou`,
  `threadStatusRunning`, `src.matrix.thread-copy.copy.recent`) and hides if the pin lacks them. The first
  page opens on the first group with threads. Copy follow-up for Neon: dedicated `threadGroup*` keys.
- An empty group in a non-empty project shows "0 threads", never "No threads yet".
- Deny confirmation is bound to request, thread, store generation and the rendered `view`; any change
  (or a generation bump, which also closes the dialog) drops it and shows "Couldn’t complete that action
  right now. Refresh and try again."
- A `host_suspended` refusal maps to `.workOff` in the store; the root shows the Work-off notice only when
  Work really is off, else only the host card ("Paused · Needs owner or admin").
- Reply outcome unknown (pruned): no invented status; the thread reloads and shows the reply if it landed.

## Verification

- `swift test --package-path ios --filter 'CompanyWork'` (with the `ios/.build` cleanup trap): 59 M1a
  tests + 7 `CompanyWorkPendingCopyTests`, 0 failures; `ios/.build` removed afterwards.
- `swiftc -typecheck -swift-version 6`, `arm64-apple-ios26.0-simulator` (iPhoneSimulator 27.2 SDK): AtumChat,
  AtumNativeAPI and AtumDesign modules emitted from source; the three `ios/App/CompanyWork` files with the
  real `LiveDesign.swift` and DesignSystem files (`AtumKit`, `AtumKitAppSupport`, `AtumVisualSystem`,
  `AtumSharedControls`, `AtumAppearance`, `PhosphorSymbols`, `Motion`) and one stub (`PeopleNameWords`):
  0 errors, 0 warnings in these files. An injected type error was caught.
- `python3 scripts/design_lint.py`: OK, no new raw values. `tests/test_copy_keys_in_pin.py`,
  `test_scroll_edge_seam.py`, `test_design_lint.py`, `test_phosphor_symbols.py`,
  `test_app_review_hygiene.py`: OK.
- Expected until M1c: `tests/test_ios_project_sources.py` fails only on the three new
  `ios/App/CompanyWork/*.swift` files missing from `project.pbxproj` (registration is out of scope here).
- Not run: `xcodebuild`, simulator or device, UI tests (MacBook Air rule).

## For M1c

- Register `ios/App/CompanyWork/*.swift` (regenerate the project) and mount `CompanyWorkRootView(design:,
  store:, companyID:, roster:)` inside the Team Space navigation stack. Entry visibility follows
  `store.entryState != .hidden`; the roster is `.loaded(snapshot.members)` or `.unavailable`.
- Device pass: AX5 and VoiceOver on the list, request cards and composer; Light/Dark; reduce transparency
  (the composer falls back to the opaque glass colour).

## Single-pass review of `03733db5`

- The hidden root now renders `EmptyView` without a navigation title. The detail title comes only from
  the current company's loaded detail. A pushed detail also observes backgrounding, clears the store
  and returns to the root on a scope wipe. This prevents a retained row title or an old thread reload
  after losing access. A summary transport outage uses the locked offline copy.
- The UI captures the generation and view at render time. `CompanyWorkStore.denyRequest` now requires
  both values and checks the pending request and thread before issuing the ticket and again before
  submission. A gated test replaces the view during issuance and checks that there is no submission.
- Composer bindings and send callbacks are scoped to their generation and thread. Both the summary
  and active assertion must permit writes. A late send cannot reload a different visible thread or
  display its result there. Recoverable failures keep the draft until a wipe.
- Reused throwing `AtumCopy.text` with typed arguments so a missing localization or mismatched export
  falls back to the lock. Compared all 148 × 5 values directly to the locked Markdown, including NFC
  and positional placeholders. No copy changes.
- Local checks include 67 passing cases under the CompanyWork filter, nine copy-pin tests, focused
  Swift 6 simulator checks for the app files and store, design lint and public guard. Package dependencies
  use the package language mode. Forcing the entire native API into Swift 6 separately hits the existing
  concurrency diagnostic at `MASHTTP.swift:79`. Focused checks use the real PeopleNameWords declaration
  and a temporary Bundle.module accessor for resource lookup. Project registration and device checks
  remain with M1c.
