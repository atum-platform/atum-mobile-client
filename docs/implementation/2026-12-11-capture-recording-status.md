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

## Follow-up: recordings findable on every cold start (owner report, 1.0.17)

**Report.** The owner could not find their recordings in 1.0.17. The only way in was the
Voice capture row inside Settings › Notifications, and it was drawn only while
`LiveAppModel.voiceCaptureSettings` existed. That model is created in
`installCaptureSession`, so after every relaunch, until the delivery session attached,
the row was missing. The recorder's blocked-state screens had no way to the
recordings either.

**Behavior.**

- **Always a page.** `LiveAppModel.voiceCaptureHistory` is the owner-bound model once
  delivery has attached, and before that a read-only fallback whose every read resolves
  the current owner. AppRoot injects it, so the environment value is never nil while
  signed in. Hosts without a capture store (scripted Home, S6) fall back to
  `VoiceCaptureSettingsModel.unavailable()`, so the row still draws and says Unavailable.
- **Three access states** (`VoiceCaptureSettingsState.Access`).
  - `live`: delivery is attached, so the page is unchanged.
  - `historyOnly`: the owner is known but delivery is not attached. The page lists that
    account's recordings, Share and Delete on held rows, and the waiting and recovered
    counts. It never shows setup, Try now, Allow transcription or the chat link. A note
    says that sending and setup resume once Atum finishes connecting. The row summary
    reads Action needed · n, n waiting to send, or Connecting….
  - `locked`: no identifiable owner (or a different owner than the page was built for),
    no queue, or `UIApplication.isProtectedDataAvailable == false`. The page explains
    this, lists nothing and touches nothing. The row reads Unavailable.
- **Read-only projection** (`VoiceCaptureSettingsState.history`). It reads the App
  Group queue by account user ID, including v1 manifests and other generations of the
  same account, and never another account's items. It also reads the account's ACK
  evidence and the device's stored capture jobs. It writes no queue item, journal,
  consent, roster cache or primary-assistant cache. A row in `.sending` is shown as on
  this iPhone, because nothing uploads while delivery is detached, and delivery checks
  the room before any resend. The owner-bound model returns the same projection when
  its session detaches, and `.locked` once another account is current.
- **Entries.**
  - The Settings index now has a top-level **Voice capture** row, right after
    Notifications (`account.settings.index.voiceCapture`).
  - The Notifications row (`account.settings.voiceCapture`) is always drawn.
    `.legacy("voiceCapture")` still lands on it and pushes the page.
  - On the recorder, every blocked state (`VoiceCaptureAttentionOverlay`: signed out,
    needs setup, microphone, Live Activities, no cloud assistant) now offers **See
    recordings** (`capture.attention.openRecordings`). Mic-busy and failed-to-start
    results offer it too (`capture.overlay.openRecordings`). Opening it dismisses the
    overlay without recording, sending or granting anything, then follows the same
    route as a Live Activity tap (`openVoiceCaptureSettings` → `presentCaptureSetup`).
- **Owner boundary.** The fallback's Delete looks up the recording under the owner
  current at the tap. A recording of any other account is never found, so it is never
  deleted. The owner-bound model keeps its existing `currentCaptureOwner == owner` guard.

**Copy** (five locales in `CaptureOverlayExtraCopy`; placeholder pending the Neon copy
lock): `recordings.open` "See recordings", `recordings.locked`, `recordings.connecting`,
`recordings.empty`, `settings.statusConnecting` "Connecting…",
`settings.statusUnavailable` "Unavailable".

**Tests.**

- Unit tests (`VoiceCaptureSettingsStateTests`):
  - `testHistoryListsAPreUpdateV1RecordingWithoutWritingAnything`: a v1 manifest from
    an older generation with no target is listed, another account's item is not, an
    interrupted upload reads as on this iPhone, and the store is byte-identical after
    the read.
  - `testHistoryIsLockedWithoutAnOwnerOrReadableProtectedData`.
  - `testReadOnlyOperationsRefuseEverySetupAndSendRoute`.
- Scripted cold start (`-AtumScripted voice-capture -AtumScriptedCaptureState
  history-legacy|history-locked`, `ScriptedCaptureHistoryShell`). It runs the real tab
  bar hero, attention overlay, Settings sheet and page over a real `CaptureQueue` seeded
  as an earlier build left it. `capture-history.txt` logs a store digest on every read
  and a line for anything that writes.
  - `VoiceCaptureHistoryColdStartUITests/testColdStartRecorderEntryListsTheLegacyRecordingWithoutWriting`
  - `VoiceCaptureHistoryColdStartUITests/testSettingsIndexOpensVoiceCaptureAtTopLevel`
  - `VoiceCaptureHistoryColdStartUITests/testUnidentifiedAccountShowsUnavailableAndListsNothing`

**Run (coordinator: native build and tests not run in this worker):**

```sh
cd ios
xcodebuild test -project AtumMobile.xcodeproj -scheme AtumMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGNING_ALLOWED=NO \
  -only-testing:AtumMobileTests/VoiceCaptureSettingsStateTests \
  -only-testing:AtumMobileTests/CaptureLifecycleTests \
  -only-testing:AtumMobileUITests/VoiceCaptureHistoryColdStartUITests \
  -only-testing:AtumMobileUITests/VoiceCaptureSettingsUITests \
  -only-testing:AtumMobileUITests/VoiceCaptureOverlayUITests
```

**Verification (worker).**

| Check | Result |
| --- | --- |
| `xcrun swiftc -parse -swift-version 6` on the 10 changed Swift files | Pass |
| `python3 scripts/design_lint.py` | OK, baseline only |
| `python3 -m unittest tests.test_copy_keys_in_pin tests.test_design_lint tests.test_app_review_hygiene` | 36 passed |
| `git diff --check` | Clean |
| App build, AppTests and UI tests | Not run (no build on this host by brief; about 5 GiB free) |
