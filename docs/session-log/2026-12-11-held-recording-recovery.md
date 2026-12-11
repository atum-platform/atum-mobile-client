# 2026-12-11 · Voice capture held-recording recovery

- What: Settings › Voice capture `roomChanged` rows (the owner's 1.0.17 "Couldn't file this
  recording. It's still here." rows) can now be checked and sent, only after the owner
  confirms the visible assistant and, if it changed, the room. Intended assistant only, fresh
  room and consent proofs, original-room reconciliation before any rebind, no silent
  retargeting. A missing transcription provider no longer becomes a `roomChanged` hold; it
  retries.
- Why: holds were permanent (excluded from `isRetryable`) and the only actions were Share and
  Delete.
- Details, observed versus inferred cause, and verification:
  `docs/implementation/2026-12-11-held-recording-recovery.md`.
- Open: copy pending Neon lock; full build and AppTests by the coordinator.
- The recovery confirmation now displays the verified Matrix room ID alongside the assistant name. A scripted UI regression checks that dismissing the proposal leaves the row held and that only explicit confirmation queues it.
- Normal delivery compares the resolved assistant and room with both the saved recording target and any existing journal binding before upload, including the first attempt without a journal room.
