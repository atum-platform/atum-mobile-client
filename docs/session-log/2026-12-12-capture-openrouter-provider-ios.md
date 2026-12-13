# CAPTURE-OPENROUTER-PROVIDER

December 12, 2026. P1 under `REQ-CAPTURE-DELIVERY-01`. The branch is
`fix/ios-capture-openrouter-provider`, based on `87560549`. It is a local commit only, with no
push, PR, CI or release. The design and behavior are in
`docs/implementation/2026-12-12-capture-openrouter-provider.md`.

## What changed

- `VoiceNoteProvider` gains `openrouter`. Unfamiliar providers still decode to nil, which is
  `.unavailable`. Grants stay per assistant and per provider.
- `LiveDesign.displayName` uses the export's provider key first and falls back to
  "OpenRouter" (`pendingDisplayName`) until the next reviewed pin. The Vendor pin is unchanged.
- Capture transcription consent is a two-step disclosure: check, then confirm that exact
  provider ("Transcribe with OpenRouter?", OK / Not now). It applies in setup and on held rows,
  and the overlay never grants.
- The readiness cache records the provider of each mark and drops it on `.required` or
  `.unavailable`.
- "Try now" runs past the retry deadline only (`ignoreBackoff`). All other gates stay. It
  reports a failed attempt.
- A recorded hold clears the stale journal deadline.

## Decisions

- In-place overlay setup does not grant. When a provider needs confirming, it opens Voice
  capture settings, where the provider is named.
- `retryNow` reports the outcome of the exact pass that served it (`CaptureManualPasses`), not
  `lastPassFailures`. A hold reached by Try now is not counted, because it shows on its own row.
- Cache marks written before this change (no provider) still count as set up offline, so
  locked cold-launch capture keeps working. They are re-checked online once, read only.
- The new delivery regression tests are in the existing `ios/AppTests/CaptureDeliveryTests.swift`
  so that `project.pbxproj` is untouched. The new SPM test file needs no project entry.

## Verification

- `git diff --check`: clean.
- `xcrun swiftc -parse -swift-version 6`: all modified and new Swift files OK.
- `swift test --package-path ios`: 1,655 AtumDesignTests ran with 1 failure. Every other target
  had 0 failures (AtumChat 1,435). The failure is the pre-existing
  `PersonAliasTests.testRequestsCarryNoAssistantOwnerOrTarget`, added in the base commit #189.
  It compares the bytes of two unordered `JSONEncoder` outputs, and a standalone probe shows
  Foundation reorders the keys in 199 of 200 encodes. It is unrelated to this change. All new
  and updated tests passed: `VoiceNoteProviderConsentTests` (5), `VoiceNoteCopyTests`, and
  `VoiceNoteEngineTests.testComposerVoiceNoteAsksForOpenRouterAndNeverReusesAnotherProvidersGrant`.
  `ios/.build` was removed afterwards.
- `python3 scripts/design_lint.py`: OK. `python3 -m unittest tests.test_app_review_hygiene`: OK.
- `xcodebuild` was not run on the MacBook Air (two-Mac policy). The SPM unit tests
  (`AtumChat`, `AtumVoiceNote`) ran and passed. The App target and the AppTests/UITests
  synthetic regression tests (`CaptureOpenRouterUpgradeTests`,
  `VoiceCaptureSettingsStateTests`, the updated `VoiceCaptureSettingsUITests`) are Swift 6
  parse-checked only and await `xcodebuild` execution on the Mac mini or CI.

## R2: Sol R1 review fixes

Branch `fix/ios-capture-openrouter-provider-r2`, one commit on top of `d1e4a9e1`.

- P1, consent bound to the checked assistant: the pending disclosure is a
  `CaptureTranscriptionConsentRequest` (assistant + provider). Confirmation grants only when
  the current target is still that assistant and it still advertises that provider. A primary
  switch between the taps writes zero grants, releases nothing, drops the stale readiness
  mark and asks again about the new assistant. Logic is in the static
  `LiveAppModel.captureTranscriptionConsentStep` so it is tested over a real `CaptureQueue`.
- P1, honest Try now: `CaptureManualPasses` binds each tap to the manual pass that served it
  and keeps that pass's outcome (item failures or a pass-level failure), so a coalesced
  automatic pass cannot hide it. `wakeCaptureWork(ignoreBackoff:)` and the
  `captureWorkIgnoresBackoff` flag are gone.
- P2: the regression-test comment no longer names the incident's assistant or recording time.
- P2: both docs now state verification accurately (above).
- Verification: SPM `AtumChat` and `AtumVoiceNote` tests passed; every modified Swift file is
  Swift 6 parse-clean; App-target tests still await `xcodebuild`.

## R3: Sol R2 review fixes

Branch `fix/ios-capture-openrouter-provider-r3`, one commit on top of `fb0d3d40`.

- P1, no leftover Try now ticket: each `LiveCaptureSession` owns its own
  `CaptureManualPasses` (`manualPasses`), so a worker retired with one session can never
  serve, consume or fail the next session's taps. The worker loop is now
  `CaptureManualPasses.serve(_:again:)`, which always ends in `finish()`: a tap no pass
  started for (the task was cancelled, expired or retired) is answered `.passFailed` at once
  and is never run past the retry deadline by a later automatic wake. `abandon()` is gone;
  retiring a session calls `finish()` on that session's ledger.
- P1, visible pass-level error: `VoiceCaptureSettingsModel.showsRetry` keeps the Try now row
  (and its inline error) on the page while `failed == .retry`, even when the refresh after a
  queue read failure lists nothing waiting. The waiting count renders only when non-zero; the
  next successful Try now clears the error and the row.
- P2: `CaptureDeliveryTests.swift` no longer names the incident assistant anywhere; fixtures
  use a synthetic `Test Assistant` (`@test_assistant:test`).
- Tests: `testTryNowQueuedBehindACancelledWorkerFailsAndLeavesNoTicketForTheNextWake`,
  `testRetiredWorkerCannotConsumeOrFailTheReplacementSessionsTryNow`,
  `testTryNowPassLevelFailureKeepsItsErrorWhenNothingIsListedWaiting`.
- Verification: SPM `AtumChat` and `AtumVoiceNote` tests passed; modified Swift files are
  Swift 6 parse-clean; a synthetic Swift 6 typecheck and run of the ledger plus the worker
  `Task` pattern passed. App-target tests still await `xcodebuild`.

## Next

Run the app-target tests on the Mac mini or CI. Then do the cross-family review and the PR.
Delete `pendingDisplayName` when the export carries `provider=openrouter`. Fix the flaky
`PersonAliasTests` byte comparison separately (`.sortedKeys`).
