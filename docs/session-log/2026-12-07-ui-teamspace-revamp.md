# UI-TEAMSPACE-REVAMP: Team Space header, page tabs, Activity row, Board toolbar (iOS), 2026-12-07

Request: `REQ-MOBILE-TEAMSPACE-REVAMP-01`. Owner, verbatim: "Team space on
mobile still has the bell icon, and also the board/chat/marketplace switch
button looks odd - that icon is more for settings and preferences? I think
team space deserves a revamp here actually; see how desktop does it, and also
how Mattermost mobile itself does it, do it just like that".

Branch `feat/v104-ui-teamspace-revamp` from `2ec2e082` (v1.0.3 train). Built by
Claude Opus 5.5 (UI/UX builder). Commits are local only: nothing pushed, no PR,
no CI, no `xcodebuild`.

## Adopt and reuse inventory

- Atum Desktop `apps/desktop/src/matrix/company-space-tabs.tsx`: the company's
  pages are one declared tab list (`companySpaceTabIds`: Chat, Board, then
  Marketplace only while the company can hire) drawn as an `ak-seg` segmented
  control with `role="tab"` buttons, never a menu. Copied as the phone's tab strip.
- Desktop `company-board.tsx` (~1579): Board and List are two views of one board
  with a separate Mine owner filter, drawn in the board's own header. Copied as
  the Board page toolbar.
- Desktop `team-space/activity-button.tsx`: Activity is always there while a
  company is open, with the mention count or dot. Kept "always there", moved
  from the header into the list.
- Mattermost Mobile channel list: team switcher with a chevron, search, then
  quick-access rows (Threads) above the channel categories, no notification bell
  in the header. Copied as the header row and the quick-access rows.
- Native and existing pieces reused, with no new copy keys: `PhoneRootHeader`
  (HDR1), `LiveGlass`, `TeamSpaceUtilityRow`, `CompanySpaceTabs.ids/effective`,
  `CompanyBoardPreference`, `TeamSpaceSidebarEntries`, SwiftUI `Toggle` with
  `.toggleStyle(.button)` for Mine, and the existing 5-locale strings
  (`team.page`, `team.pagesLabel`, `team.boardView`, `team.boardViews`,
  `team.mine`, `team.activityTitle`).

## What changed

Before: one root row held the logo, the search field and four 44 pt glass
circles: a sliders glyph (a menu with Chat · Board · Marketplace plus Board ·
List and Mine), a bell (Activity) and "…".

After:

1. Root row (HDR1): company logo with a chevron (the switcher menu, as before),
   "Search {company}", "…". The bell and the sliders glyph are gone.
2. Under the row: a Liquid Glass segmented tab strip `Chat | Board
   (| Marketplace)` (`TeamSpaceSegmentedTabs` in `CompanySpaceViews.swift`).
   Each tab is a 44 pt button with the selected trait; text grows to AX2, and
   the Large Content Viewer shows it past that. It keeps the old identifiers:
   `company.pages` for the strip and `company.page.<tab>` for each tab.
3. Chat page: quick-access rows above Channels, Activity first (always there
   while a company is open, with its mark; keeps `company.activity.open` and
   `company.activity.badge`), then Threads and Saved once there is something to
   open. The rule lives in `TeamSpaceQuickAccess` (AtumNativeAPI) with unit tests.
4. Board page: an inline toolbar (`company.board.toolbar`) with `Board | List`
   (`company.board.view.<view>`) and a Mine toggle (`company.board.mine`) over
   the board's unavailable state, as desktop draws its board header.

## Decisions

- The company name is not drawn as a title. The owner ruled on 29 Nov 2026 "no
  screen titles on any screen on mobile", and HDR1 keeps search and buttons on
  one row. The name is spoken by the switcher and shown in the field's prompt
  ("Search Anka", the Slack and Mattermost pattern). The chevron marks the logo
  as a switcher.
- Activity leads the quick-access rows instead of following Threads, so the
  first row never moves when Threads arrives after its read. The Activity glyph
  is the Kit's History. The Kit has no pulse or `@` glyph, adding one needs
  `DesignSystem/` (outside this lane), and the owner asked to drop the bell.
- Activity is now reached from the Chat page (as in Mattermost), not from the
  Board page.
- A custom 44 pt strip on `LiveGlass` instead of `Picker(.segmented)`: the system
  segmented control does not promise 44 pt targets at AX sizes, and the UI tests
  need per-tab identifiers.
- The search field stays hidden on the Board page, as before (it filters the
  channel list).

## Verification

| Check | Result |
| --- | --- |
| `xcrun swiftc -parse` and `-swift-version 6 -parse` on every modified Swift file | OK |
| `swift test --package-path ios --filter TeamSpace` | OK (TeamSpaceRevampPolicyTests 19/19, incl. 2 new) |
| `python3 scripts/design_lint.py` | OK (one note: CompanyWorkspaceViews padding 36 < baseline 40; baseline file outside this lane, not updated) |
| `python3 -m unittest tests.test_scroll_edge_seam tests.test_design_lint tests.test_ios_project_sources` | OK (22 tests) |
| `git diff --check origin/main..HEAD` | OK |
| `sh scripts/pre-push-public origin/main HEAD` | PASS (no leaks; ancestry, identifiers, metadata OK) |
| `xcodebuild` / Simulator UI tests (`TeamSpaceDailyUITests`, `TeamSpaceRevampUITests`, `TeamSpaceInviteUITests`) | Not run locally (not allowed on this Mac); hosted CI verifies |

## Known risks / follow-ups

- The app target was not compiled locally. Hosted CI is the first full compile
  and UI test run for the new views.
- `TranscriptUITestSupport.companyViewMenu*` helpers (not owned by this lane)
  are now unused by Team Space tests; remove them in a later cleanup.
- The contrast audit's top-edge rule measures from `phone.rootHeader`. List
  content scrolled under the new tab strip would only be counted as under the
  edge in a scrolled audit. No current audit scrolls the Team Space root.
- Optional: lock the design-lint progress with `python3 scripts/design_lint.py --update`.
