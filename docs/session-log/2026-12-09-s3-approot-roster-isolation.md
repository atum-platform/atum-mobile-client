# S3: roster and `AppRoot` observation isolation, with M-C4 (`REQ-MOBILE-SMOOTHNESS-LEAN-01`, v1.0.12)

Branch `perf/v1012-s3-approot-roster-isolation`, stacked on S2a
(`perf/v1012-s2a-root-quick-wins` @ `9dd5a703`). Not pushed; the coordinator assembles, reviews and
opens the PR. `MARKETING_VERSION` and `project.pbxproj` are untouched. `ChatScreen.swift` and the
other S1/S2b files are untouched.

## Why

Every room-list publication (a new message, a preview change, each streaming edit of the open
chat) re-ran `AppRoot.body`, and with it the whole signed-in shell: two full roster builds, the
Home, Team Space and Account presentations, the tab bar, and a new `ChatScreen` value. S3 moves
those reads out of the root so a publication re-runs only the views that draw from the rooms.

## What changed

### 1. `AppRoot.body` no longer reads the room list

`AppRoot` keeps the stage switch, the launch cover, the consent sheet, its own sheets and alerts,
and sign-in. Everything else moved, in `ios/App/AppRoot.swift`:

| New type | Holds |
| --- | --- |
| `RootShell` (struct of references) | `model`, `router`, `design`, the thread coordinators, the listing-hire flow, the legal-link router, the two memos below, and all room routing (`routeRoom`, `requestRoomOpen`, `configureRouter`, `validatePendingPush`, `attemptChatRestore`, `routePendingWidget`, ...). The method bodies are the old `AppRoot` ones, moved unchanged. |
| `RootShellState` (`@Observable`) | `dismissChatPresentationRequest` and `roomlessAppFallback`, which were `AppRoot` `@State` |
| `SignedInShell` | was `product(_:)`: environment values and the router-only `onChange` handlers |
| `RootTabsHost` | `RootTabs`, reading only tab availability and the Team Space badge |
| `HomeTabHost` | `HomeScreen`, `homeActions`, the chat-list snapshot record, the preview subscriptions |
| `TeamSpaceTabHost` | `TeamSpaceScreen` and its action bundles |
| `StoreTabHost`, `AccountSheetHost` | read `model.cachedProductRooms()` themselves; they no longer take `rooms` from the root |
| `LiveChatHost` | was `chatHost(_:roomID:)` |
| `RoomClassificationObserver` | invisible leaf beside the stage content: the classification `.task(id:)`. It is mounted whether or not the shell is, so a cold notification is still validated behind the boot screen |
| `ShellRosterObserver` | invisible leaf under the shell: assistant typing watch, held-notification validation, chat restore retry, share-sheet rooms, notification-extension faces. These ran as modifiers on `RootTabs`; they must run whichever tab is selected, so they are not inside a tab |
| `CaptureOverlayHost` | the capture window's request (see finding 1) |

Hosts take `shell` (plus `account` or `roomID`). `RootShell` holds references only, so SwiftUI
sees an unchanged host and skips it when a parent re-runs.

`RosterStore` is no longer used by the shell. It cached `RosterProjection.project(snapshot)`; the
home memo is that cache now, and the output is identical. The type and its tests stay.

### 2. `ObservedMemo`: one roster build per change

`ios/Sources/AtumChat/ObservedMemo.swift`, 89 lines with comments, over `withObservationTracking`.

- `value` is always what the closure would return now. It is rebuilt only after something the
  closure read has changed.
- A view that reads a value the memo already holds tracks `revision` alone, and `revision` moves
  only when the rebuilt value differs.
- After a change the memo rebuilds on the next main-actor turn and then tells readers. A view that
  reads before that turn rebuilds the value itself and, for that one pass, tracks the inputs
  directly; this keeps reads correct and never mutates observed state inside a view update.
- `reset()` forgets the value and tells every reader.

Three memos:

| Memo | Owner | Readers |
| --- | --- | --- |
| `productRooms()` rows, as `LiveAppModel.cachedProductRooms()` | model | home memo, badge memo, Team Space, Store, Settings, both observers, `chatInfoPresentation` |
| `ShellHome` (Home presentation and roster snapshot) | `RootShell` | `HomeTabHost`, `TeamSpaceTabHost`, `AccountSheetHost`, `ShellRosterObserver` |
| `PhoneTabBadges` | `RootShell` | `RootTabsHost` only, so the bar re-runs when a badge changes, not on every row change |

Invalidation: the model's memo is `reset()` when `liveMatrix` is replaced and when the account in
`context` changes. Sign-out needs no call: `signOutInProgress` is an input, so the rows become
empty by tracking. The model's memo closure holds the model weakly. The shell's closures hold the
model strongly, and the model does not hold the shell, so there is no cycle (tested for the weak
case).

It lives in the `AtumChat` package, not inside `AppRoot.swift` or `LiveAppModel.swift` as the
brief suggested, so that its tests run under `swift test` here and on hosted CI. A package source
file needs no `project.pbxproj` entry.

### 3. `HomeScreen`

- `HomeRosterSections` splits the rows into assistants, chats and requests in one pass per body.
  The roster ran the three filters up to nine times per pass.
- `HomeRowView` is `Equatable` over `(design identity, row, clock minute, isJoining, isSearching,
  has a thumbnail loader)` and the one call site wraps it in `.equatable()`. The minute bucket is
  safe: the row shows a clock time or a day label, and both change only on minute boundaries. The
  thumbnail loader is a closure and is compared only by presence.

### 4. M-C4: bounded parallel reads in `RoomListController`

`BoundedConcurrency.map` (`ios/Sources/AtumChat/BoundedConcurrency.swift`) runs at most `limit`
transforms at once and returns results in input order. `RoomListController.apply` uses it with a
limit of 6. The generation guard is unchanged and still runs after the reads.

## Findings the coordinator should read

1. **The capture overlay also read the room list in `AppRoot.body`.** `captureOverlayRequest`
   reads `model.captureDestinations`, which walks `matrix.rooms`. The plan's audit did not list
   it. It is now in `CaptureOverlayHost`. Without this move the root would still have re-run on
   every publication.
2. **M-C4 has no effect in the shipping app.** The serial loop it replaces is in
   `RoomListController.apply(_:)`, an instance method that only `AppTests/S2StateTests.swift`
   calls. Production uses the static `RoomListController.apply(_:to:)` from
   `LiveMatrixSession.onUpdate` and reads rooms in `LiveMatrixSession.readAndPublish`, which
   already uses a `withTaskGroup` with no limit. The change is correct and tested, but the plan's
   "faster catch-up" will not appear. Whether to bound the production group instead is a separate,
   measured decision; `LiveMatrixSession.swift` was outside this lane.
3. **`LiveChatHost` still re-runs on a room-list publication.** It no longer re-runs because the
   root did, but its own body reads the rooms: `chatInfoPresentation`, `chatHeaderSeed`,
   `appBotPresentation(roomID:)`, `firstRunContext`, `founderIntroPresentation`,
   `privateCosTurnKey`, `aiConsentGatesRoom`, and every `assistant…Actions(roomID:)` through
   `agentForRoom`. `companyChatNotice` and `conversationChat` also read `conversation.snapshot.rows`,
   so they re-run it on each timeline publication. `ChatScreen` is not `Equatable`, so each of
   those passes re-runs `ChatScreen.body`. The plan's gate "50 roster preview changes with a chat
   open: `ChatScreen` 0" is therefore **not met by this slice**; it needs the `ChatScreen:
   Equatable` step deferred to assembly, with those reads moved into `Equatable` value inputs.
   `chatInfoPresentation` now uses `cachedProductRooms()`, so the host no longer builds the roster
   a second time per pass.
4. The S2a base typechecks cleanly in the harness below, which S2a could not confirm.

## Files

`ios/App/AppRoot.swift`, `ios/App/LiveAppModel.swift`, `ios/App/Home/HomeScreen.swift`,
`ios/App/Chat/SDK/RoomListController.swift`, new `ios/Sources/AtumChat/ObservedMemo.swift` and
`ios/Sources/AtumChat/BoundedConcurrency.swift`.
Tests: new `ios/Tests/AtumChat/ObservedMemoTests.swift` and
`ios/Tests/AtumChat/BoundedConcurrencyTests.swift`; additions in
`ios/AppTests/HomeChatsWave2StateTests.swift` and `ios/AppTests/S2StateTests.swift`. No new files
under `ios/App` or `ios/AppTests`.

One existing test changed: `testRoomListControllerReadsOnlyTouchedRooms` compared the order in
which rooms were read; reads in one batch now run side by side, so it compares the sorted reads.
The publication order assertion beside it is unchanged.

## Verification

| Check | Result | Notes |
| --- | --- | --- |
| `swift test --package-path ios -j 2` | PASS | 2,917 tests, 0 failures: `AtumDesignTests` 1592, `AtumChatTests` 1237 (14 new), `AtumDriveTests` 51, `AtumVoiceNoteTests` 21, `AtumTelemetryTests` 16 |
| `ObservedMemoTests` (10) | PASS | Builds once; one rebuild per change and per burst; no rebuild or revision on an unrelated property; revision only when the value differs; a reader that rebuilt is not run twice; follows a replaced input object; reset; owner and memo are released |
| `BoundedConcurrencyTests` (4) | PASS | Input order when later inputs finish first; never more than the limit in flight (gated, not timed); optional results; serial path |
| `swiftc -parse -swift-version 6` on all 10 changed Swift files | PASS | |
| Swift 6 iOS simulator typecheck of `AppRoot.swift`, `LiveAppModel.swift`, `HomeScreen.swift`, `RoomListController.swift` against **all** app sources | PASS | `swiftc -frontend -typecheck -primary-file`, iOS 26 simulator target, with real `MatrixRustSDK`, `AtumChat`, `AtumNativeAPI`, `AtumDesign`, `AtumDrive`, `AtumTelemetry` modules. No diagnostics in the changed code. The one warning in `AppRoot.swift` (`aiConsentAllow`) is on the S2a base too. A planted type error was reported, so the harness does check bodies |
| Same typecheck of the added test code in the two `AppTests` files | PASS | Compiled with the app sources. No diagnostics in the added lines |
| `python3 scripts/design_lint.py` | PASS | No new raw values |
| `python3 -m unittest tests.test_design_lint tests.test_copy_keys_in_pin tests.test_scroll_edge_seam tests.test_ios_project_sources` | PASS | 31 tests |
| `python3 -m unittest discover -s scripts/tests` | PASS | 13 tests |
| `bash scripts/pre-push-public perf/v1012-s2a-root-quick-wins HEAD`, `git diff --check` | PASS | |
| `xcodebuild`, `AtumMobileTests`, UI tests | NOT RUN | Not run on the MacBook Air by policy. The app has not been linked or launched, and the new `AppTests` cases have not executed |

Harness limits: `AtumVoiceNote`, `Sentry` and `Textual` were empty stub modules, so the few files
that use them report errors in the harness; none is a changed file. The package modules were built
without `DEBUG`, which makes `LiveAppModel.init(statusFixture:)` report a missing fixture in the
harness only.

## Not verified, and what to watch on the first device build

- Nothing here was measured. No Instruments run and no body counters exist yet (plan sections 4.2
  and 4.3, Mac mini).
- `ObservedMemo` relies on Observation joining a nested tracked read to the reader's own tracking.
  `testAReaderThatRebuiltTracksTheInputsItself` pins that on macOS; it has not run on iOS.
- The two observers are `Color.clear` leaves in a `.background`. Their `.task(id:)` and `onChange`
  handlers are expected to run as the old root-level ones did. Flows to check: a cold notification
  tap (classification behind the boot screen), launch into the last chat (restore), assistant
  typing dots on Home while another tab is selected, and the share sheet's room list.
- The Home memo reads one input Observation cannot see: the exited-rooms store
  (`exitedPersonalChatRoomIDs`). It is read again whenever the rooms or the saved chat list change,
  which are the moments it decides anything. Before S3 any unrelated root pass also re-read it.
- `ShellRosterObserver` and `CaptureOverlayHost` still run on every publication (each walks the
  rooms once or twice). They are leaves, so nothing below them re-runs.

## Next

1. Assembly with S1 and S2b, then the first whole-app build on CI or the Mac mini.
2. The `ChatScreen: Equatable` step (finding 3), with the closure-capture audit the plan asks for.
3. Decide M-C4's real target (finding 2).
4. Body-count gates and Instruments on the Mac mini.
