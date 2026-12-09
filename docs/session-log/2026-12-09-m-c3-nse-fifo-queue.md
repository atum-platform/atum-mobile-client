# M-C3: bounded FIFO queue for notification-extension fetches

Branch `fix/v1012-mc3-nse-fifo-queue`, base `origin/main` (`f97017b3`).

## Problem

`MatrixNotificationFetcher.fetch` rejected any overlapping fetch with
`guard !busy else { throw .fetchBusy }`. Two or three pushes arriving within a
second or two in the same extension process all but the first fell back to the
generic "New message" alert.

## Change

- `ios/Sources/AtumChat/NotificationFetchGate.swift` (new, pure Swift, no SDK):
  `public actor NotificationFetchGate`. One holder at a time; later callers
  wait in arrival order, up to `maxWaiters`; a full queue throws `Full` at once.
  A waiter whose task is cancelled (already cancelled on entry, or while
  queued) leaves the queue and throws `CancellationError`; the continuation is
  resumed exactly once because both `enqueue` and `cancel` run on the actor.
  Release hands the slot straight to the oldest waiter (`busy` stays set), so
  no newcomer can jump the queue. A waiter cancelled after being handed the
  slot is caught by the `checkCancellation` in `run`, which releases again.
- `ios/Notifications/MatrixNotificationFetcher.swift`: the fetch body moved to
  `private static func fetchOnce`; `fetch` runs it through
  `NotificationFetchGate(maxWaiters: 4)` and maps `Full` to the existing
  `NotificationFallbackReason.fetchBusy`. Still at most one SDK `Client` alive
  at a time, and each admitted request builds a fresh client as before, so the
  24 MB extension memory ceiling is unchanged. Waiters hold no SDK state.

## Deadline behaviour (checked against `NotificationService.swift`)

Each `didReceive` starts a `PushDelivery` with its own 20 s deadline task.
When the deadline fires, or `serviceExtensionTimeWillExpire` expires every
pending delivery, `PushDelivery.finish` cancels that delivery's fetch task.
A queued fetch therefore leaves the gate when its own deadline passes and the
alert goes out generic (the late `CancellationError` reaches `onFailure` after
delivery, so nothing is logged twice). A holder cancelled mid-fetch throws
through `fetchOnce`, pauses its client, and the gate passes the slot on.

## Decisions

- The gate lives in `AtumChat` so `swift test --package-path ios` covers it;
  the Notifications target already links the `AtumChat` package product, so no
  `project.pbxproj` change. The test file is in `ios/Tests/AtumChat/`, which is
  SwiftPM-only (not referenced by the Xcode project).
- Not done: reusing a warmed `NotificationClient` across queued requests (an
  idea in the whole-system plan). Each request still builds its own client;
  reuse would hold SDK memory between requests and needs an on-device memory
  check first.

## Verification

| Check | Result |
| --- | --- |
| `swiftc -parse -swift-version 6` on the 3 changed Swift files | PASS |
| `swiftc -typecheck -swift-version 6` of the gate for iOS 17 SDK and macOS 13 (Swift 5 and 6 modes) | PASS |
| Swift 6 iOS typecheck of the fetcher's `fetch`/`fetchOnce` wrapper with Sendable stand-ins for SDK types | PASS |
| `swift test --package-path ios -j 2` | PASS: all 5 SwiftPM suites (AtumChatTests 1222, AtumDesignTests 1590, Drive, VoiceNote, Telemetry), 0 failures |
| `NotificationFetchGateTests` repeated 15× | 15/15 PASS (6 tests: FIFO + max concurrency 1, full queue, cancelled middle waiter, pre-cancelled task idle/busy, throwing holder, cancelled holder) |
| `xcodebuild` / `AtumNotificationsTests` / device NSE memory check | NOT RUN: no xcodebuild on the MacBook Air; hosted CI covers the Xcode build. Needs an on-device burst-push check (2–3 pushes in 1–2 s) before release. |
