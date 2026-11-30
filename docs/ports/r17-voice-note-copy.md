# R17 VN3 voice-note copy (wave 4r)

2026-11-30. Branch `feat/r17-voice-note-copy`, stacked on
`feat/r17-voice-note-ui` (`78ed0716`: VN1 engine, VN2 UI, fix r2).

## Provisional pin

The iPhone pins atum-desktop `c0db677f53e00edff1cc0e4194f5fac1279b77aa`
(branch `feat/mobile-export-wave4r-voice`, stacked on wave 4q `b215b778`,
desktop PR #204, **not merged**), manifest SHA-256
`a1f8f9d118940e23ea26ed8f2e3db82ce800ac565dcb805c54f70fe9f4c666f8`.
The previous pin was `2ee373b7` (manifest `fad3f950…`, see
`r17-copy-repin-wave4q.md`). **The coordinator re-pins to merged desktop main
at assembly** with the same importer and re-runs the checks below.

`python3 scripts/import-design-exports c0db677f53e00edff1cc0e4194f5fac1279b77aa --source <atum-desktop checkout>`
updated `atum-design.lock`, the String Catalog, copy contract and manifest
(copy inventory unchanged). The catalog grows from 4,378 to 4,387 keys.

Wave 4r:

- `src.matrix.mobile-copy.mobilePhoneCopy.microphoneUsage`, the phone's one
  microphone permission prompt, now names voice notes as well as dictation
  in en, vi, ja, zh and zh-Hant (en: "Atum uses the microphone to turn your
  speech into text and to record voice notes.").
- `src.matrix.voice-note.copy.copies.notNow`: "Not now".
- `src.matrix.voice-note.copy.copies.transcriptionProvider.provider=<p>`, a
  choice formatter for p in deepinfra, elevenlabs, groq, local, mistral,
  nous, openai, xai (DeepInfra, ElevenLabs, Groq, Local speech model,
  Mistral, External speech provider, OpenAI, xAI).

Both voice-note additions are desktop's English fallback table: every
locale reads the English words, as desktop draws them.

## What changed on the phone

- **Mic permission prompt.** `scripts/generate-info-plist-localization.py`
  re-projected `ios/App/InfoPlist.xcstrings`; `NSMicrophoneUsageDescription`
  carries the new text in all five locales. The base (vi) text in
  `ios/project.yml` and `ios/App/Info.plist` is the export's new vi value.
- **Not now.** `VoiceNotePresentation.Copy.notNow` reads
  `copies.notNow`; the phone-only `phoneNotNow`
  (`mobilePhoneCopy.notNow`, "Để sau" in vi) is gone. Every `Copy` key is
  now `copies.<rawValue>`. The consent row therefore reads "Not now" in
  every locale, matching desktop; `VoiceNoteUITests` follows.
- **Provider names.** `VoiceNoteProvider.displayName` (a phone-held English
  table, the r17 export gap) is replaced by `displayNameKey`, the export's
  choice key; `LiveDesign.displayName(_:)` reads it with the raw value as its
  choice argument and feeds "Transcribe with %@?". The rendered words do not
  change.
- Tests: `VoiceNotePresentationTests` (new keys), `VoiceNoteCopyTests`
  (new: "Not now" and all eight names in every locale; a mismatched choice
  argument throws), `tests/test_copy_keys_in_pin.py` (pin, manifest, 4,387),
  `tests/test_info_plist_localization.py` (new: the mic prompt in every
  locale and the vi base text; and the existing projection test now expects
  the always-projected Face ID key, a stale assertion from approvals 2b
  that failed before this change).

No VN1 engine files changed.

## Verification

- `scripts/import-design-exports --verify`: exit 0.
- `python3 scripts/design_lint.py`: exit 0 (two files now below baseline, not
  re-baselined here).
- `python3 -m unittest tests.test_copy_keys_in_pin tests.test_import_design_exports tests.test_info_plist_localization tests.test_design_lint`:
  30 tests OK, exit 0.
- `swift test --filter 'VoiceNotePresentationTests|VoiceNoteCopyTests|AtumCopyTests'`
  (scratch path on `/Volumes/AtumTestFlight`): 28 tests, 0 failures, exit 0.
- Built strings: `xcrun xcstringstool compile ios/App/InfoPlist.xcstrings`
  (exit 0) produced en, vi, ja, zh and zh-Hant `InfoPlist.strings`, each with
  the new `NSMicrophoneUsageDescription`. `xcodegen generate` produced the
  same `Info.plist` (its unrelated `project.pbxproj` churn was discarded).
- Generic iOS `build-for-testing`: **not run.** Swap free stayed between
  0.8 and 1.1 GB, below the lane's 1.5 GB floor. The one app-target edit
  (`VoiceNoteViews.swift`, `LiveDesign.displayName(_:)`) is compiled only by
  that build, and `VoiceNoteUITests` ("Not now") only runs on a simulator;
  both are left for the assembly build.

## Coordinator follow-up: VN2 review r2 P3-a (30 Nov 04:4x UTC)

VN2 targeted review r2 (Opus) returned MERGE with three P3s. P3-a is fixed here:
closing a thread store (Back from a thread, a thread store re-made on session
re-ready, a failed thread open) no longer stops every playing voice note.
`LiveConversationStore.close()` calls `VoiceNotePlaybackCoordinator.shared.stopAll()`
only for the room's own timeline (`info.threadRootID == nil`), matching desktop,
which keeps the room's player running while its thread panel opens and closes.
Not compiled locally (swap under the 1.5 GB bar); the hosted CI build compiles it.

Recorded follow-ups, not fixed: P3-b switching notes briefly lets other apps'
audio resume (`VoiceNotePlayback.swift` `willPlay`/`didStop` deactivate between
notes); P3-c a tap still loading, or a paused note's position, is lost when the
row's view is re-created.
