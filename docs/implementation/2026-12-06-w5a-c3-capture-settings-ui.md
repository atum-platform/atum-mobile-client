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

## r2: Neon r1 fixes

r2 sits on `72677892` with C2 r2 (`948d3da3`) merged in. The two lanes share no files.

| Neon r1 finding | Fix |
| --- | --- |
| P1 setup labels | Setup rows no longer combine the title and body into one label. The title is a header, carries the done value (`On`) and has the id `capture.setup.<step>.title`. Each body line is its own text with the id `capture.setup.<step>.body`. VoiceOver reads title, guidance and action in order. The UI tests read those ids. |
| P1 overlay activate test | Once the overlay is saving it is no longer a button, so the test reads the label change from `capture.overlay`. It also asserts that no `capture.overlay` button remains. |
| P1 `named(_:agent:)` | When `agent` is nil, `named` first reads K0's `<suffix>.agent=null` key, passing one empty word, as the other `=null` keys do. Otherwise it falls back to the pending `.none` value. |
| P1 queue projection | `project(queue:file:)` now takes a `file` closure that I1 binds to the item's staged recording, for example `try? queue.files(id:owner:).ogg`. A held row with a file shows Share recording (`capture.held.share`). The projection also reads C2's persisted holds from `lastError`: `mediaTooLarge` maps to `.tooLarge` ("Too large to send") and `roomChanged` maps to `.roomChanged` (`receipt.failed`, "Couldn’t file this recording. It’s still here."). Both count only when the item is in `queued`, `uploading` or `sent`. Held items never count as waiting. The new scripted state `held` and the UI test `testHeldTooLargeOffersShareAndDelete` exercise both, and `AppTests/VoiceCaptureSettingsStateTests` covers the projection against a real `CaptureQueue`. |
| P1 busy guards | `run(_:_:)` clears `busy` in a `defer`, after `refresh()` has landed. In the aliases sheet, Return does nothing while a save is in flight. |
| P2 polish | The rules test reveals the footer before it counts the rows. Confirmation buttons and Share recording wrap at accessibility sizes. The held row's actions use `ViewThatFits`, and the card no longer indexes `candidates[0]`. The page posts a VoiceOver announcement whenever `outcomeToken` changes: the error line on a failure, otherwise the new summary. When Reduce Motion turns on, the pulse settles inside a transaction with animations disabled. `VoiceCaptureSettingsModel.summary` hides confirmations answered on this page, so the Settings row updates at once. The scripted host's row reads it. |

**I1 handoff change.** Bind the Settings row to `model.summary`, not `model.state.summary`. Call `project(queue: items, file: { try? queue.files(id: $0.id, owner: owner).ogg })`. `deleteHeld` must also delete held delivery items. `CaptureQueue.deleteUnrecoverable` refuses any item that is not `.unrecoverable`, so a held `mediaTooLarge` or `roomChanged` item needs a queue delete for held items. `CaptureQueue` belongs to C1 and C2, so C3 doesn't add one; that delete is open for I1 or the queue owner. Until it exists, Delete on such a row shows the inline error, and Share still works.

### r2 verification

| Check | Result |
| --- | --- |
| `swift test --package-path ios` | 2,698 executed, 2,698 passed, 0 failed: AtumDesign 1,499, AtumChat 1,115, AtumDrive 48, AtumVoiceNote 20, AtumTelemetry 16. |
| `xcrun swiftc -parse` and `-parse -swift-version 6` | All 10 C3 Swift files, including the new `AppTests/VoiceCaptureSettingsStateTests.swift`, parse cleanly. |
| Scratch `swiftc -typecheck -swift-version 6`, iOS 26 simulator SDK | The four C3 app files and the three UI test files both report 0 errors and 0 warnings. The harness is r1's: thin app stubs, with `CaptureQueue.Item.lastError` added. The AppTests file needs the whole app module, so only hosted Xcode can check it. |
| `python3 scripts/design_lint.py` | OK, with 0 new findings. |
| `git diff --check 948d3da3 HEAD` and `bash scripts/pre-push-public 948d3da3 HEAD` | Both passed. |

## Still open

- Hosted UI execution of both new UI test classes, after the coordinator regenerates the project. XCUITest cannot drive VoiceOver. The activate test proves that the overlay is a single hittable button whose activation stops the capture, and the overlay also declares an explicit `accessibilityAction`.
- The live `Operations` binding and the AppRoot cover (I1), and placing the Notifications row (coordinator or CA).
- CA's K0 import. Afterwards, `CapturePendingCopy` can be deleted once the export carries every key.

## Hosted UI r1 fixes (PR #152 @ `a58ad5e2`)

The first hosted simulator run of the assembled branch failed 8 Wave 5a UI tests. Each cause below was read from that run's step logs and xcresult hierarchy, not guessed. No assertion was removed or loosened beyond floating-point rounding.

| Test | Root cause | Fix |
| --- | --- | --- |
| `VoiceCaptureOverlayUITests.testOverlayIsOneAccessibleButton` | `.accessibilityElement(children: .ignore)` on a SwiftUI `Button` wrapped the Button in a new element. The Button itself stayed in the hierarchy, carrying the joined child ids and its three static texts, so `capture.overlay.timer` existed. | The overlay is no longer a `Button`. It is one plain element: `.ignore`, the label and hint, `.isButton` only while recording, and an explicit `accessibilityAction`. |
| `testAccessibilityActivateStops` | The inner `Button` keeps `.isButton`, and `accessibilityAddTraits([])` cannot remove it, so the cover was still a button after the stop. | Same change. The button trait now exists only while recording. |
| `testOverlayAt320PointsAndAX3` | The cover's accessibility frame spans the full screen (the backdrop ignores the safe areas). Only the inner Button inside the safe area took touches, so a tap at 5 % height (42 pt, under the status bar) did nothing. | The tap gesture sits on the safe-area-ignoring backdrop. The non-interactive words and mic pass touches through to it, so the whole screen stops the capture, as §3.4 says. |
| `VoiceCaptureSettingsUITests.testLiveActivitiesOffShowsItsCard` | The card is the section after the four setup steps, below the fold of a lazy `List`, and the test never scrolled to it. | The test waits for the page, then reveals the card and its Open Settings button before reading and tapping them, like the other page tests. |
| `testQueuedStopCancels` | The 44 pt Stop button's XCUITest frame height reads `43.99999999999994` (floating-point error from converting to screen coordinates). | `VoiceCaptureUITestCase.frameRounding` (0.001 pt, far below one pixel) is the only tolerance. A control that is really shorter than 44 pt still fails. |
| `testFitsA320PointColumnAtAX3` | At AX3, `capture.setup.button` (the Action Button step row) is 751 pt tall. `reveal` stops as soon as the row is hittable, which left it at y = −236. | `revealFully` follows `reveal` with short, held drags until the whole element is inside the list, then the same `assertFullyInside` runs. |

The `WidgetRoutingUITests` fixes are recorded in `2026-12-06-w5a-i1-app-integration.md`.

Pre-existing failures in the same run, not caused by Wave 5a (the branch does not touch Home, the roster, Desk or Bell code, and both tests passed on `main`'s latest hosted run, 47588062114):

- `HomeShellUITests.testRosterAccessibilityAudit` failed the contrast audit on a roster timestamp, "7:37", on the scripted `ScriptedHomeHost`. That host does not use `AppRoot`, so AppRoot's new `.safeAreaInset` is not on this screen. The text is the scripted clock time, so the audited glyphs change with each run.
- `AgentDeskBellUITests.testDeskAndBellInEnglishAndVietnameseLightAndDark` failed in its third of four passes (vi-light), after en-light and en-dark passed the same steps. The desk sheet was gone when More's routines were expected. This is a scroll/sheet timing flake in a 285-second test.

If either repeats on the next hosted run, quarantine it with a tracking entry as `ui-tests.yml` requires.

| Check | Result |
| --- | --- |
| `xcrun swiftc -parse`, default and `-swift-version 6` | All 3 changed Swift files parse. |
| Scratch `swiftc -typecheck -swift-version 6`, iOS 26 simulator SDK | The three UI test files (with a thin `AtumUITestCase` and `ScriptedScenarios` stub) and a stub of the overlay's modifier chain report 0 errors. |
| `python3 scripts/design_lint.py`, `python3 -m unittest tests/test_ios_project_sources.py`, `git diff --check`, `bash scripts/pre-push-public origin/main HEAD` | All passed. |
| Hosted simulator | Not run in this lane (no `xcodebuild`, no push). The coordinator's next hosted run is the evidence. |

## Hosted UI r2 fixes (PR #152 @ `ad35c843`, run 47629881710)

`origin/main` `23622a03` (v1.0.2) was merged first. Conflicts: `AppRoot.init` keeps the shared `LiveCaptureRuntime` model and widget router; `LiveCaptureRuntime` now builds the model with main's `LiveAppModel(copyCatalog:appLanguage:)`. `clearAccountCaches` keeps the widget publisher unbind together with main's bootstrap and `WorkStartupReads` resets. `project.pbxproj` is W5a's XcodeGen output with main's delta applied (`AgentPetStage.swift` removed by #157, `MARKETING_VERSION = 1.0.2`), and it matches `xcodegen generate` except for the checkout-folder group name.

Three tests still failed on hosted CI. Each cause below comes from the run's step logs.

| Test | Root cause | Fix |
| --- | --- | --- |
| `VoiceCaptureOverlayUITests.testOverlayIsOneAccessibleButton` | Only `capture.overlay.timer` leaked. `limit`, `instruction` and the instruction text were already absorbed. The timer is the one text inside a `TimelineView`, and its content escaped the overlay's `.accessibilityElement(children: .ignore)`. | The `TimelineView` is `.accessibilityHidden(true)`. The time is visible on screen, and VoiceOver reads the single "Stop and send" element. |
| `testAccessibilityActivateStops` | After the stop, the label changed to Saving, but `app.buttons["capture.overlay"]` still matched. On iOS 26, `accessibilityAddTraits(isRecording ? .isButton : [])` does not drop a trait that was added earlier on the same element. | `OverlayAccessibility` is a branching modifier. While recording, the element is `.isButton` with a hint and an activate action. After the stop, it is a different plain element with the same `capture.overlay` id and label, and `.isButton` removed. Taps still go to the backdrop, so `testTapAnywhereStopsAndSendsOnce` and `testOverlayAt320PointsAndAX3` are unchanged. |
| `VoiceCaptureSettingsUITests.testFitsA320PointColumnAtAX3` | `revealFully`'s drags swung ±71.7 pt between "bottom below the list" and "top above the list". The four-sentence privacy footer (about 330 characters, footnote at AX3, 320 pt column) is about 40 pt taller than the whole list, so no scroll position can show all of it. | The footer renders one `Text` per sentence, using Foundation `.bySentences` (UAX #29, so `。` ends a sentence too). The texts sit in a `capture.privacy` container (`children: .contain`) with ids `capture.privacy.0…3`. The test reveals each sentence and runs the same `assertFullyInside` on it. The longest English sentence is about 380 pt tall at AX3. `testPrivacyFooterSplitsIntoSentences` (AppTests) covers the split. |

The copy itself is unchanged. The desktop-owned string is split only when it is drawn.
