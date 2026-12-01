# W4-AJ2: search scope in the roster filter, an always-visible Send, Discover

> **Superseded in part by SRCH1 (owner, 1 Dec 2026).** The roster filter funnel
> and its S16 list filter are gone from the phone. The search scope now sits in
> the full-screen search's Messages tab. See `docs/plans/srch1-chats-search.md`.
> The Send and Discover rows below are unaffected.

Desktop #190 parity, three rows of `parity-190-20261129.md`: "Search scope in the
roster filter", "Send arrow and voice" (the arrow only) and "Discover settings,
billing and rename" (the rename only). Branch `feat/w4-aj2-roster-send-discover`
from main `2f25e94b` (#119 merged). Design pin unchanged:
`atum-design.lock` → atum-desktop `a0e27fd7` (desktop #196 merge, wave 4l + 4n
copy).

## Adopted first: what is reused

Phone seams (file:line on this branch):

| Seam | Where | Used for |
| --- | --- | --- |
| #119 scope controller | `ios/App/Home/HomeSearchController.swift:177` (`offersDeviceScope`), `:196` (`select`), `:203` (`dismiss`) | The funnel's "Search in" group calls `select` unchanged: it clears the field and results and fences the old scope. The search engine is not touched. |
| #119 list filter session | `ios/Sources/AtumChat/ChatSearchResultsPresentation.swift:113` (`ChatRoomListFilterSession`), `ios/App/Home/HomeScreen.swift:938` (`availableFilters`), `:942` (`selectFilter`) | The funnel's first group drives the same session, including the All-anchor scroll restore. |
| Filter policy | `ios/Sources/AtumChat/ChatRoomListFilter.swift:3` (`ChatRoomListFilter.available/effective`) | Availability on the unfiltered roster and the stale-choice fallback to All. |
| Home header row | `ios/App/Home/HomeScreen.swift:760` (`header`), `:777` (`filterButton`) | The funnel joins the existing row, styled like the glass plus (`createButton`). |
| Pinned words | `ios/Sources/AtumChat/ChatSearchCopy.swift:3–10` (`filterMenu`, `filterAll/Unread/Favourites`, `plain`, `device`, new `searchIn`) | Every visible and spoken word in the funnel. |
| Composer controls row | `ios/App/Chat/Views/Composer.swift:181–204` (row), `:287` (`sendButton`), `:422` (`stopControl`), `:459` (`canSend`), `:505` (`micButton`) | The existing send circle, Stop and Save (edit) states. Only their visibility and the disabled look change. |
| Tab and screen titles | `ios/App/Shell/RootTabs.swift:223` (`PhoneTabCopy.title(.store)` → `mobileDeviceCopy.uiStore`), `ios/App/Store/StoreScreen.swift:59` | Already read the export, which says Discover in every locale at this pin. |
| Tab order | `ios/App/Shell/RootTabs.swift:49–53`, `:290` (`barOrder`) | Drive stays before Discover. Not changed. |
| Purchased routing | `ios/App/Chat/Stores/Router.swift:332` | Not changed. |
| Kit glyph pipeline | `scripts/generate-phosphor-symbols.py`, `ios/Vendor/AtumKitIcons/phosphor-map.json` | Vendors the Kit's `funnel-simple` (Light and Fill) as custom symbols. |

Desktop sources (atum-desktop `a0e27fd7`, read only):

| Behaviour | Source |
| --- | --- |
| Funnel between search and plus. One filter at a time, All resets it, and only filters with something to show are offered. Search in is the menu's second radio group. The trigger is disabled only with no choices and no scope, active (`data-active`) for a non-All filter or the private scope, and spoken as "Filter: Unread, Private · This device" | `apps/desktop/src/matrix/roster-filter-button.tsx:32–40` (owner 2026-11-29 note), `:67–81`, `:112–131` |
| Search words | `apps/desktop/src/matrix/roster-message-results-copy.ts:8–10,33,48,63,78`, `roster-message-results.tsx:13` |
| Funnel glyph | `apps/desktop/src/lib/icons.ts:118` (`Funnel` = Phosphor `funnel-simple`) |
| Send always drawn. It is disabled without text or a staged file, voice notes sit beside it, and Stop takes its slot during a run | `apps/desktop/src/matrix/app.tsx:4150–4200`, `MatrixSendButton` `app.tsx:2319–2360`, `voice-note/composer.tsx:167–181` |
| Disabled Send look | `apps/desktop/src/styles.css:8357–8361` (12 % text tint, muted glyph) |
| Discover words | `apps/desktop/src/i18n/en.ts:571` (`nav.discover`), `:825–827` (`discover.title`, `shelvesAria`), `:4439–4440` (`matrixShell.discover`, `discoverUnavailable`), `store/store-copy.ts:182–183`, `settings-index-copy.ts:74` |

## What changed

1. **Roster filter funnel.** `HomeRosterFilterButton`
   (`ios/App/Home/HomeSearchResultsView.swift:46`) replaces both #119 chip rows
   (`HomeFilterChips`, `HomeSearchScopeChips`, `HomeChip`, now deleted). It is a
   native SwiftUI `Menu` in the header, right after the search field and before
   the bell and plus. While searching it sits before Cancel. At accessibility
   sizes it shares the field's row. Its first group is an inline `Picker`
   with All, then Unread and Favourites when they have rows. It appears only while
   not searching and once the roster has rows. The second group is a `Section`
   headed "Search in", with an inline `Picker` holding Plain chats (chat circle)
   and Private · This device (lock). It appears whenever the session offers
   private search, searching or not, with or without rows. The pure state is
   `ChatRoomListFilterMenu` (`ios/Sources/AtumChat/ChatRoomListFilter.swift:39`),
   which owns enabled/active/spoken state.
   - Enabled whenever there is a filter past All **or** a search scope, so the
     funnel stays available without category data. It is drawn disabled at
     45 %, as on desktop, otherwise.
   - Active (a filter past All, or the private scope) draws the Kit's Fill
     funnel. Kit STYLE §8 uses Fill for a selected state, and the tab bar does
     the same. The spoken name stays "Filter". The accessibility value lists
     what is chosen in desktop's order, joined by ", " (for example "Unread,
     Private · This device"). It is empty at rest.
   - Choosing a scope calls #119's `select`, which clears the field. Choosing the
     private scope also focuses the field, so a scope chosen before any search
     opens the search in that scope (Cancel shown, private placeholder). Cancel
     returns to plain as before.
   - `GlobalChatSearchScope` gains `Hashable` for the picker tags. Behaviour
     is unchanged.
2. **Send always visible.** The composer's controls row is always drawn. Its
   last slot is Stop during a live turn (unchanged `stopControl`), otherwise the
   send circle. Send is disabled with nothing to send. It is no longer hidden for an
   empty draft. Disabled Send now renders as desktop's: an ink circle at 12 %
   with a muted glyph, instead of the old 40 % fade. Editing keeps the Check (Save)
   glyph and label, disabled for an empty draft. At rest the mic (dictation) draws
   in the quiet `soft` ink, as desktop's ghost dictation button. While listening
   it keeps its ink fill.
3. **Discover.** At this pin the export already says Discover for every phone
   slot: `mobileDeviceCopy.uiStore` (tab, spoken tab label, large-content title,
   Store screen title) and `mobileScreensCopy.store.title`. The locales read
   Khám phá, 見つける, 发现 and 探索, the same as desktop's `nav.discover` and
   `matrixShell.discover`. No word is typed in. What remained:
   - The scripted Home host's chat-to-tab link read a typed "Store". It now
     reads `PhoneTabCopy.title(.store)`.
   - `S1MatrixUITests` still looked for the old Vietnamese "Cửa hàng" tab word,
     so its negative check passed vacuously. It now checks "Khám phá" and
     asserts the tab label.
   - A new AppTest pins the five Discover words for the tab key,
     `matrixShell.discover` and `store.title`.
   - Internal names (`Router.Tab.store`, `StoreScreen`, `phone.tab.store`,
     `store.*` identifiers) stay, so no test or route changes.

Glyph: `Funnel` → Phosphor `funnel-simple` Light and `FunnelFilled` → Fill
(`phosphor-map.json`). The Kit subset (`ios/Vendor/AtumKitIcons/phosphor-icons.json`)
was refreshed from **atum-desktop `a0e27fd7` `packages/atum-kit/dist/phosphor-icons.json`**
(SHA-256 recorded in the file). The Kit now ships in atum-desktop. The old atum-app
`050ede8e` Kit has no funnel. Every previously vendored path is byte-identical
between the two Kit files (Phosphor 2.1.1). The refresh adds only the two
`ph.funnel-simple*.symbolset` assets, and `--check` passes. The generator gains
`--repository` (default `atum-platform/atum-app`) so the provenance names the
real source.

## Deviations and decisions

- **The chips are gone.** #119 drew S16 as chips under the field and S2 as chips
  while searching. Desktop #190 and the owner's 29 Nov note put both in the
  funnel menu ("not out raw on the roster panel"), so the phone follows that
  rendering. This is a visual change to the Home header, the row's purpose.
- **List filter hidden while searching.** Desktop shows both groups always. On
  the phone search looks through every chat (#119 policy, matching Element X).
  A filter chosen mid-search would show a check that does nothing, so the
  filter group is offered only while not searching. The choice persists and
  applies again after Cancel. While searching the funnel is active only for
  the private scope.
- **No separator between All and the other filters.** Desktop has one. A native
  inline `Picker` is one menu section. Splitting it into two pickers on one
  binding would make VoiceOver read two groups.
- **Active state.** Desktop marks the active funnel with ink color. The phone
  funnel is already ink (like the plus), so the active state is the Fill glyph
  plus the spoken value.
- **Spoken composition.** Desktop composes "Filter: A, B" in its aria-label. The
  phone keeps the exported "Filter" as the label and puts "A, B" in the
  accessibility value. VoiceOver reads it the same way, and no punctuation is
  composed around a locale's words.
- **Voice notes not in this lane.** Desktop's record/review/send voice notes and
  their copy (Record/Discard/Send voice note) need native capture and the
  Matrix voice path (Sol transport). The phone mic stays dictation.
- **Balance chip conflict (recorded, not changed).** `StoreScreen.swift:66`
  keeps P6's Proton balance chip in the Discover toolbar. Desktop #190 moves the
  wallet to Settings → Billing & Protons and shows no Discover chip. P6's phone
  header records the chip, so the UI lane that owns P6 and Settings/Billing
  must resolve the conflict. Settings (index, Billing & Protons, Purchased
  items) is untouched here because another lane owns the Settings index.
- **Export inconsistencies left with the export owner.** The pin's
  `desktop.atum.discover.shelvesAria` still reads "Store shelves" in ja/vi/zh
  (ストアの棚, Các gian hàng, 商店货架). `mobileScreensCopy.store.discover` still
  reads "Cửa hàng" in vi. The phone uses neither key. Discover's loading,
  unavailable and purchase lines ("Loading the store…" and similar) are
  desktop's own current words, unchanged at `en.ts:887–899`, so the phone
  keeps them.

## Copy

All words come from the pin. **No PENDING keys were added.** The only new key
reference is `src.matrix.mobile-copy.mobileScreensCopy.search.searchIn`
(`ChatSearchCopyKey.searchIn`). It is pinned in all five locales and identical to
desktop's `rosterSearchCopy.searchIn`. The retired moniker is not rendered.

## Verification (no local Xcode build; memory-constrained Mac)

| Check | Exit |
| --- | --- |
| `xcrun swiftc -parse` on every edited Swift file (17 files) | 0 each |
| `xcrun swiftc -typecheck ChatRoomListFilter.swift Badge.swift` + a scope stub | 0 |
| `python3 -m unittest tests.test_copy_keys_in_pin tests.test_design_lint` | 0 (17 tests) |
| `python3 -m unittest tests.test_ios_project_sources` | 0 |
| `python3 scripts/design_lint.py` | 0 |
| `python3 scripts/generate-phosphor-symbols.py --check` | 0 (123 symbols) |
| `python3 scripts/public_guard.py --base origin/main --head HEAD` | 0 (PASS, no leaks) |

The pbxproj is not touched. New tests went into existing files, and the asset
catalog is a folder resource.

Hosted lane-check inputs:

- **app_tests:** `AtumMobileTests/HomeSearchControllerTests`,
  `AtumMobileTests/StoreCommercePresentationTests`,
  `AtumMobileTests/KitGlyphTests`
- **swift_filter:** `ChatRoomListFilterTests|ChatRoomListFilterSessionTests|ChatSearchResultsPresentationTests|ComposerRulesTests|ChatCopyContractTests`
- **UI test classes:** `HomeSearchM1CaptureUITests` (funnel filter, Search in,
  private scope), `ComposerAndMenuUITests` (idle disabled Send, row order,
  Stop), `HomeShellUITests` (Discover tab label, header row), `S1MatrixUITests`
  (Discover tab word), `TranscriptUITests`, `AgentDeskBellUITests` (header order
  with the bell)

## Follow-ups

- Voice notes (record/review/send) with the voice export: Sol transport, then
  Opus controls.
- The P6/Settings lane resolves the Discover balance chip against Billing &
  Protons.
- The export owner fixes `shelvesAria` and `store.discover` (vi).

## Review r1 fixes

Branch `fix/r15-settings-roster-looks-r1` (from `cccb35fb`).

6. **P2 · Switching from a submitted private search to Plain chats ended the
   search.** Return unfocuses the field. Plain chats then cleared the query
   (#119's `select`), so the field was empty, unfocused and in the plain
   scope, and the header fell back to the roster. `selectSearchScope` now
   focuses the field after either scope change. The controller's
   `select` still clears the field and results and fences the old scope's
   input. Test: `HomeSearchM1CaptureUITests.testSearchInLivesInTheRosterFilterMenu`
   now asserts keyboard focus after choosing Private. It then submits
   `photos`, switches to Plain chats, and asserts the field is focused,
   cleared and still searching (Cancel shown). It switches back to Private
   and asserts focus and the private prompt again.

### Hosted lane-check inputs (r1)

- `app_tests`: `AtumMobileTests/HomeSearchControllerTests`
- `swift_filter`: `ChatRoomListFilterTests|ChatRoomListFilterSessionTests`
- UI classes: `HomeSearchM1CaptureUITests`

### 30 Nov 2026 · r16 hosted failure follow-up

Run 46290816413 could not find the native menu's “Search in” section header
as a static text element. The UI test checks that both scope choices are
absent on the roster and available in the funnel before search, in order
after Unread. It also checks that the category filter is absent from the
funnel during a search. The app-level copy test still verifies the exact
section title and choice labels in every locale. Desktop's funnel order
and the phone menu implementation are unchanged.
