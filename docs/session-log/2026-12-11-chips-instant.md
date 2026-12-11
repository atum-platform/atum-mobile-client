# App chat chips: instant render, chips signal, tolerant decode

- **Owner requests (relayed by the Moon coordinator, 2026-12-11):**
  1. "Chips reload on every chat open": the owner saw chips load from
     scratch each time they opened the chat. The web app keeps the last chips
     on screen and refreshes them quietly.
  2. Chips must appear within seconds of an app publishing them. Before this
     change they appeared only on room open, on app foreground, or 750 ms
     after a new bot message.
- **Ship target:** TestFlight v1.0.17.
- **Branch:** `feat/ios-chips-instant`, from `main` `7777beca`.
- **Built by:** Claude Opus 5.5 (implementation sub-agent). Local commit only:
  no push, no PR, no CI, no `xcodebuild`, no simulator. The coordinator
  builds the App target on the Mac mini.
- **App-agnostic:** no app slug and no app-specific code. Rooms are matched by
  the app's declared bot user ID. `testChipsSourcesNameNoApp` now also scans
  the new cache file.

## A. Instant render

**Why chips appeared late.** `AppBotChatChipsController.states` lived only in
memory, so a cold launch started empty. Also, even with state in memory, the
strip and the read waited for `fetchEligible`/`stripVisible`. Those need the
store to confirm the room's members (`chatChipsBotUserID`) and that it is not
encrypted (`roomIsEncrypted == false`), and both arrive after the chat opens.

**Change.**

- `ios/Sources/AtumNativeAPI/AppBotChatChipsCache.swift` adds
  `AppBotChatChipsDiskCache`: one small JSON file per account in
  `Caches/atum-chat-chips/<installation-uuid>.v1.json`.
  - The file is excluded from backup, uses
    `completeFileProtectionUntilFirstUserAuthentication`, and is capped at
    256 KiB, 24 rooms (the most recently saved are kept) and 30 days per room.
  - Each entry holds the slug, room ID, the verified bot user ID,
    `room_was_unencrypted: true`, `saved_at_ms`, and the last response
    (revision, cleared, chips).
  - Chips are written in their wire shape and read back through the same
    validating decoder (`NativeAPI.decode`), so a tampered file cannot get
    past the wire checks.
  - `url` chips are never written, and expired chips are dropped on both read
    and write.
  - A corrupt or foreign file, or one over the size cap, reads as empty and is
    deleted.
  - There are no secrets in it. The account key is the local installation
    UUID, which must match `[A-Za-z0-9-]{1,64}`, so it can never form a path.
- **Reuse check.** I looked for an existing store first. The closest patterns
  are `ChatListSnapshotStore` (one account-scoped JSON file in Caches) and
  `NativeDisplaySnapshots` (delete other accounts' files on activate). Neither
  can store chips: one is typed to room rows, the other to its own slots. The
  new store copies their shape (Codable plus a file, the same file
  protection, retain-only-this-account) and adds no new mechanism.
- **Controller changes** (`AppBotChatChipsController`, in
  `AppBotChatChips.swift`):
  - `beginAccount(_:accountKey:)` still purges memory. The disk cache keeps
    only that account's file; a nil key (sign-out, stranded session, recovery)
    deletes every file. The account's cached rooms are then loaded into
    `states` and `verifiedBots` under the new generation.
    `LiveAppModel.invalidateAppAccount` passes
    `nextInstallationID?.uuidString`, so a relaunch into the same account
    keeps the cache and switching account deletes the old file.
  - `confirmRoom(scope, botUserID:)` records that the live checks verified the
    room. If the bot changed, the old state is dropped first.
  - The room's last read is persisted after each applied read and each
    accepted dismissal, but only for verified rooms. A dismissal that is still
    pending stays memory-only, as before, so the cache never diverges from the
    Shell.
  - ~~A read replaces the chips only when its revision differs.~~
    *Superseded in review round 1 (fix 2):* any served chip set that differs
    replaces the one on screen, at any revision; an identical one is a no-op.
    Nothing is cleared while a read is in flight, and a failed read keeps the
    last good state.
  - `forgetRoom(scope)` (the same as `invalidate`) drops the room's state, its
    verified bot, and its disk entry. `invalidate` from the Shell's
    "not the canonical room" check now also removes the disk entry.
- **Policy** (`AppBotChatChipsPolicy`):
  - `roomEvidence(...)` returns `.verified`, `.unknown`, `.disproven` or
    `.unavailable`, using positive proof only.
    - `.disproven` means the room is known to be encrypted, or the confirmed
      member list is not exactly me plus the expected bot.
    - `.verified` means the store's confirmed one-to-one bot matches and the
      room is known to be plain.
    - Everything else is `.unknown`. A closed store or a thread is
      `.unavailable`.
  - `rendersCached(evidence, cachedBotUserID:, expectedBotUserID:)` is true
    only while the evidence is `.unknown` and the cache verified the **same**
    bot.
  - `StripFacts.cachedRoomEligible` lets `stripVisible` show cached chips in
    that window. A room known to be encrypted still never shows them.
  - `fetchEligible` is unchanged: reads still wait for live verification.
- **App wiring:**
  - `LiveConversationStore.chatChipsRoomEvidence(expectedBotUserID:)` builds
    the evidence from the store's facts. The new observed
    `chatChipsFactsRevision` is bumped in `updateRoomInfo` when the confirmed
    members, agent IDs, catalog bots or kind change, so views re-judge when
    membership is confirmed.
  - `Composer.chatChipFacts` passes `cachedRoomEligible`.
  - `AppBotChatChipsLifecycle`:
    - On live verification it calls `confirmRoom` and then `refresh`.
    - A `DropCheck` runs `onChange(initial: true)` and calls `forgetRoom` as
      soon as the evidence is `.disproven` or the cached bot differs from the
      app's bot.
  - The 30 s `TimelineView` already removes expired chips locally.

**Result.** On open, a room this account verified before shows its cached,
unexpired chips on the first frame. When members and encryption confirm, the
quiet read runs, and the chips change only if the revision moved.

## B. Chips signal (`io.atum.chat_chips`)

**Contract (agreed with Platform, binding).** The room's declared app bot
sends a timeline event of type `io.atum.chat_chips` with content
`{"revision": <positive int>}`, no body and no msgtype, and only in
unencrypted rooms.

**SDK findings.** All citations are `matrix-org/matrix-rust-sdk` at
`97a1589b70bd122c1d66e0d68ea008d8554076a5`. That is the upstream of the
app's `atum-matrix-rust-components-swift` 26.10.15-atum.3-rc3, per the founder
SDK `patches/source.json`.

1. **Timeline: dropped, never rendered.**
   `bindings/matrix-sdk-ffi/src/room/mod.rs` (`timeline_with_configuration`,
   around lines 260–288):
   - `TimelineFilter::EventFilter` runs
     `default_event_filter(event) && event_filter.filter(event)`.
   - `OnlyMessage` also runs `default_event_filter` first.
   - `All` keeps the builder default, which is `default_event_filter`
     (`crates/matrix-sdk-ui/src/timeline/controller/mod.rs:273`).

   `default_event_filter` (same file, lines 289–365) returns `false` for any
   message-like content outside its list (`_ => false`, line 356). A custom
   type such as `io.atum.chat_chips` is ruma's `_Custom`, so it never becomes
   a timeline item in any FFI timeline: not the chat timeline
   (`SDKTimelineSource`, `.eventFilter(.exclude(...))`), and not the roster or
   other timelines (`.all`). So `MsgLikeKind.other`, which `ItemMapper` would
   map to `ContentFact.customMessageLike` (a generic placeholder row), is
   never reached for it. **No app-side timeline filter is needed.** I added
   none, because a new App filter would be untestable without the App build
   and would protect against nothing the SDK lets through.
2. **Unread count: not counted.**
   `crates/matrix-sdk/src/event_cache/caches/read_receipts.rs:673`
   (`marks_as_unread`) counts only `m.room.message`, `m.message`, polls,
   `m.room.encrypted` and `m.sticker`; everything else is `_ => false`. The
   server's default push rules match `m.room.message` and `m.room.encrypted`
   by type, so the server's notification counts do not include it either.
3. **Room-list preview: not suitable.**
   `crates/matrix-sdk/src/latest_events/latest_event/builder.rs:720`
   (`filter_any_message_like_event_content`) handles any other content with
   `_ => filter_continue()` ("not suitable"), so it never becomes the room's
   latest event.
4. **Observing it.** `Room.subscribeToMessageLikeEvents(eventType:listener:)`
   (`bindings/matrix-sdk-ffi/src/room/message_like_events.rs`) registers a
   sync event handler on `AnySyncMessageLikeEvent`, compares the raw `type` at
   runtime (so custom types work), and delivers `RoomMessageLikeEvent`
   (`sender`, `contentJson`, `encryptionInfo`). Events come from sync only,
   not pagination. That is fine, because a read runs on every open. This is
   the SDK-native hook, and the app already uses it for `m.room.message` in
   `TypingController` and for `m.room.redaction` in `LiveMatrixSession` and
   `LocalSearchSource`.

**Change.**

- `AppBotChatChipsSignal.revision(sender:botUserID:eventIsEncrypted:roomIsEncrypted:contentJSON:)`
  is a pure rule. It accepts the event only when the sender is the room's
  confirmed app bot (matched by user ID, never slug), the event is not
  encrypted, the room is not known to be encrypted, the content has no `body`
  and no `msgtype`, and `revision` is an integer token from 1 to 2^53−1.
  Other additive content keys are tolerated, in line with the tolerant decode
  in C. Content over 1 KiB is ignored.
- `LiveConversationStore.observeChatChipsSignals(in:generation:)` is hooked in
  `attach(room:)` next to `startTyping`, for `.appBot` non-thread rooms only.
  It subscribes through `Room.subscribeToMessageLikeEvents`, bridges to the
  main actor with an `AsyncStream`, and is cancelled in `closeTimeline()`
  (`stopChatChipsSignals`). The store publishes `chatChipsSignalRevision`,
  which is the highest revision seen from the confirmed bot.
- `AppBotChatChipsLifecycle` handles `.onChange(of: store.chatChipsSignalRevision)`
  by calling `controller.noteSignal(scope, revision:)`. That ignores a
  revision less than or equal to the last chips revision read (including a
  cached one), and otherwise calls the existing `scheduleRefresh`, so a burst
  of signals makes one coalesced read. It acts only while the room is live
  verified.
- The signal does nothing until Platform emits the event. Unit tests use fake
  events (see Verification).

## C. Tolerant decode

- `AppBotChatChip.init(from:)` and `AppBotChatChipsResponse.init(from:)` now
  use `decoder.openFields()` instead of `c.closed(...)`. Every known-field
  check stays: instance ID, ID, route and start-param patterns, label and
  reply length and single-line rules, `tone`, `expires_at >= 1`, the required
  `profile`, the integer `revision`, the 0–4 source-chip bound, and duplicate
  removal. An unknown `kind` still throws, so `LossyDecodableArray` drops that
  chip.
- The dismiss response (`AppBotChatChipsDismissResponse`) and
  `AppBotChatChipsRevisionMismatch` are open too. Before this, an additive key
  there would have turned an accepted dismissal into a refusal and the chip
  would have reappeared. The manifest's `starter_chips` schema is a separate
  contract and is unchanged.
- `AppBotChatChip` and `AppBotChatChipsResponse` gain `Encodable`, writing
  the wire shape for the cache only.

## Decisions

- **The cache survives a relaunch into the same account.** The spec says to
  purge with every account change. `beginAccount` purges memory on every
  generation. On disk, it keeps only the file of the account now signed in,
  keyed by its installation UUID, and deletes everything on sign-out. A cold
  launch restores the same installation, so its file stays, which is the
  point of the feature. A different installation (account switch or new
  sign-in) deletes the previous file.
- **Reads still wait for live verification.** Cached facts allow rendering
  only, never a Shell read. A disproving fact (encrypted, or a member list
  that is not exactly me plus the bot) drops the room's cache at once.
- **Pending dismissals are not persisted.** This is unchanged. A relaunch
  after an offline dismissal can show that chip again until the next read, as
  before.
- **No app-level timeline filter**, because of SDK finding 1. *Superseded
  in review round 1:* a redacted signal event passes the SDK's default filter
  as a redacted row, so the chat timeline now excludes the exact type.

## Files

- `ios/Sources/AtumNativeAPI/AppBotChatChips.swift`: tolerant decode,
  Encodable, policy evidence and cached eligibility, and the controller's
  cache, facts and signal handling.
- `ios/Sources/AtumNativeAPI/AppBotChatChipsCache.swift` (new): the signal
  rule and the disk cache.
- `ios/App/Chat/Stores/ConversationStore.swift`: room evidence, the facts
  revision, and the signal subscription and listener.
- `ios/App/Chat/Views/AppBotChatChipsStrip.swift`: the lifecycle's confirm,
  drop and signal handling.
- `ios/App/Chat/Views/Composer.swift`: `cachedRoomEligible`.
- `ios/App/LiveAppModel.swift`: the controller cache and the account key at
  `beginAccount`.
- `ios/Tests/AppBotChatChipsTests.swift` (updated) and
  `ios/Tests/AppBotChatChipsCacheTests.swift` (new).

None of the files owned by the transcript lane were touched (`TranscriptView`,
`MessageBubbleRow`, `MessageFoldViews`, `BubbleMeta`, `MessageFold`).

## Verification

| Check | Result |
| --- | --- |
| `swift build --target AtumNativeAPI` | pass |
| `swift build --build-tests` (all package targets) | pass |
| `swift test --filter "AppBotChatChips\|NativeDomainClientTests\|LookPresentationTests"` | 198 tests, 0 failures |
| `swift test` (all six package suites: AtumDesign, AtumChat, AtumDrive, AtumRichText, AtumTelemetry, AtumVoiceNote) | all passed |
| App target (`ConversationStore`, `AppBotChatChipsStrip`, `Composer`, `LiveAppModel`) | **not compiled here** (no `xcodebuild` on the Air, by instruction). The SDK calls were checked against the rc3 bindings (`subscribeToMessageLikeEvents`, `messageLikeEventTypeFromString(s:)`, `RoomMessageLikeEvent.contentJson` and `.encryptionInfo`) and copy the existing `TypingController` listener pattern. The coordinator must build on the Mac mini. |

New tests:

- `AppBotChatChipsCacheTests`:
  - cache round trip through the wire checks, with URL and expired chips
    dropped;
  - per-account isolation and purge on account change or sign-out;
  - path-unsafe keys refused;
  - the room and age bounds;
  - corrupt or foreign files;
  - the signal rule (sender, encryption, body/msgtype, revision token
    validity, additive keys, size);
  - the room evidence table;
  - `rendersCached` and `stripVisible` with cached eligibility.
- `AppBotChatChipsCachedControllerTests`:
  - a verified read is cached and seeds the next run;
  - an unverified room is never cached;
  - cached chips are not blanked during, or after, a failed read;
  - only a different revision replaces the chips;
  - `forgetRoom` drops memory and disk;
  - a different bot replaces the facts;
  - an account switch and a sign-out purge the disk;
  - signals at or below the read revision are ignored, a newer burst makes one
    read, and a signal with no read yet makes a read.
- `AppBotChatChipsTests` updated: additive chip and envelope keys are now
  ignored, and the known-field checks still drop bad chips.

## Left for the coordinator

- Build the App target on the Mac mini (first compile of the App-side code).
- Device check on v1.0.17:
  1. Open an app chat, leave, relaunch, and reopen: the chips should be on the
     first frame.
  2. Once Platform emits `io.atum.chat_chips`, the chips should update within
     about a second of a bot publishing them, and no row, preview or unread
     badge should appear.
- `ios/.build` was deleted after the checks (disk).

## Review round 1 (Sol R1 on `bcd84536`: HOLD, 5 × P1 + 1 × P2)

All five P1s and the user-visible P2 are fixed. The App target still has not
been compiled here. Every new SDK call was checked against the exact pinned
bindings, `atum-platform/atum-matrix-rust-components-swift@b76612d8`:
`timelineEventTypeFromString(s:)` (`ruma_events.swift:3371`),
`TimelineEventCondition.eventType` (`matrix_sdk_ui.swift:1317`),
`Room.subscribeToMessageLikeEvents` (`matrix_sdk_ffi.swift:13963`), and
`RoomMessageLikeEvent.contentJson` / `.encryptionInfo`.

1. **A publish was missed while the chat opened.** Two causes: the sync
   listener registered only after `TimelineController.make`, and a signal that
   arrived before the room was verified was discarded.
   - `LiveConversationStore.attach(room:)` now calls `observeChatChipsSignals`
     at the top, before the timeline is built and before any chips read can
     land. It does this for every non-thread chat, because the kind may still
     be settling.
   - The store keeps a new `AppBotChatChipsSignalLedger`
     (`AppBotChatChipsCache.swift`). It holds the highest revision per sender
     (not me, plain events only, a room not known to be encrypted, at most 8
     senders) from the moment the subscription starts. It is never cleared by
     a reattach.
   - `AppBotChatChipsLifecycle` reads the app bot's held revision by user ID
     (`chatChipsSignalRevision(from:)`). Once the room is verified and the
     first read returns, the `.task` replays it through `noteSignal`. Later
     raises also reach `noteSignal` through `.onChange(of: heldSignal)`.
2. **A dismissal could strand the old chip set.**
   - `RoomState.response` is now always the last chip set a GET served, with
     that GET's revision.
   - An accepted dismissal goes into `RoomState.dismissedAt`
     (instance → answer revision). From that come `dismissalRevision`,
     `knownRevision` (used only as the next dismissal's `expected_revision`)
     and `visibleChips`.
   - The `.dismissed` branch no longer bumps the request token, so it never
     fences or overrides a GET. The old `response.removing(...)` stamping is
     deleted.
   - `apply` replaces the state whenever the served set differs, at any
     revision. A chip with an accepted dismissal stays hidden only while the
     GET predates the answer (`response.revision < answer`). A GET at or after
     that revision is the Shell's word.
   - `noteSignal` compares against the GET revision only, so the signal that
     matches a duplicate-dismiss answer still triggers the read.
   - The cache leaves out chips whose dismissal was accepted.
3. **Back navigation leaked the stream consumer.** `close()` now calls
   `stopChatChipsSignals()`, which cancels the SDK `TaskHandle` and the
   consumer task, so the suspended `for await` ends.
4. **Sign-out from recovery left chip text on disk.**
   - Every `stage = .signedOut(...)` now goes through
     `LiveAppModel.enterSignedOut(_:)`, which calls
     `appBotChatChips.beginAccount(appAccountGeneration, accountKey: nil)`.
     That clears memory and every account's file.
   - This covers five sites: account sign-out, the contextless
     `signOutFromStatus` stranded-session archive, and the three launch paths
     that find no account. No direct `.signedOut` assignment remains.
5. **Room updates left eligibility stale.**
   - `updateRoomInfo` now applies `roomIsEncrypted = true` as soon as the
     update reports it (fail closed).
   - The new `AppBotChatChipsController.reconcileRoomFacts(roomID:ownUserID:confirmedMemberUserIDs:roomIsEncrypted:)`
     purges the room under every scope of the current account, in memory and
     on disk. It does this when the room is known to be encrypted, or when the
     confirmed members are not exactly me plus the bot it was verified with.
     Unknown facts change nothing.
   - `LiveAppModel.reconcileAppBotChatChips(_:)` calls it from
     `openConversation` and `refreshConversationIdentity`, by room ID. So it
     still works after a third member makes the app chat context (and the
     lifecycle's `dropCheck` scope) disappear.
6. **P2: a redacted signal event shown as a placeholder.** The
   `SDKTimelineSource.configuration` filter, which threads inherit, now also
   excludes `.eventType(timelineEventTypeFromString(s: "io.atum.chat_chips"))`.
   Its conditions are evaluated in
   `crates/matrix-sdk-ui/src/timeline/event_filter.rs` (`EventType` matches
   `event.event_type()`, redacted or not).

Optional P2s that are **not done** (deferred): moving cache I/O off the main
actor or coalescing its writes (the file is at most 256 KiB, usually a few
KiB), and strict decoding of the signal (additive keys stay tolerated, as in
C).

Tests added:

- **Fix 1:** `testSignalLedgerHoldsTheBotsHighestRevisionUntilConsumed` and
  `testASignalDuringTheFirstReadStillReadsTheNewerRevision`.
- **Fix 2:** `testADuplicateDismissAnswerNeverStrandsTheOldSet`,
  `testALateDismissAnswerNeverCancelsANewerGet`,
  `testAGetAtTheAnswersRevisionDecidesAndTheCacheDropsAcceptedDismissals`, and
  `testAServedChipSetThatDiffersReplacesItAtAnyRevision` (which replaces the
  old same-revision test).
- **Fix 5:** `testRoomFactsPurgeTheRoomUnderEveryScope` and
  `testKnownEncryptionOrAnotherBotPurgesTheRoom`.

The existing dismiss tests in `AppBotChatChipsTests` now assert
`visibleChips` and `dismissalRevision` instead of a rewritten `response`. The
delayed-GET test now shows that the stale GET lands but keeps the dismissed
chip hidden.

| Check | Result |
| --- | --- |
| `swift build --target AtumNativeAPI` | pass |
| `swift build --build-tests` | pass |
| `swift test --filter AppBotChatChips` | 54 tests, 0 failures |
| `swift test` (all six package suites) | all passed |
| App target (`ConversationStore`, `AppBotChatChipsStrip`, `SDKTimelineSource`, `LiveAppModel`) | **not compiled here**; Mac mini build required |

## Review round 2 (coordinator fix)

Sol R2 on `e0b878a6`: one P1. A signal heard during a slow opening GET started a coalesced read through `onChange`. The lifecycle then replayed the same revision after the first read. If the signal's read was still in flight, the replay scheduled a second GET whose token superseded it, so a good response could be discarded.

Fix (`AppBotChatChips.swift`): the controller keeps `signalInFlight[scope]`, the highest signal revision whose read is scheduled or in flight. `noteSignal` ignores a revision at or below it. The entry clears when that read finishes or fails (a `scheduleRefresh` completion), so a later replay can retry after a failure. It is also dropped with the room's state.

Test: `testReplayingAnInFlightSignalDoesNotStartASecondRead`. `swift test --filter AppBotChatChips` passes 55 tests with 0 failures.

## Silent push rule for the chips signal (Platform request, 2026-12-11)

**Why.** A room set to "All messages" has a per-room rule that notifies on
every event type, so `io.atum.chat_chips` would notify there. The fix is one
account-wide `override` rule, which outranks room rules. Desktop installs the
same rule, and whichever client is first wins.

- **Rule.** Kind `override`, rule_id `atum.chat_chips` (no leading dot:
  `.`-prefixed IDs are server defaults), conditions
  `[{"kind":"event_match","key":"type","pattern":"io.atum.chat_chips"}]`,
  actions `[]`.
- **Adopted, not built.** The pinned FFI
  (`atum-matrix-rust-components-swift@b76612d8`, `matrix_sdk_ffi.swift`)
  exposes `NotificationSettings.getRawPushRules()` and
  `setCustomPushRule(ruleId:ruleKind:actions:conditions:)`.
  - Upstream (`97a1589b`), `bindings/matrix-sdk-ffi/src/notification_settings.rs:754`
    calls `create_custom_conditional_push_rule`
    (`crates/matrix-sdk/src/notification_settings/mod.rs:279`).
  - That calls `RuleCommands.insert_custom_rule`, which issues
    `Command::SetCustomPushRule`, a server `PUT
    /pushrules/global/override/atum.chat_chips`, and then updates the SDK's
    local rule set.
  - `getRawPushRules` returns the `m.push_rules` account data (line 801).
  - No raw HTTP path was needed.
- **Package** (`ios/Sources/AtumNativeAPI/AppBotChatChipsPushRule.swift`):
  `AppBotChatChipsPushRule` holds the shape and `requestBody()`, plus the
  read-first decision `decision(rawPushRules:)`:
  - `install` when the rule is missing, unreadable, or has other content
    (the PUT replaces it);
  - `upToDate` when the content matches, accepting `["dont_notify"]` as the
    older spelling of `[]`;
  - `disabled` when the content matches but someone disabled it. It is left
    as is: a PUT cannot re-enable it, and the person may have chosen it.
- **App.** `ChatChipsPushRuleSetup.ensure(client:)` is in
  `ios/App/Push/RoomNotificationController.swift`, next to the app's other
  `getNotificationSettings()` use.
  - It reads, decides, and writes only on `install`, then returns an outcome:
    `installed`, `up_to_date`, `disabled`, `read_failed` or `write_failed`.
  - It is hooked in `LiveAppModel`'s `matrix.onInitialSyncCompleted`, which
    fires once per Matrix session (sign-in or launch) after the first sync.
  - It runs in `Task.detached(priority: .utility)` and logs through
    `LiveFlowLog.push(.chipsRule, …)` on the main actor. The new `PushStage`
    case is `chips_rule`.
  - It never throws to the caller and never blocks sign-in. A failure is
    logged and retried at the next session.
- **Tests.** `AppBotChatChipsPushRuleTests` (4 tests) cover the rule shape and
  exact body, missing or unreadable rules, a matching rule (also
  `dont_notify`, a bare rule set, disabled), and different content under the
  same ID. `testChipsSourcesNameNoApp` also scans the new file.

| Check | Result |
| --- | --- |
| `swift build --build-tests` | pass |
| `swift test --filter AppBotChatChips` | 59 tests, 0 failures |
| `swift test` (all six package suites) | all passed |
| App target (`RoomNotificationController.swift`, `LiveAppModel.swift`, `LiveAuthDiagnostics.swift`) | **not compiled here**; Mac mini build required |

## Release

Bumped `MARKETING_VERSION` to 1.0.17 in `ios/project.yml` and `project.pbxproj`. v1.0.17 carries this PR (#183) and the message fold polish (#182) to TestFlight.
