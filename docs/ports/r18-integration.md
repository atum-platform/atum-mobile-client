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
