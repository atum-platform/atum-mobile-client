# Composer voice note: retry after a lost acknowledgement

REQ-VOICE-RETRY-LOST-ACK-01 (Platform Astra Reliability Audit P1 #6). Before
this change, an iPhone composer voice note whose `sendRaw` reached the
homeserver but whose HTTP response was lost (timeout, backgrounding,
cancellation) failed with the draft kept. **Retry** then uploaded and sent it a
second time: two `m.audio` events and two agent turns. The SDK's encrypted
`sendRaw` chooses its own transaction ID (see `CaptureEventSend`), so the
server cannot de-duplicate on its own.

## What changed

- `AtumVoiceNote` (package, no SDK):
  - `VoiceNoteDraft.id` is a stable `UUID`. It defaults to `UUID()`, so existing
    call sites still compile. It is kept across retries, and a restore passes
    the original value.
  - `VoiceNoteSendJournal` keeps one atomic JSON file per
    `(accountID, roomID, draftID)` under
    `Application Support/Atum/VoiceNoteSends/<sha256(account)>/<sha256(room)>/`,
    excluded from backup and written with
    `completeFileProtection` on iOS. Each record stores the
    SHA-256 of the draft's bytes, the uploaded `mxc://` URL with its
    attachment descriptor, the scan boundary, `submission`
    (`pending` / `unconfirmed(attemptAt:attempts:)` / `posted(eventID:)`), the
    number of submissions and a one-way `requiresEncryption` fence.
  - `VoiceNoteDeliveryCoordinator.deliver` is the recovery state machine.
    1. `admit` runs first on every call: transcription consent, AI consent,
       protected memory and room admission. It is never cached, so a revoked
       grant stops even a retry that would only reconcile.
    2. `posted` returns `alreadySent` without uploading or sending.
    3. `unconfirmed` (`willSubmit` fired before) reconciles first. `found`
       settles on that event. `incomplete` fails without sending, and the next
       retry reconciles again. An `absent` scan must start at least 120 seconds
       after submission, using the same interval as `CaptureEventSend` to
       allow for delayed acceptance. A positive echo settles immediately.
       The record remains unconfirmed until the next submission, so a
       failed final check cannot skip reconciliation on the next tap.
       The original boundary, including an empty room, stays fixed. At most
       two submissions are allowed in total.
    4. `pending` refuses an encryption downgrade, captures the boundary, and
       uploads only if nothing was uploaded yet. Its `willSubmit` writes
       `unconfirmed` to disk before `sendRaw`, which carries
       `"io.atum.voice_note": {"v": 1, "id": "<lowercase draft id>"}`.
  - `VoiceNoteSendMarker` owns the marker and the one matcher used for both
    decrypted and plaintext history.
  - `VoiceNoteEngine.onDiscard` reports an explicit discard (`cancel()` of a
    reviewed or failed draft), so the app drops that draft's journal entry.
    `restore(_:)` brings an interrupted submission back as a failed send.
    The first `willSubmit` atomically saves the Ogg bytes, duration and
    waveform with the ambiguity record. Recovery checks the account, room,
    installation, assistant identity and digest, regenerates a playable
    preview and reinstates any protected memory generation. No recording
    enters this recovery store before submission. Recovery never auto-sends.
- App adapter (no new App files, `project.pbxproj` untouched):
  - `CaptureReconcile.Match.voiceNote(UUID)` plus the plaintext
    `io.atum.voice_note` field reuse `CaptureReconcile.scan` and
    `LiveMatrixSession.captureReconcile` for encrypted and plaintext rooms.
    A malformed composer marker never hides a capture match.
  - `LiveConversationStore.sendVoiceNote(_:journal:room:matrix:admit:isCurrent:)`
    sends through the coordinator. It keeps the REL-B2 `aiConsentDispatch`
    fence inside `admit`, the `VoiceNoteMatrixSend.send(prepared:…extra:…
    willSubmit:)` encryption checks, and `sendHandoff.sentRaw`,
    `awaitSendEcho` and `typing?.messageSent()`. These now run for both a
    direct send and a reconciled echo. A reconciled echo also calls
    `VoiceNoteMatrixSend.onRawSendCompleted` (a direct send already did, in
    `sendMessage`).
  - `LiveAppModel.voiceNoteEngine(for:)` moves its existing people/assistant
    checks unchanged into the `admit` closure: `requireVoiceNotePeopleRoom`,
    `assistantVoiceNoteConsent`, `requireVoiceNoteAssistantRoom` and
    `chatMemoryStore` protected send authorization. It also wires `onDiscard`.
    On chat attach or Record, the factory checks for an interrupted send.
    Entries expire after seven days. Opening the journal prunes expired
    entries and skips unreadable files while locked. Sign-out purges the
    account before local teardown, including contextless and resumed cleanup
    of the single-account journal.
  - The coordinator serializes attempts per draft. It rechecks scope after
    admission, history pages and decryption, upload, encryption and raw send.
    Late responses cannot recreate deleted entries or notify a replacement
    session. A late encryption upgrade survives an SDK cache mismatch.
  - `LiveMatrixSession.sendVoiceNote` became `uploadVoiceNoteMedia`. It was
    only used by the composer.
- No user-facing copy changed. Failures still surface as
  `VoiceNoteEngine.Failure.sendFailed`, with the draft kept.

## Verification (MacBook Air, no `xcodebuild`)

- `swift test --package-path ios`: run on the assembled revision.
  `VoiceNoteLostAckRetryTests` includes 16 synthetic tests. They use a fake
  homeserver and agent (one turn per accepted `m.audio`), synthetic accounts
  and rooms, and a temporary directory:
  lost ack → background → relaunch → retry, a same-session retry,
  `incomplete` then `found`, `absent` → one resubmit that reuses the upload,
  the submission cap, a pre-upload failure, consent revoked on retry,
  account and room isolation, the encryption downgrade fence, the marker
  contract, `alreadySent`, a digest mismatch, discard/prune,
  session changes during upload, reconciliation or send, a failed
  resubmission, and a late encryption upgrade with cancellation at submission.
  The relaunch test restores the draft from a reopened journal.
- `swiftc -parse -swift-version 6` on every touched Swift file.
- `xcrun --sdk iphonesimulator swiftc -typecheck -swift-version 6` (iOS 26
  simulator) of verbatim excerpts: `VoiceNoteMatrixSend`, `CaptureReconcile`,
  `captureReconcile`, the new `sendVoiceNote` and the whole `voiceNoteEngine(for:)` factory. They
  were checked against package modules built for the simulator with
  `swift build --triple`, with stand-ins for MatrixRustSDK types, and the
  journal was checked in Swift 6 mode on its own. This caught a real
  Swift 5→6 `@Sendable` mismatch on `willSubmit`, which is fixed.
- A temporary Swift 6 harness exercised the actual scanner against ten
  synthetic histories including nil boundaries, empty pages, wrong senders,
  malformed IDs, missing anchors, repeated tokens and undecrypted events.
- `tests/test_ios_project_sources.py`, `test_app_review_hygiene.py`,
  `test_scroll_edge_seam.py`, `scripts/design_lint.py` and
  `scripts/public_guard.py`.

## Known limits / follow-ups

- A pre-submit draft still lives only in memory. Closing the conversation
  discards a reviewed or failed draft. A process kill after submission
  leaves a protected copy for manual retry. The scan and time interval
  reduce duplication risk but cannot provide server-side idempotency if
  an accepted event stays invisible past the interval.
- Not exercised on a device or simulator: live SDK `sendRaw` timeouts,
  history decryption timing, and the full App target build. These need the
  Mac mini build lane or CI.
