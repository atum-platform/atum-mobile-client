# SMALL1: four small UX decisions

Lane SMALL1, 1 Dec 2026. Branch `feat/small1-ux-decisions`, based on
`origin/feat/r18-integration` (release PR #130, head `ff57d0b8`). That base
holds HDR1 (one-row root headers), SRCH1 (full-screen Chats search), REL-B1
(placeholders hidden for non-beta accounts) and TOUCH1.

The owner delegated these small calls to the coordinator on 1 Dec. Each one
below is a **coordinator decision**, and each can be reversed: the
"Reverse it" line names the change to undo.

## Decision 1: the model picker hides unavailable models

**Coordinator decision (reversible).** App Store guidelines 2.1 and 2.3 flag
placeholder UI. Every account saw "Sonnet 5.5 · Coming soon" in the model
picker as a disabled row.

- `PhoneModelPickerCatalog.listed(_:)` (AtumNativeAPI) is the new rule. It drops
  any entry that is coming soon (the announced line-up row,
  `ManagedModelLineup.announcedID`, or a `.flagship` tagline). It also drops any
  entry marked unavailable (`isUnavailable`, the T3 "Unavailable" badge). This
  applies to every account.
- **One exception: the account's own saved choice stays,** even while its
  plan cannot run it (a signed-out or not-ready subscription, or a Work
  selection its catalog no longer lists). That row is real state, not a
  placeholder. The composer chip still names that model, so the picker keeps
  showing it, with its reason ("Signed out", "Not ready"). Without the
  exception, the chip would name a model the picker no longer lists.
- `PhoneModelPickerList.entries` applies the rule before grouping. Nothing
  else changes: sections, collapse, favourites, search, staging and Save
  stay as T3's picker (lane MP1) draws them.
- The projection (`PhoneModelPickerProjection.cloud`) still carries the
  announcement row. The contract and the projection tests are unchanged, and
  the hiding happens at the picker's catalog step only.
- **Deliberate difference from desktop.** Desktop's picker still lists the
  announced model as coming soon. The phone does not, because it ships through
  App Review.
- **Reverse it:** return `entries` unfiltered in `PhoneModelPickerList.entries`.

## Decision 2: the Team Space root gets the one-row header

**Coordinator decision (reversible).** HDR1 left Team Space with two rows:
the switcher and menus in the navigation bar, and a search drawer under it.

- The Team Space root (`TeamSpaceScreen`) hides the navigation bar and mounts
  HDR1's `PhoneRootHeader` in a top `safeAreaBar`. It does not use
  `PhoneHeaderChrome`, because the Team Space root is never pushed. The row
  holds, left to right:
  1. **Company switcher** (`company.switcher`). This is the logo, drawn plain
     like Home's account face, and it opens the same switcher menu.
  2. **Kit search field** (`company.search`). Its prompt is "Search {company}"
     and it filters the channel list as you type. Return runs company message
     search, as the drawer's keyboard Search did.
  3. **Page menu** (`company.pages`). It holds Chat · Board, Board · List and
     Mine.
  4. **Activity** (`company.activity.open`), with its badge.
  5. **Company "…"** (`company.menu`).

  Controls 3–5 sit on Home's 44 pt glass circles.
- **While searching,** Cancel replaces the switcher and the menus, as Home
  hides its face and plus. `PhoneRootHeader` gained an optional `leading` slot,
  hidden while searching, and an optional `submit`. Discover and Drive call it
  as before.
- **The Board page** has no search, as it had none before. On that page the
  row keeps the switcher and the menus, with no field.
- **The page menu is now a glyph.** It was the page's name as text. In the
  root row it is a 44 pt glass circle with the Kit `slidersHorizontal` glyph.
  The page is still its spoken value. In Vietnamese, a "Trò chuyện" capsule
  beside the switcher, Activity and "…" left the field about 80 pt wide, so
  its prompt wrapped. With the glyph, the field gets about 145 pt.
- The "…" now has a spoken name, "More" (`desktop.atum.chat.more`, an existing
  key). Before, VoiceOver read the bare glyph.
- **Pushed screens are unchanged.** A pushed Team Space screen (a channel,
  for example) keeps the system bar and Back, so the native swipe-back stays.
  Sheets are unchanged too.
- `PhoneRootHeaderGlass` (`RootTabs.swift`) is Drive's root "…" glass, promoted
  so Team Space can share it. Drive draws exactly as before.
- **Reverse it:** restore the `.toolbar { toolbar }` bar items and the
  `.searchable(.navigationBarDrawer)` on the channel list.

## Decision 3: Unread and Favourites become quick chips in search

**Coordinator decision (reversible).** SRCH1 removed the Chats Filter funnel,
so All / Unread / Favourites had no home.

- **Where the chips show.** The empty Chats tab of the search layer now starts
  with two chips, **Unread** and **Favourites**
  (`home.search.filter.unread|favourites`). They are capsules styled like the
  tab bar's segments: the Kit quiet fill at rest, the selection fill and the
  `.isSelected` trait while chosen.
- **What a tap does.** A tap chooses a chip. Its chats then replace the faces
  row and Recent chats, under the chip's name, in roster order with
  assistants first. A second tap clears the chip, and tapping the other chip
  switches to it. All is simply no chip chosen.
- **The matching rule.** Matches use the funnel's own S16 rule
  (`ChatRoomListFilter.includes`). Unread means a real room with any badge
  mark. Favourites means a real room with `m.favourite`.
- **When a chip shows.** As on desktop, a chip shows only when it has
  something to list (`ChatRoomListFilter.available`). The chosen chip stays
  even after it empties, so it can always be cleared. In that case the list
  shows the search's existing empty state.
- **The chips reset** when the search opens or closes. They are not shown
  while typing, because typed results already search every chat.
- **Copy.** The words are `src.matrix.roster-create-copy.copies.filterUnread` and
  `.filterFavourites`, the keys the old funnel used, through
  `HomeSearchWords.filter`. No header button was added.
- **Reverse it:** drop `quickFilterChips` and the `searchQuickFilter` branch
  from `HomeScreen.chatsTab`.

## Decision 4: Return ends editing in the root-header search

**Coordinator decision (reversible).** This is a follow-up from r18 round 3.
Cancel in `PhoneRootHeader` already ends editing with `endEditing()`. Return
only set the focus binding to false, which can leave the keyboard up inside
the root `safeAreaBar`.

- `HomeSearchField`'s Return now runs `submit` (if given) and then
  `HomeSearchField.endEditing()`, which resigns first responder.
  `PhoneRootHeader.endEditing()` delegates to it.
- **Where this applies:** Discover, Drive, Team Space and the Chats search
  layer. Nothing is drawn differently.
- **Reverse it:** remove the `endEditing()` call from the Return path.

## Not touched

- The message menu and touch handling (TOUCH2).
- Read receipts (READ1).
- App Store screenshots (REL-SHOTS).

## Copy gaps (for the next desktop export; nothing was invented)

1. **Empty Unread or Favourites chip.** A line for a chip with nothing left in
   it, such as "No unread chats". It shows the search's "No results" state for
   now. This only happens when a chosen chip empties.
2. **The company "…" name.** It borrows the chat "More" key
   (`desktop.atum.chat.more`). A Team Space key ("Company menu") would be more
   exact.

## Tests

- `ios/Tests/PhoneModelPickerCatalogTests`:
  `testComingSoonAndUnavailableModelsAreNotListedButTheSavedChoiceStays`.
- `ios/Tests/PhoneModelPickerProjectionTests`:
  `testThePickerListsTheLineUpWithoutTheAnnouncement`.
- `ios/AppTests/HomeChatsSearchPolicyTests` covers the chip filters (roster
  order, assistants first), the chip availability, tap and clear, and the
  pinned chip words in five locales.
- UI tests:
  - `PhoneModelPickerCatalogUITests.testThePickerListsNoComingSoonModel`, plus
    the catalog test now asserts no Coming soon row on every screenful.
  - `HomeChatsSearchUITests.testUnreadAndFavouritesChipsFilterTheChatsAndClearOnASecondTap`.
  - `TeamSpaceDailyUITests.testTeamSpaceRootHasOneHeaderRowAndPushedScreensKeepBack`
    covers the one row, no drawer, Cancel, Return ending editing, and a pushed
    channel's Back.
  - `DriveRevampUITests`: Return ends editing in Drive's root header.
- Updated for the new row, with no assertion weakened:
  - `companyTitle` finds the switcher in `phone.rootHeader`, not the
    navigation bar.
  - `TeamSpaceRevampUITests` finds the field by `company.search` and clears it
    with `company.search.clear`.
  - The view menu is checked against the root row instead of the bar.

## Verification

| Check | Result |
| --- | --- |
| `python3 scripts/design_lint.py` | OK (553 baseline findings in 43 files) |
| `python3 -m unittest tests.test_copy_keys_in_pin tests.test_import_design_exports tests.test_info_plist_localization tests.test_design_lint tests.test_ios_project_sources` | 36 tests, OK |
| `python3 scripts/import-design-exports --verify` | exit 0 |
| `xcrun swiftc -frontend -parse -enable-bare-slash-regex` on every changed Swift file | OK (syntax only) |
| `git diff --check` | OK |
| `python3 scripts/public_guard.py --base origin/main --head HEAD` (run alone) | exit 0 |
| Local Debug build and tests | **Skipped.** `sysctl vm.swapusage` showed 598 MB free, below the 1.5 GB floor. The hosted lane check is the first compile. |

Hosted lane check, for the coordinator to run after pushing this branch as
`wip/small1-ux-decisions` (`docs/ci-lane-check.md`):

```sh
gh workflow run lane-check.yml --ref main \
  -f ref=wip/small1-ux-decisions \
  -f app_tests="HomeChatsSearchPolicyTests HomeSearchControllerTests TeamSpaceDailyTests CompanySwitcherTests" \
  -f swift_filter="PhoneModelPickerCatalogTests|PhoneModelPickerProjectionTests|PhoneModelPickerCleanupTests|PhoneSubscriptionModelsTests"
```

The pull request's UI shards then cover `PhoneModelPickerCatalogUITests`,
`HomeChatsSearchUITests`, `TeamSpaceDailyUITests`, `TeamSpaceRevampUITests`,
`TeamSpaceInviteUITests` and `DriveRevampUITests`.
`KitBoardCaptureUITests` (the Team Space header capture) is LOCAL_ONLY.

## Open for the owner

- A visual check on TestFlight or a simulator:
  - the Team Space row in Vietnamese at L and AX sizes;
  - the page-menu glyph in place of the page's name;
  - the chips above the faces in light and dark.
