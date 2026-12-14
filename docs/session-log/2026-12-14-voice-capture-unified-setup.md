# 2026-12-14 · REQ-VOICE-CAPTURE-MOCKUP-UX-01: one-step voice capture setup and mockup recorder

Branch `feat/ios-voice-capture-unified-mockup` (from `main` `5222526a`). Builder: Claude Opus.
State: **built, not live.** Committed locally only (no push, PR or CI from this lane).

## Owner request

From the v1.0.20 build: "the atum mark record flow is too clunky - multiple consent/ access
confirmation; a separate 'allow openrouter' whatever - nonpower users don't know what that is,
just confusing. If we need consent or confirmation, we should fold it all into one step at the
beginning when user starts using the record feature." Also: match the approved mobile redesign
mockup's recorder (`Atum mobile design review/index.html`, `/* recorder overlay */` and
`function recorder(o)`).

## Before → after

**Setup.** Before, a fresh user could meet up to four stops: "Allow microphone" (screen 1),
"Allow and start" (screen 2), the app-wide AI provider modal (the overlay dismissed itself), then
a redirect to Settings › Voice capture for "Transcribe with OpenRouter?". Now an undetermined
microphone, missing AI consent and missing transcription consent all show **one** screen in the
same capture window: the obsidian Atum medallion, "Set up voice capture", one plain line, a quiet
disclosure naming the exact provider ("…Audio is transcribed via OpenRouter and shared with your
assistant's AI provider…"), and **Allow and start recording**. When this also enables account-wide
AI, the same screen shows the existing AI consent body. One tap confirms the disclosed provider
and assistant, records the AI choice, asks iOS for the microphone if needed, and starts recording on the same canvas. A denied microphone still gets its own Open Settings state.

**Recorder.** Matches `recorder(o)`: glass "× Discard" and "Goes to <Agent> ▾" band; a 120 pt
obsidian `AtumEclipseMark` medallion (the root bar's `AtumBrandTile.heroMedallion`, not a mic
glyph) inside two ink rings that follow the live microphone level (`.lvl` 18 pt out at 12%,
`.lvl.b` 34 pt out at 6%; size fixed under Reduce Motion); a light 52 pt tabular timer (to 1.3×
with Dynamic Type) that turns warn at 29:30; "Tap anywhere to stop and send" / bold warn
"Stops and sends at 30:00"; a full-width "■ Stop and send" pill and the Action Button cue.
Starting is the medallion and "Starting…". Saving and outcomes are 88 pt tinted circles (ok
check, quiet cloud, warn cloud-off / mic / alert, danger alert) with a semibold heading, one muted
line and full-width pills; a sent capture offers "Open <Agent> chat". The stage dims to 40%
behind the Discard confirmation, as the mockup's `discard` state.

## App Store 5.1.1(i) / 5.1.2(i) invariants

- The preflight (`LiveAppModel.preflightCaptureSetup` → `readCaptureTranscriptionProvider`) only
  reads (`voiceNoteConsent(confirmed: nil)` never writes). It needs no AI consent, records no
  cache mark, releases no held recording and never raises the separate AI modal.
- `completeUnifiedCaptureSetup(attentionID:shown:)` grants a transcription provider only for the
  request the screen displayed. If the tap came before the preflight answered, the overlay waits
  for it and, when a provider needs agreeing to, names it in place without granting. If the
  assistant or provider switched between preflight and tap, nothing is written and the new
  provider is named in place (`VoiceCaptureSetupResult.disclose`).
- Account-wide AI consent requires the existing AI disclosure covering OpenRouter, model
  providers, messages, files and chats. A failed or mismatched check leaves that choice alone.

## Adopt-and-reuse

- Medallion: `AtumBrandTile.cachedHeroMedallion` (`ios/App/DesignSystem/ProviderMark.swift`), the
  same pre-drawn obsidian Eclipse medallion as the voice hero (`ios/App/Shell/RootTabs.swift`).
- Consent: existing `captureTranscriptionConsent` / `captureTranscriptionConsentStep`,
  `VoiceNoteMatrix.voiceNoteConsent`, `VoiceNoteTranscription.decide`,
  `VoiceCaptureTranscriptionConsentCache`, `setAIProviderConsent`, `AVAudioApplication`.
- Provider names: `LiveDesign.displayName(_:)`. Buttons: `AtumKitButtonStyle` (glass / primary /
  secondary / plain). Motion: `.motion(.quick, …)`. Open chat: the existing `captureChatRequest`.
- Both `.microphoneUndetermined` and
  `.needsSetup` render the unified step, and one tap resolves both before `resumeAfterSetup`.

## Files

`ios/App/Capture/VoiceCaptureOverlay.swift`, `ios/App/Capture/CaptureCopy.swift` (7 Neon-locked
keys × 5 locales), `ios/App/LiveAppModel.swift`, `ios/App/AppRoot.swift` (capture overlay wiring
only), `ios/App/Debug/ScriptedCaptureHost.swift`, `ios/AppTests/VoiceCaptureSettingsStateTests.swift`,
`ios/UITests/VoiceCaptureOverlayUITests.swift`, this log, and the superseded note in
`docs/implementation/2026-12-12-capture-openrouter-provider.md`.

## Verification (MacBook Air, no xcodebuild)

- `swift test --package-path ios --filter "VoiceNoteProviderConsentTests|VoiceNoteFormatTests"`:
  11 tests, 0 failures (package sources unchanged). `ios/.build` removed afterwards.
- Swift 6 `-typecheck`, `arm64-apple-ios26.0-simulator` (iPhoneSimulator 27.2 SDK), against
  AtumChat/AtumDesign/AtumNativeAPI/AtumDrive/AtumVoiceNote/AtumTelemetry/AtumRichText built for
  the simulator, with all 246 App sources that do not import MatrixRustSDK/Textual/Sentry:
  `VoiceCaptureOverlay.swift`, `CaptureCopy.swift`, `ScriptedCaptureHost.swift` as primary
  files: 0 errors, 0 warnings. `AppRoot.swift`: none in the capture wiring ranges (its other
  errors are SDK-file types). `LiveAppModel.swift` (its one SDK import stubbed out): the only
  diagnostic in the new functions is `VoiceNoteMatrixError` (declared in an SDK-importing file).
  An injected type error in the overlay was caught, so the check is real.
- `swiftc -parse` on every changed Swift file; `python3 scripts/design_lint.py` OK (no baseline
  increase); `tests/test_ios_project_sources.py` + `tests/test_info_plist_localization.py` OK;
  public guard; `git diff --check` clean; `project.pbxproj` untouched.
- Not run: `xcodebuild`, App/UI test targets (new `testUnifiedSetupDisclosureNamesProviderInEveryLocale`
  and `testFirstTimeSetupIsOneStepThatNamesTheProviderAndRecords` are written, not executed),
  simulator or device.

## Open device checks

- Fresh install: one setup screen, provider named before Allow, one iOS microphone prompt, then
  recording. Offline first launch: generic line and retry, no grant.
- The 120 pt medallion and rings in Light/Dark, Reduce Transparency, Increased Contrast, Reduce
  Motion, and at AX5 Dynamic Type (timer cap, no clipping).

## Single-pass review and fix of ff6f55a6

- The original Allow task read mutable preflight state after the tap. The button now captures
  the rendered request. A tap on the generic line can surface a later result but cannot confirm
  it. Each attention ID owns fresh view state. Dismissal, a new ID or a switch from personal
  to company retires the old setup, and hiding the window cancels pending setup work.
- The original tap enabled AI even if the provider changed or the check failed. That answer
  can wake unrelated chat queues. Reuse `AIConsentText.text(design, .body)` on the same screen when needed
  and call `setAIProviderConsent` only after the transcription decision succeeds. The setter
  settles the current account and clears the pending prompt. Settings retains its AI gate.
- Pass the live setup check through the existing Matrix `isCurrent` callback immediately before
  dispatching a grant and again before caching or releasing holds. It checks cancellation,
  account/session, attention, consent revision, personal scope and primary destination. An
  already-dispatched account write cannot be recalled. A stale response cannot start capture.
- Recheck after microphone permission, refresh Settings synchronously and carry the live
  personal-space check through ActivityKit and the engine's existing `canStart` callback.
  System starts retain their personal-capture exception. Delivery still checks both permissions
  before upload and send.
- Added regression cases for a stale consent answer, company switch during recorder startup,
  and the account-wide disclosure. All 35 locked copy values match the original brief.
- Focused Swift 6 simulator typechecks passed for the recorder, controller, copy, scripted host,
  extracted AppRoot and LiveAppModel capture code, three AppTests files and both UI test files.
  The focused app harness substitutes SDK boundaries and omits unrelated app code. One existing
  unused-result warning remains in CaptureDeliveryTests. AppTests and UI tests require execution
  on the build host. The device checks above remain open.
