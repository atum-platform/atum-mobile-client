# W4-AF phone model picker cleanup

Owner, 29 Nov, after installing TestFlight r13 (client main `2077449`):

1. Moniker names like the retired default model's still showed on Atum's rows,
   the composer chip and the card's Model row. The chip also flashed the
   moniker and then switched to the real model.
2. A second ChatGPT list showed names with raw size suffixes ("…900K").
3. The picker listed every model instead of a short list by priority.

Built on W4-AE (`feat/w4-ae-picker-refresh`, PR #121). Selection and write
semantics are unchanged: Work rows write `work_selection_set` only; cloud rows
write the 1.1 offer or the 1.3/1.4/1.5 destination with the same fences.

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

- `ManagedModelLineup` keeps only the two served wire aliases and their
  taglines. The announced third row is gone. Atum's rows are named only by the
  offer, the same way desktop #186 (`fix/retire-moniker`, `matrixPlainModelName`)
  does it: `ManagedModelOffer.name` takes a served alias's plain name from
  `providerModel` ("openai/gpt-6-luna" → "GPT-6 Luna"). The offer's
  `displayName` is not read for those aliases, because it still carries the
  moniker. Other aliases keep the server's own name. `ManagedModelNames`
  merges the offer's names with names an earlier read left behind.
- An Atum row with no name yet has `namePending` set. The list draws
  "Loading model…" with the row's tagline, never a built-in name.
- `ModelNameMemory` keeps each alias's last plain name and each assistant's
  last real chip label in `UserDefaults`, so they survive a relaunch as on
  desktop #186. It stores model names only, keyed by account and assistant
  principal (`faceKey`). A label kept from an earlier launch is drawn without
  a mark until a read answers.
- `PhoneModelPickerProjection.shownChip`. A Work model shows as soon as it is
  read. A pick shows at once. A cloud face waits until every read of the first
  load has settled. Until then the chip and the card's Model row show the
  assistant's last real face, or "Loading model…".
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

Three new pending keys, localized in en, vi, ja, zh-Hans (`zh`) and zh-Hant in
`PhoneModelPickerPendingCopy`:

- `src.matrix.model-picker-copy.COPY.showAllModels` (phone-first; desktop has no short list)
- `src.matrix.model-picker-copy.COPY.showFewerModels` (phone-first)
- `src.matrix.model-picker-copy.COPY.modelLoading`: desktop #186's own words
  ("Loading model…"), which desktop has not exported yet

`COPY.taglineFlagship` is no longer used. The pinned `Localizable.xcstrings`
carries no moniker string, so no exported key has to be removed for the phone.

## Desktop parity (atum-desktop `origin/main` c013e691, read only)

- Desktop main still has the moniker (`MATRIX_MODEL_LINEUP`, `atumChipName`)
  and the announced flagship row. Desktop #186 (`fix/retire-moniker`,
  f42db72a, open) removes both. The phone follows #186: names come from
  `providerModel`, the last names persist, and "Loading model…" shows when
  nothing is known.
- Desktop has no short list. It draws the full list.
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
  because its pending list still named the retired `COPY.taglineFlagship`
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
- Local checks passed for the copy gate, design import, design lint and
  Swift source review. The public outbound guard runs against the committed
  head. Swift build and runtime verification use the hosted lane check.
  - Set `app_tests` to `PhoneModelPickerCopyTests HomeChatsWave3StateTests TimelinePaginationPublicationTests AccountConnectionsStateTests`.
  - Set `swift_filter` to `AccountConnectionsTests|ChatSearchTests|PhoneModelPicker(Cleanup|Projection|Sections)Tests|PhoneSubscriptionModelsTests|PhoneWorkPickerFaceTests`.

## Follow-ups

- The platform now offers more Atum aliases (Sonnet 5.5 in its short list,
  more under "show more"). The phone still lists only the two served aliases;
  drawing the rest is a product decision and changes the selectable set.
