# 2026-12-11 · Owner-confirmed recovery of `roomChanged` voice-capture holds

## Observed vs inferred

- Observed (owner screenshot, 1.0.17): three Settings › Voice capture rows reading
  "Couldn't file this recording. It's still here." with only Share and Delete.
- That text is `receipt.failed`, which Settings shows only for the persisted hold
  `lastError = "roomChanged"` (`VoiceCaptureSettingsState.holdReasons`). Delivery's
  `isRetryable` skips every hold, so nothing could ever send these recordings again.
- Inferred, not proven: 1.0.17 wrote `roomChanged` from three different places in
  `CaptureDelivery.deliver(_:using:syncObservedAt:)`, and the persisted token does not say
  which one fired:
  1. `resolveTarget` returned `.unavailable` (the roster had settled and the target, or any
     cloud assistant for an untargeted recording, was not an active joined assistant room);
  2. the journal's `roomID` differed from today's room for the same assistant;
  3. `checkTranscriptionConsent` returned `.unavailable`: the assistant had no MSC4133
     transcription provider, or the homeserver didn't support MSC4133. This is a lookup
     result, not a room change, but it was recorded as one.
  The device journal would distinguish (2) from the others, since only (2) has a different
  journal `roomID`. Nobody read it: this lane had no recording or device access.

## What changed

- Going forward (`CaptureDelivery.deliver`): case (3) now throws
  `Failure.transcriptionUnavailable`, which is recorded as the retryable token
  `transcriptionUnavailable` with the normal backoff instead of a hold. Cases (1) and (2)
  still hold as `roomChanged`. Thrown room and consent lookups were already retryable.
- Recovery (`CaptureDelivery.checkHeldRecovery` / `confirmHeldRecovery`,
  `CaptureQueue.releaseRoomChangedHold`). This works for any `roomChanged` hold, including
  items that pre-update builds seeded on disk without target fields.
  - Intended assistant: the item's `targetAssistantUserID`. Without one, the assistant of
    the journal's room. With no room either, the primary assistant, because untargeted
    recordings were made for the primary. Another assistant is never proposed.
  - Today's live roster is the joined cloud assistant rooms from `liveCaptureDestinations()`,
    never the cold-launch cache. A missing assistant is `assistantUnavailable` once the
    roster has settled and `checking` while it hydrates. An untargeted journal room that no
    longer resolves is `ambiguous`.
  - Journal:
    - posted: recorded as delivered with evidence, never sent again.
    - unconfirmed: reconciled in its original room, gated by the same 120 s sync rule.
      Found means delivered. Absent with budget left means the send becomes pending.
      Incomplete, lookup failure or no checkpoint means `checking`. An exhausted budget
      means `ambiguous`.
    - pending with an earlier attempt and a changed room: the original room is checked again
      first. Found means `ambiguous`; a failed or incomplete check means `checking`.
  - Fresh proofs every time: joined assistant room (`verifyAssistantRoom`), AI provider
    consent and per-assistant transcription consent, all fenced on the consent revision.
    Transient results return `checking` and leave the hold untouched.
  - Confirm runs the whole check again. Any difference in assistant, room, binding or attempt
    count returns `.changed` for a new confirmation. Nothing is retargeted silently. The
    release happens in one main-actor step:
    - the journal is re-read and must be unchanged;
    - it is pinned to the confirmed room, and its boundary is cleared on a room change;
    - the manifest clears `lastError` and pins `targetAssistantUserID`/`targetRoomID`;
    - normal delivery then sends. If the room changes again, it holds `roomChanged` again.
  - Races:
    - A per-delivery `recoveringHeld` set coalesces checks and confirmations, and Delete is
      refused while one runs (`isRecoveringHeld`).
    - The model disables Delete during a recovery, and recovery during a delete.
    - `isCurrent` and owner checks fence account changes.
    - Audio is never removed on any failure.
- Settings (`VoiceCaptureSettingsPage`): `roomChanged` rows get "Check and send". A
  confirmable result shows the destination ("Send this recording to {agent}?"), and when the
  room changed it also says so before the "Send to {agent}" / "Not now" buttons. Blocked
  results explain why, and Share and Delete stay. A transcription-consent block also shows
  Allow transcription. That grants consent only: it does not release a `roomChanged` hold.
- Live wiring (`LiveAppModel.makeCaptureSettings`): `checkHeldRecovery` and
  `confirmHeldRecovery` closures bound to the current `LiveCaptureSession`. They wake
  delivery after a release. `deleteHeld` refuses a recording that is being recovered.

## Accessibility identifiers

`capture.held.recovery.check`, `capture.held.recovery.destination`,
`capture.held.recovery.roomChanged`, `capture.held.recovery.confirm`,
`capture.held.recovery.cancel`, `capture.held.recovery.blocked`; existing
`capture.held.share`, `capture.held.delete`, `capture.held.allowTranscription`.

## Pending

- Copy: eight `settings.hermes.recovery.*` strings in `CaptureOverlayExtraCopy` (five
  locales) are placeholders for Neon to lock. "Send to {agent}" reuses `confirm.send`.
- An original room this account has left can't be reconciled, so a recording with an
  outstanding or earlier attempt there stays `checking` (fail closed); Share and Delete remain.
- The scripted Settings host's `roomChanged` fixture uses the default (no-op) recovery
  operations.

## Verification (worker)

| Check | Result |
| --- | --- |
| `xcrun swiftc -parse` (default and `-swift-version 6`) on changed files | Pass |
| `python3 scripts/design_lint.py` | OK, no new findings |
| `python3 -m unittest tests.test_copy_keys_in_pin tests.test_design_lint tests.test_app_review_hygiene` | 36 passed |
| `git diff --check` | Clean |
| App build, AppTests | Not run here (coordinator). New: `CaptureHeldRecoveryTests` (11 tests) in `CaptureDeliveryTests.swift`; two model tests in `VoiceCaptureSettingsStateTests.swift` |

## 1.0.19 addendum (2026-12-12): Check and send resolves stale inputs

On 1.0.18 every check of the owner's three holds returned `checking` and the row never changed. Two causes:

- An auth herd: an expired combined bearer was reported as `grant_storage_unavailable`. It failed the agents
  read, and nothing read agents again afterwards.
- The check never refreshed its own inputs.

What changed:

- Each `.checking` result now carries a `HeldRecoveryWait` reason.
- For refreshable reasons, the check and confirm paths call an injected refresh once: an agents re-read,
  then a wait for the synced room list, then a catch-up sync checkpoint, bounded to 12 s in total. They then
  evaluate once more.
- A row that is still blocked shows "Last checked at {time}".
- Confirm keeps every earlier gate and still never retargets without a new confirmation.

Details: `docs/session-log/2026-12-12-held-recovery-check.md`.
