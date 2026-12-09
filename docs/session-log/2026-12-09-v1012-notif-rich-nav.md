# REQ-NOTIF-RICH-NAV-01 (v1.0.12 Slice C): notification-tap navigation and NSE timeouts

Branch `fix/v1012-notif-rich-nav`, base `origin/feat/v1012-smoothness-lean`
(`7fe2b240`, already carrying M-C3's NSE fetch queue and REQ-CRASH-V1010-01's
main-thread delegate fix).

## Problems and changes

### 1. Warm notification tap: pop-to-root race (`AppRoot.routeRoom`, `Router`)

With Room A open, a push for Room B ran `prepareRoot(.personal, stagedCold: false)`
→ `router.showHomeRoot()` before `await model.openRoom(B)`. That published
`homeRoomID = nil` (the `SignedInShell` observer could then call
`closeConversation()` on a newly opened B) and started a UIKit pop that the later
`homePath = [B]` write collided with, which could leave the person on the Chats root.

- `Router.beginRoomSwitch(to:)` (new): it claims navigation, dismisses the
  presentation and selects the tab, and leaves the stack alone. Warm `prepareRoot`
  calls it in place of `showHomeRoot`/`showTeamSpaceRoot`. Once `openRoom`
  succeeds, the existing `router.open`/`openTeamSpace` replaces the path in one write.
- If the tab already shows the opened room (a tab return, or a push for the room
  a background tab holds), `routeRoom` only selects the tab. It does not push
  again or jump to latest, and it still clears that room's notifications. A
  cold-staged room still completes through `open`'s same-room path, as before.
- When a room can't open, or the route is superseded while it still owns the tab,
  `routeRoom` now pops to the root whether the open was warm or cold. This keeps the
  S2 rule that a room which can't open lands on the root. When the authoritative
  tab differs from the requested one, the requested tab is popped on a warm switch.
- `SignedInShell` now closes the conversation on a nil `homeRoomID`/`teamSpaceRoomID`
  only if the conversation belongs to the room that was popped. A nil published
  mid-switch never closes the room being opened.
- These invariants still hold: `stagedCold`, `landOnHiddenTeamSpace`,
  `didPopHomeRoom` and `navigationGeneration` cancellation. `showHomeRoot` itself
  is unchanged. It is still the fallback for hidden Team Space and for widgets.

### 2. Notification dropped before the roster syncs (`RoomPushDecision`, `LiveAppModel`)

`pushRoutingReady` is true on a stale cached snapshot or during a reconnect error.
A tapped room missing from `productRooms()` got `.deny`, and the hold was consumed.

- `RoomPushDecision.decide(..., rosterSettled:)`: if the cached list can already
  open the room, it is still allowed at once. If it can't, the tap stays `.pending`
  until the roster settles, and is denied only after that.
- `LiveAppModel.pushRosterSettled` means `roomRosterProvenance == .synced` with
  `liveMatrix.error == nil`. `AppRoot` re-validates whenever it changes.
- `Router.pushRosterHold = 15 s` bounds the wait. `AppRoot` runs a `.task` keyed on
  the held room and on readiness. When it ends, it calls
  `router.expirePendingDeepLinkRosterHold(roomID:)` and validates again, so a
  room that is really missing or revoked is still cleared. The flag resets on
  every new hold, on consumption and on an account reset.
- The widget path keeps its own policy (`rosterSettled: true`, synced-only gate).

### 3. Sheets and covers stayed up on a notification tap (`AppRoot`)

`AppRoot.dismissPresentationsForPushTap(router:model:legalLinks:)` (static, so it
can be tested) closes Settings, the app-content browser, the legal Safari cover and
app onboarding (only while its sheet is up). It also asks the chat and Home to
close their own sheets (`router.dismissPresentation`). `RootShell` adds the
continue-on-computer sheet. It runs at the top of `handlePushRoomIntent`, which
includes the same-room fast path, and again when a held notification validates
(`onValidatedRoom`/`onValidatedColdRoom`, which only push validation calls). The
recovery-key and sign-out sheets and the AI-consent sheet are deliberately left
alone, because closing them has side effects (sign-out, consent bookkeeping).

### 4. NSE timeouts too tight within the 20 s budget

- `MatrixNotificationSession`: `defaultBound` went from 6 s to 10 s, and
  `latestSpendStartDelay` from 3 s to 6 s. Both are now named constants, and the
  doc comment is updated.
- `MatrixNotificationFetcher.requestConfig`: `retryLimit` 1, `timeout` 10 000 ms,
  `maxConcurrentRequests` 2, `maxRetryTime` 10 000 ms.
  `notificationTimeouts`: poll 2, network 8, decryption 8, encryption poll 2,
  encryption network 6.
- `NotificationService`'s 20 s deadline and `serviceExtensionTimeWillExpire()`
  still cancel the fetch and deliver the generic alert.

## Adopt and reuse

No new navigation machinery was added. The fix reuses `NavigationStack` path
replacement via the existing `Router.open`/`openTeamSpace`, the existing
`PendingRoomDecision.pending` hold in `validatePendingDeepLink`, the
`.task`-sleep pattern already used for `coldDeepLinkHold`, and the existing SDK
`RequestConfig`/`NotificationClientTimeouts` knobs. The only new code is one
Router method, one hold flag with its expiry, one model property and one
dismissal helper.

## Tests (added to existing files; no `project.pbxproj` change)

- `ios/AppTests/S2StateTests.swift` (new extension at the end of the file):
  - pending while unsynced, fast allow when cached, deny once settled;
  - a held push that survives an unsynced roster, then routes, or is denied after
    the bounded hold (including stale-timer and reset cases);
  - a warm switch that replaces the path without popping to root (Home and Team
    Space), with a hidden Team Space guard;
  - a warm switch that ends the restore intent and leaves cold staging intact;
  - a push tap that dismisses root presentations.
- `ios/NotificationsTests/NotificationServiceTests.swift`: widened but bounded
  fetcher config.
- `ios/Tests/MatrixCustodyTests.swift`: the session bound and spend cutoff fit the
  delivery deadline (SwiftPM).

## Verification

| Check | Result |
| --- | --- |
| `cd ios && swift test` | PASS: all SwiftPM suites, 0 failures (includes the new `MatrixCustodyTests` case) |
| `python3 scripts/design_lint.py` | PASS (OK; baseline notes only, in untouched files) |
| `xcrun swiftc -parse -swift-version 6` on the changed App/Notifications/test files | PASS |
| `sh scripts/pre-push-public origin/feat/v1012-smoothness-lean HEAD` | PASS (exit 0; paths, ancestry, identifiers, secrets, metadata) |
| `xcodebuild` App/AppTests/NotificationsTests | NOT RUN: no xcodebuild on the MacBook Air. Needs hosted CI or the Mac mini. |
| Device checks | NOT RUN. Before release: (a) Room A open, tap a push for B, B shows; (b) wake from a long sleep, tap a push for a new room, it opens after sync; (c) tap a push with Settings or a browser up, it lands in the chat; (d) rich alert on a slow network. |

## Known risks and follow-ups

- The nil-room close guard compares `conversation.roomID` with the popped room. If
  a stale conversation was never shown in the popped tab, it now stays open until
  the next open instead of closing. That is harmless, and the next `openConversation`
  closes it.
- The roster-hold clock restarts if `pushRoutingReady` flips while waiting. It is
  still bounded once readiness stays stable.
