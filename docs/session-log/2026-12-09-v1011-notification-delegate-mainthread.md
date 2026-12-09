# v1.0.11 hotfix: notification delegate completes on the main thread (REQ-CRASH-V1010-01)

Branch `fix/v1011-notification-delegate-mainthread`, base `main` (`f97017b3`).

## The crash

v1.0.10 aborted (`SIGABRT`) when a notification was tapped or actioned. All four symbolicated
live reports carry the same stack on a cooperative-pool thread:

- `-[UIApplication _performBlockAfterCATransactionCommitSynchronizes:]` (main-thread assertion)
- `-[UIApplication _updateStateRestorationArchiveForBackgroundEvent:saveState:exitIfCouldNotRestoreState:updateSnapshot:windowScene:]`
- `-[UIApplication _updateSnapshotAndStateRestorationWithAction:windowScene:]`
- `@objc closure #1 in AtumAppDelegate.userNotificationCenter(_:didReceive:)`

`AtumAppDelegate` declared both `UNUserNotificationCenterDelegate` callbacks as
`nonisolated … async`. The compiler's Objective-C bridge for that form runs the method on the
cooperative pool and calls UIKit's completion handler from that same pool once the method
returns. UIKit updates the app snapshot inside the handler and asserts the main thread.

## The change

- `ios/App/AtumMobileApp.swift`
  - Both callbacks are now the explicit completion-handler methods
    (`userNotificationCenter:willPresentNotification:withCompletionHandler:` and
    `userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:`). They only
    unpack the notification and forward to two static helpers, `AtumAppDelegate.willPresent` and
    `AtumAppDelegate.didReceive`.
  - The helpers call the handler exactly once, on the main thread, on every path:
    - Synchronous paths (foreground presentation, the Debug-simulator scripted fixture, a tap
      with or without a usable `room_id`, a stop action with no usable capture ID) run inline when
      the caller is already on the main thread, and on the next main-queue turn otherwise.
    - A queued-capture stop with a valid capture ID runs in a main-actor task and completes only
      after `stopQueuedCaptureFromNotification` returns.
  - `MainThreadCompletion` is a small private `@unchecked Sendable` box whose only way to call
    the block is a `@MainActor` method, so the compiler rejects an off-main call.
  - The helpers take the relay and stop calls as parameters with the live defaults, so tests can
    drive them without a `UNNotification` (which has no public initialiser).
- `ios/AppTests/S2StateTests.swift`: five tests beside the existing push-routing and relay tests.
- `MARKETING_VERSION` `1.0.10` → `1.0.11` in `ios/project.yml` and the two matching lines in
  `ios/AtumMobile.xcodeproj/project.pbxproj`. No other project-file change; `xcodegen` not run.

Behaviour is otherwise unchanged: the same routing decisions, the same relay and stop calls.

## Other async Objective-C delegate methods in `ios/`

No other `nonisolated … async` Objective-C delegate method exists. The remaining `async`
delegate implementations were reviewed and left alone:

- Six `URLSessionTaskDelegate` `urlSession(_:task:willPerformHTTPRedirection:newRequest:)`
  implementations (`AccountDevices.swift`, `RoomThreadsMatrix.swift`, `CompanySpaceMatrix.swift`,
  `CompanyWorkspaceModel.swift`, `LiveMatrixSession.swift`, `AccountDeletionFlow.swift`). These
  classes are not actor-isolated, so they share the bridge shape, but `URLSession` does not require
  its completion handler on the main thread.
- Two `WKNavigationDelegate` `webView(_:decidePolicyFor:)` methods in `SafariView.swift`.
  `WKNavigationDelegate` is `@MainActor`, so the bridge completes on the main actor.

## Verification

| Check | Result | Notes |
| --- | --- | --- |
| `swiftc -parse -swift-version 6` on both modified Swift files | PASS | |
| Extracted-code harness, macOS, Swift 6, `-warnings-as-errors` | PASS | The edited delegate block and the five new tests, copied verbatim by script into a scratch package with stubs for the relay, model and category; 5 tests, 0 failures |
| Same harness, mutation checks | PASS | Each of four seeded faults fails the tests: a second completion, completing before the stop finishes, always hopping when already on main, a dropped completion |
| Extracted code typechecked against the iOS simulator SDK, Swift 6, `-warnings-as-errors` | PASS | Real `UIApplicationDelegate` conformance, Debug and Release flags, plus the tests against the simulator XCTest |
| `swift test --package-path ios -j 2` | PASS | 2,894 tests across the 5 SwiftPM test targets (`AtumChatTests` 1216, `AtumDesignTests` 1590, `AtumDriveTests` 51, `AtumVoiceNoteTests` 21, `AtumTelemetryTests` 16), 0 failures. These do not include the app target |
| `python3 scripts/design_lint.py`; `python3 -m unittest tests.test_design_lint tests.test_scroll_edge_seam tests.test_copy_keys_in_pin tests.test_ios_project_sources` | PASS | |
| `python3 -m unittest discover -s scripts/tests` | PASS | |
| `plutil -lint ios/AtumMobile.xcodeproj/project.pbxproj`; `git diff --check` | PASS | |
| `bash scripts/pre-push-public <base> <head>` | PASS | Base `origin/main` (`f97017b3`), run on the committed head |
| `xcodebuild` (app target, `AtumMobileTests`) | NOT RUN LOCALLY | Not run on the working Mac by policy. The app target and the new tests are compiled and run by hosted CI and the build host |

## Residual

- The new tests have not run inside the real app target yet. The harness compiles the same
  source text, but hosted CI's `AtumMobileTests` run is the first real execution.
- The fix has not been exercised on a device. Confirm on the v1.0.11 build by tapping a message
  notification and by using Stop on a queued-capture notification, foreground and background.
