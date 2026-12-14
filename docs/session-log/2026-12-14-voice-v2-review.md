# Voice capture V2 review, 14 December 2026

Reviewed the combined V2a and V2b changes through `cce6fa53` for REQ-VOICE-CAPTURE-STREAMLINE-01.

## Capture delivery

- Stop commits the encoding result before waiting for the Live Activity update. Only Stop completes the saving phase. The retained manifest and the recording ID determine later delivery feedback.
- The preflight cache can accelerate an encrypted media upload. Every key-bearing message needs fresh, concurrent transcription and room proofs, a current AI consent revision, the same resolved assistant and room, and unchanged queue and send journals. A failed history lookup preserves the uploaded MXC for retry. Revocation, room changes and session retirement invalidate preflight state.
- **Compatibility change.** Capture now holds audio for a cleartext assistant room. A Matrix v2 attachment alone would expose its key inside a cleartext message. The assistant must have a verified encrypted room for delivery. Check deployment readiness for this requirement before rollout. The existing room-change hold keeps the local recording available.
- The pinned Matrix Swift bindings expose `Room.sendRaw(eventType:content:)` without a caller-supplied transaction ID. The local journal rejects a different clip ID on retry. The SDK handles encrypted submission. After an ambiguous send the app waits for a sync checkpoint and reconciles the capture UUID in history before allowing a retry. This does not establish server-side exactly-once semantics.
- Moved the V2 delivery tests to the test case that owns the assistant fixtures. Added coverage of early settlement, remote revocation across a warm cache, changes during upload, cleartext refusal and retry identity.

## Transcript

- Both SDK JSON representations participate in suppression and roster walk-back. A malformed original stays hidden. The loaded incoming unread suffix discounts sidecars and bounds notification and highlight counts. A later sidecar following a hidden fallback now advances the read receipt through both events.
- Plain audio file cards retain their file controls and use the same literal transcript, folding and accessibility presentation as voice bubbles. Personal search ignores sidecars before decoding potentially malformed message fields.

## Local verification

- SwiftPM filter `VoiceTranscript|AtumChatTests|Capture` passed, including the canonical SHA-256 and all 26 contract fixtures. The package suite excludes the app-hosted tests.
- Swift 6 simulator type-checks covered all twelve changed app sources, both changed AppTests files, changed AtumChat files and personal search. Used the iOS 26 arm64 simulator target, SDK 27.2, the project's combined OAuth define, simulator package modules and pinned Matrix bindings. Unchanged Textual presentation files were simplified only in scratch inputs and optional Sentry was omitted. Existing warnings remain in unrelated code.
- Full app parse, design lint, 17 project and localization tests, public guard and whitespace checks passed. No project file changes.
- App-hosted test execution, real microphone and network behavior, live assistant room encryption, VoiceOver, contrast, Dynamic Type and Reduce Motion still require hosted or device validation.
