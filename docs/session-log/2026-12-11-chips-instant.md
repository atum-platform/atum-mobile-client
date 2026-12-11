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
  - A read replaces the chips **only when its revision differs**. A
    same-revision read keeps what is on screen. Nothing is cleared while a
    read is in flight, and a failed read keeps the last good state.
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
- **No app-level timeline filter**, because of SDK finding 1.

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
