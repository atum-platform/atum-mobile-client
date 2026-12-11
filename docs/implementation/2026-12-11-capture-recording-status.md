# Voice capture: per-recording delivery status (Action Button incident)

## Incident

An Action Button recording finished as "Saved on iPhone · Sends when you're online"
whenever delivery had not finished within the controller's 8-second feedback window.
That was an offline guess, not evidence: the phone was online, delivery was still
running (or held for consent), and a later network acknowledgement never reached the
Live Activity or the overlay. Direct Hermes delivery has no `capture_jobs` row, so once
the queue dropped the media the phone had no record of when, where, or whether the
recording arrived, and nothing separated "the homeserver accepted the event" from
"the assistant processed it".

## Behavior

- **8-second window** (`CaptureController.closeFeedbackWindow`). It reports only what the
  queue knows: `.sent` if acknowledged, `.needsAction` if delivery holds the recording,
  `.sending` while delivery is still running (the Live Activity stays open), and
  `.savedOnPhone` only when no delivery was started for this owner (account switched
  mid-capture). It never infers "offline".
- **Late acknowledgement / hold** (`intakeAccepted`, `deliveryHeld`). Either settles the
  capture whenever it lands: in `.saving` it completes at once; on a `.sending` or
  `.savedOnPhone` completion it upgrades the overlay state in place and ends the still-open
  Live Activity with the real outcome. Both are idempotent. A new capture closes an older
  unsettled activity first, and a late ACK never touches the active capture. The live app
  tracks every queued capture of the session (`capturesAwaitingAcknowledgement`) and settles
  them after each delivery pass, even when another capture in the pass failed.
- **Live Activity** phases `sending` ("Saved · still sending / Tap to see its status") and
  `needsAction` ("Saved · not sent / Needs your action. Tap to fix it"). Every non-recording
  phase opens `atum-capture://status?id=…`, which opens Settings › Voice capture. A
  `needsAction` activity uses the system default dismissal so its fix stays on the Lock Screen.
  The in-app overlay keeps `needsAction` on screen with "Open Voice capture"; returning to
  the foreground re-presents it like `failed`.
- **Evidence** (`CaptureDeliveryEvidence`, `CaptureDeliveryEvidenceStore`). Before the queue
  marks a capture delivered and drops its media, delivery writes an account-scoped record
  under `CaptureQueue/Status/<sha256(userID)>/Evidence/<id>.json`: recorded time and zone,
  source, route (`assistant` or `intake`), assistant and room, event ID, submit time,
  acknowledgement time, and whether the ACK came from the send response or a history check
  after an interrupted send. First write wins, so replays after a crash or retry keep the
  original time. Retention is the queue's seven days. Account deletion removes it with the
  status directory. It never records processing.
- **Settings › Voice capture › Recordings** (`VoiceCaptureSettingsState.projectRecordings`).
  One row per recording, newest first, from the queue (including recordings queued before
  this build and on other generations of the account), the evidence (which outlives the
  queue), unconfirmed sends from the delivery journal, and capture jobs where a route has
  them. Each row shows time and destination, then: saving, on this iPhone, sending, not sent
  yet (retrying), sent · checking it arrived, delivered to {agent} · {ACK time}, or the hold.
  Processing shows only a reported job result; direct delivery says the result is not
  reported here. Held rows reuse the existing Allow transcription / Share / Delete controls.
  The Settings row summary shows "Action needed · n" whenever a hold exists.

## Not changed

Recordings, consent and idempotency paths: no deletion, resend, reinstall or consent
behavior changed. Delivery still reconciles history before any resend.

## Pending

- Copy for the new strings is placeholder pending the copy lock (Neon): five locales in
  `CaptureOverlayExtraCopy` and en/vi in `CaptureLocalizable.xcstrings` (also listed in
  `scripts/generate-voice-localization.py`). `generate-voice-localization.py --check` already
  fails at the base commit on the post-wave vendor export; the catalog was edited in its
  exact serialization.
- The scripted Settings host has no Recordings fixture yet.

## Verification (worker)

| Check | Result |
| --- | --- |
| `xcrun swiftc -parse` (default and `-swift-version 6`) | All 19 changed Swift files pass. |
| Simulator SDK Swift 6 typecheck of the Live Activity, attributes, intents and copy (widget glyph/palette stubbed) | Pass. |
| `python3 scripts/design_lint.py` | OK, no new findings. |
| `python3 -m unittest tests.test_copy_keys_in_pin tests.test_design_lint tests.test_app_review_hygiene` | 36 passed. |
| `git diff --check` | Clean. |
| App/AppTests/WidgetsTests build and run | Not run here (coordinator owns the full build). New tests: `CaptureControllerTests` (window never infers offline + late ACK, hold at window, hold before window, late ACK after a new capture), `CaptureHermesDeliveryTests` (evidence before media drop + account scope, interrupted send checked then late ACK recorded once, retry across restart + first-write-wins + retention, preexisting/legacy/held rows + summary), `CaptureDeliveryTests` intake route evidence and job-only processing, lifecycle and widget phase tables. |
