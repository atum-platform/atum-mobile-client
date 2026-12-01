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
| `PhoneModelPickerList.handoffSection(_:reason:)`, `drawnHandoffs` | the disabled relay pick rows with their reason under each model's name. The hand-off line to the Mac is kept. |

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

## Known gaps

- Desktop's `relayNote` (a settled Work read whose plan is greyed) has no phone
  counterpart yet; a settled read with no eligible plan shows no line.
- The desktop composer chip's fallback warning (`matrixLatestAnswerFallback`)
  is not ported here.
