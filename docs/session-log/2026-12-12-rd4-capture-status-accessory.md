# 2026-12-12 · RD-4 lane B: capture status projection and accessory view

Branch `t3/voice-capture-status-accessory` (from `main` `ecd8dee1`, after #185). Plan:
`docs/plans/2026-12-12-ios-redesign-plan.md` (commit `73e5fa30`) RD-4, A6, A7, D7, §5 lane B.
Builder: Claude Opus (Neon weekly quota at 99.26 %, Opus is the approved alternate and UI owner).
State: **built, not live.** Nothing is mounted, gated or registered yet.

## What was added

| File | What |
|---|---|
| `ios/Sources/AtumChat/RootAccessoryItem.swift` | Pure accessory line (`id`, `priority`, design glyph alias, `title`, `detail`, `route`, `fraction`, `expiresAt`), `choose(_:now:)`, `nextExpiry(_:after:)`, and the `@MainActor RootAccessoryProvider` protocol. Other lanes add a provider and a `Route` in their own files. |
| `ios/App/Capture/CaptureTransferStatus.swift` | Pure projection from the owner-bound `VoiceCaptureSettingsState` to one status: `actionNeeded` (held) › `needsConfirmation` › `uploading(count, fraction?)` › `confirming` (checking, network confirmation) › `waiting(count, recovered)` › `processing` (only when the job reported it) › `delivered(agent, result, at)` (briefly). `CaptureMarkBadge` for the mark (waiting count, needs-action count, upload fraction; never processing). `CaptureUploadAttempt` / `CaptureUploadMeasurement` for A7. |
| `ios/App/Shell/RootAccessory.swift` | The native accessory content view (reads `tabViewBottomAccessoryPlacement`; bar or detail only when expanded; one button; Large Content Viewer; percent as VoiceOver value) and `CaptureTransferAccessory`, the voice capture provider, mapping each status to **existing** `CaptureCopy` wording. |
| `ios/Tests/AtumChat/RootAccessoryItemTests.swift` | 7 tests: choose, ties, expiry, next expiry, fraction sanitising, priority order, routes. |
| `ios/AppTests/CaptureTransferStatusTests.swift` | 14 tests: every delivery state, delivered × every processing value including nil, held vs waiting, priority, history-only, nothing-to-say/locked/signed-out, windows, A7 attempt matching, impossible measurements, badge. |

## Decisions

- Truth rules: nothing shows when locked or signed out; held is action, never waiting; still-encoding
  (`.saving`) is not waiting; "processing" appears only when a job reported `inProgress`; nil or
  `.notReported` stays unknown ("its result isn't reported here"); a delivery with no acknowledgement
  time is never shown (age unknown); an acknowledgement in the future is ignored.
- Windows: "Delivered" shows for 15 s after acknowledgement; a reported "in progress" is believed for
  15 min after acknowledgement, after which it is treated as a stale poll. Both are constants on
  `CaptureTransferStatus`.
- A7: a fraction is drawn only when the live attempt and the measurement name the same attempt of the
  only recording in `.sending`. Today no hook supplies either, so no fraction is ever drawn.
- `CaptureTransferStatus` lives in `App/Capture` (it reads the App-only state type, no mirrored enums);
  `RootAccessoryItem` is pure in `AtumChat` per A12.
- Company space shows no capture status (`personalSpace: false` → nil, A10).

## Verification (MacBook Air, lightweight only)

- Scratch macOS XCTest bundle built with `swiftc -swift-version 6` from `RootAccessoryItem.swift`,
  `CaptureTransferStatus.swift`, the `VoiceCaptureSettingsState` struct (lines before its first
  extension) and both test files: **21 tests, 0 failures.**
- `swiftc -typecheck -swift-version 6` for `arm64-apple-ios26.0-simulator` of `RootAccessory.swift`
  with the real `CaptureCopy.swift` and typecheck stubs for `LiveDesign`, `AtumKit.Space`, `AtumGlyph`,
  `VoiceCaptureSettingsModel`: clean.
- Not run: `xcodebuild` app/test build (needs project regeneration and is heavy), SwiftPM `swift test`
  (needs package fetch; low disk), UI tests, any device.

## Handoff

- Coordinator: register the new App and AppTests files (`project.yml` globs `App` and `AppTests`; regenerate
  `project.pbxproj`). The AtumChat files need no registration.
- Lane A mount: see the sketch at the top of `RootAccessory.swift`; route `.recordings` to Settings ›
  Voice capture; badge from `CaptureTransferAccessory.badge`; gate `statusAccessory`.
- Lane B follow-ups after this: the upload hook in `CaptureIntakeClient.perform` supplying
  `CaptureUploadAttempt` and `CaptureUploadMeasurement`; two-track Recordings rows; scripted host and UI tests.
- Neon copy still needed (none invented here): "Sending {count} recordings…", "{sent} of {total}",
  offline, "result in the chat", track names Upload / Processing and their sub-states, and a shorter
  one-line "result not reported" for the accessory (the existing sentence truncates in one line).

## T1 integration

Registered both app sources and CaptureTransferStatusTests in the Xcode
project. The provider suppresses a stale processing report as soon as
the current model confirms cancellation, without treating a Stop request as
a completed cancellation. Added a regression including an unrelated ID.
The view uses kit spacing and the system determinate progress style.

The isolated Swift 6 package using the actual state declaration passed 15
projection and seven accessory tests. Project sources and design lint passed
18 tests. App compilation and simulator checks remain pending. This slice
does not mount the accessory or enable any status feature. Once mounted,
the host must follow protected-data transitions and suppress stale account
state, including while an account is being replaced.

## Correct the generated source group

The first native build stopped before tests. The project registered the
RootAccessory.swift file in Products, which made Xcode resolve it from the
project root. Restored the XcodeGen App/Shell group and added a project check
that walks the App group tree and matches actual Swift paths. The check
rejected the original project and passed the corrected project. Nineteen
project and design tests passed. Native verification follows.
