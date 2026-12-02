# Relay honesty on the phone (fix/relay-honest, 1 Dec)

Owner, 1 Dec: "desktop is honest when a relay conversation has to fallback to
default atum model, and when a relay model is not reachable it shows an error
- but on mobile, i don't see the fallback notify line, nor the error in the
model picker like desktop."

Desktop source of truth: `atum-desktop` main `1675822c`.

## Part 1: the fallback line under the answer

When a plan (ChatGPT or Claude through the owner's Mac, or OpenCode Go) cannot
answer a cloud turn, the cloud agent posts one `m.notice` with an empty body
that replies to the answer and carries `io.atum.presentation`
`{version: 1, code: "subscription_fallback", args: {plan, reason, servedBy}}`
(`atum.agent-turns/1.7`). No Mac-local data is needed.

| Phone | Mirrors (desktop) |
| --- | --- |
| `ios/Sources/AtumChat/SubscriptionFallback.swift` `ChatSubscriptionFallback.parse` | `shared/matrix-subscription-fallback.ts` `matrixSubscriptionFallback`: notice, empty body, `$`-event reply, exact keys, version 1, closed plan and reason sets, the `servedBy` pattern. An unknown reason is rejected, as on desktop. |
| `ChatSubscriptionFallback.why` | `subscription-fallback-line.tsx` `MATRIX_FALLBACK_WHY`: offline / limit (rate_limited) / slow (timeout) / other (every other known reason). |
| `ChatSubscriptionFallback.fold`, called in `Projection.projectedRows` | `matrixFoldSubscriptionFallbacks` (`app.tsx` transcript): the notice is never a row; it marks the same sender's answer it replies to; an answer out of view shows nothing. |
| `ios/App/Chat/SDK/ItemMapper.swift` (parse) | `message.ts` :571, read from the original content of an agent's notice only. |
| `RelayTurnLine.answeredByFallback` and `ios/App/Chat/Views/SubscriptionFallbackLine.swift`, placed in `MessageBubbleRow` | `SubscriptionFallbackLine` (`app.tsx` :1710): one faint line, `COPY.fallbackAnswer`; the plan that could not answer is `COPY.fallbackWhy.*(plan)`. Desktop shows it as a hover tip; the phone shows it in a popover on tap and as the line's VoiceOver value. |

`servedBy` is display correlation only and is never drawn (the retired moniker
cannot leak through it). No price, cost, VND or paid/bonus split is shown.
Desktop does not treat the notice in roster previews or unread counts. Round 3
(below) departs from that on the phone only where the SDK forces it: the
receipt moves onto the hidden notice, and the roster preview steps back past it.

## Part 2: the model picker's unreachable plans

Desktop `model-picker.tsx` :458 `planReadReason` (`readAgentPlans` pending:
`modelsLoading`; settled `null` or no Work read: `modelsUnavailable`) is drawn
as the reason of each relay plan's disabled row (:1278). The phone already
drew its own read lines (`PhoneModelPickerStatus`), but the plans Work reports
on a Mac (`workPlanHandoffs`) said only "Works in Work for now", and with a
Work read present they were hidden altogether while the read was pending or
had failed, leaving nothing or a stale list.

| Phone | Mirrors |
| --- | --- |
| `PhoneModelPickerWorkSelectionState.eligibilityState` | the settling of desktop's `readAgentPlans` (undefined / value / `null`). |
| `PhoneModelPickerProjection.workPlanReadReason` | `planReadReason`: `.loading` while pending, `.notReady` (`modelsUnavailable`) when failed or with no Work read, nil once settled. |
| `PhoneModelPickerList.handoffSection(_:reason:)`, `drawnHandoffs` | the disabled relay pick rows with their reason under each model's name. (Round 1 kept the hand-off line; round 2 removed it.) |

## Strings

None added. `COPY.fallbackAnswer`, `COPY.fallbackWhy.{offline,limit,slow,other}`,
`COPY.modelsLoading` and `COPY.modelsUnavailable` are already in the pinned
catalog in every shipped locale, equal to desktop `model-picker-copy.ts`
(`RelayHonestCopyTests` holds en/vi/ja/zh to the desktop's words).

## Verification

Local swap was above 6 GB, so no `swift test` or `xcodebuild` ran here.
`swiftc -emit-module` of `AtumChat` and `AtumNativeAPI` and `swiftc -typecheck`
of `SubscriptionFallbackTests` and `PhoneModelPickerPlanReadReasonTests`
passed. The App layer is left to the hosted lane check
(`docs/ci-lane-check.md`):

- `swift_filter`: `SubscriptionFallbackTests|PhoneModelPickerPlanReadReasonTests|PhoneModelPickerStatusTests|PhoneWorkPickerFaceTests|PhoneModelPickerCleanupTests|AtumTurnMarkersTests|AccountConnectionsTests`
- `app_tests`: `RelayHonestCopyTests PhoneModelPickerCopyTests`

## Known gaps (round 1)

Closed in round 2 below: `relayNote`, the chip's fallback warning, and the
phone-only "Works in Work for now" line.

## Round 2 (fix/relay-honest-r2, 1 Dec)

Desktop source of truth unchanged: `atum-desktop` main `1675822c`.

### `relayNote`: a settled Work read that greys a plan

| Phone | Mirrors (desktop) |
| --- | --- |
| `PhoneModelPickerProjection.WorkRelayGreyed`, `workRelayGreyed(_:state:)` | `relay-view.ts` `workRelayPickerView`: `unavailable` when the plans are not published (`agentPlans` `null`; on the phone a failed eligibility read, or the read's own `unavailable`), `connect` when the plan is not connected (the read's `connect`, or the plan missing from it). `allow`, `google` and `encrypted` are never produced for a relay pick, so they are not ported. |
| `workPlanReadReason` now returns nil for `.failed` | `model-picker.tsx` :458: `planReadReason` only speaks while `agentPlans === undefined`; a failed read settles to `null` (`agent-plans-store.ts` :201 `failAgentPlansRead`) and the relay rows go greyed with the note instead. Round 1 had mapped a failure to `modelsUnavailable`. |
| `PhoneModelPickerList.handoffSection`, `relayNoteRow` | `model-picker.tsx` :1084 `relayNote` (`relay.greyed[greyed]`), drawn as the section note after the greyed rows (`model-picker-list.tsx` :324 `data-matrix-model-note`), with `relay.fix.connect` as its action (:1390) for `connect`. The rows carry no reason of their own once the read settled, as on desktop (`relayRoutes`, :1086). Connect opens the existing sheet in hand-off mode ("Open Atum on your Mac to connect.", desktop's words on a device without Work). |

### The composer chip's warning after a fallback answer

| Phone | Mirrors (desktop) |
| --- | --- |
| `ChatSubscriptionFallback.latestAnswer(_:agent:)` | `shared/matrix-subscription-fallback.ts` :201 `matrixLatestAnswerFallback`: scan back, a notice is seen before its answer; skip own items, other senders, working lines, deletions (and on the phone rows that are not event content); the latest real reply's fallback, or none. A later reply from the plan clears it. |
| `LiveConversationStore.latestAnswerFallback`, passed to `ComposerModelChoiceButton(lastFallback:)` | `app.tsx` :4142 `lastFallback={matrixLatestAnswerFallback(messages, roomAgent.userId)}`. Nil in a room without exactly one assistant. |
| `ChatSubscriptionFallback.relayReason`, `.workPlan` | `relay-view.ts` `workRelayFallbackReason` (offline/timeout → `mac_off`, rate_limited → `limit`, consent/switch kept, the rest `other`) and `matrix-work-relay.ts` `workRelayNoticePlan`. |
| `PhoneModelPickerProjection.chipWarning` | `model-picker.tsx` :2736 `chipWarning = relayChip ?? (chipDown ? planUnavailable : fellBack ? fallbackWhy : nil)`. A Work plan that answers: greyed first, then `relay.fallback(model, relay.fallbackWhy[reason](plan))` when the latest answer fell back from that plan (`relay-view.ts` `workRelayChip`). A saved cloud plan (ChatGPT, OpenCode Go): `planUnavailable` when it cannot answer, else `COPY.fallbackWhy[MATRIX_FALLBACK_WHY[reason]](provider)` (:2716 `fellBack`). |
| `PhoneModelPickerCopy.chipWarning`, drawn by the chip's existing danger glyph and label | `model-picker.tsx` :2842-2872 (`data-matrix-model-warning`, tooltip). The phone has no hover tip: the words are the chip's VoiceOver label suffix, as round 0's `planWarning` already was. |

`model` in `relay.fallback` is desktop's `workRelayServedByName()` called with
no argument: the everyday model's plain name as this session knows it, else
"Atum". Never `servedBy`, and never a retired moniker (filtered by
`ModelDisplayName.showable`). No price or cost. The phone has no gate, so the
`limit` chip (and turn lines that need the Mac's receipts) stay unported.

### The "Works in Work for now" line is gone

Desktop `docs/work-subscriptions.md` :139: a pending relay read shows neutral
loading copy, never "Works in Work for now"; every plan is a relay plan since
#106, so desktop never draws `picker.inWork` (also
`docs/ports/w4-e6-connections.md`). The phone's hand-off row under each
reported plan is removed. `PhoneModelPickerSettledReadsUITests` now asserts
the Claude rows carry desktop's `planReadReason` words
(`COPY.modelsUnavailable`, this fixture has no Work read) and that neither the
hand-off row nor the "Works in Work for now" words exist.

### Strings

Reused from the pin: `mobileScreensCopy.relay.greyed.connect`,
`relay.chipGreyed.connect`, `relay.fallback`, `relay.fallbackWhy.*`,
`COPY.fallbackWhy.*`, `connections.connect` (equal to `relay.fix.connect`:
"Connect" / "Kết nối").

Not in the pinned export (desktop `relay-copy.ts` has them, but
`mobile-copy.ts` `relay` does not export them), so they are in
`PhoneModelPickerPendingCopy` with desktop's own words, never hand-edited into
`ios/Vendor/AtumDesign` (its digest is pinned to a desktop revision):

| Key | en | vi | ja, zh, zh-Hant |
| --- | --- | --- | --- |
| `src.matrix.mobile-copy.mobileScreensCopy.relay.greyed.unavailable` | Plan unavailable. Connect this Mac to Atum Work. | Gói chưa khả dụng. Hãy kết nối máy Mac này với Atum Work. | English, as desktop shows them |
| `src.matrix.mobile-copy.mobileScreensCopy.relay.chipGreyed.unavailable` | %1$@ unavailable | %1$@ chưa khả dụng | English |

Follow-up for the desktop lane: add `greyed.unavailable`,
`chipGreyed.unavailable` to `mobile-copy.ts` `relay` and re-export; the
pending test (`testAPendingKeyThePinLaterCarriesSaysTheSameThing`) then
proves the wording did not change.

### Verification (round 2)

Swap was 9.4-9.6 GB used, so no `swift test` or `xcodebuild` ran locally.
`swiftc -emit-module` of `AtumChat` and `AtumNativeAPI`, and
`swiftc -typecheck` of `SubscriptionFallbackTests` (+ fixtures) and
`PhoneModelPickerPlanReadReasonTests` passed; every changed App, AppTests and
UITests file passes `swiftc -parse`. `scripts/design_lint.py` OK.
Hosted lane check:

- `swift_filter`: `SubscriptionFallbackTests|PhoneModelPickerPlanReadReasonTests|PhoneModelPickerStatusTests|PhoneWorkPickerFaceTests|PhoneModelPickerCleanupTests|AtumTurnMarkersTests|AccountConnectionsTests`
- `app_tests`: `RelayHonestCopyTests PhoneModelPickerCopyTests`
- UI (`ui-tests.yml`, `only`): `PhoneModelPickerSettledReadsUITests`

### Open questions

- Desktop draws one note in the filtered provider's list; the phone lists all
  providers at once, so each greyed plan carries its own note.
- With a Work plan answering and a saved cloud plan fallback for another plan,
  desktop could still show `fellBack` for the cloud plan; the phone only warns
  about the plan the chip names.

## Coordinator fix (lane check 46682026675)

`SubscriptionFallbackLine.swift`: `hitSlop` lives on `ReaderAvatarMarks` (DeliveryLine.swift:183), not `DeliveryLine`. Renamed the reference; no behaviour change.

## Round 3 (fix/relay-honest-r3, 1 Dec)

Cross-family review of `02af888e`: FIX-THEN-SHIP. Desktop source of truth
unchanged (`atum-desktop` main `1675822c`).

| Finding | Fix |
| --- | --- |
| P1a: a delayed fallback notice left the chat unread. The fold dropped it from the rows, so `ReadPolicy`'s newest event stayed the answer, while the pinned Matrix SDK counts the notice as unread (matrix-rust-sdk `read_receipts.rs` L673-716 at rev `97a1589b`, per the review). | `ChatSubscriptionFallback.fold` now runs after the projection's row filter and leaves the notice's event ID on the event row before it (`ChatItem.foldedNoticeEventID`, never drawn). `ReadPolicy.latestSettledEventID` returns it when that row is the newest, so `ConversationCore.readStep` sees a new latest event and sends the receipt (`.markReadPrivate` lands on the SDK's latest event, the notice; `.markMainRead` names it). Tests: `ConversationCoreTests.testADelayedFallbackNoticeIsReadThoughItDrawsNoRow` (answer read, notice arrives, receipt and fully-read move to `$n`), `SubscriptionFallbackTests.testTheFoldedNoticeStaysTheReadReceiptTarget`. |
| P1b: a failed Work read could show no picker warning when a saved plan's only model was the saved row (`drawnHandoffs` dropped a plan with no model left). | `drawnHandoffs` keeps the plan's section with zero rows; the section draws `relayNote` (failed read: `relay.greyed.unavailable`), or, while the read is pending, the `planReadReason` once as `phone.model.handoff.<plan>.reason`. Mirrors desktop's zero-row note (`model-picker-sections.ts` :196). Scripted `-AtumScriptedPickerReads work-failed,claude-one-model` with `-AtumScriptedWork claude:claude-sonnet-5-5`; UI test `PhoneModelPickerSettledReadsUITests.testAFailedWorkReadStillWarnsWhenTheSavedRowTakesThePlansOnlyModel`. |
| P1c: the chip warning's reason was only in the VoiceOver label. | Desktop draws the danger glyph and puts the words in a hover tip (`model-picker.tsx` :2842 `<Tip label={chipWarning}>`). The phone's glyph is now its own button (`composer.model.glyph`) that opens the same words in a popover (`composer.model.warning`), as the fallback line does; the rest of the chip still opens the picker, and VoiceOver keeps the words in the chip's label (the glyph is hidden from it). Same pinned words; no desktop copy changed. |
| P2: the roster preview could show the empty notice instead of the answer. | `rosterPreview` reads the cached timeline also for someone else's empty `m.notice`; a candidate whose raw content `ChatSubscriptionFallback.parse` accepts is `fallbackNotice`, and the existing cleared-working-line lookback (`replacingClearedWorkingLine`) steps back past it to the answer. An empty notice without the descriptor, or my own, is left as it was. Test: `S2StateTests.testRosterPreviewStepsBackPastATrustedFallbackNotice`. |
| Nit: reply-ID whitespace | `isEventID` uses ECMAScript `\s` (Zs, TAB, LF, VT, FF, CR, NBSP, U+FEFF, U+2028, U+2029), not Unicode `White_Space` (U+0085 is accepted, as desktop's `/u` regex does). Test: `testTheReplyIDFollowsECMAScriptWhitespace`. |
| Nit: `isOne` | Replaced by the shared `jsonInteger` (`AtumTurnMarkers.swift`). |

The roster's trust is the strict parse plus "not my own event": the roster has
no room context naming the agent. A spoofed notice from another member can only
hide itself from the second line; it never draws anything.

### Platform follow-up (out of scope)

Desktop disables relay models when every reporting Mac is offline. The phone's
Work eligibility response carries no per-model or per-machine status, so the
phone cannot do the same; the platform needs to add machine reachability to
the eligibility read before the picker can grey those rows.

### Verification (round 3)

Swap was 9.97 GB used, so no `swift test` or `xcodebuild` ran locally.
`swiftc -emit-module` of `AtumChat` and `swiftc -typecheck` of
`SubscriptionFallbackTests` and `ConversationCoreTests` (+ fixtures) passed;
every changed App, AppTests and UITests file passes `swiftc -parse`.
Hosted lane check:

- `swift_filter`: `SubscriptionFallbackTests|ConversationCoreTests|ReadPolicyTests|ProjectionTests|ProjectionS1Tests|PhoneModelPickerPlanReadReasonTests|AtumTurnMarkersTests`
- `app_tests`: `S2StateTests RelayHonestCopyTests PhoneModelPickerCopyTests`
- UI (`ui-tests.yml`, `only`): `PhoneModelPickerSettledReadsUITests PhoneModelPickerWorkUITests`

### CI fix: pending copy keys (coordinator, 1 Dec)

PR #134's `client` check failed `test_copy_keys_in_pin`: the desktop export
pinned in `ios/Vendor/AtumDesign` does not carry
`mobileScreensCopy.relay.greyed.unavailable` or
`mobileScreensCopy.relay.chipGreyed.unavailable` yet. `PhoneModelPickerCopy`
already reads both behind `design.copy.contains` with desktop's own words as
the fallback, so both keys join the test's `PENDING` set. Remove them once the
desktop export carries them and the phone re-pins. Verified with
`python3 -m unittest tests.test_copy_keys_in_pin` (8 tests pass).

### Merge into r19 (`feat/r19-integration`, 2 Dec)

`origin/main` (RELAY-HONEST #134) was merged into the r19 release candidate.
Both behaviours survive: r19's `turnStatus = nil` gate and main's
`subscriptionFallback` parse run sequentially in `ItemMapper`; `ChatItem` keeps
`turnStatus` plus the three fallback fields. r19 moved the roster preview into
`RowPreview.LatestEvent`, so main's `fallbackNotice` / `hiddenFromTranscript` /
`mayBeFallbackNotice` and the step-back past a trusted fallback notice live
there (`LiveLatestEventPreview` is gone). The picker keeps r19's `planMachines`
and `refreshMachines` plus main's `eligibilityState` (set right after
`planEligibility`, before the Macs refresh). The fallback-notice roster test now
lives in `ClearedWorkingLineTests`. Not compiled locally (no Xcode builds on this
machine); CI is the compiler.

### A slow Mac is not an off Mac (desktop #223, 2 Dec)

Owner bug: the model picker said the Mac was off while both Macs were on; the
cloud Work call had timed out. Ported from atum-desktop PR #223
(`workRelayFallbackReason`, `docs/relay-timeout-copy-1201.md` there):

| `subscription_fallback` reason | Before | After |
|---|---|---|
| `offline` | `macOff` | `macOff` |
| `timeout` | `macOff` | `macSlow` (new, `mac_slow`) |
| `consent_off`, `switch_off`, `rate_limited` | unchanged | unchanged |
| `refused`, `grant_invalid`, `unattended` | `other` | `other` |

`ChatSubscriptionFallback.relayReason` (`SubscriptionFallback.swift`) is the
phone's only derivation of a relay fallback reason; it feeds the composer
chip's `relayFallback` warning (`PhoneModelPickerProjection.chipWarning`).
Desktop's `unreachable` → `other` needs no phone change: the phone's notice
parser has no `unreachable` reason and drops unknown reasons, as desktop's does.
The "Answered with a fallback" line already mapped `timeout` to
`COPY.fallbackWhy.slow`.

Copy: `mobileScreensCopy.relay.fallbackWhy.mac_slow` is not in the pinned
export yet (the pin is hash-locked in `manifest.json`/`atum-design.lock`, so it
is not hand-edited). It joins `PENDING` in `tests/test_copy_keys_in_pin.py`
and `PhoneModelPickerPendingCopy` with desktop's words verbatim: en "your Mac
didn’t answer in time", vi "máy Mac của bạn chưa trả lời kịp"; ja, zh and
zh-Hant repeat the English, as desktop's `mobile-copy.ts` exports them.
`PhoneModelPickerCopy.chipWarning` asks the pin first (`copy.contains`).
Remove the pending entry once the desktop export carries the key and the
phone re-pins. No visual or layout change.

Tests: `SubscriptionFallbackTests` (timeout → `macSlow`),
`AccountConnectionsTests.testASlowMacIsNotCalledOff`,
`RelayHonestCopyTests.testASlowMacHasTheDesktopsWordsInEveryLocale` and
`testATimedOutWorkCallSaysTheMacDidNotAnswerInTimeNotThatItWasOff`.
