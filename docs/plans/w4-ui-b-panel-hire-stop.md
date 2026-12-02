# W4-UI-B: side panel and bell, researcher hire, persona About, Stop and run status

Lane `feat/w4-ui-b-panel-hire-stop`, cut on 1 Dec 2026 from r17 main `cf8f9489`.
It merges three branches:

- `origin/feat/r18-integration` (PR #130)
- `origin/feat/w4-d-repin-wave4-catchup`, which pins desktop export `1675822c`
  (manifest `193b3c38…`)
- `origin/feat/w4-turn-state` (W4-A)

The three-way merge applied cleanly and needed no conflict resolution.

The goal is phone parity with desktop *as rendered*. Desktop references are
`atum-desktop@1675822c`, and the producer record is
`docs/mobile-export-wave4-phone-catchup.md`. Copy comes only from the pin.
This lane writes no new words, does not render the retired moniker and shows
no paid/bonus split or rate.

Out of scope, owned by other lanes:

- Work/Connections, Google, Drive and plan cues (W4-UI-A)
- headers and search (SMALL1)
- message touch (TOUCH2)
- read receipts (READ1)

## Per-surface diff against desktop

### 1. Side panel and bell

| Item | Desktop (`1675822c`) | Phone before | Phone now |
| --- | --- | --- | --- |
| App page words | `app-bots/panel-copy.ts` `openIn`/`noScreens`/`failed` (`panel.tsx:53`) | Already moved by W4-D (`AppPanelPages.swift` reads `panel-copy`) | Unchanged; verified |
| Desk routines overflow | `agent-desk.tsx:861`: when the host's schedule read is `truncated`, a quiet status line under the routines says `moreRoutines(remaining)`. That is "+N more", or "More routines available" when no count is given. | Not drawn. The decoder was closed on four keys, so a host read that carried desktop's optional `remaining` or `globallyPaused` failed to decode, and the desk showed no routines at all. | The decoder accepts both optional fields with desktop's schema rules: `remaining` is a non-negative integer that may be absent but not null, and `globallyPaused` is a bool. `AgentDeskPolicy.moreRoutines` picks the counted key, or the `n=null` branch when no count is given. The line sits under the routines behind More (`desk.moreRoutines`), and the section also shows when a truncated read lists no rows, as on desktop. |
| Bell placement | No bell (owner 2026-11-24). What waits sits at the top of the account face's menu, and the face wears a red dot (`rail-account.tsx:185`). | Already in the account face (P6, owner decision 6) | Unchanged |
| Bell list | `attention-indicator.tsx:309`: the rows sit on a sunk, rounded ground. The list is named "Notifications" by `aria-label` only, with no visible heading. Each row's dot uses its item's tone, and every cause the phone knows is `warn`; only a damaged device is `danger`. | It showed a visible "Notifications" heading, and every row dot was red. | No visible heading: the list carries the name as its accessibility label (`home.account.attention.list`). The rows sit on `sunk` with the kit's small radius, and their dots are `warn`. The face badge stays red, as on desktop. |

Residual: the face badge keeps its 10 pt dot with a ground ring. Desktop draws
an 8 px dot with no ring, inside the frame padding around its 24 px face. On
the phone's 44 pt face the dot overlaps the avatar, so the ring keeps it legible.

### 2. Researcher hire

| Item | Desktop | Phone now |
| --- | --- | --- |
| Heading over the sheet's own fields | `agent-roster.tsx:646`: `copy.makeYourOwn` in `LISTING_SECTION`, the same caption-semibold-muted label as "Ready to hire". It shows only when listings show. | Reads `roster-create-copy.copies.makeYourOwn` ("Make your own" / "Tự tạo trợ lý"). It is drawn as a semibold system section header, matching the phone's "Ready to hire" header, which is now semibold too. It is still shown only with a shelf (REL-B1 hides the shelf without beta). |
| Primary button | `shell.agentCreate` "Create assistant" / "Tạo trợ lý" | Unchanged: `createAssistant` has the same words. |
| Hire flow (`ListingHireView`) | Face, title, one line, price/hiring/hired/short/failed, Back plus one action | Already ported (E1). Unchanged. |

### 3. Persona About (desktop agent card revamp 2026-11-28)

| Item | Desktop (`assistant-card/about-section.tsx`) | Phone before | Phone now |
| --- | --- | --- | --- |
| Section | "About" title with an "Edit" text action | Inline fields with no section head | "About" header with Edit (`assistant.card.about.edit`), disabled when the card can't edit |
| Body | Up to three lines from `matrixAssistantAboutSummary`, or the quiet "Not set yet.", then a Personality row with its value and a chevron | Raw purpose (or instructions) text field, and a Personality row that expanded an inline field | The summary (port: `AssistantAboutSummary`, with desktop's tests ported) clamped to three lines (six at accessibility sizes), or "Not set yet." in `soft`. The Personality row opens the editor on the personality. |
| Editor | Dialog titled `editorTitle(name)` ("About Lan"). The main field is labelled `editorWhat(name)`, or Instructions for a hand-written persona, with `longPersona` under it. The Personality field follows, then the footnote and Done at the foot. Leaving a field saves; closing keeps what was typed. | — | A large sheet with the same title, labels, hint position and footnote, and Done in the bar (`assistant.card.about.done`). The editor has its own focus and reports it to the card, so a remote update never overwrites a field being typed in. Leaving a field saves through the card's existing queue. Closing saves any field still holding an unsent edit, but not one whose save already failed: that field waits for the band's Retry. The keyboard keeps Undo/Done. |

Residuals:

- Desktop shows a field's saved or failed note under that field inside the
  editor. The phone keeps its card-level band and "Saved" header, which show
  once the editor closes.
- Desktop's personality is a single-line field (Return saves). The phone keeps
  its multi-line personality field.
- The persona read-only message still has no desktop words (see copy gaps).

### 4. Stop wording and run status codes

| Item | Desktop | Phone now |
| --- | --- | --- |
| Disabled Stop with no exact target | `app.tsx:4174`: the Stop shows, disabled, when `matrixStopRoute` is `unavailable`, with the tooltip "Stop target unavailable" (`cloud.stopTargetUnavailable`) | `AssistantTurnStop.targetUnavailable` (a scheduled run that names no exact job and execution) adds the exported line to the disabled Stop as `.help` (pointer tooltip) and as its VoiceOver hint |
| Scheduled "Stopped." | `NoticeBand` above the composer after a confirmed exact scheduled Stop (`app.tsx:4031`) | Already drawn there (E5 and W4-A). Unchanged. |
| Status notices by code | `app.tsx:1574-1579`: only `failed` is re-localized. Every other code renders the publisher's body, because it carries details the bare code does not. | `ChatTurnStatus.noticeLine`: `failed` reads Atum's words as before, and every other code keeps the body, so live behaviour is unchanged. The exported sentences are wired as desktop's `matrixAgentStatusText` without details: `turnLimit`, `reminderMissed`, `stuck`, `accessFinal` plus `accessRemedy`, `dailyCap`, `dailyCapWarning`, `attachmentUnreadable` and so on. They are used only when a coded notice arrives with no words at all. |
| `checkingLine` | Plain chat text the Mac publishes as a notice body (`invocation.ts:1471`) | Arrives as a body and renders as the body. The phone publishes no turns, so nothing else reads it. |
| Progress "Done." | `matrixProgressCopy.done` is defined but read nowhere at `1675822c`. Settled lines are hidden. | Not drawn, as on desktop. The phone's projection already drops settled lines. The key stays pinned. |

Residual: desktop also shows the disabled Stop with the tooltip in one more
case. A cloud Hermes agent can be working with no own unanswered event ID and
no scheduled run. The phone hides Stop there. Changing that visibility belongs
to the turn-state owner (W4-A), so it is listed rather than changed here.

## Copy gaps (desktop lacks the words)

- **Hire "set up, chat still getting ready".** Desktop's sheet shows Done at
  once. The phone keeps `launch-copy.copies.gettingReady` for its `settingUp`
  phase (`ListingHireCopy.settingUp`). No words were invented.
- **Persona "can't be edited here"** for an ambiguous persona. The card simply
  disables Edit and the Personality row.
- **Stop tooltip in ja/zh/zh-Hant.** The pin repeats the English, because
  desktop's inline text is en/vi only.
- **A lone Recents row and the Drive folder-only line** belong to other lanes
  and are unchanged.

## Verification (1 Dec 2026)

Local build gate: swap had 0.83 GB free, below the 1.5 GB floor. **No app build
and no SwiftPM test run.** Instead:

- `swiftc -frontend -parse` passed on all 23 changed or new Swift files.
- Under the heavy-build lock, taken without queueing:
  - `swiftc -emit-module` of `AtumChat` and of `AtumNativeAPI` had no errors.
  - `swiftc -typecheck` of the `AtumChatTests` sources against that module,
    including the new and changed tests, had no errors in this lane's files. The
    only failures were in two pre-existing fixture-backed files that need
    SwiftPM resources (`TimelineParityTests`, `WorkingLineParityTests`).
- `python3 scripts/design_lint.py` passed, and `git diff --check` was clean.
- 40 Python tests passed: `test_copy_keys_in_pin`, `test_design_lint`,
  `test_import_design_exports`, `test_native_catalog`,
  `test_ios_project_sources` and `test_info_plist_localization`.
- `scripts/import-design-exports --verify` matched `1675822c` / `193b3c38…`.
- Run `python3 scripts/public_guard.py --base origin/main --head HEAD`
  standalone; its result is in the lane report.

New and changed tests:

- `HostAgentDeskTests.testATruncatedScheduleCarriesWhatTheHostLeftOut`
- `AgentDeskPolicyTests.testMoreRoutinesFollowsTheHostsTruncationAndCount`
- `AssistantTurnStopTests` (target unavailable)
- `AssistantAboutSummaryTests` (desktop's cases)
- `TurnStatusNoticeLineTests`
- `PanelHireStopCopyTests`: five-locale resolution and desktop's branches
- `ListingHireStateTests`: `makeYourOwn` is pinned
- UI: `AgentDeskBellUITests` (no visible heading, list label),
  `ChatInfoUITests` (About, editor, save, conflict, AX5 hint) and
  `ListingHireUITests` ("Make your own")

### Hosted dispatch (coordinator)

After pushing this commit to `wip/w4-ui-b-panel-hire-stop`:

```sh
gh workflow run lane-check.yml --repo atum-platform/atum-mobile-client --ref main \
  -f ref=wip/w4-ui-b-panel-hire-stop \
  -f app_tests="ListingHireStateTests AgentDeskBellTests AppSidePanelStateTests" \
  -f swift_filter="HostAgentDeskTests|AgentDeskPolicyTests|AssistantTurnStopTests|AssistantAboutSummaryTests|TurnStatusNoticeLineTests|PanelHireStopCopyTests|ChatCopyContractTests|AtumTurnMarkersTests|AtumCopyTests"

gh workflow run ui-tests.yml --repo atum-platform/atum-mobile-client \
  --ref wip/w4-ui-b-panel-hire-stop \
  -f only="AgentDeskBellUITests ChatInfoUITests ListingHireUITests"
```

The lane-check is the first compile of the app target with these changes. The
UI run is the visual evidence: it captures the bell list, the hire sheet and
the AX5 About editor screenshots.

## Follow-ups

- Desktop could write five-locale copy for the Stop tooltip and the persona
  read-only line, and a hire "setting up" line if desktop ever shows one.
- W4-A (turn-state owner): show the disabled Stop for a working cloud Hermes
  turn that has no own event ID, as desktop's `matrixShowCloudStop` does.
- Per-field save notes inside the About editor, if the owner wants desktop's
  in-editor placement rather than the card band.
