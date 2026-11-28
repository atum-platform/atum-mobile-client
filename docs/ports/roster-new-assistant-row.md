# W4-AC3: New assistant is the roster Assistants' last row

Parity with desktop `atum-platform/atum-desktop#150` (roster-placement slice
only). Desktop source read on `origin/main` `1ceed177`, read-only:

- `apps/desktop/src/matrix/agent-roster.tsx` `NewAssistantButton`: "the last
  row of the roster's Assistants section (owner, 2026-11-27), quiet, in the
  rows' own language. A circle "+" sits where an avatar would."
- `apps/desktop/src/matrix/app.tsx`: passed as `agentActions` when
  `matrixCanCreateAssistant(snapshot)`, disabled while
  `snapshot.state !== 'ready'`.
- `apps/desktop/src/matrix/roster-conversations.tsx`: drawn after the agent
  rows as `{!searching && !filtered && agentActions}`; the Assistants heading
  only shows when there are agents, the row shows either way.
- `apps/desktop/src/matrix/start-chat.tsx`: Start chat's footer has Add friend
  only ("new assistants live at the foot of the roster's Assistants").

## What changed on the phone

- `ios/App/Home/HomeScreen.swift`
  - `HomeScreen.roster`: `newAssistantRow` follows the Assistants section and
    precedes Chats; it is omitted while the search field holds text.
  - `newAssistantRow` / `HomeNewAssistantRowLabel`: a dashed 52 pt circle
    with the kit plus where a face would be, then the pinned
    `src.matrix.roster-create-copy.copies.newAssistant` string ("New
    assistant") in muted ink, medium weight; the roster row's own insets
    (`rowInsets`, shared with `decoratedRow`), clear background, separator.
    Identifier `home.roster.newAssistant`.
  - Gate unchanged: the row exists only when `actions.newAssistant` is set,
    i.e. `LiveAppModel.canCreateAssistant` (signed-in Matrix readiness plus
    the lifecycle capability, which cloud-only primaries have) and its
    `pending` request recovery. Like desktop it is disabled until the roster
    is loaded (`.ready` or `.empty`).
  - It opens the existing `AssistantNewSheet` in its own sheet with a
    NavigationStack and a Close button (`home.newAssistant.cancel`); the
    created room opens as before. `dismissPresentationRequest` closes it too.
  - Empty roster (no rows yet): the same row sits under the empty-state copy,
    so a first assistant is never reachable only through a menu.
  - Start chat: the footer's New assistant button is gone; Add friend stays.
    `HomeActions.hasCreationActions` no longer counts `newAssistant`, so New
    assistant alone does not put + on Home.
- UI tests: `AtumUITestCase.rosterNewAssistant(_:)` finds the roster row.
  `AssistantsWave3UITests`, `HomeShellUITests` and `ListingHireUITests` open
  New assistant from the roster; the Start chat test now asserts it is
  absent there. New `HomeShellUITests.testNewAssistantIsTheAssistantsLastRowNotAStartChatButton`
  captures Home and Start chat (light/dark, default and AX L text), then
  checks the row is above Chats, reads "New assistant", is absent from Start
  chat, hides while searching, and opens and closes the create sheet.

## Out of scope

Paid custom creation and Top up Protons from this row: they need a platform
quote contract.

## Verification (2026-11-28)

- `python3 scripts/design_lint.py`: OK (exit 0). The roster row uses kit
  spacing tokens and shares `rowInsets` with `decoratedRow`.
- `python3 scripts/public_guard.py --base origin/main --head HEAD`: PASS,
  exit 0.
- **Xcode: not run yet (blocked).** The single locked run
  `/Volumes/AtumTestFlight/w4-ac3/locked-run.sh` waited 2 h on
  `/Volumes/AtumTestFlight/.heavy-build.lock` behind other sessions' queued
  jobs. The background limit then stopped it, so it never got the lock
  (`logs/run.log` is empty). No build, UI test or capture has run. To resume,
  run this command once:

  ```sh
  TMPDIR=/Volumes/AtumTestFlight/tmp lockf -k /Volumes/AtumTestFlight/.heavy-build.lock \
    /Volumes/AtumTestFlight/w4-ac3/locked-run.sh > /Volumes/AtumTestFlight/w4-ac3/logs/run.log 2>&1
  ```

  It builds **before** (detached `origin/main` `f923168` at
  `/Volumes/AtumTestFlight/w4-ac3/before-src`, with only the UI-test patch
  applied, so its placement asserts are expected to fail after capturing).
  It then builds **after** (this branch) with derived data in
  `/Volumes/AtumTestFlight/w4-ac3/dd/{before,after}`, runs the five focused
  UI tests and copies the `w4ac3-*` PNGs (Home, Home row, Start chat;
  light/dark × default/AX L; plus the opened sheet) into
  `/Volumes/AtumTestFlight/w4-ac3/shots/{before,after}`.

## Fix round 1 (2026-11-29): hosted run 46187541623

`HomeShellUITests.testRosterAccessibilityAudit` failed on shard 1 with
"Dynamic Type font sizes are partially unsupported". `main` passes the same
test. The finding's element is the new row, `Trợ lý mới` at
(16, 406, 358, 52), and it is reported as a StaticText. The roster rows
that pass are reported as Buttons.

Cause: `HomeNewAssistantRowLabel` replaced its own accessibility node with
`children: .ignore` and a `Text(verbatim:)` label that had no font. The
node then showed up as static text whose text did not scale. The label also
changed its `lineLimit` (1 → 3) and its face size (52 → 44 pt) at
accessibility sizes, so the node changed while the audit stepped through
text sizes.

Fix (`ios/App/Home/HomeScreen.swift`): the enclosing `Button` is now the only
element. Its name comes from the title `Text` itself, whose `.body.weight(.medium)`
font scales; the dashed circle stays hidden. Nothing in the label switches
on the text size any more. The face is 52 pt at every size, the same as
`HomeRowView`'s avatar, and the title wraps up to three lines. At the
default size the row looks as it did before. The audit and its handler are
unchanged, and no exception was added.

Verification:

- `python3 scripts/design_lint.py`: OK (exit 0).
- Debug simulator build, iPhone 17 arm64 (locked, derived data
  `/Volumes/AtumTestFlight/w4-ac3/dd/after`): BUILD SUCCEEDED. A first try
  with `generic/platform=iOS Simulator` also built x86_64 and failed to link
  `MatrixRustSDK` for that slice. No Swift errors; that is an environment
  issue, not this change.
- `python3 scripts/public_guard.py --base origin/main --head HEAD`: exit 0
  before push.
- Hosted `ui-tests.yml`, dispatched for `HomeShellUITests`,
  `AssistantsWave3UITests` and `ListingHireUITests`: run ID in the branch
  handoff. UI tests are not run locally.
