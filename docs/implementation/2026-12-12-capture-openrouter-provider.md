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
  reuses `voiceNoteConsent` and `VoiceNoteTranscription.decide` in two steps:
  1. **Check** (`confirming: nil`, read only). `.allowed` updates the cache, releases that
     assistant's `transcriptionConsentRequired` holds and wakes delivery. `.required(p)`
     returns `p`, and Settings shows "Transcribe with OpenRouter?" (`copies.transcribeWith`)
     with OK and Not now (`copies.ok`, `copies.notNow`). The held recording is untouched.
     `.unavailable` writes nothing, keeps the recording and shows the error line.
  2. **Confirm** (`confirming: p`). `decide` writes only `p`'s grant. If the server switched
     providers in between, it writes nothing and returns `.required(new)`, and the prompt
     shows the new provider.

  This applies to setup (`VoiceCaptureSettingsModel.allowRouting` / `confirmRouting`) and to
  held rows (`allowHeldTranscription` / `confirmHeldTranscription`). The capture overlay never
  grants. If a provider still needs confirming, it dismisses and opens Voice capture settings.
- **Readiness cache follows the server.** `VoiceCaptureTranscriptionConsentCache` records the
  provider of each mark. `record(_:)` drops a mark on `.required` or `.unavailable`, both from
  delivery's checks (`onTranscriptionConsentDecision`) and from launch restore. A mark written
  before this change has no provider, so it is re-checked online once, read only. The cache
  only decides whether setup looks finished. Every send still asks the server.
- **Honest "Try now".** `CaptureDelivery.deliverToAssistant(syncObservedAt:ignoreBackoff:)`
  and `LiveAppModel.wakeCaptureWork(ignoreBackoff:)` take `ignoreBackoff`. Only the owner's
  `retryNow` passes `true`, and a coalesced wake carries it into the next pass. It skips only
  the journal deadline. The unconfirmed-send reconcile gate and the account, room, encryption,
  AI-consent, transcription-consent and hold checks are unchanged, so it cannot send twice.
  `lastPassFailures` lists retryable failures from the last pass, and `retryNow` throws when
  that list is not empty, so the page shows its error instead of looking done. A hold reached
  by Try now is not a failure; it shows as its own row with its own action.
- **Hold clears the stale deadline.** Recording a hold now clears the journal's
  `nextAttemptAt`. Once the owner confirms consent, the released recording sends on the next
  automatic pass instead of waiting out the old 600 s backoff.

## Existing-queue upgrade path (verified synthetically)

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
- App target (compile-checked only on the Air; run on the Mac mini or CI):
  `CaptureOpenRouterUpgradeTests` (existing-queue upgrade, unfamiliar provider, Try now keeps
  the reconcile gate) and `VoiceCaptureSettingsStateTests` (two-step disclosure, server switch,
  Not now, unavailable, cache follow-through, honest Try now). `VoiceCaptureSettingsUITests`
  fresh setup now confirms the disclosed provider.

## Follow-ups

- Delete `VoiceNoteProvider.pendingDisplayName` once the reviewed export carries
  `transcriptionProvider.provider=openrouter`. `VoiceNoteCopyTests` then checks the exported
  name automatically.
- A device run (Mac mini or CI `xcodebuild test`) of the app-target tests above is still owed.
