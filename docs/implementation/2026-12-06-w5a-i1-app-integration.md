# Wave 5a I1 app integration

The branch `feat/w5a-app-integration` starts at the approved C3 commit `8bf8a8a07ca01aaa759819bea68806ec2dc9c9ec`. Merge `5f88c854` brings in W3 `8290988b7002b9acde5b18bd8eb98b6a92d734a7`. This is the client integration lane for `W5A-VOICE-WIDGETS` on the 1.0.2 train.

## Behavior

- App Intents, incoming URLs, the notification delegate and background delivery share the live app model. A widget action can wait through launch, binds to the installation generation, and expires 30 seconds after readiness with a 120-second limit from arrival. Router supersedes pending routes on user navigation. Before a room opens, its matching-generation snapshot key goes through the same live roster and company classification checks as a push. A denied or unknown route lands on Home. A widget activation in the current room skips the room-open callback that clears notifications. Ask Atum hands a focus-only action to that room's mounted composer.
- Authoritative Home publications include the total across Home and company channels. The widget publisher sees the publication before the saved-row equality check. Backgrounding flushes with the existing UIKit assertion, and account cleanup purges the snapshot and cancels pending activation.
- Startup recovers the protected queue and ends orphaned Live Activities. The scene presents recording and save progress over any mounted sheet via a scene-local cover. The Island URL stops the matching active capture. The existing shared microphone lease arbitrates composer voice notes and capture. Recording ActivityKit content becomes stale at 570 seconds.
- Voice Capture appears on the Notifications settings page and the confirmation banner opens it directly. The row reads the observable summary, while commands, confirmations and held files come from durable status and queue projections. A held clip can be shared only when its staged Ogg exists and the capture is recoverable. Delete removes the recording, its delivery journal and capture-specific status sidecars, while preserving the polling cursor.
- Delivery uses the live Matrix runtime, the owner and device binding, and account routing consent. A successful Matrix sync recovery or authenticated capture-room catch-up supplies the reconciliation observation. A complete C2 history scan still governs resubmission. App foreground, enqueue, sync recovery and the declared processing task run delivery, poll status and post receipts. The app schedules the next persisted retry and continues polling for active commands. The notification Stop action claims its capture UUID before calling the idempotent cancellation endpoint. A body tap keeps the existing push path.
- The phone caches successful room registration under the installation generation for an already restored offline account. The server independently checks the canonical room on delivery. Spoken aliases are saved locally after a successful PUT because the client contract has no alias read route. Account deletion clears capture data, status, registration, aliases and consent. Unsent recordings remain available to their owner across ordinary sign-out and rebind.

## Verification

| Check | Result |
| --- | --- |
| `swift test --package-path ios` | 2,698 executed, 2,698 passed, 0 failed. AtumDesign 1,499, AtumChat 1,115, AtumDrive 48, AtumVoiceNote 20, AtumTelemetry 16. |
| `xcrun swiftc -parse` and `xcrun swiftc -parse -swift-version 6` | Both passed for all 15 changed Swift files. |
| Standalone Swift 6 XCTest | 15 executed, 15 passed, 0 failed. Included 9 widget navigation and publication tests and 6 capture lifecycle tests. Used real Router, adapter, W1 store, W3 publisher logic, queue, intake client and notification parser with thin platform bindings. |
| Simulator SDK Swift 6 typechecks | Passed for the routing host and router, UI test sources, the ActivityKit driver, and extracted launch, cover and capture lifecycle bindings with app shells stubbed. |
| `python3 scripts/design_lint.py` | Passed with 0 new findings versus public main merge base `2031821f`. |
| `git diff --check` and `bash scripts/pre-push-public 2031821f HEAD` | Passed. |

## I1 r2 capture lifecycle

- A foreground recording or save can open the overlay. Completion stays visible for the usual hold only while the same capture owns the window. The scene's background notification closes the window and clears that ownership even if SwiftUI has yet to update. A capture that completes before its overlay opens has no full-screen completion feedback. New overlay windows inherit the app's appearance override.
- The root observes the current setup request on mount. The shared router consumes each nonzero request once and opens the Voice Capture row in Notifications.
- The notification Stop action releases its in-process claim if cancellation throws so the same ID can be retried. Concurrent requests and repeated requests after a successful cancel still share one dispatch.
- Successful sign-out clears the capture-room cache for the outgoing installation generation, including recovery sign-out when its marker is available. Offline restoration continues to look up the same generation-specific key.

| Check | Result |
| --- | --- |
| `swift test --package-path ios` | 2,698 executed, 2,698 passed, 0 failed. |
| Standalone Swift 6 XCTest | 21 executed, 21 passed, 0 failed across 12 capture lifecycle and 9 widget navigation and publication tests. Platform bindings were stubbed. The standalone sign-out test exercises the scoped cache clear. |
| `xcrun swiftc -parse` in default and Swift 6 modes | Both passed for the 16 Swift files in the cumulative I1 change. The changed overlay and setup observer also typechecked against the simulator SDK with app dependencies stubbed. |
| `python3 scripts/design_lint.py` | Passed with 0 new findings versus `2031821f`. |

The combined sign-out integration test also asserts that sign-out removes a seeded capture-room key. It needs the app test target. Device verification still covers the scene transition, overlay appearance, and cold App Intent launch.

## CA assembly

1. Merge the I1 commit, import K0 copy, then regenerate the Xcode project. Include `ios/Notifications/CaptureQueuedCategory.swift` in the app target as well as the NSE and its tests. App and test source discovery should pick up the I1 files. Keep `ScriptedWidgetRouteHost.swift` Debug-only through the existing `Scripted*.swift` exclusion.
2. Run hosted `app_tests="WidgetNavigationTests CaptureLifecycleTests WidgetSnapshotPublisherTests"` and the `WidgetRoutingUITests` selector. The two new UI tests were typechecked locally and still need simulator execution. Confirm the actual app target and signed extension compile against the pinned Matrix SDK after regeneration.
3. On device, verify cold launch from a widget and from Ask Atum, same-room notification preservation, capture toggle and compact Stop while locked, the 570-second Live Activity warning, the overlay above existing sheets, processing-task delivery and a real decrypted queued notification Stop. F0's shared toggle currently declares dynamic foreground support and returns its result without explicitly requesting continuation. Confirm the signed-out and missing-setup paths at Gate V1, where the intent itself may need to request foreground continuation.

## Hosted UI r1: widget routing tests (PR #152 @ `a58ad5e2`)

Both `WidgetRoutingUITests` failed at their second URL. The hosted run's recording and failure hierarchy show why. `XCUIApplication.open(_:)` sends the simulator to the Home Screen and cold-launches Atum with the URL, so the restored session the test had built was gone, and the host was back at Restore session with Widget route held. The router and `AppRoot` were not at fault; the cold-launch path the first URL tests passed.

The tests now deliver every URL meant for the running app through `XCUIDevice.shared.system.open(_:)`, which activates the existing process as a widget tap does. The helper taps SpringBoard's Open confirmation if one appears, and asserts that the app is running in the foreground. The first URL in `testChatURLReceivedDuringBootAndHomeURLReturnToRoster` still uses `app.open`, because a cold launch with the URL is the "received during boot" case. Every assertion is unchanged. A relaunch would still fail them, because a fresh host has no `widget.scripted.room`.
