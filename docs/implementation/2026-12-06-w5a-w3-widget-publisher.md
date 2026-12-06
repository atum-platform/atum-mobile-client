# Wave 5a W3 widget snapshot publisher

W3 is based on the reconciled Wave 5a foundation `1c3d76efc27f8ababc98f65b4375a345bc825d8a` for the 1.0.2 train.

The publisher takes a W1 write ticket when it receives a live, authoritative Home observation. The ticket holds the wall-clock observation time. A continuous-clock deadline controls the two-second debounce, so a wall-clock adjustment cannot stretch or shorten the delay. A newer admitted observation replaces queued work and cancels outstanding face rendering. W1 checks the ticket epoch under its cross-process lock before committing.

The foundation names the Home state described in the plan `HomePresentation`. The publisher takes its existing `appIconCount` before filtering or capping rows, so company channels and unpublished rows can contribute. It preserves Home order, skips `hiddenUpgradePredecessors` by room ID, uses the first listing for each valid Matrix room, and publishes at most 24 chats. It maps marks through `Badge.mark(for:)` and uses W1's per-generation room keys. Snapshots and face input project explicit row fields. Preview text and preview sender names stay out of the projection.

The bitmap path uses `HomeRow.avatarSource`, `AtumAvatarCandidateLoader`, and `AtumAvatar`. It renders 56 pt at 3× in light appearance and large Dynamic Type. The store names faces with the `widget-face-v1` prefix, reuses cached bytes, and prunes unused faces in the snapshot commit. Photos that fail to load or exceed the store's 64 KiB PNG limit leave the widget with its identity fallback. A changed observation time refreshes the six-hour freshness deadline. Before comparing snapshots, the publisher applies the W1 whitespace and 64-grapheme name bounds. Identical snapshots preserve their original write time and skip the timeline reload.

## I1 integration

1. Keep one `WidgetSnapshotPublisher` on `LiveAppModel`. Construct it with `WidgetSnapshotStore()` and `WidgetAvatarRenderer(design:loadMatrixThumbnail:)`. Use the existing model thumbnail path with a weak model capture, as the publisher retains the renderer. Handle App Group setup or purge errors through the app's diagnostic path without blocking login.
2. At bootstrap, call `try setAccountGeneration(installation.generation)` when the installation marker is read. Also bind the generation before publishing signed-in state so explicit sign-ins take the same path. Use the installation or runtime ticket generation UUID that backs `ShareAccount.generation`. Binding preserves a valid stored snapshot for the same generation and purges stale storage on a mismatch. A purge failure leaves the publisher unbound until cleanup is retried.
3. Pass `nil` to `setAccountGeneration` in `clearAccountCaches` and alongside the two bootstrap `shareIntake.clearAccount()` calls for resumed sign-out and missing installation. The call synchronously cancels pending work, purges the store, and requests reloads for Chats and Chat.
4. Add the derived Home `appIconCount` to `HomeSnapshotPublication` equality so changes exclusive to company channels invoke the model. Pass the matching `HomePresentation` to `observe(_:accountGeneration:isAuthoritative:)` behind the same scope, installation, account and authority checks as `recordChatListSnapshot`. Invoke it before the existing saved-row equality early return. The model still owns authority admission and stale-callback rejection.
5. Call `sceneEnteredBackground()` from the model's existing scene handler. It immediately claims a pending observation and cancels the foreground debounce, even before the two-second deadline. It returns the task for the newly started or already running publication. When there is a task, the existing `LiveBackgroundAssertion` pattern can hold the scene background budget until its value completes. The flush uses the original ticket and its `observedAt`. An idle call returns `nil` without writing or refreshing a snapshot.

Widget kind strings match F0's `com.atum.mobile.widget.chats` and `com.atum.mobile.widget.chat`. During coordinator-owned regeneration, discover the two new source files from the existing app and AppTests source directories. The hosted lane selector is `app_tests='WidgetSnapshotPublisherTests'`.

## Verification

| Check | Result |
| --- | --- |
| `swift test --package-path ios` | 2,698 executed, 2,698 passed, 0 failed. AtumChat 1,115, AtumDesign 1,499, AtumDrive 48, AtumTelemetry 16, AtumVoiceNote 20. |
| `xcrun swiftc -parse` and `xcrun swiftc -parse -swift-version 6` | Both passed for the two W3 Swift files. |
| Standalone Swift 6 `WidgetSnapshotPublisherTests` on macOS | 18 executed, 18 passed, 0 failed. The harness compiled both W3 sources with the real AtumChat and W1 modules, extracted Home model declarations, and used macOS SwiftUI with app-view and UIKit shims. The run covers cancellation of an already-sleeping debounce, a mid-debounce background flush, idle backgrounding, hidden upgrade predecessors, and duplicate snapshots with bounded names. |
| `python3 scripts/design_lint.py` | Passed. Output matched the archived foundation scan exactly, with zero new findings. |
| `git diff --check 1c3d76ef HEAD` and `bash scripts/pre-push-public 1c3d76ef HEAD` | Both passed. |

The standalone run verifies store and publisher behavior against actual files. Hosted iOS AppTests remain the gate for the real UIKit avatar view and App Group wiring.
