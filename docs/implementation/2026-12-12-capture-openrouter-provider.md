# 2026-12-12 · Voice capture and voice notes accept the `openrouter` provider (REQ-CAPTURE-DELIVERY-01)

## Incident (P1, 1.0.19)

- The assistant profile advertises `io.atum.voice_transcription_provider = "openrouter"`.
- `VoiceNoteProvider` did not list `openrouter`, so `VoiceNoteMatrix.voiceNoteProvider` decoded
  it to nil and `VoiceNoteTranscription.decide` answered `.unavailable` before reading any
  consent.
- `CaptureDelivery` recorded that as the retryable token `transcriptionUnavailable` with the
  5, 30, 120 and 600 s backoff. The row read "Not sent yet · will try again", and no upload
  ever happened.
- "Try now" woke delivery, but `deliver` returned early while `nextAttemptAt` was in the
  future. During the backoff the tap did nothing.
- Setup and held-recording consent (`grantCaptureTranscriptionConsent`) checked and then
  confirmed whatever provider the server returned. The owner was never shown the provider's
  name.
- The local readiness cache had no provider and was never cleared when the server answered
  `.required` or `.unavailable`.

## What changed

- **Provider.** `VoiceNoteProvider` gains `openrouter`. Any other unfamiliar raw value still
  decodes to nil, which means `.unavailable`. Nothing falls back to `local` or to another
  provider. Grants stay per assistant and per provider: the account-data key is
  `SHA256(JSON.stringify([assistantID, provider]))`, so an existing `local`, `openai` or
  `groq` grant never covers `openrouter`.
- **Display name without moving the pin.** `VoiceNoteProvider.pendingDisplayName` gives
  "OpenRouter" for `openrouter` only. `LiveDesign.displayName(_:)` reads the export's
  `copies.transcriptionProvider.provider=<raw>` first and uses the pending name only when the
  pin lacks the key. `LiveDesign.text` traps on a missing key, so this check is required. When
  the next reviewed export carries `provider=openrouter` (queued on desktop for all 5
  locales), the exported string wins and the pending name can be deleted.
  `ios/Vendor/AtumDesign/` is untouched.
- **Deliberate, provider-specific consent.** `LiveAppModel.captureTranscriptionConsent(for:owner:confirming:)`
  runs `LiveAppModel.captureTranscriptionConsentStep`, which reuses `voiceNoteConsent` and
  `VoiceNoteTranscription.decide` in two steps. The question shown to the owner is a
  `CaptureTranscriptionConsentRequest`: the assistant whose profile was checked and the
  provider it advertised.
  1. **Check** (`confirming: nil`, read only). `.allowed` updates the cache, releases that
     assistant's `transcriptionConsentRequired` holds and wakes delivery. `.required(p)`
     returns `(assistant, p)`, and Settings shows "Transcribe with OpenRouter?"
     (`copies.transcribeWith`) with OK and Not now (`copies.ok`, `copies.notNow`). The held
     recording is untouched. `.unavailable` writes nothing, keeps the recording and shows the
     error line.
  2. **Confirm** (`confirming: (assistant, p)`). A grant is written only when the assistant
     being confirmed is still the one that was checked and it still advertises `p`; `decide`
     then writes only `p`'s grant for that assistant. If the primary assistant switched
     between the taps (even to another assistant that also advertises `p`), the confirmation
     becomes a read-only check of the new assistant: no grant is written, no recording is
     released, a stale readiness mark is dropped, and the prompt asks about the new
     `(assistant, provider)`. A provider switch on the same assistant likewise writes nothing
     and shows the new provider.

  This applies to setup (`VoiceCaptureSettingsModel.allowRouting` / `confirmRouting`) and to
  held rows (`allowHeldTranscription` / `confirmHeldTranscription`).
  **Superseded for the recorder on 2026-12-14** (`REQ-VOICE-CAPTURE-MOCKUP-UX-01`,
  `docs/session-log/2026-12-14-voice-capture-unified-setup.md`): the capture overlay no longer
  dismisses to Settings. Its one first-time setup step runs the same two steps in place:
  `preflightCaptureSetup` reads the provider (read only, no AI consent needed, nothing recorded
  or released) and names it on screen; "Allow and start recording" then confirms exactly that
  shown `(assistant, provider)` through `captureTranscriptionConsent(confirming:)`. When nothing
  was named yet, or the assistant or provider switched, nothing is written and the new
  provider is named in place for another tap.
- **Readiness cache follows the server.** `VoiceCaptureTranscriptionConsentCache` records the
  provider of each mark. `record(_:)` drops a mark on `.required` or `.unavailable`, both from
  delivery's checks (`onTranscriptionConsentDecision`) and from launch restore. A mark written
  before this change has no provider, so it is re-checked online once, read only. The cache
  only decides whether setup looks finished. Every send still asks the server.
- **Honest "Try now".** `CaptureDelivery.deliverToAssistant(syncObservedAt:ignoreBackoff:)`
  takes `ignoreBackoff` and returns that pass's own retryable item failures (nil when no pass
  ran). `CaptureManualPasses` pairs each `retryNow` tap with the one capture-work pass that
  serves it: the tap takes a ticket, and the next pass to start runs with
  `ignoreBackoff: true` and records its outcome (`completed`, `itemsFailed`, `passFailed`)
  for that ticket. `retryNow` awaits capture work and throws unless that pass completed, so a
  failed item and a pass-level failure (session, transport, a pass that did not run) both show
  the page's error. A later coalesced automatic pass keeps the deadline and clears
  `lastPassFailures`, but cannot overwrite the manual outcome; a tap that arrives while an
  automatic pass is running is answered by the manual pass that follows it. Ending the
  capture session abandons pending tickets, so no later session's pass skips the deadline for
  them. Only the journal deadline is skipped. The unconfirmed-send reconcile gate and the
  account, room, encryption, AI-consent, transcription-consent and hold checks are unchanged,
  so it cannot send twice. A hold reached by Try now is not a failure; it shows as its own row
  with its own action.
- **Hold clears the stale deadline.** Recording a hold now clears the journal's
  `nextAttemptAt`. Once the owner confirms consent, the released recording sends on the next
  automatic pass instead of waiting out the old 600 s backoff.

## Existing-queue upgrade path (synthetic App-target regression test, awaiting `xcodebuild`)

A recording stuck by 1.0.19 has attempts 4, `transcriptionUnavailable`, and a deadline 600 s
ahead.

1. An automatic wake still waits.
2. Try now runs past the deadline. OpenRouter is decoded, and if only a `local` grant exists
   the recording becomes `.held(.transcriptionConsentRequired)` with the same UUID and audio.
   Nothing is uploaded or sent, and a `roomChanged` hold elsewhere is untouched.
3. The owner confirms "Transcribe with OpenRouter?". Only the `openrouter` grant is written,
   and only that assistant's consent holds are released.
4. The next pass uploads once and sends one event for the same capture UUID.

An unfamiliar provider stays retrying: zero grant reads or writes, zero uploads, and Try now
reports the failed attempt.

## Tests

- SPM `AtumChatTests.VoiceNoteProviderConsentTests`: decoding, display key and pending name,
  the desktop grant digest, no cross-provider reuse, explicit-confirmation-only writes,
  mismatch fails closed, unknown provider has zero reads and writes.
- SPM `AtumDesignTests.VoiceNoteCopyTests`: the pending name answers until the pin carries the
  key; "Transcribe with OpenRouter?".
- SPM `AtumVoiceNoteTests.VoiceNoteEngineTests`: the composer voice note to `openrouter` over
  the real `decide`.
- The SPM tests above (`AtumChat`, `AtumVoiceNote`) ran and passed.
- App target, AppTests and UITests: synthetic regression tests, Swift 6 parse-checked
  (`xcrun swiftc -parse -swift-version 6`) on the Air only, not compiled or run. They await an
  `xcodebuild test` run on the Mac mini or CI:
  `CaptureOpenRouterUpgradeTests` (existing-queue upgrade, unfamiliar provider, Try now keeps
  the reconcile gate, a confirmation shown for one assistant never grants or releases for a
  switched primary that also advertises `openrouter`, Try now reports its own failed pass
  when an automatic pass follows, Try now reports a pass-level failure) and
  `VoiceCaptureSettingsStateTests` (two-step disclosure, provider and assistant switch,
  Not now, unavailable, cache follow-through, honest Try now). `VoiceCaptureSettingsUITests`
  fresh setup now confirms the disclosed provider.

## Follow-ups

- Delete `VoiceNoteProvider.pendingDisplayName` once the reviewed export carries
  `transcriptionProvider.provider=openrouter`. `VoiceNoteCopyTests` then checks the exported
  name automatically.
- A device run (Mac mini or CI `xcodebuild test`) of the app-target tests above is still owed.
