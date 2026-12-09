# v1.0.12 S2b: transcript scroll and streaming at 120 Hz

`REQ-MOBILE-SMOOTHNESS-LEAN-01`, slice S2b (Transcript Scroll & Streaming 120 Hz). Branch
`perf/v1012-s2b-transcript-streaming`, stacked on S1 (`perf/v1012-s1-typing-composer` @ `6f5e82a4`).
No version bump, no new Swift files, no `project.pbxproj` change. Plan:
`plan-mobile-smoothness-lean-20261209.md` §1 #2/#3, §2 `S2b`, §4.1.

## Problem

- **Every row re-rendered on every transcript pass.** `TranscriptView.withRowInteractions` wrote three
  fresh closures into `\.chatRowInteractions` each pass. `MessageBubbleRow` reads that key, so
  `.equatable()` on `ChatRowView` protected nothing, and the stack is eager, so that meant the whole
  loaded history. Each row then re-ran `MarkdownBlocks.blocks`, a second walk for `links`, fold
  measurement, speech strings and time formatting. `NativeRichText` did the same with a fresh
  `\.openURL` closure per row.
- **Each timeline publication cost many O(rows) passes on the main thread.**
  - The store deep-compared `[String: AttributedString]` parse maps.
  - `ChatScreen.body` read `snapshot.rows` four times (the app-bot projection input, which also
    restarted a detached `.task(id:)` per token in every chat, `isEmptyChat`, `agentWorking`,
    `hasCompletedFirstAssistantReply`) plus `snapshot.generation`.
  - `TranscriptView` re-filtered the rows and recomputed `growingIDs`, the seen slot and the bot
    reply row. It also deep-compared `store.snapshot` and allocated `rows.map(\.id)` for two
    `.onChange` keys.
  - `SendFailureHaptic` deep-compared the snapshot too.

## Design

Native-first. Observation's per-property tracking, `EquatableView`, and the store's existing
set-only-on-change mirror pattern (`sync()`) do the work. The only new reference type is
`ChatRowInteractionsRelay`, which mirrors the existing cached `ChatActions` pattern
(`ChatHaptics.actions(of:)`, `ChatLinkRouter.actions(for:base:)`).

- **Engine** (`ConversationStore.swift`, `TimelineController.swift`):
  - `ParsedBody` now carries `blocks` and `links`, built off the main actor in
    `TimelinePipeline.absorb` together with the parse. Its `==` compares the sources and the
    text. Blocks and links are pure functions of the text, so they are not compared again.
  - `TimelinePipeline` bumps `parsedRevision` only when the parse map changes: an entry parsed,
    replaced or dropped. `TimelinePublication.parsedRevision` carries it, and
    `LiveConversationStore.receive` assigns `parsedBodies` only when the pair
    `(timeline generation, parsedRevision)` changes. There is no main-thread dictionary compare
    any more.
  - New observed mirrors on the store, written only when their value changes:
    - `snapshotRevision` and `rowOrderRevision`. `snapshotRevision` bumps whenever `snapshot` is
      replaced, never on geometry. `rowOrderRevision` bumps only when `transcript.rowIDs` changes.
    - `transcript: TranscriptDerived`: `contentRows`, `loadingEarlier`, `rowIDs`, `growingIDs`,
      the bubble seen slot (`seenSlot(flat:)`) and `botReplyRowID`.
    - `isEmptyChat`, `agentWorking`, and `hasCompletedFirstAssistantReply` (previously a computed
      property over `snapshot.rows`).
  - `refreshRowMirrors()` runs from `sync()` when the snapshot changes, and from `updateRoomInfo`
    when kind or agents change. Pagination changes refresh `isEmptyChat`. A room-info change that
    moves the bot reply row refreshes `transcript`.
  - No streaming-publication throttle. B6/B7 are untouched (§2 `S2b` #3).
- **Views**:
  - **`TranscriptView`**
    - Holds one `@State ChatRowInteractionsRelay`. Its `interactions` and `openURL` closures are
      built once and forward to the handlers each pass sets (`relayHandlers()`, which the body never
      observes). The environment therefore gets the same value every pass:
      `\.chatRowInteractions`, plus a new `\.chatOpenURL` entry.
    - Reads `store.transcript`, or the transcript held still during a drag (`HeldTranscript`, which
      replaces `heldRows`).
    - Keys `.onChange` on `StoreRevisionKey(store, snapshotRevision)` and
      `StoreRevisionKey(store, held?.rowOrderRevision ?? rowOrderRevision)`. The store's identity is
      part of each key.
    - `snapshotChanged` takes the old side from `scratch.lastSnapshot`. `rowsShown` takes it from
      `scratch.positions.order`, and is skipped when the IDs are unchanged.
  - **`NativeRichText`** installs the transcript's `chatOpenURL` when present. Outside a transcript
    it falls back to its own closure, so link routing (`LinkPolicy` through
    `ChatActions.openLink`) is unchanged.
  - **`ChatRowView` / `MessageBubbleRow`** take `parsed: ParsedBody?` in place of
    `parsedBody: AttributedString?`. Bubbles use the pre-parsed `blocks` and `links`. They parse on
    the main thread only when no parse is ready yet, or to paint an open search's matches.
  - **`ChatScreen.body`** no longer reads `store.snapshot`, except inside the agent desk sheet's
    content.
    - It uses the store's mirrors.
    - A private `ChatRowWatchers` leaf in `.background` holds `AppBotNoticeWatcher` and
      `ChatSearchRowsWatcher`. `AppBotNoticeWatcher` is mounted only while the catalog has apps and
      clears its displays when it leaves. Its `.task(id:)` is keyed on only the rows the projection
      can use (a catalog app's notices with app-bot metadata), so its output is identical and a
      streaming token never restarts it. `ChatSearchRowsWatcher` hands search the rows on a new
      generation.
  - **`SendFailureHaptic`** (`Composer.swift`) keys on `StoreRevisionKey(store, snapshotRevision)`.

Accessibility identifiers, scroll anchors, the hold-while-dragging behaviour and visuals are unchanged.

## Tests

All in `ios/AppTests/ChatViewsOptimizationTests.swift` (an existing file):

- `testRowInteractionsRelayKeepsOneValueThatForwardsToTheLatestHandlers`: a value captured earlier
  forwards to handlers set later, including the link opener.
- `testParsedBodyBlocksAndLinksMatchAMainThreadParse`.
- `testThePipelineParsesBlocksAndLinksOffMainAndRepublishesOnlyAChangedParse`: an edit of my own
  message (not parsed) does not invalidate `parsedBodies`. An answer's edit does, with re-parsed
  blocks.
- `testTranscriptMirrorsMatchTheViewsFormerWorkAndCountOnlyTheirOwnChanges`: the mirrors equal the
  view's former computations at open, after an in-place edit, after an arrival and with typing. An
  in-place edit leaves `rowOrderRevision` alone. A geometry-only `handle(_:)` leaves
  `snapshotRevision` and every mirror alone (checked with `withObservationTracking`).
- `testChatScreenMirrorsIgnoreAStreamingTokenThatKeepsThem`.

## Verification (MacBook Air, no `xcodebuild`)

- `swiftc -parse -swift-version 6` on every modified Swift file: OK.
- `swift test --package-path ios -j 2`: exit 0 (XCTest: 1219 tests and 17 tests, 0 failures).
- `python3 scripts/design_lint.py`: OK. The one note is a pre-existing baseline improvement in
  `CompanyWorkspaceViews.swift`, outside this slice.
- `git diff --check`: clean. `scripts/pre-push-public <S1> <head>`: run on the commit.
- Not run locally, by policy: the App target build, AppTests and UI tests. The Mac mini or hosted
  CI runs them. The new AppTests above are compiled for the first time there.

## Follow-ups

- §4.2 body-count gates and §4.3 Instruments runs, on the mini.
- `NoticeRow` still splits blocks on the main thread for notices. Notices are few and short.
  Consider passing `parsed.blocks` when `line == body` if §4 shows it.
- S2c (bounded eager stack, cheaper shadows) stays behind its measured gate.
