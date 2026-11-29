# W4-AF phone model picker cleanup

Owner, 29 Nov, after installing TestFlight r13 (client main `2077449`):

1. Moniker names like the retired default model's still showed on Atum's rows,
   the composer chip and the card's Model row. The chip also flashed the
   moniker and then switched to the real model.
2. A second ChatGPT list showed names with raw size suffixes ("…900K").
3. The picker listed every model instead of a short list by priority.

This branch merges W4-AE (client PR #121, `3ca7e80b`). Git merged the
overlapping files cleanly. The composer and both pickers retain W4-AE's
foreground and reappearance refresh and revision fences. Work rows write
`work_selection_set`. Cloud rows write the 1.1 offer or the 1.3/1.4/1.5
destination with the existing fences.

## Root causes

1. **Moniker.** `ManagedModelLineup.lineup` (`ModelChoice.swift`) hard-coded the
   three product monikers, and the projection named Atum's rows, the chip
   (`productName(for:)`) and the card from it, never from the server. The chip
   drew whatever face it had as each read landed: the offer and the cloud
   destination are read before the Work selection, so the Atum default was
   named first and the Work model replaced it a moment later.
2. **"…900K".** The ChatGPT relay catalog (`atum.chatgpt-relay/1`) can carry
   the Mac runtime's long-context aliases (`gpt-6-sol-900k`). Desktop drops
   them from every ChatGPT list (`atumChatGptModelVisible`,
   `apps/desktop/electron/matrix/subscriptions.ts`); the phone did not. The
   same relay models were also listed a second time beside the Work ChatGPT
   plan's rows (`PhoneModelPickerProjection.subscriptions` plus `workRows`).
   Desktop drops the relay list beside a Work ChatGPT plan (`hasCodexRelay`).
3. **Full list.** `PhoneModelPickerList` drew every catalog row. It had no rule
   for a short list.

## What changed

- Atum's served rows take their names from the offer's `providerModel`, as in
  merged desktop #186 (`fbbc385d`, `matrixPlainModelName`). The current lineup
  reads **GPT-6 Luna** and **GPT-6.1 Terra**. Older `binh-minh` selections use
  the Luna alias for display and keep the original wire value. Offer references
  must produce a valid plain name. Case, accents and separators are folded
  before rejecting retired labels from catalogs, peer placement and caches.
  The assistant's current and last-known offer names take precedence over a
  peer label.
- Desktop #190 (`222288e6`) supplies the **Sonnet 5.5** announcement. The
  conversation and destination pickers use the existing disabled row treatment
  with the desktop's flagship tagline and localized “Coming soon” copy. This
  row has a local list ID, no star and no selection or write route. The placement
  chooser continues to list the models available for that destination.
- An Atum row with no name yet has `namePending` set. The list draws
  "Loading model…" with the row's tagline, never a built-in name.
- `ModelNameMemory` keeps each alias's last plain name and each assistant's
  last real chip label in `UserDefaults`, so they survive a relaunch as on
  desktop #186. It stores names keyed by account and assistant principal
  (`faceKey`). Existing per-assistant chip labels are filtered on read. The old
  shared alias cache is bypassed because those entries cannot be attributed to
  an assistant or account. A remembered name is drawn without a mark or warning.
- `PhoneModelPickerProjection.shownChip`. A Work model shows as soon as it is
  read. A pick shows at once. A cloud face waits until every read of the first
  load has settled. Until then, or when those reads fail to confirm a choice,
  the chip and the card's Model row show the assistant's last confirmed name
  or “Loading model…”. A destination recommendation alone, or a missing name
  for an explicitly saved choice, cannot name the chip.
- `SubscriptionModelListing` hides ChatGPT `-900k` aliases from relay and Work
  rows and from hand-offs. A saved choice that names one stays visible.
  `withoutWorkDuplicates` drops a relay row when the Work ChatGPT plan lists
  the same model, unless the relay row is current or names the saved choice.
  A connection filter keeps the relay list.
- `PhoneModelPickerShortlist`, adapted from T3 Code mobile, works per provider
  group. The current choice comes first, then the catalog's own top models,
  three rows in all. "Show all models" / "Show fewer models" sits under the
  model sections. Atum's line-up and starred models are never cut. A row that
  is current, names the saved choice, or is saving is never hidden. A search
  or a filter always shows every model. Ordering is the same short or full.
- Scripted host: offer names are now "GPT-6 Luna" / "GPT-6.1 Terra".
  `-AtumScriptedSubscriptions many` adds a long relay catalog with a `-900k`
  alias, and `-AtumScriptedPickerReads slow-offer` holds the offer for 20 s.
  Both are synthetic and used for the captures.

## Copy (desktop export needed next wave)

The pending keys below are localized in en, vi, ja, zh-Hans (`zh`) and zh-Hant in
`PhoneModelPickerPendingCopy`:

- `src.matrix.model-picker-copy.COPY.showAllModels` (phone-first; desktop has no short list)
- `src.matrix.model-picker-copy.COPY.showFewerModels` (phone-first)
- `src.matrix.model-picker-copy.COPY.modelLoading`: desktop #186's own words
  ("Loading model…"), which desktop has not exported yet
- `src.matrix.model-picker-copy.COPY.taglineFlagship` restores the localized
  desktop tagline alongside the pinned `desktop.surfaces.comingSoon` label.

The pinned copy, scripted host and gallery already carry plain provider names.
The source regression check covers them and the phone's JSON fixtures.

## Desktop parity decisions

- Desktop #186 supplies the naming and last-confirmed chip behavior. The
  phone uses its existing first-read gate and loading copy for a remote Work
  plan. It has no Mac-local Work startup signal and adds no launch hold or
  pulse for that state.
- Desktop #190 supplies the lineup. The phone keeps W4-AF's compact default
  for long provider catalogs, with all three Atum rows in lineup order.
  “Show all models”, search and connection filters expose the full provider lists.
- With a Work ChatGPT plan, desktop shows only the Work rows for ChatGPT
  (`hasCodexRelay`). Without one, it lists the cloud relay's
  `modelDetails`. `atumChatGptModelVisible` is applied only on the local
  catalog path. Whether the cloud relay path also filters `-900k` was not
  checked at runtime.

## Verification

- Run 1 (`/Volumes/AtumTestFlight/w4-af/run.log`, heavy-build lock, `-j 2`):
  the focused SwiftPM suite exited 1. 290 tests ran with 5 failures, in two
  `PhoneModelPickerProjectionTests` cases that still expected the retired
  third row; those are fixed. The Debug `build-for-testing` was stopped by the
  coordinator (exit 143) after 57 min stuck in disk-wait. AppTests and UI
  captures did not run.
- Coordinator decision: no local Debug build or UI tests for this lane. The
  app build, AppTests and UI tests (including the new
  `PhoneModelPickerShortlistUITests` captures) run on hosted CI after client
  #122 merges.
- Run 2 (the SwiftPM suite only, `swift-rerun.sh`) never got the lock. It was
  stopped by owner decision: no more local builds on the external drive. The
  fix for run 1's failing cases is therefore unverified locally. All of it,
  the SwiftPM suite included, is verified on hosted CI.

## r3 hosted check fixes

- On `fb3f79ab`, hosted `swift` and `resources` passed. The copy gate failed
  because its pending list still named the then-unused `COPY.taglineFlagship`
  and omitted `COPY.showAllModels`, `COPY.showFewerModels` and
  `COPY.modelLoading`. The pending list now matches those guarded reads.
  `PhoneModelPickerCopy.text` checks `design.copy.contains` before looking up
  any of the three keys. The existing five-locale fallbacks apply until the
  next desktop export carries the two phone-first controls and desktop
  #186's loading key.
- `testAJoinedSearchWalkAdvancesBeyondTheSharedPage` reported one walk page
  against the expected two. W4-AF changes picker entry points and projections.
  This test attaches its source straight to `LiveConversationStore` and
  exercises the same `ConversationCore`, `TimelineController` and
  `ChatHistorySearch` code as PR #121, whose AppTests passed. It signaled before the
  second caller reached the store, and the fake SDK call could return and
  begin the publication timeout while the test was still arranging the
  join. The result is consistent with the second caller missing page one.
  The test now holds the first SDK return and its page until the joiner's
  `MainActor` load suspends on the shared request. It asserts that the
  original request reports more history and that the joined walk finds
  the match after two pages and two SDK calls.
- The client workflow runs design lint after the copy gate. Its existing
  shortlist animation exceeded the raw-animation baseline by one. A scoped
  lint exception preserves the picker's disclosure timing and its immediate
  toggle under Reduce Motion.
- Local verification for the #121 merge and desktop parity update uses the
  focused SwiftPM filter below, `swiftc -parse` for touched app and UI-test
  sources, `tests.test_copy_keys_in_pin` and `tests.test_design_lint`. All
  exited 0, with 235 Swift package tests and 18 Python tests passing. The
  first package run exposed three assertions that assumed every lineup row
  could name the chip or be selected. They now check the announcement's
  read-only behavior.
- The public outbound guard runs against the committed head. The coordinator
  owns the hosted app build and runtime verification.
  - `app_tests` uses `PhoneModelPickerCopyTests HomeChatsWave3StateTests TimelinePaginationPublicationTests AccountConnectionsStateTests`.
  - `swift_filter` uses `AccountConnectionsTests|AgentHomeContractTests|ChatSearchTests|ModelChoiceDestinationContractTests|ModelPickerPreferencesTests|PhoneModelPicker(Cleanup|Projection|Sections|Status)Tests|PhoneSubscriptionModelsTests|PhoneWork(PickerFace|Selection)Tests|WorkPlanReadinessTests|ManagedModelPickerStateTests|ModelWriteRequestsTests`.
  - The UI classes for the separate UI workflow are `PhoneModelPickerShortlistUITests PhoneModelPickerSettledReadsUITests PhoneModelPickerWorkUITests ChatInfoUITests`.

## Follow-ups

- Promoting the Sonnet announcement or listing additional platform aliases
  needs a separate change to the selectable lineup.

## Review r1 fixes

- **Retired names.** The integration base already rejects retired monikers in
  offers and remembered labels. The settled no-Work path now also uses the
  offer's safe display name when its provider reference cannot supply one.
  With neither name it uses “Loading model…”. The source scan found the
  retired name only in regression assertions.
- **Current Cloud subscription.** A destination and catalog can arrive
  before Work. The saved subscription stays listed and unchecked until Work
  confirms an empty selection or a successful Cloud write acknowledges the
  clear at the active revision. An eligible saved route can be explicitly
  chosen while unchecked. A retained destination after an unavailable
  refresh supplies only a remembered name to the composer and assistant
  card. The existing Work fence still gates effort writes.
- **Cloud and Work route identity.** Following desktop's preference for a
  usable Work plan, the default list suppresses a duplicate legacy ChatGPT
  row only when the list shows a selectable Work entry. Saved Cloud routes
  are retained independently of the checkmark or catalog membership. A
  Cloud row being saved stays in the list if its catalog changes.
- **Pending names.** The picker keeps unnamed Atum rows read-only. Both
  dispatch paths check the current named row before calling the existing
  writers, and the conversation can still use the destination fallback with
  a previously learned name.
- **Exact aliases.** The selected offer supplies the row and chip identity.
  A protected Gemini offer keeps its own name and wire alias alongside Luna.
  Only the documented `binh-minh` runtime equivalent falls back to the
  everyday alias when no exact offer or name exists. The alias cache uses a
  new key because older entries could associate a protected name with Luna.
  The per-assistant remembered chip label remains available.

The focused package regressions cover the settled no-Work name, unavailable
destination labels, failed and confirmed Work reads, Cloud write readback,
deduplication during catalog omission and refresh, unnamed Mac and
conversation rows, and the protected offer's encoded wire ID.

The first package run exposed an empty relay fixture that the wire contract
rejects and two Mac section fixtures that needed offer names. After those
fixtures were corrected, the filtered Swift package suite passed all 210
tests. Swift parsing passed for all four edited app sources. The pinned
copy, design lint and iOS project source checks passed all 24 Python tests.
App build and UI runtime coverage remain with the coordinator's hosted lane.

- `app_tests` uses `PhoneModelPickerCopyTests AccountConnectionsStateTests`.
- `swift_filter` uses `AccountConnectionsTests|AgentHomeContractTests|ModelChoiceDestinationContractTests|ModelPickerPreferencesTests|PhoneModelPicker(Cleanup|Projection|Sections|Status)Tests|PhoneSubscriptionModelsTests|PhoneWork(PickerFace|Selection)Tests|WorkPlanReadinessTests|ManagedModelPickerStateTests|ModelWriteRequestsTests`.
- The UI classes are `PhoneModelPickerShortlistUITests PhoneModelPickerSettledReadsUITests PhoneModelPickerWorkUITests PhoneModelPickerVisualsUITests ChatInfoUITests`.

## 2026-11-30 hosted shortlist UI test

- Hosted UI run `46284161779` reached the short-list capture and tapped
  “Show all models” on `c6fcdd0f`. Its first post-tap `label` read failed to
  resolve `phone.model.show-all`. The added rows push the disclosure below the
  lazy `List` viewport. `showsAll` keeps the disclosure in the list even after
  the hidden count drops to zero.
- The `many` fixture has no eligible Work rows and its saved GPT-6.1 is already
  first in the relay catalog. After the `-900k` alias is filtered, the shortlist
  holds back two ChatGPT rows and one OpenCode Go row. Desktop supplies the
  relay and alias rules. The three-per-provider shortlist is phone-first.
- The UI test reuses its scroll helper to reveal the footer after expanding,
  checks that it exists before polling its “Show fewer models” label, and
  scrolls back toward the newly listed GPT-5.6 Codex row. The picker and its
  accessibility identifiers are unchanged.
- Local verification passed all 94 `PhoneModelPicker` Swift package tests and
  Swift parsing of the edited UI test. Simulator execution is pending the
  coordinator's hosted UI run.
