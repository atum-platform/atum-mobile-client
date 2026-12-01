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
Desktop does not treat the notice in roster previews or unread counts, so the
phone does not either.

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
