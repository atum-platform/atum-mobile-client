# Bot API 1.3 composer nudge chips (iOS, Stage A3-M)

Branch `feat/bot-api-1-3-chat-chips-ios`, base `main` `310579f2`. Implements the iOS client of
`atum.bot-api/1.3` / `atum.chat-chips/1` composer chips. The contract is `atum-platform` `main`
`c853a3aed`: `packages/protocol/src/bot-api-chips.ts`,
`packages/protocol/conformance/bot-api-chips-v1.json`, and the Shell routes in
`apps/shell/src/lib/app-bots/user.ts`. Nothing here names an app: every catalog bot's chips are
read, judged and drawn by the same rules against that app's own manifest.

## Authority

- Chips live only in the Shell's authenticated, revisioned state. The phone reads
  `GET /api/matrix/v1/apps/{slug}/bot/chips?room_id=…` and dismisses with
  `POST …/bot/chips/dismiss` `{ room_id, instance_id, expected_revision }`. It never reads or
  writes Matrix room state and never touches `m.room.power_levels`.
- The workspace (manifest) read always sends `Atum-App-Chips-Profile: atum.chat-chips/1`, so the
  platform adds `manifest.starter_chips` when its emit flag is on.

## Core (`ios/Sources/AtumNativeAPI/AppBotChatChips.swift`)

- **Wire decoding.** `AppBotChatChipsResponse` is closed (`profile`, `revision`, `cleared`,
  `chips`), requires the exact profile, and has at most 4 source chips. Each chip is closed per
  kind (`reply` / `route` / `url`). An unknown kind, an unknown field or an invalid value drops
  only that chip (`LossyDecodableArray`), and duplicate `id`s or `instance_id`s are dropped.
  A `url` chip keeps no URL. A `route` chip validates its fallback `url` as a string and then
  discards it, so no decoded value can fall back to it.
- **Dismiss wire.** `AppBotChatChipsDismissRequest` validates the room ID, the instance ID pattern
  and `expected_revision >= 1`. A `409 { error: "revision_mismatch", revision }` decodes as
  `.revisionMismatch`, not as an error.
- **Starter chips.** `AppStarterChip` / `AppStarterChipList` are closed, with 1–4 chips and unique
  IDs. They are decoded lossily into `AppWorkspaceSnapshot.starterChips`. Absent or invalid means
  `[]` and never invalidates the manifest, so older platforms are unaffected.
- **iOS boundary (`AppBotChatChipsPolicy`, `AppBotChatChipsRouteGate`).**
  - `url` chips never show.
  - A `route` chip (dynamic or starter) shows only when the gate allows it. The gate needs a
    declared manifest route that the signed launch accepts (`supportsLaunch`,
    `session == .required`) and that is not a commerce route (`LinkPolicy.isCommerceRoute`) or the
    catalog `purchase_route_id`. `LiveAppModel` also closes the gate unless the app is linked with
    accepted consent, which matches `openAppRoute`. A route chip opens only through
    `openAppRoute(_:routeID:startParam:)` (signed launch plus the `#atum_start_param` fragment).
    There is no URL fallback.
  - A `reply` chip only fills an empty draft (`LiveConversationStore.pickStarter`). Nothing is
    sent.
  - Chips with `expires_at <= now` are filtered out, and the strip re-judges every 30 s
    (`TimelineView`).
- **Starter rule.** Starter chips show only when there is a read with `revision == 0` and
  `!cleared`, no live chip is showing, and the loaded transcript holds none of my messages.
  Without a read (offline or 503) nothing shows (fail closed).
- **Visibility (`stripVisible`).** Requires a verified one-to-one app bot chat, encryption known
  to be off, and a ready composer (no refusal line, no media cover). The strip hides while any of
  these is active: reply or edit, dictation or the voice-note ledge, a non-empty draft, or
  attachments.
- **Controller (`AppBotChatChipsController`).** Every result is fenced by account generation +
  scope (slug, room) + request token. `beginAccount` (called beside `appAccountGeneration &+= 1`)
  purges states, tokens, coalesced reads and pending dismissals. The dismiss outcomes:
  - **Accepted:** the chip is hidden at once and the Shell is told.
  - **`409`:** the chips are read again, and the dismiss is retried once against the new revision
    if the chip is still there.
  - **Offline or 5xx:** the dismiss is kept pending, scoped to
    `(generation, slug, room, instance)`, and the chip stays hidden. It is re-sent on the next read
    of that room, or dropped if the chip is gone.
  - **Refused:** the chip shows again.
- **Copy.** The only words added are the locked Neon accessibility labels
  (`AppBotChatChipsCopy`): "Suggested actions" / "Gợi ý thao tác" and "Dismiss suggestion" /
  "Ẩn gợi ý".

## Transport (`NativeDomainClient`)

- `appBotChatChips(slug:roomID:locale:)` and `dismissAppBotChatChip(slug:value:)` were added.
- `appURL` / `isAppPath` accept `bot/chips` and `bot/chips/dismiss`.
- `isApprovedURL` accepts exactly one `room_id` query item that is a valid Matrix room ID, and only
  on `bot/chips`. The room ID is percent-encoded to RFC 3986 unreserved characters.
- The `perform` guard allows `bot/chips` only as a bodyless GET and `bot/chips/dismiss` only as a
  POST.
- The header allowlist gains:
  - `Atum-App-Chips-Profile: atum.chat-chips/1`, only on the manifest GET.
  - `Accept-Language: vi|en`, only on the chips GET, so the Shell picks the reviewed route-label
    language from the app language.

## App (`ios/App`)

- `App/Chat/Views/AppBotChatChipsStrip.swift` is new: `AppBotChatChipsContext`, the
  `\.appBotChatChips` environment entry, the `AppBotChatChipsLifecycle` modifier and the
  `AppBotChatChipsStrip` view. `ComposerChipRow` is unchanged.
- `Composer.swift` mounts the strip directly above the composer surface, after the mention picker,
  and attaches the lifecycle modifier. Chips are read at these points:
  - when an eligible chat opens (`task(id: scope)`);
  - when the app returns to the foreground (that room is read, then pending dismissals reconcile);
  - once after new bot messages (`latestChatChipsBotRowID` changes, coalesced to 750 ms).
- `LiveAppModel` owns one `appBotChatChips` controller. Its transport is fenced to the signed-in
  generation. `appBotChatChipsContext(roomID:)` builds the scope, bot, gate and starters from the
  app's catalog entry and cached workspace.
- `ConversationStore` gains `chatChipsBotUserID`, the confirmed one-to-one catalog bot of a
  non-thread `.appBot` room (the A2-I fence). It also gains `hasOwnMessages` and
  `latestChatChipsBotRowID`.
- `ChatScreen` / `AppRoot` pass the context through the environment. `project.pbxproj` gains only
  the new view's four entries. The `xcodegen generate` ID churn on `MacCompanionBridgeCard.swift`
  was not kept.

## Verification

- Targeted SwiftPM tests are in `ios/Tests/AppBotChatChipsTests.swift` (decoding, iOS filter,
  gates, starter rules, copy, zero-hardcoding scan, controller) and in an extension in
  `ios/Tests/NativeDomainClientTests.swift` (header negotiation, query encoding, Accept-Language,
  dismiss body and 409, request-free refusals).
- Full `swift test -j 2` (in `ios/`, after `swift build --build-tests`) exited 0: 2,877 tests and 0 failures
  across five targets (1,586 + 1,204 + 51 + 20 + 16). That includes the 32 new chips tests. An
  earlier attempt was cut short by `ENOSPC` while other work filled the shared disk. It was rerun
  cleanly; no files were deleted.
- **Not run on this MacBook Air (per brief):** `xcodebuild` and simulator builds. The App-target
  edits (`AppBotChatChipsStrip.swift`, `Composer.swift`, `ChatScreen.swift`, `AppRoot.swift`,
  `LiveAppModel.swift`, `ConversationStore.swift`) are not compiled by SwiftPM. They need the
  hosted iOS build, or a Mac mini build-for-testing, before merge.

## Known limits and follow-ups

- **"Reconnect".** It is approximated by the foreground transition and the next read of the room.
  There is no network-reachability trigger.
- **`hasOwnMessages`.** It reads only the loaded transcript. The Shell's `revision == 0` gate is
  the second fence for long histories.
- **Membership changes.** `ConversationStore.info` is observation-ignored, as with the A2-I reply
  fence. A late membership confirmation reaches the strip on the next view update.
