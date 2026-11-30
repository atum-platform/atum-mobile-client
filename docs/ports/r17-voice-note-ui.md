# R17 iPhone voice-note UI (lane VN2)

2026-11-30. Branch `feat/r17-voice-note-ui`, stacked on the VN1 engine
(`feat/r17-voice-note-engine` at `714f0cf3`, after VN1 fix r3, `docs/ports/r17-voice-note-engine.md`).
Desktop reference: atum-desktop `2ee373b7` (branch
`feat/mobile-export-wave4q-refresh`, stacked on desktop PR #201), files
`apps/desktop/src/matrix/voice-note/{composer,player,copy}.tsx|ts`,
`apps/desktop/src/matrix/app.tsx:3120-3126,4106-4107,4189-4194,4206` (mount
beside Send) and `apps/desktop/src/matrix/rich-row.tsx:67-77` (timeline voice
row). Parity means the live, rendered behaviour.

## Adopt-first inventory

| Piece | Source | Used how |
| --- | --- | --- |
| Composer recording/preview split | Element X iOS (Apache-2.0 era `0f3b33c5`) [`VoiceMessageRecordingComposer.swift`](https://github.com/element-hq/element-x-ios/blob/0f3b33c5ae3f9864197b20384e63286e4bfeb913/ElementX/Sources/Screens/RoomScreen/ComposerToolbar/View/VoiceMessageRecordingComposer.swift), [`VoiceMessagePreviewComposer.swift:22-94`](https://github.com/element-hq/element-x-ios/blob/0f3b33c5ae3f9864197b20384e63286e4bfeb913/ElementX/Sources/Screens/RoomScreen/ComposerToolbar/View/VoiceMessagePreviewComposer.swift#L22-L94) | Same shape (a recording composer, then a preview composer with play/pause, waveform, time). Layout and states follow desktop, not Element X: no hold-to-record, no lock, Discard always leads. Independently written. |
| Timeline playback view | Element X [`VoiceMessageRoomPlaybackView.swift:21-48`](https://github.com/element-hq/element-x-ios/blob/0f3b33c5ae3f9864197b20384e63286e4bfeb913/ElementX/Sources/Services/Timeline/TimelineItems/Items/Messages/VoiceMessages/VoiceMessageRoomPlaybackView.swift#L21-L48), [`WaveformInteractionModifier.swift:45`](https://github.com/element-hq/element-x-ios/blob/0f3b33c5ae3f9864197b20384e63286e4bfeb913/ElementX/Sources/Other/VoiceMessage/WaveformInteractionModifier.swift#L45) | Same button + waveform + time row. Element X drags to scrub; the phone taps to seek in the timeline (a drag there scrolls) and drags in the review ledge. |
| Audio session for playback | Element X [`AudioPlayer.swift:145-169`](https://github.com/element-hq/element-x-ios/blob/0f3b33c5ae3f9864197b20384e63286e4bfeb913/ElementX/Sources/Services/Audio/Player/AudioPlayer.swift#L145-L169) | Adopted: `.playback` category, active while playing, deactivated with `notifyOthersOnDeactivation` after. |
| Player | Apple [`AVAudioPlayer`](https://developer.apple.com/documentation/avfaudio/avaudioplayer) | Native. Element X uses `AVQueuePlayer` for streamed items; a voice note is a whole local file, so `AVAudioPlayer` is enough and gives exact `currentTime`/`duration`. |
| Waveform | SwiftUI `Capsule` bars | Desktop's `VoiceWaveform` is 30 CSS bars; drawn the same in SwiftUI. Element X's DSWaveformImage dependency is not needed. |
| Adjustable position | SwiftUI [`accessibilityAdjustableAction`](https://developer.apple.com/documentation/swiftui/view/accessibilityadjustableaction(_:)) | Native equivalent of desktop's `<input type="range" aria-label="Voice note playback position">`. |
| Ogg Opus playback, capture, encode, send | VN1 engine (`ios/Sources/AtumVoiceNote/*`) | Consumed through its public surface only (see "Engine hook"). |
| Icons | Kit Phosphor (`ios/Vendor/AtumKitIcons/phosphor-icons.json`, same SHA at desktop `a0e27fd7` and `2ee373b7`) | Added the four desktop aliases the ledge uses: `AudioLines` → `wave-sine`, `Play` → `play`, `Pause` → `pause`, `Square` → `square` (desktop `lib/icons.ts`, Light weight). `Trash2`, `ArrowUp` already existed. |

## Desktop parity, row by row

| Desktop (2ee373b7) | Phone | Where |
| --- | --- | --- |
| `MatrixVoiceStart`: ghost icon `AudioLines`, `aria-label` "Record voice note", beside Send, never in its place (owner 2026-11-29) | `VoiceNoteStartButton` in the controls row immediately before Send; the dictation mic is unchanged and stays where it was | `ios/App/Chat/Views/Composer.swift` (`showsVoiceNoteStart`), `ios/App/Chat/VoiceNotes/VoiceNoteViews.swift` |
| Start shown only when `!disabled && !paused && !sending && !attachClosed && !teamSpaceBox && !threadRootId && !recipient && !directBotId && !mode && !staged && !draftText.trim() && voiceRoom` | `VoiceNotePresentation.showsStart`: engine available (VN1 admission covers closed rooms, threads, company/team space, app bots, edit mode), empty draft, no attachments, not editing or replying, no Stop (a running turn), dictation not active | `ios/Sources/AtumChat/VoiceNotePresentation.swift` |
| `voiceRoom = matrixHumanVoiceRoom(...) \|\| cloudAssistant` | `LiveAppModel.voiceNoteEngine(for:)` returns nil outside people rooms and cloud assistants (VN1). The composer hides Start and, in an open ledge, disables Send and Record again when it turns nil | `ios/App/LiveAppModel.swift:3241` (VN1), `Composer.swift` |
| While `state.kind !== 'idle'` the composer surface is hidden and `MatrixVoiceLedge` takes its place | The composer swaps the pill for `VoiceNoteLedgeView` in the same glass shape and radius | `VoiceNoteViews.swift` |
| Ledge row order: Discard (trash), then meter / player / status, then review error, then Record again (error, no note), then Stop or Send (round ink `atum-composer-send`) | Same order; Stop and Send use the composer's 36–44 pt ink circle with desktop's 12 % idle tint when disabled | `VoiceNoteLedgeView` |
| Starting: "Starting microphone…" | `.status(.starting)` | |
| Recording: red `size-2` dot, `voiceTime(elapsed)`, live `VoiceWaveform` | 8 pt `danger` dot, `m:ss` from the engine's 80 ms meter, 30 bars of `livePeaks` | |
| Stop → "Preparing voice note…" | `.finishing` → `.status(.preparing)` | |
| Too short (< 0.5 s): "Record for at least half a second." | Engine `tooShort` → status line + Record again | engine `VoiceNoteAudio.finish`, `VoiceNotePresentation.ledge` |
| Record failed: "Could not record. Try again." | Engine `recordFailed` → status + Record again | |
| Microphone denied: desktop names the Mac's "System Settings" | `microphoneDeniedPhone`: "Allow microphone access in Settings, then try again." | `VoiceNotePresentation.Failure.copy` |
| Review: `MatrixVoicePlayer` + Send; Send disabled while sending or when consent is pending | Same; the review player plays the local CAF preview | |
| Send failed: review stays with "Could not send. Try again." | Engine `.error(.sendFailed, draft)` → player + error + Send (retry) | |
| Transcription unavailable: review with "Voice transcription is unavailable." | Engine `.error(.transcriptionUnavailable, draft)` → same | |
| Consent: `AudioLines`, "Transcribe with {provider}?", OK (primary), Not now | Same line above the ledge row; OK calls `send(confirming:)`, Not now `dismissConsent()`; wraps to two lines when narrow (`ViewThatFits`) | |
| Discard disabled only while sending | Same | |
| `MatrixVoicePlayer`: play/pause `size-8` icon button, waveform with range input (disabled until loaded), time = length at rest / position while playing, "Could not play. Try again." on failure | `VoiceNotePlayerView` with a 44 pt target, `VoiceNotePlayback` on `AVAudioPlayer`; seek enabled after the first load | `VoiceNotePlayback.swift`, `VoiceNoteViews.swift` |
| `VoiceWaveform`: 30 bars, `waveform[floor(i*n/30)]`, height `max(2, peak/45)` px in a 28 px row, played 0.9 / rest 0.32, `gap-0.5` | Same numbers; gap is `space(.s1) / 2` (2 pt) | `VoiceNotePresentation.bars/barHeight/isPlayed` |
| Timeline `case 'voice'`: `w-72` bubble (own: `composer-human-message`, other: `matrix-chat-bubble`) holding the player and a save button | `VoiceNoteBubble`, at most 288 pt, own `bubbleOwn` / other `surface` fill and ink, the row's `BubbleMeta` time | `ios/App/Chat/Views/MessageBubbleRow.swift` (`.file` where `media.isVoice`) |
| Received Ogg Opus | `access.file(media)` then `VoiceNoteAudio.playbackFile(ogg:)` off the main actor; non-Ogg audio plays as is | `VoiceNotePlayable.media` |
| Several `<audio>` elements can play at once | **Phone decision:** one note at a time, and none while the microphone records (`VoiceNotePlaybackCoordinator`). iOS has one shared audio session and capture would fail under a playing note. | |

## Decisions

- **Native first.** SwiftUI views, `AVAudioPlayer`, `AVAudioSession`, accessibility adjustable action. No new package dependency.
- **The ledge replaces the pill.** Desktop hides its composer surface (`className="hidden"`), so the phone does the same; there is no field while a note is live.
- **Start hides while dictation listens.** Desktop has dictation only in assistant rooms; the phone shows the mic everywhere (unchanged), and the microphone lease would refuse a second capture anyway.
- **Tap-to-seek in the timeline, drag in review.** A drag on a timeline bubble must scroll the transcript.
- **Provider names.** Desktop's `MATRIX_VOICE_TRANSCRIPTION_NAMES` lives in `shared/matrix-rich-content.ts`, outside the phone export. Brand names are proper nouns and copied as is; the two generic names ("Local speech model", "External speech provider") are English literals in `VoiceNoteProvider.displayName` until exported. **Export follow-up** below.
- **VoiceOver.** Every control has the exported label (Record, Discard, Stop recording, Send voice note, Play/Pause voice note, Voice note playback position, OK, Not now). The status line, review errors, consent line and play failure are announced when they change (desktop `role="status"`). The elapsed time carries `updatesFrequently`.
- **Dynamic Type.** Text uses text styles (`caption`, `subheadline`, `body`) and wraps; icons cap at `xxxLarge` like the other composer controls; the round buttons use the composer's scaled 36–44 pt circle and 44 pt targets.
- **Design tokens.** Spacing is `kit.space(.s1/.s2/.s3)`, colours are `ink`, `soft`, `muted`, `onInk`, `danger`, `bubbleOwn`, `onBubbleOwn`, `surface`; the ledge reuses `LiveGlass` and the composer radius. `scripts/design_lint.py` reports 0 new findings.

## Engine hook (separate commit, for the coordinator to reconcile with VN1 fix r3)

- New file `ios/Sources/AtumVoiceNote/ScriptedVoiceNoteRecorder.swift` (`#if DEBUG`): `VoiceNoteEngine.scripted(send:)` builds the real engine on a recorder that writes a 440 Hz tone in the capture format instead of opening the microphone. It touches no existing engine file, no upload/encryption path and not `MicrophoneLease` (it uses its own lease instance). Release builds compile none of it.

## Gaps and follow-ups

1. **Microphone purpose string (release blocker for shipping voice notes).** `NSMicrophoneUsageDescription` is projected from the export key `src.matrix.mobile-copy.mobilePhoneCopy.microphoneUsage` (`scripts/generate-info-plist-localization.py`) and still says dictation only ("…to turn your speech into text when you tap the mic"). The words must come from the desktop export, so the phone cannot reword it here. **Desktop export follow-up:** reword `mobilePhoneCopy.microphoneUsage` in all five locales to cover voice notes, then re-pin and run the generator.
2. **Export follow-up:** the export has no `src.matrix.voice-note.copy.copies.notNow` (checked at desktop `2ee373b7`, `b215b778` and main `56007e11`). The consent line's Not now reads the phone's exported `src.matrix.mobile-copy.mobilePhoneCopy.notNow` ("Not now"; vi "Để sau") until it lands. Desktop draws English "Not now" in every locale.
3. **Export follow-up:** publish `MATRIX_VOICE_TRANSCRIPTION_NAMES` (at least `local` and `nous`) in the phone export.
4. **Save from the bubble.** Desktop's voice row has `MatrixFileSave`; the phone bubble has no save button (other phone file rows open Quick Look, which has share). Deferred to the media lane.
5. **Device checks** (owner/integration lane): microphone capture, review playback through the speaker with the ring switch on, iPhone ↔ desktop playback of sent and received notes, first-use assistant consent.
6. The coordinator re-pins the design export to merged desktop main at assembly (`docs/ports/r17-copy-repin-wave4q.md`).

## Checks

Run 2026-11-30 on the branch rebased onto engine `714f0cf3`, one heavy build at a time,
build output on `/Volumes/AtumTestFlight/dd/r17-vn2`.

- `swift test -j 2 --filter 'VoiceNotePresentationTests|VoiceNoteCopyTests|VoiceNoteEngineTests|VoiceNoteFormatTests|AtumCopyTests|ProbeAndLaunchTests|ComposerAndMenuTests'`
  (in `ios/`): exit 0, 45 test cases, 0 failures. The first run caught a missing
  `import AtumChat` in the engine hook and the missing export key `copies.notNow`; both fixed.
- `xcodebuild -scheme AtumMobile -destination generic/platform=iOS ... CODE_SIGNING_ALLOWED=NO build-for-testing`
  (app, `AtumMobileTests`, `AtumMobileUITests`): `** TEST BUILD SUCCEEDED **`, exit 0. No new
  warnings in the changed files.
- The UI suite (`VoiceNoteUITests`, `R16L7ParityUITests`, `ChatInfoUITests`) was not run
  locally (memory); hosted CI runs it.
- `python3 scripts/design_lint.py`: OK, 0 new findings.
- `python3 -m unittest tests.test_ios_project_sources tests.test_copy_keys_in_pin tests.test_import_design_exports`: OK.
- `python3 scripts/public_guard.py --base origin/feat/r17-voice-note-engine --head HEAD`: exit 0.

- The `chat.voice-notes` scenario uses the synthetic cast member Minh Anh: the public
  guard reads that other cast member's constant as a LAN host name.
