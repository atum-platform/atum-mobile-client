# r16 root headers: no screen titles, no bell, no filter row

Branch `feat/r16-root-headers`, cut from `origin/feat/r15-phone-parity`
(1d055e6b, the r15 release integration). This ports the still-applicable parts
of `origin/feat/polish-p6-root-headers` (278c607b, P6 r4) onto the r15 base.
P6's full notes are kept on that branch in `docs/ports/polish-p6-root-headers.md`.

## Owner asks

1. 29 Nov 2026: "no i don't want the screen titles on any screen on mobile;
   just takes up valuable space".
2. 29 Nov 2026 (desktop parity, atum-desktop 783600a7): the bell left the top
   bar and moved into the account face. 30 Nov: "Bell icon also still there".
3. 30 Nov 2026: "on next build don't do the all/ unread/ favorite tab line -
   takes up unnecessary space".

## Decisions

- **One modifier for screen names.** `phoneScreenName(_:)` (`ios/App/Shell/RootTabs.swift`)
  keeps the name as the screen's `navigationTitle` (VoiceOver, the Back
  history menu, the app switcher) but removes the drawn title
  (`toolbar(removing: .title)`) and never uses the large title. Back, Close,
  Done and each screen's own bar items stay. Chat headers (face and name) are
  conversation identity, not screen titles, and are unchanged.
- **Home keeps r15's own header row.** P6 moved Home onto a system navigation
  bar with `.searchable` in the drawer. r15 (W4-AJ2) built a one-row header
  (face, search, desktop's funnel, plus) with no title already, so that row is
  kept. Only the bell was taken out of it. P6's Home test rewrites for the
  drawer search were not ported, and neither were the
  `homeSearch`/`homeSearchClear`/`searchCancel` helpers.
- **Bell in the account face** (`ios/App/Home/HomeAccountFace.swift`, from P6).
  The face wears a red dot while something waits (`AttentionBellPolicy`: sign in
  again, fresh Protons). Tapping it opens the attention list with Settings as
  its last row. With nothing waiting, tapping goes straight to Settings. This is
  desktop's `rail-account.tsx` / `attention-indicator.tsx` order.
  `AttentionBell.swift` is deleted. The face stays at r15's 44 pt so Home looks
  the same as before, minus the bell.
- **Filter row (ask 3): already met on the r15 base, so nothing was removed.**
  Desktop puts All / Unread / Favourites in a funnel menu beside the roster
  search (`apps/desktop/src/matrix/roster-filter-button.tsx`). r15
  (`bd028b6b`, W4-AJ2) ported that as `HomeRosterFilterButton` and dropped the
  chip row. No chip row is left in the app (`HomeFilterChips` does not exist),
  and `HomeSearchM1CaptureUITests` asserts `home.filters` is absent. P6's
  `HomeFilterChips`/`HomeChipRow` were not ported.
- **Back-vs-X (from P6).** Pages pushed inside the chat panel (Members, app
  pages) show only the system Back. The X stays on the panel's root page, and
  Escape still closes the panel from pushed pages (`ChatPanelHost`).
- **Sheet backgrounds.** Where r15 set a ground background on Start chat's Add
  friend and New group sheets, r15's background is kept, so only the title
  changes.

## Per screen

| Screen | Change |
| --- | --- |
| Home (Chats) | Bell removed; the account face carries the badge and list. Start chat, Add friend, New group and the group draft have no drawn titles. |
| Settings sheet and sections, Ignored people, Legal, Phone approval | No drawn title; Done/Back unchanged. |
| Store / Discover, item sheet, Purchased, Proton top-up | No "Store" title; the connection glyph shows only while it says something, then the balance. |
| Team Space (workspace, spaces, threads, channel chrome, invites, conversation) | Titles removed; the company logo leading the bar switches company (`company.switcher`), and the view menu is on the bar. |
| Drive (root and folders) | No drawn title; the folder name is spoken only. |
| Coming soon tabs | No title, and the navigation bar is hidden. |
| Chat panel pages, Members, app pages, pins, shared collections, group threads | No drawn title; Back only on pushed pages. |
| Assistant home/new/routines/card, model picker, message menu, select text, chat info, agent desk, agent screen, forward picker, chat background picker | No drawn title. |
| Recovery sheets, listing hire | No drawn title. |

Desktop references (read-only, `~/projects/atum-desktop` main): 783600a7 (bell
into the account face), `roster-filter-button.tsx` (funnel filter). The Element
X iOS root header was checked for behaviour only; no code was copied.

## Tests touched

- `AgentDeskBellUITests`: the face's badge, label and list replace the bell; a quiet face opens Settings.
- `HomeShellUITests`: Team Space's company logo replaces `company.header`; Start chat asserts no title and taps a row clear of the bar. r15's one-row header assertions are kept.
- `ChatLookUITests`: the wallpaper picker asserts no "Hình nền" title.
- From P6: `AppSidePanelUITests`, `ChatPanelUITests`, `KitBoardCaptureUITests`, `TeamSpaceDailyUITests`, `TeamSpaceInviteUITests`, `TeamSpaceRevampUITests`, and the Team Space helpers in `TranscriptUITestSupport`.
- `scripts/design-lint-baseline.json`: lowered for the Company files P6 trimmed; HomeScreen stays at r15's counts.

## Verification

Local xcodebuild was not run because the Mac mini's swap is nearly full.

- `swiftc -parse` passed on every touched Swift file.
- `python3 scripts/design_lint.py` exited 0.
- `python3 scripts/public_guard.py --base origin/main --head HEAD` passed with exit 0 (48 new commits, no leaks).

Hosted CI should run: `HomeShellUITests`, `AgentDeskBellUITests`,
`HomeSearchM1CaptureUITests`, `ChatLookUITests`, `ChatPanelUITests`,
`AppSidePanelUITests`, `TeamSpaceRevampUITests`, `TeamSpaceDailyUITests`,
`TeamSpaceInviteUITests`, `KitBoardCaptureUITests`, `S6SystemUITests` (Store).

Known risk: the P6 Company and Team Space edits applied cleanly in a 3-way
apply, but they have not been compiled against r15 yet. The hosted build is the
first type check.

### 30 Nov 2026 · hosted failure follow-up on r16

The wallpaper picker now follows the Back rule for a pushed chat panel page.
Its panel root keeps the X, and the host keeps the Escape shortcut. The
wallpaper UI tests check Back at the picker and Close at the panel root.
The Drive test follows the existing Back then Done route through Settings.
The Screen toolbar keeps the desktop's short visual text and uses the
desktop's longer accessible label.

Hosted AppTests to run: `AgentScreenGlueTests`, `AccountSettingsStateTests`,
`HomeSearchControllerTests`. Hosted UI classes to run:
`AgentScreenUITests`, `AgentPlacePetUITests`, `ChatLookUITests`,
`HomeSearchM1CaptureUITests`, `DriveRevampUITests`, `ChatPanelUITests`,
`AppSidePanelUITests`.

### 30 Nov 2026 · distinguish the Company switcher from its logo

Run 46306473743 opened Companies from the logo and found the current
company check, Invitations and Create. The dismissal assertion matched the
logo that stayed on the underlying workspace because it shared the sheet's
identifier. `company.switcher.sheet` now identifies the sheet. The UI test
asserts that Close removes it and the logo is still available. The Kit
board capture also waits for the sheet's identifier. Swift parsing and
design lint passed locally. Rerun `TeamSpaceDailyUITests` and
`KitBoardCaptureUITests` on the assembled head.
