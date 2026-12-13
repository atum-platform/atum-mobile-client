# RD-1: screen Preferences beside + in the phone header

- **Owner approval (2026-12-12, verbatim):** approved the phone redesign mockup
  (`Atum mobile design review/index.html`) with one amendment: "in place of the
  filter button, we should put a 'preference' button with the usual preference
  icon (not the settings gear) for screen-specific preferences (chat, work etc.)
  - same icon swap for Desktop. The rest of the mockup looks good. Let's go"
- **Owner placement correction (2026-12-12, binding, relayed by the
  coordinator):** wherever the two header controls appear together, the sliders
  sit immediately LEFT of +, and + is the rightmost button. On mobile the header
  order is avatar → Search → sliders → +. Keep the account gear and the real
  filters inside Search as they are. A UI test checks the order by element
  frames. The build already used this order; the frame-order assertions were
  added after the correction.
- **Branch:** `feat/ios-header-preferences`, from `main` (`e76b9c7a`).
- **Built by:** Claude Opus 5.5 (UI/UX implementation sub-agent). Committed
  locally only: no push, no PR, no CI. Isolated from release PR #185 and from
  the capture, held-recording and auth code.

## What the mockup and main showed

- Mockup `header()` (index.html, the HDR1 header): avatar · Search capsule · a
  trailing glass "+" on Chats and Work. There is no filter button: "Unread and
  Favourites live inside full-screen Search."
- On main, the phone header had no filter button either. SRCH1 (owner, 1 Dec
  2026) removed the roster funnel. Unread and Favourites became quick chips in
  Search (`HomeChatsSearchPolicy.quickFilters`,
  `ios/App/Home/HomeChatsSearch.swift:139`; `HomeChatsSearchQuickFilters`,
  `:237`). The only funnel glyph left is in the model picker
  (`ios/App/Chat/Views/PhoneModelPickerList.swift:1101`), which is the picker's
  own provider filter and not a screen header, so it was left alone.
- So the "filter button's place" on the phone is the slot beside "+", where it
  used to sit. Preferences goes there.
- There is no Work tab on main (tabs: Chats, Drive, Discover/Store, Team
  Space; `ios/App/Shell/RootTabs.swift:74-83`), so Work gets no button in this
  slice.

## Preference inventory (adopt before building)

The phone already has one model for "a screen's own settings": the screen
entrances of the single Settings index (desktop `SETTINGS_ENTRANCES`).

| Reused piece | Where |
|---|---|
| `AccountSettingsRoute.Entrance` (`.chat`, `.teamSpace`, `.drive`, `.discover`) → `.section(...)` | `ios/App/Account/AccountSettingsState.swift:107-119` |
| `Router.presentSettings(entrance:)` (Settings on that section, Back to the index) | `ios/App/Chat/Stores/Router.swift:200` |
| Settings › Chat page: muted chats, link to notification preferences, assistants | `ios/App/Account/AccountSettingsDetail.swift:683-724` (`chatContent`) |
| Settings › Drive page: View and Group by (same keys as the toolbar) | `ios/App/Account/AccountSettingsDetail.swift:846-878` (`driveContent`) |
| Drive's existing "…" › Settings entrance | `ios/App/Drive/DriveScreen.swift:417` |
| Header glyph (44 pt, text-style sized, capped at AX2) | `PhoneRootHeaderGlyph`, `ios/App/Shell/RootTabs.swift:926` |
| Glass circle used by the plus | `LiveGlass(design:radius: 22)`, as in `HomeScreen.createButton` |
| `SlidersHorizontal` glyph (Phosphor `ph.sliders-horizontal`) | `ios/App/DesignSystem/AtumVisualSystem.swift:88`, `PhosphorSymbols.swift:95` |
| Section title words (VoiceOver value) | `AccountSettingsCopy.sectionTitle`, `AccountSettingsDetail.swift:1508` |

No new storage, model, sheet or action was added.

| Screen | Header button? | Opens |
|---|---|---|
| Chats (Home) | **Yes**: `home.preferences`, sliders, between Search and + | Settings › Chat (`router.presentSettings(entrance: .chat)`) |
| Work | Not on main | — |
| Drive | No new button: its header is Search + "…" (mockup "current" keeps the "…"). Its existing "…" › Settings item now wears the sliders instead of the gear. | Settings › Drive (unchanged route) |
| Discover / Team Space | No: no header entrance exists today. Not in this slice. | — |

## What changed

- `ios/App/Home/HomeScreen.swift`: a new `preferencesButton` in the header row,
  between `searchTrigger` and `createButton`. At AX sizes it sits in the
  controls row above the search: face, spacer, sliders, +. It is always shown;
  the + stays conditional on `canStartChat` as before. It uses
  `PhoneRootHeaderGlyph(.slidersHorizontal)`, 44×44, in `LiveGlass`, with ink
  foreground (light and dark through the design tokens). Identifier
  `home.preferences`.
- `ios/App/Drive/DriveScreen.swift`: the "…" › Settings item (Settings › Drive)
  uses `AtumGlyph.slidersHorizontal` instead of `.settings`. The gear is now
  only on global Settings (the account face's menu row and the Settings index).
  The label is unchanged.
- The account face, its menu, global Settings and the Search quick chips are
  unchanged.

## Copy (no new words)

- VoiceOver label: `desktop.atum.settings.title` ("Settings" / "Cài đặt",
  present in en/ja/vi/zh/zh-Hant). Drive's entrance already speaks these
  words for the same kind of route.
- VoiceOver value: the opened section's exported title,
  `src.matrix.settings-index-copy.copies.sections.chat` ("Chat" /
  "Trò chuyện"), so it reads "Settings, Chat" and is not confused with the
  account face, which reads "Settings".
- **Needed copy key (for the copy owner, Gemini Neon, after quota resets Dec 13
  04:51 ICT):** there is no exported "Preferences" / "Tùy chọn" string. The
  nearest are `notificationPreferences` and `advancedOptions`. Proposed key:
  `screenPreferences` = "Preferences", in all five locales, plus optionally a
  per-screen form ("Chat preferences"). When it lands, swap the label in
  `HomeScreen.preferencesButton` and the Drive menu item, and update the two UI
  tests that assert "Cài đặt"/"Settings".

## Tests

- `ios/UITests/HomeShellUITests.swift`:
  - `testPersonalRosterHeaderAndFourDistinctDestinations`: Preferences exists;
    order face < search < preferences < plus (midX); still no `home.filter`.
  - New `testHeaderPreferencesOpenChatSettingsAndTheFaceStillOpensSettings`
    (vi, L, light): order by **minX**, avatar < search < preferences < plus
    (the owner correction); 44 pt frame; label and value; one row with +; tap
    → `account.settings.chat` with muted chats and the notifications link;
    Back → index; Done closes; the account face still opens the index and
    not a section; Search still offers `home.search.filter.unread` and
    `.favourites`.
  - New `testHeaderPreferencesAtAccessibilitySizeInDark` (en, AX5, dark): the
    button is hittable, 44 pt, on the controls row with + above the search,
    and opens Settings › Chat. Screenshot `roster-preferences-en-dark-ax5`.
- No existing UI test tapped a header filter button (it was already gone).
  Drive's tests find its Settings item by identifier or label, not glyph, so
  they need no change.

## Verification (MacBook Air, no xcodebuild per brief)

| Check | Result |
|---|---|
| `xcrun swiftc -parse` HomeScreen.swift, DriveScreen.swift, HomeShellUITests.swift | OK |
| `python3 scripts/design_lint.py` | OK. Its notes are pre-existing under-baseline counts in unrelated files; the baseline was not updated. |
| `python3 -m unittest discover -s scripts/tests` | 22 OK |
| `python3 -m unittest scripts/test_public_guard.py` | 27 OK |
| `tests/test_copy_keys_in_pin.py`, `test_info_plist_localization.py`, `test_app_review_hygiene.py` | OK |
| `python3 -m unittest discover -s tests` | 131 run: 1 failure and 29 errors, all pre-existing and environmental: scripts missing from this checkout (`probe-*.py`, `sdk_*`, `study-*`, `extract-ui-screenshots.py`), a missing `docs/contracts/provider/owner-time-zone` file, and an app-icon byte mismatch. None involve the changed files. |
| `swift build` (ios package) | Build complete |
| `swift test --filter AtumCopyTests` | Ran 0 tests; not investigated, because the build took the disk to 452 MB free. No package code changed. |
| `ios/.build` | Deleted after the build |

**Not compiled yet (App target, needs the Mac mini `xcodebuild`):**
`ios/App/Home/HomeScreen.swift`, `ios/App/Drive/DriveScreen.swift`,
`ios/UITests/HomeShellUITests.swift`. Run `HomeShellUITests` (the three tests
above) and `DriveRevampUITests.testDriveSettingsEntranceSharesTheToolbarView`.

## Dependencies and follow-ups

- **Desktop:** the owner asked for the same icon swap on Desktop (the screen
  entrances, such as the Drive gear `SETTINGS_ENTRANCES.driveGear`, move to
  sliders, with sliders left of + where both appear). That is in the Desktop
  repo; not done here.
- **Platform:** none. All routes and settings are local.
- **Copy:** the `screenPreferences` key above.
- **Work:** when the Work tab lands (mockup §5), give its header the same
  sliders button left of + if Work has screen settings by then, and extend the
  frame-order test to it.

## Delete and reopen regression check

The broader Home run timed out before entering the delete flow. Address the scripted Moon room and its replacement by separate accessibility IDs. Require hittability, permit one extra long press if the menu never appears, and retain the exactly-once hidden action assertion. Swift parse and diff checked. Simulator verification pending.
