# SRCH1: Chats search as a full-screen experience

Owner request (1 Dec 2026, on TestFlight r17a): "on Chats, I think we should remove the Filter button. I think we go with how Telegram does it here: Search is a full screen experience, with dynamic top favorite items, recent items, nav tabs to switch between different types".

The owner's Telegram iOS screenshots show:

- A full-screen search with a close X beside the field.
- Sectioned lists with "Show More".
- A floating glass segmented tab bar (Chats / Channels / Apps / Posts) with the results scrolling under it.
- With an empty query, a horizontal row of top people and recent items.

**Licence.** Telegram iOS is GPL-2.0, and this repository is public under a different licence. No Telegram source was opened, copied or translated. The behaviour and layout are rebuilt from the screenshots with our own SwiftUI.

Branch `feat/srch1-chats-search`, based on `origin/feat/r17-integration` (release PR #129).

## Inventory (before building)

### What Chats search was

- **Field in the Home header row.** `ios/App/Home/HomeScreen.swift` `header` held the account face, the Kit search capsule (`HomeSearchField`), the glass funnel (`HomeRosterFilterButton`, id `home.filter`) and the plus. While searching, Cancel replaced the face and the plus.
- **Results replaced the roster in place.** The `roster` List drew, in desktop order, "Searching…", People, Channels, Messages, Files, then the roster's own name matches, with a coverage line at the foot. "No results" replaced the List.
- **The funnel held two groups** (W4-AJ2, desktop #190): the S16 list filter (All / Unread / Favourites over the roster sections) and S2 "Search in" (Plain chats / Private · This device).
- **Engine.** `HomeSearchController` (`HomeSearchController.swift`) wraps `GlobalChatSearch`. There is one controller per live session. It owns the field text, the plain/device scope, every source query and the rechecked `shown`. It is unchanged by this lane. See `docs/implementation/chat-parity-phone-search.md` for its contract, the device index (`MatrixLocalSearchStore`, `LocalSearchSource`) and exact event placement.

### Data available per result type

| Type | Source on the phone | Notes |
| --- | --- | --- |
| People / DMs | Roster rows `.person` (plus `.invitation`); People directory `actions.peopleDiscovery` via the controller (`shown.people`, filtered by `HomePeopleSearchPolicy.shown`) | The directory is asked from 2 characters, with a 250 ms debounce. |
| Groups | Roster rows `.group` | Name and handle matching are local. |
| Assistants / agents | Roster rows `.atum`, `.assistant` | The roster's "Assistants" section. |
| Apps / bots | Roster rows `.app`, including catalog apps not started yet (`awaitsStart`) | Desktop roster label "Apps". |
| Team Space channels | `actions.globalSearch.channels`, matched by `HomeGlobalSearchPolicy.channels` | Opening them goes to Team Space. |
| Messages | Personal server search, company search and the device index (`shown.messages`, grouped by room) | Device scope is private-only and on-device. |
| Files | Company file search (`shown.files`) | Drive is not searchable from Home on the phone. Desktop has `drive-search.ts`, which is out of this lane's scope. |

### Favourites and recents

- **Favourites.** Matrix `m.favourite` is already projected as `HomeRow.isPinned` (roster pins, `pinnedRoomCount`). Desktop calls the same flag `favourite` (`roster-context-menu.tsx`). Desktop has no "top people" row.
- **Recents.** Neither client keeps recent searches. The phone has `HomeRow.latestEventAt` (recent activity). Desktop's global search (`roster-global-search.ts`) has no recents.
- **Decision.** The faces row is favourites first, in roster order, then the most recently active chats, up to 8, so it is never empty. "Recent chats" lists the chats opened from search during this Home's life (in memory, most recent first), then the most recently active chats, excluding the faces.
- **Persisted recent searches are deferred.** They would need a storage and sign-out purge decision: query text is sensitive, and UserDefaults is backed up.

### Native options considered

- `.searchable` with `searchScopes`, `searchSuggestions` and `.searchPresentationToolbarBehavior`. It needs a navigation bar, and Home deliberately has none (owner, 29 Nov: no screen titles). It also places scopes under the field, not as a floating bar at the foot, and it cannot be centred on Home's custom header row.
- `TabView` with `Tab(role: .search)`. That is a root-level search tab. The owner asked for search inside Chats, and the root tab bar is shared with Discover/Drive (lane HDR1 owns those headers).
- `fullScreenCover`. It splits the focus state across a presentation boundary. It also fires `onDisappear` on Home, which would stop device backfill, clear the root retap hook and report the presentation as ended. A chat opened from results would have to dismiss the cover first.
- **Chosen: an in-place full-screen layer on Home.** It covers the header and roster, and the root tab bar is hidden with `.toolbarVisibility(.hidden, for: .tabBar)`. The field reuses the Kit `HomeSearchField` with the same `@FocusState`. A chat opened from results pushes on Home's own stack, so Back returns to the search, as in Telegram. The floating bar is our own capsule on `LiveGlass` (iOS 26 `glassEffect`, with an opaque fallback for Reduce Transparency and Increase Contrast) and sits in a bottom `safeAreaInset` so results scroll under it.

### Tab mapping

| Telegram | Atum | Why |
| --- | --- | --- |
| Chats | **Chats**: every roster match (assistants first, as the roster draws them), then People (directory) and "Channels and teams" | Telegram's Chats tab lists every kind of chat. Atum's desktop global search puts People and Channels next to the roster matches. |
| Channels | (folded into Chats as "Channels and teams") | Team Space channels are few, and desktop shows them in the same block. A separate tab would usually be empty. |
| Apps | **Apps**: roster `.app` rows, including apps not started yet | Same concept. Desktop roster label `desktop.atum.roster.apps`. |
| (none) | **Assistants**: roster `.atum` / `.assistant` rows | Assistants are Atum's first-class type, with their own roster section (`desktop.atum.roster.assistants`). |
| Posts | **Messages**: message hits grouped by chat, then Files, then the coverage line; the Plain / Private · This device scope picker sits at the top | Message search is Atum's "posts". The device scope moved here from the removed funnel. |

### Copy

Every visible word resolves from the pinned export:

- Tabs use `desktop.atum.roster.title`, `.assistants`, `.apps` and `.messages`.
- Sections use `.people`, `.channels`, `.files` and `src.matrix.group-picker-copy.copies.recent` ("Recent chats").
- "See all" uses `src.matrix.person-info-copy.copy.seeAll`.
- Close uses `src.matrix.chat-search-copy.copies.close` ("Close search").
- The scope picker uses `src.matrix.roster-message-results-copy.copy.plain` / `.device`.
- Empty and searching states use `desktop.atum.roster.emptySearch`, `.emptySearchHint` and `.searching`.

Copy gaps, for the next desktop export (no wording was invented in shipped locales):

1. A search-scoped "Show more" / "Show less" toggle. "See all" (person info) is used for now and only expands.
2. A tab-bar accessibility label for the group, such as "Result type".
3. A Messages-tab empty-query hint, such as "Search messages and files". The tab shows only the scope picker until something is typed.
4. An empty state for the Assistants and Apps tabs when the account has none.
5. A "Recent" heading meaning "recently searched", if persisted recent searches are added later.

## What was built

### Chats header (`HomeScreen.header`)

- The header is now the account face, the Kit search capsule and the plus.
- The funnel (`HomeRosterFilterButton`) and its S16 list filter (All / Unread / Favourites) are removed, along with `HomeRowVisibility` and `HomeFilterScrollRequest`. The roster always lists every chat.
- The capsule is a button (`home.search.open`, spoken "Search everything") that opens the search.
- `ChatRoomListFilter*` in the AtumChat package is unchanged and still covered by its own tests.

### Search layer (`HomeScreen.searchScreen`, pieces in `ios/App/Home/HomeChatsSearch.swift`)

- **Top.** The Kit field (`home.search`, which takes focus on open) and a glass close button (`home.search.close`, spoken "Close search"). Close resets the controller to plain with the field cleared and returns to the roster, which kept its scroll place underneath.
- **Floating tab bar** (`HomeChatsSearchTabBar`, `home.search.tab.<chats|assistants|apps|messages>`):
  - It is a `LiveGlass` capsule in the List's bottom `safeAreaInset`, so results scroll under it.
  - The selected segment uses the Kit selection fill and the `.isSelected` trait.
  - When the names don't fit, it scrolls sideways (`ViewThatFits`).
  - The root tab bar is hidden while the search is open.
- **Chats tab, empty field.**
  - The faces row (`home.search.faces`): favourites first, then recent activity, up to 8.
  - "Recent chats" (`home.section.recent`): chats opened from search, then recent activity, excluding the faces.
- **Chats tab, while typing.**
  - The roster's matches (assistants first), then People (directory) and "Channels and teams".
  - When more than one of these has rows, each collapses to 3 with "See all" (`home.section.<id>.seeAll`). See all expands until the query changes.
- **Assistants and Apps tabs.** Every assistant or app (an app not started yet included) while empty; the roster's matches while typing.
- **Messages tab.**
  - The Plain chats / Private · This device segmented picker (`home.search.scope`, shown only when the device index exists). Choosing a scope clears and focuses the field, through the same `select` as before.
  - Then the M1 message cards, Files, and the coverage line.
  - Leaving Messages in the private scope returns to plain (`scopeAfterLeaving`), so a private term never matches the roster or remote sources on another tab.
- **Shared behaviour.**
  - Tabs only filter what the one `HomeSearchController` query returns, so switching keeps the query and the results.
  - The engine, source fan-out, privacy fences and exact event placement are unchanged.
- **Opening a result.**
  - A chat opened from results pushes over the search, and Back returns to it.
  - A result that switches root tab (a Team Space channel or company message) ends the search.
  - A notification-routed chat (`dismissPresentationRequest`) also ends it.

### Tests

- `ios/AppTests/HomeChatsSearchPolicyTests.swift`: faces, recents, matching, tab kinds, See all, the private scope on tab change, and pinned copy in five locales.
- `ios/UITests/HomeChatsSearchUITests.swift`: open → switch tab → close; leaving Messages ends the private scope.
- Updated for the new entry point and tabs: `HomeShellUITests` (header, search, People/Channels/Messages/Files order, audits) and `HomeSearchM1CaptureUITests`. `testSearchInLivesInTheRosterFilterMenu` was removed with the funnel; the new UI tests cover its scope behaviour.
- Removed with the funnel: `HomeSearchControllerTests.testRowVisibilityAnchorIsTheFirstVisibleRowInListOrder`. The words test is now `testSearchScopeWordsArePinnedInAllLocales`.

### Still different from Telegram, and why

- **No separate Channels tab.** Team Space channels are few and desktop shows them in the same block as people. They sit in Chats as "Channels and teams".
- **No public directory sections** such as "Similar channels" or "Grossing apps". Atum has no public channel or app ranking feed on the phone. Apps lists the account's own and catalog apps.
- **"See all" expands one way.** No "Show less" until the copy exists (gap 1).
- **Recents are not persisted** across launches (privacy and storage decision deferred). The faces row has no frequency ranking: Atum keeps no open counts, so it uses favourites and then recency.
- **Home layer, not a modal.** No zoom transition from the capsule; it is an opacity cross-fade, honouring Reduce Motion through `Motion`.
- **The S16 Unread filter has no home on the phone now.** This is a parity gap with desktop #190's funnel, accepted by the owner's request. Favourites live on in the faces row.

## Verification

| Check | Result |
| --- | --- |
| `python3 scripts/design_lint.py` | Passed (`OK (561 baseline findings in 43 files)`). New spacing and padding use `kit.space`. |
| `xcrun swiftc -parse` on every changed and new Swift file | Passed (syntax only, no type check). |
| `git diff --check` | Passed. |
| `plutil -lint ios/AtumMobile.xcodeproj/project.pbxproj` | Passed. The three new files were added by hand with XcodeGen's deterministic IDs, because a fresh `xcodegen generate` would rewrite the hand-maintained project wholesale. |
| `python3 scripts/public_guard.py --base origin/main --head HEAD` (run alone, not piped) | Exit 0: `PASS: 50 new commits`. |
| Local Debug compile and tests | **Not run.** `sysctl vm.swapusage` showed 786 MB and then 581 MB free, under the lane's 1.5 GB floor. Nothing has type-checked yet, so the hosted lane check below is the first compile. |
| UI tests (`HomeChatsSearchUITests`, updated `HomeShellUITests` / `HomeSearchM1CaptureUITests`) | **Not run locally.** They run in the pull request's `ui-tests.yml` shards. |

Hosted lane check for the coordinator (`docs/ci-lane-check.md`), after pushing this branch as `wip/srch1-chats-search`:

```sh
gh workflow run lane-check.yml --ref main \
  -f ref=wip/srch1-chats-search \
  -f app_tests="HomeChatsSearchPolicyTests HomeSearchControllerTests HomeGlobalSearchPolicyTests KitGlyphTests" \
  -f swift_filter="ChatRoomListFilterTests|ChatSearchResultsPresentationTests|GlobalChatSearchTests"
```

Live checks still open, on device:

- Open, type and switch tabs on a real account, in light and dark, at L and AX5.
- Back from a chat opened in search returns to the search.
- Close restores the roster's scroll position.
- The root tab bar hides and returns.
- The private scope on Messages starts and stops backfill.

- 1 Dec (coordinator): hosted lane check 46559390295 failed to compile `HomeChatsSearchUITests` (missing `import AtumChat` for `ScriptedScenarios`). Added the import; no other change.
- 1 Dec (coordinator): re-check 46566697639 hit "unable to type-check this expression in reasonable time" in the HomeScreen modifier chain (`HomeScreen.swift:656`). The badge task body and the search-tab change moved into `updateAppIconBadge()` and `searchTabChanged(from:to:)`; behaviour is unchanged.
- 1 Dec (SMALL1): the Unread filter's home is now a pair of quick chips
  (Unread, Favourites) on the empty Chats tab; see
  `docs/plans/small1-ux-decisions.md`.
