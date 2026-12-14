# 2026-12-14 — Space switcher as an entity picker (REQ-SPACE-SWITCHER-ENTITY-UX-01)

Branch `feat/ios-space-switcher-entity-ux` off `main@5222526a`. Built by Claude Opus 5.5
(UI/UX authority). Committed locally only: no push, PR or CI.

## Owner direction (Minh, v1.0.20 screenshot, 14 Dec 2026 09:38 ICT)

The switcher showed the account card, a Settings row, then a second "Personal" row with
the same face, then Team Spaces with a long footnote and a heavy "Create company" card.
Asked for: one row per entity; a chevron on each row that opens that entity's settings;
team rows with their own settings chevron; a secondary "Create new team" at the end of
the team list; the active row shown by a highlight instead of a checkmark.

## What changed

- `ios/App/Shell/SpaceSwitcherSheet.swift`: one row anatomy for Personal and every
  confirmed company (`entityRow`). Each row has two sibling buttons, never nested:
  - The row button (face, name, metadata, unread mark) switches space and closes the
    sheet. Identifiers stay `space.switcher.personal` and `space.switcher.company.<id>`.
  - A trailing chevron in a quiet 30 pt disc inside a 44×44 pt hit target opens that
    entity's settings: `space.switcher.settings` for Personal (the account's Settings,
    labelled "Account settings"), `space.switcher.companySettings.<id>` for a company
    ("{company} settings"). It uses `.borderless`, so the two buttons in a List row stay
    separate. A company whose member can open no company-sheet tab on the phone gets an
    empty 44 pt slot instead of a dead chevron, so rows stay aligned.
  - Personal row: account face, account name, "@handle · Personal" (or "Personal").
    The separate account card, Settings row and second Personal row are gone.
  - Active entity: the `fill-selected` kit fill over the cell surface, a 2 pt ink ring
    around its face (2.5 pt with Increase Contrast), a semibold title, and the
    `isSelected` trait. The cue is not colour alone, because the ring is a shape. The old
    checkmark is gone.
  - Team Spaces ends with "Create new team" (`space.switcher.create`): a muted plus in
    a quiet disc in the faces' column, muted text, and a push to `CompanyCreateForm`.
    When there are no companies but the person can create one, the section shows just
    this row.
  - The two-sentence confirmed-companies footnote is no longer drawn. Its key stays in
    `RedesignPendingCopy`.
  - Invitations are unchanged and follow Team Spaces.
- `ios/Sources/AtumChat/SpaceShellState.swift`: `SpaceSwitcherHandoff.teamSpaceSettings(companyID:)`,
  plus `companyID` and the pure `armsTeamSpaceSettings(scopeCompanyID:viewingCompanyChats:confirmedCompanyIDs:)`
  gate. Generation fencing is the existing `SpaceSwitcherSheetState` mechanism and is
  unchanged.
- `ios/App/Chat/Stores/Router.swift`: `openTeamSpaceSettingsFromSwitcher(_:companyID:observedGeneration:confirmedCompanyIDs:)`
  reuses Settings › Team Space's `TeamSpaceSettingsIntent` pipeline:
  1. The company must be confirmed, otherwise nothing happens (fail closed).
  2. `showTeamSpaceRoot` moves the scope to the company at its root.
  3. The intent is stored in `pendingTeamSpaceSettings`, fenced by account and
     navigation generation.
  4. The hand-off is queued on the switcher.

  `spaceSwitcherDismissed` then arms `teamSpaceSettingsRequest`, but only if the
  intent's company, account generation and navigation generation still match and that
  company's chats are on screen. Team Space's existing `applySettingsRequest` opens the
  company sheet. The two sheets never overlap.
- `ios/App/AppRoot.swift` (`SpaceSwitcherHost`): each company's `settingsTab` is the first
  tab from `AccountTeamSpaceSummary.make(…, menu: menuAllowed(companyID:))`, the same rule
  Settings › Team Space uses. Wires `openCompanySettings` and saves the chosen space as a
  row tap does.
- `ios/Sources/AtumChat/RedesignPendingCopy.swift`: three Neon-locked keys in all five
  locales, copied verbatim from the brief: `spaceCreateNewTeam`, `spaceRowOpenSettingsLabel`
  and `spaceCompanyOpenSettingsLabel` (`{company}`). The lock digest was recomputed, and
  the same script reproduces the old digest `0x53f58795d5b87773` before the change.

## Adopt and reuse

- Settings hand-off after dismissal: `SpaceSwitcherSheetState.queue/didDismiss` (existing).
- Company settings opening: `Router.TeamSpaceSettingsIntent`, `pendingTeamSpaceSettings`,
  `teamSpaceSettingsRequest`, `showTeamSpaceRoot` and Team Space's `applySettingsRequest`
  (existing). No new sheet or presentation path.
- Which tab to open: `AccountTeamSpaceSummary.make` and `CompanySettingsSections.available`
  (existing). `CompanySettingsSections.initial(fromSettings: true)` returns `.workspace`.
  The phone doesn't draw that tab, and `applySettingsRequest` would drop it, so it was not
  used.
- Faces, marks and tokens: `AtumAvatar`, `CompanyLogo`, `HomeBadgeView`,
  `kit.space`, `kitColor(.fillSelected/.fillQuiet/.fillHover)` and `atum.symbol(.chevronRight/.plus)`.
- New custom code: one hand-off case, one pure gate, one router method and the row view.

## Verification (MacBook Air, no Xcode build)

- `swift test --package-path ios --filter 'SpaceShellStateTests|RedesignPendingCopyTests'`:
  21 tests, 0 failures. That is 15 SpaceShellState tests, 4 of them new (company hand-off
  after dismissal, latest wins, generation and reset fencing, the company gate), and 6
  RedesignPendingCopy tests (43 keys, 215 values, NFC, new digest, new locked values).
  `ios/.build` was removed by the trap.
- `swiftc -frontend -typecheck -swift-version 6`, `arm64-apple-ios26.0-simulator`
  (iPhoneSimulator 27.2 SDK), against AtumChat, AtumDesign, AtumDrive and AtumTelemetry
  (Swift 6) and AtumNativeAPI (Swift 5), emitted from source, with a `Bundle.module` shim:
  - `SpaceSwitcherSheet.swift` and `Router.swift` as primary files, with every App file
    that does not import the SDK as secondaries, plus stubs for `CompanyHomeRow` and
    `PersonalChatRestoreEntry`: 0 errors.
  - `SpaceSwitcherHost`, extracted verbatim from `AppRoot.swift` with stubs for the
    model and shell surface it reads: 0 errors.
  - An injected argument swap was caught, so the check is real.
- `python3 scripts/design_lint.py`: OK. The only notes are existing below-baseline
  counts in other files.
- `python3 -m unittest tests/test_ios_project_sources.py tests/test_info_plist_localization.py`:
  OK. `tests/test_copy_keys_in_pin.py`, `tests/test_app_review_hygiene.py` and
  `tests/test_scroll_edge_seam.py`: OK.
- `python3 scripts/public_guard.py --base origin/main --head HEAD`, after the commit.
- `project.pbxproj` untouched. No new Swift files.
- Not run: `xcodebuild`, App, UI and test targets, simulator, device.

## Single-pass review of 3e091095

The chevron captured membership at render time. During dismissal the directory can
lose confirmation while the router still shows that company's scope. In particular,
the membership observer only reconciles ready or hidden directories. A request armed
in that gap could wait for a workspace and open later. The account sheet's dismissal
could also consume the switcher's pending intent, and a late tap on a closed switcher
could bypass dismissal entirely.

The host now reads current membership both at tap and at dismissal. The router
accepts a tap only from the presented generation, queues it using the existing
sheet state, and tags the existing settings intent with that generation. Only a
matching dismissal with confirmed membership may release it. A cancellation or
reopening drops it. The account sheet only consumes its own intents.

The SwiftPM gate test covers lost membership before scope reconciliation.
`SettingsRouteTests` covers stale taps, wrong-sheet callbacks, re-presentation,
lost membership, account reset and newer navigation. Focused Swift 6 simulator
typechecking passed for the router, sheet, extracted host, dismissal binding and
new test methods with stand-ins for SDK-dependent models. Design lint and the
16 project and localization checks passed. Run the app tests on the build host.

## For the device pass

- The two buttons in one List row: a chevron tap must open settings and never switch.
- The `cell` palette surface under rows against the sheet's grouped background, in light,
  dark and Increase Contrast.
- Chevron → company settings: the switcher closes, the scope moves to that company, and
  the company sheet opens on People or AI once.
