# Action button voice capture engine

C1 adds the iPhone recording and local queue for the 1.0.1 capture flow. The existing voice-note engine and microphone lease manage both recording policies. The composer still records and encodes up to 120 seconds. Capture records up to 600 seconds, retains its CAF during recording and keeps going when the app enters the background. A microphone interruption, Live Activity dismissal, user stop, or timeout enters the same capture-ID-checked stop method.

Capture encoding reads one second of mono PCM at a time, keeps 100 waveform bins, and writes Ogg pages as it goes. The final granule preserves the original sample count after Opus pre-skip and padding. Received Ogg Opus accepts up to 600 seconds. If AVFoundation cannot open the Ogg directly, the native bridge decodes it to a seekable CAF one packet at a time.

The queue owns the CAF and Ogg. Its App Group directory has after-first-unlock protection, mode 0700, and backup exclusion. An atomic manifest publishes the Ogg only after it is complete. At launch, recovery retries recordings and interrupted encodes from the original CAF. Unreadable files remain available for seven days. A queued original remains until intake and a receipt are recorded, or the account is deleted. Items are bound to the signed-in account, generation and logical device captured at start.

The round-two decision removed the lock probe and the `authenticated` field from local metadata. The controller supplies `toggle(source:)`, `stopAndSend(captureID:trigger:)`, its observable state, and a queue callback. The app integration supplies the current owner, permission/setup navigation and intake acknowledgement. It can map shared intent source and stop values to `CaptureQueue.Source` and `CaptureController.StopTrigger`. The ActivityKit driver takes the shared attributes and content mapping as inputs and exposes launch cleanup for orphan activities. Shared attributes and intent conformance land with the foundation and integration lanes.

## Verification

- SwiftPM streaming coverage lives in the existing `AtumVoiceNoteTests` target. `VoiceNoteEngineTests` also belongs to SwiftPM. Hosted AppTest selection for this lane is `CaptureControllerTests CaptureQueueTests`.
- The app tests cover competing and stale stop triggers, the 600-second timer, interruption and Activity dismissal, short clips, unfinalized CAF recovery, the retention rule, account and device isolation, and 600-second received-message playback.
- The native codec smoke test passed with an exact 28,800,000-frame round trip. The seekable CAF retained the tone in its last 100 milliseconds, and validation rejected the file at a limit one frame below its duration.
- `swift test --package-path ios --filter VoiceNote` used build-volume caches and scratch. It reached compilation, then stalled with 166 of 352 build tasks reported. A second SwiftPM run using only the voice targets also stalled before test execution. Both were stopped after sustained host I/O waits. The local SwiftPM result is 0 executed tests. The nine AppTests were added for hosted execution.
- `python3 scripts/public_guard.py --base origin/main --head HEAD` exited 0 on implementation commit `12bc2744`. `git diff --check` and the Xcode project plist check passed.
- Generated project entries came from XcodeGen 2.46.0. The lane retains only its added references to preserve the baseline project entries. Assembly should regenerate from the combined source configuration.
- Hosted app execution and the physical Action button, locked recording, and memory checks remain part of integration and device acceptance.

- 1 Dec 12:5x UTC (coordinator): hosted lane check 46630028899 (Xcode 26.6) failed in `CaptureActivityDriver.swift:66,72`: ActivityKit `Activity` is not Sendable, so main-actor calls to its async `update`/`end` were rejected. These now go through a nonisolated static hop with an `@unchecked Sendable` call box. Local Xcode 27 does not reproduce the error; the hosted re-check is the evidence.
