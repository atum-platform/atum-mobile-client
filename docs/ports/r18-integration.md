# R18 iPhone integration

## 2026-12-01

Base: main `cf8f9489` (r17, PR #129). Assembled by the coordinator; each lane
was built and lane-checked on its own branch first.

| Lane | Branch head | What it brings |
|---|---|---|
| REL-B1 | `09a4ce8d` | App Store 2.1/2.3: no Team Space tab, page or settings for non-beta accounts; no coming-soon hires or skills; the "Not available yet" Apps/Google rows are gone for everyone |
| REL-B2 | `78255f4e` | App Store 5.1.2(i): one-time per-account AI-data consent after sign-in, Settings › Privacy › Memory toggle, usage-data switch on the sign-in screen, Moon birth data declared |
| TOUCH1 | `09e9b5bb` | Element X press/scroll/menu behaviour: no press feedback before 0.25 s or during scroll, system sheet menu that any outside tap closes, drag hides the keyboard |
| HDR1 | `214907ab` | Discover and Drive search and buttons on one root row (`PhoneRootHeader`); soft top/bottom scroll edge app-wide (no header ledge) |
| FEAT1 | `2f052717` | Discover Featured: Moon first when it can be opened or started, then desktop's order; coming soon filtered; hidden if empty |
| SRCH1 | `7ed459ed` | Chats: Filter button removed; full-screen search with faces, recents, sectioned results and Chats / Assistants / Apps / Messages tabs |

### Conflict resolutions

- `ios/App/Shell/RootTabs.swift` (REL-B1 × HDR1): kept HDR1's
  `PhoneRootHeader`, `PhoneHeaderChrome`, `PhoneRootHeaderGlyph` and
  `phoneRootHeaderInsets`; kept REL-B1's deletion of the
  `teamSpaceComingSoon` helper (nothing references it any more).
- `ios/App/Store/StoreCommercePresentation.swift` (REL-B1 × FEAT1):
  `StoreShelfPlan.init(items:apps:query:listed:canStartApps:isComingSoon:)`.
  `listed` (REL-B1) keeps its default and filters before FEAT1's featured
  selection. `isComingSoon` stays required, so a trailing closure can never
  bind to `listed` by accident.
- `ios/App/Store/StoreScreen.swift`: FEAT1's `shelfPlan(query:)` now passes
  `listed`; HDR1's root header, bar items and balance label are kept next to
  FEAT1's `featuredSection`/`itemRow`.
- `ios/AppTests/StoreCommercePresentationTests.swift`: REL-B1's public-listing
  test now calls the combined initializer, and its beta Featured expectation
  follows FEAT1's order and row IDs (assistants before skills,
  `store.featured.<id>`).
- `ios/App/Home/HomeScreen.swift` (HDR1 × SRCH1): HDR1's `safeAreaBar` header
  over the roster is kept, and SRCH1's full-screen search layer and hidden tab
  bar sit above it. In-place search and its no-results page are gone, as
  SRCH1 intended. The header row uses HDR1's insets with no ground band.

### Verification

Local (the r17 TestFlight archive held the build lock, so no Xcode build):
see the checks recorded below. Hosted PR CI is the compile and UI evidence.

- `python3 -m unittest tests.test_copy_keys_in_pin tests.test_import_design_exports tests.test_info_plist_localization tests.test_design_lint tests.test_ios_project_sources`:
  36 tests, OK.
- `python3 scripts/import-design-exports --verify`: exit 0.
  `python3 scripts/design_lint.py`: exit 0.
- `plutil -lint` on the Xcode project and `ios/App/Info.plist`: OK.
- `swiftc -frontend -parse -enable-bare-slash-regex` on the 60 changed Swift
  files: exit 0.
- Lane checks on the lane branches: TOUCH1, HDR1, FEAT1 and REL-B1 passed.
  REL-B2's first run failed downloading the YbridOpus/YbridOgg binaries
  (HTTP 618, a hosted network fault). SRCH1's first run predated its
  `import AtumChat` fix (`7ed459ed`). Both were re-run at 03:11 UTC.

## Coordinator round 2 (1 Dec, after review r1 FIX on `4361a66a`)

- Merged the fixed lane heads: SRCH1 `98dc51a4` (HomeScreen closures split so the modifier chain type-checks) and REL-B2 `25c7a158` (duplicate `@MainActor` removed). The CI on `4361a66a` was cancelled; it could not compile.
- **P1 search leak:** `homeSearchChannels()` and `homeSearchTargets()` return nothing while `TeamSpaceBetaGate` hides Team Space. Chats search shows no Team Space channels, company messages, company files or company device-index rooms to non-beta accounts. Retained hits drop through the existing eligibility checks.
- **P1 Featured test:** expectations follow FEAT1's slot fill (public `[skill/owned]`; beta `[agent/b, skill/a, skill/owned]`).
- **P2 Back from search:** `openingFromSearch` is set by every in-app open from search. While it's set, the router's dismisses (staging, then opening) don't end the search, so Back returns to it. It clears on the Chats root or when search ends. Notification-routed chats still end the search.
- **P3 parity UI test:** asserts the retired `home.filter` is absent instead of skipping.
- Checks: `swiftc -parse` on the four changed files, public guard. Hosted CI on this head is the compile and UI evidence.
- Round 2 CI (`0a7763dc`) found two compile errors. `CompanySpaceReads.swift` needed `import AtumChat` for `TeamSpaceBetaGate`. HomeScreen's single modifier chain timed out in the type checker, so it's now three typed properties (`homeCore` → `homeLifecycle` → `homeBody`), with the same modifiers in the same order.
- Round 3 CI (`470dbad5`) hit a Swift 6.3.3 compiler crash (IRGen of HomeScreen, a reabstraction thunk for `GlobalChatSearchScope` with actor isolation). It came from SRCH1's `Binding(get:set: selectSearchScope)`, which passes a main-actor method reference. The setter is now a plain closure, `{ selectSearchScope($0) }`, with the same behaviour.

## Coordinator round 3 (1 Dec, after UI shard 3 failed on `2254c327`)

The app build, AppTests and UI shards 0–2 passed. Shard 3 failed four tests.
Each was diagnosed from the run's `ui-3-xcresult` (failure hierarchy and
screen recording), not only from the log.

- **`DriveRevampUITests.testCaptureDriveSurfaces`: product bug (HDR1).** The
  recording shows the root header's Cancel clearing the query and bringing
  back the "…" while the keyboard stayed up, with the caret still in the field.
  Inside the root `safeAreaBar`, `focused = false` did not resign the text
  field. The next tap (the "…") handed focus back, so `searching` turned true,
  Cancel replaced the "…", and its menu went with it ("no tappable Group
  menu"). Fix: `PhoneRootHeader`'s Cancel also resigns first responder
  (`PhoneRootHeader.endEditing()`). This covers Drive and Discover, and nothing
  changes visually. The test now also asserts that Cancel ends keyboard focus.
- **`HomeShellUITests.testHomeSearchFindsAChatByItsPartnersHandle` and
  `testSearchFiltersNamesAndCancelRestoresRows`: product bug (SRCH1,
  accessibility).** The search layer drew the right rows ("Lan @lannguyen", no
  Atum), but the matched labels ("Lan, … Mai gặp nhé.", "Atum, …") were the
  roster's rows under the full-screen search. `.accessibilityHidden` on the
  container outside the roster `List` did not reach the List's cells, so
  VoiceOver could also reach the covered roster. Fix: the roster's rows, its
  section headers, the notification card and the safe-area header bar each
  carry `.accessibilityHidden(searchPresented)`. Nothing is drawn differently.
  The handle test now waits for the handle to arrive in the row label instead
  of reading the label once. Neither assertion was weakened.
- **`HomeShellUITests.testWithoutBetaFeaturesSettingsHasNoTeamSpace`: test
  out of date.** The failure hierarchy shows Settings open on the index,
  with no Team Space section, as REL-B1 intends. The index `List` builds only
  the rows on screen, and the last row drawn was Billing. The Screens group
  (Chat, Discover) sits below App's nine rows, so `account.settings.index.chat`
  did not exist yet. The test now waits for the index (`index.general`) and
  scrolls to Chat (`revealByScrolling`) before it checks Discover is present
  and Team Space is absent.
- **Sweep:** no test in `HomeShellUITests` or `DriveRevampUITests` still uses
  the retired `home.filter` (one asserts it is absent), `home.search.cancel`, or
  Drive's bar "…" and search drawer. The Start chat sheet keeps its system
  `.searchable`, as it should. `testHomeSearchDoesNotListAKnownChatAgainUnderPeople`
  now matches the search's own Lan row instead of the hidden roster's.
- **Checks:** `swiftc -frontend -parse -enable-bare-slash-regex` on the four
  changed Swift files: OK. `design_lint.py`: OK. Python checks
  (`test_copy_keys_in_pin`, `test_design_lint`, `test_ios_project_sources`):
  24 OK. Public guard: exit 0. No local UI run, because swap had 0.9 GB free
  (the bar is 1.5 GB). Hosted CI on this head is the UI evidence.
- **Follow-up to check on device:** `HomeSearchField`'s Return also ends
  editing only through the focus binding. In Drive's or Discover's root header
  it may keep the keyboard the same way. It was not changed here because no
  failure showed it.

## Coordinator round 4 (1 Dec, after UI shard 3 failed on `ff57d0b8`)

Run 46586548709: shards 0–2 passed; shard 3 failed three tests. Diagnosed
from the failure hierarchy and the `ui-3-xcresult` trace attachment.

- **`HomeShellUITests.testHomeSearchFindsAChatByItsPartnersHandle` and
  `testSearchFiltersNamesAndCancelRestoresRows`: tests addressed rows by
  label.** Round 3's `.accessibilityHidden(searchPresented)` on the roster's
  `ForEach` and headers did not take the List's cells out of the tree. The
  hosted hierarchy, typed "lan", still lists the roster's `home.list`
  (Assistants: Atum…; Chats: Lan… Mai gặp nhé.). A `label BEGINSWITH` query
  meets the roster before the search layer. Fix: identifiers, nothing drawn
  differently. `rowButton` now tags each row by layer:
  `home.search.row.<roomID>` in the search, `home.roster.row.<roomID>` in the
  roster. The tests now query the search row by identifier. For the covered
  roster they assert its Atum row is not hittable under the search, and that it
  is hittable again after Close (with `home.search.screen` gone).
  `testHomeSearchDoesNotListAKnownChatAgainUnderPeople` passed only because of
  the same roster row, so it now checks the search row too.
- **`ChatOpenBlipUITests.testUnreadAssistantKeepsEventRowsThroughLateReceipt`:
  timing flake, not r18.** `ff57d0b8` touches no chat code (HomeScreen
  accessibility, `PhoneRootHeader.endEditing`). In the trace, the receipt
  scripted at +30 s reached the UI at +32.078 s. Its own follow request
  (`scroll sequence=8`, then `scroll-skipped reason=pinned`) fell inside the
  test's fixed "≥ 31.5 s means duplicate typing" window. The duplicate typing
  itself produced nothing. Fix: the window is anchored to the observed receipt
  snapshot. Any `scroll` request more than 0.5 s after the receipt fails the
  test, as before, and the watch extends to receipt + 6 s so the typing step
  (receipt + 2 s) is always covered.
- **Known gap (follow-up):** VoiceOver can still reach the covered roster
  under the full-screen search. `accessibilityHidden` on List content doesn't
  hide the cells. The next fix to try is the `.isModal` trait on
  `home.search.screen`, verified on device. It was not shipped blind here.
- **Checks:** `swiftc -parse` on the three changed Swift files: OK. Public
  guard: see the commit. Hosted shard 3 on the new head is the UI evidence.
- Round 4b (`a5a9ea13` CI): shard 0 `HomeChatsSearchUITests.testOpenSearchSwitchTabAndClose` checked `phone.tab.chats` with `.exists` immediately after launch, before the tab bar identifiers are pinned. It now waits up to 5 s. Test-only.
