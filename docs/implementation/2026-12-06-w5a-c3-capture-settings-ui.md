# Wave 5a C3: capture settings, overlay and scripted host

C3 builds on C2 commit `397dafaf4dc38d4eda4613eb64af547c0df74c43` (W1, F0, C1 and C2), on the 1.0.2 train, in branch `feat/w5a-capture-settings-ui`. The specs are `docs/plans/phone-wave5a/action-button-voice.md` §3.4–§3.6 and §5 (r3), and `widgets-voice-lanes.md` §2 C3 in platform `origin/main`.

## What landed

| File | Content |
| --- | --- |
| `ios/App/Account/VoiceCaptureSettings.swift` | The `VoiceCaptureSettingsState` value type. It has projections from `CaptureJob`, which supply commands and confirmations, and from `CaptureQueue.Item`, which supply the waiting, recovered and held counts. The file also contains `VoiceCaptureConsent` (per-account routing consent), the `@Observable` `VoiceCaptureSettingsModel` with its typed `Operations` seam, `VoiceCaptureSettingsRow` (On, Set up, {n} waiting to send, {n} need your OK), `VoiceCaptureSettingsPage`, `VoiceCaptureConfirmationCard`, `VoiceCaptureAliasesSheet` and `VoiceCaptureMicBadge`. |
| `ios/App/Capture/VoiceCaptureOverlay.swift` | A full-screen tap-to-stop overlay. The whole screen is one `Button` and one accessibility element, with the label `la.stopSend`, the hint `overlay.instruction`, the button trait and an explicit accessibility action. The timer is a 1-second `TimelineView`. It shows the 56 pt figures with monospaced digits, scaled with Dynamic Type and capped at 112 pt, and turns to the warning color from 570 s. The pulse ring stays static under Reduce Motion. The overlay shows saving, then a finished phase for 1.5 s, and then calls `onFinished`. `Phase.init?(CaptureController.State)` maps the controller's state. |
| `ios/App/Capture/CaptureCopy.swift` | `CaptureCopy` reads the export first. `CapturePendingCopy` holds 83 rows in five locales, generated verbatim from atum-desktop `a5168b76` (`feat/phone-widget-capture-copy`, `apps/desktop/shared/matrix-phone-capture-copy.ts`), which is K0's r3 source. The table includes `status.*`, `aliases.*`, `notify.stop`, `rules.queued`, `receipt.uncertain\|cancelled\|stopped` and `notice.*`. `rules.locked` is absent. No value contains price, rate or Proton text. |
| `ios/Sources/AtumChat/Scripted/ScriptedScenarios.swift` | `ScriptedScenarios.voiceCapture = "voice-capture"` and `ScriptedSelection.voiceCapture`. The frozen `ScriptedScenario` enum and `allNames` are unchanged, because this scenario has no chat or roster. Existing scenario tests still enforce those. |
| `ios/App/Debug/ScriptedCaptureHost.swift` | A Debug-only host. `Scripted*.swift` keeps it out of Release. It shows the real row, page and overlay on 12 scripted states, with scripted intake, cancel (200 then 202), decision and alias-conflict routes. Probes report each action to UI tests. |
| `ios/App/AtumMobileApp.swift` | **Checkpoint 1 hunk only.** It selects `ScriptedCaptureHost()` when `AtumScriptedLaunch.selection?.voiceCapture == true`, directly after the `ScriptedHomeHost` branch. |
| `ios/App/Account/AccountSettingsState.swift` | The row hunk adds `AccountSettingsRow.voiceCapture` (`voice-capture`) and the row route `"voiceCapture"` to Notifications with row `.voiceCapture`. No section was added. A new `AccountSettingsSectionID` would break exhaustive switches in `AccountScreen.swift` and `AccountSettingsDetail.swift`, which C3 does not own. |
| `ios/UITests/VoiceCaptureSettingsUITests.swift`, `ios/UITests/VoiceCaptureOverlayUITests.swift` | 20 hosted UI tests. They run against `-AtumScripted voice-capture` and are listed below. |

### Decisions

- **Copy keys.** The full export key is built at run time from `CaptureCopy.prefix` plus the table suffix. `tests/test_copy_keys_in_pin.py` therefore skips it as a prefix, so `PENDING` needs no edit. Once CA imports K0, the export wins without any code change. A `count` phrase reads `<suffix>.one` for one item. A nullable `agent` phrase reads `<suffix>.none` when the owner has no assistant. The generator used `node --experimental-strip-types` to evaluate every leaf with `{name}` placeholders. If K0 changes its desktop source, regenerate the table rather than editing it.
- **Stop outcomes.** `200 cancelled` shows `notice.cancelled` ("Cancelled · saved to Inbox") immediately. A local override holds that result until the next status poll agrees, because the persisted status still says queued until then. `202 stop_requested` shows a spinner until status reports `stopped` (`receipt.stopped`) or `uncertain` (`receipt.uncertain`). An outcome stays visible only for a Stop pressed on this page.
- **Setup marks.** ✓ means done and reads `settings.statusOn` to VoiceOver. ● marks the next step, with the primary button. ○ marks a later step, with a secondary button. The Action button step is text only.
- **Routing consent** is stored per account in `UserDefaults` under a SHA-256 of the user ID. `VoiceCaptureConsent.version(for:)` supplies intake's `routingConsent`.
- **Accessibility.** Every control is at least 44 × 44 pt (Kit capsule buttons and explicit frames). The overlay is one element. Every in-progress, confirmation, header and row layout stacks at accessibility sizes. Only the overlay timer and pulse carry a `design-lint: allow` comment, each with its reason.

## I1 handoff

1. **Checkpoint 1 is committed.** `ios/App/AtumMobileApp.swift` passes to I1 at this commit. Its only C3 hunk is the `ScriptedCaptureHost` branch. I1 adds the `AppDependencyManager`, `BGTaskScheduler`, `CaptureQueue.recover()` and `capture.queued` category registration and leaves that branch in place.
2. **Overlay.** In `AppRoot`, add `.atumFullScreenCover` bound to `VoiceCaptureOverlay.Phase(controller.state) != nil`, and keep the last finished phase until `onFinished` fires. Present it as follows:
   ```swift
   VoiceCaptureOverlay(design: design, phase: phase,
                       stop: { if let id = controller.recordingID { Task { await controller.stopAndSend(captureID: id, trigger: .inAppOverlay) } } },
                       onFinished: { overlayDismissed = true })
   ```
   Clear the dismissed flag on the next `.recording`. The overlay never starts a capture.
3. **Settings row and page.** The live Notifications page is in `AccountSettingsDetail.swift`, which neither C3 nor I1 owns, so the coordinator or CA must place this row there. Put `VoiceCaptureSettingsRow(design:summary:action:)` after the permission row, with `.id(AccountSettingsRow.voiceCapture)`, and push `VoiceCaptureSettingsPage(design:model:)`. The row route `"voiceCapture"` already resolves to that section and row.
4. **Model.** Build one `VoiceCaptureSettingsModel` per live account and replace it when the account changes. Bind `Operations` as follows:
   - `refresh` builds the state from these sources:
     - `AVAudioApplication.shared.recordPermission`
     - `VoiceCaptureConsent.version(for:) == VoiceCaptureConsent.current`
     - the `CaptureRoom` registration (`404` → `.unavailable`)
     - `CaptureActivityDriver.isEnabled`
     - the owned assistants with their aliases
     - `VoiceCaptureSettingsState.project(jobs: delivery.jobs())`
     - `project(queue: queue.items(owner:))`
   - `allowMicrophone` calls `AVAudioApplication.requestRecordPermission`.
   - `allowRouting` calls `VoiceCaptureConsent.grant`.
   - `createRoom` calls `CaptureRoom.ensure()`.
   - `cancel` calls `CaptureIntakeClient.cancel`.
   - `decide` calls `CaptureIntakeClient.decide` and then `delivery.recordDecision(job)`.
   - `setAliases` calls `CaptureIntakeClient.setAliases`. Rethrow `Failure` unchanged so that `capture_alias_conflict` reaches the sheet.
   - `retryNow` calls `delivery.deliver(...)`.
   - `deleteHeld` calls `queue.deleteUnrecoverable`.
   - `openChat` routes to the capture room.
   - `openSystemSettings` opens `UIApplication.openSettingsURLString`.

   Call `model.refresh()` after each status poll.
5. **Home banner.** For the §3.6 banner, use `CaptureCopy.confirmBanner(state.confirmations.count)`.
6. **Notification action.** Use `CaptureCopy.notifyStop` as the localized title for the `capture.queued` Stop action, or take it from the F0 xcstrings catalog when that title must resolve without a `LiveDesign`.

## Verification

| Check | Result |
| --- | --- |
| `swift test --package-path ios` | 2,698 executed, 2,698 passed, 0 failed: AtumDesign 1,499, AtumChat 1,115 (including the `ScriptedScenarios` tests), AtumDrive 48, AtumVoiceNote 20, AtumTelemetry 16. |
| `xcrun swiftc -parse` and `-parse -swift-version 6` | All 9 added or modified Swift files parsed. |
| Scratch `swiftc -typecheck -swift-version 6` against the iOS 26 simulator SDK | Clean, with 0 errors and 0 warnings. It covered the real Kit, `AtumVisualSystem`, `Motion` and `VoiceCaptureAttributes`, plus C3's four app files with thin stubs for the app types. The two UI test files and `AtumUITestCase` were checked separately against simulator XCTest. This is not a build, and hosted Xcode remains the proof. |
| `python3 scripts/design_lint.py` | OK, with 0 new findings against `397dafaf`. |
| `python3 -m unittest tests.test_copy_keys_in_pin tests.test_scroll_edge_seam tests.test_design_lint` | Passed. |
| `tests.test_ios_project_sources` | Expected failure until the coordinator regenerates the project. The four new app files are absent from the generated phases, as are C2's files on `397dafaf`. |
| `git diff --check 397dafaf HEAD` and `bash scripts/pre-push-public 397dafaf HEAD` | Both passed on the C3 commit. |

## Still open

- Hosted UI execution of both new UI test classes, after the coordinator regenerates the project. XCUITest cannot drive VoiceOver. The activate test proves that the overlay is a single hittable button whose activation stops the capture, and the overlay also declares an explicit `accessibilityAction`.
- The live `Operations` binding and the AppRoot cover (I1), and placing the Notifications row (coordinator or CA).
- CA's K0 import. Afterwards, `CapturePendingCopy` can be deleted once the export carries every key.
