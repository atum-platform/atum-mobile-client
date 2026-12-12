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
| Several `<audio>` elements can play at once | **Phone decision:** one note at a time, and none while anything holds the shared `MicrophoneLease` (a voice note or dictation) (`VoiceNotePlaybackCoordinator`). iOS has one shared audio session and capture would fail under a playing note. | `ios/Sources/AtumChat/VoiceNotePlayback.swift` |
| A note keeps playing when its row scrolls away | The coordinator holds the playing note, keyed by the row's ID (which the remote copy keeps), until it stops; leaving the chat stops it (`LiveConversationStore.close()`), as desktop unmounts the room | same |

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

- New file `ios/Sources/AtumVoiceNote/ScriptedVoiceNoteRecorder.swift` (`#if DEBUG`): `VoiceNoteEngine.scripted(send:)` builds the real engine on a recorder that writes a 440 Hz tone in the capture format instead of opening the microphone. It touches no existing engine file and no upload/encryption path. Release builds compile none of it.
- Fix r2: the scripted engine takes `MicrophoneLease.shared` (was its own instance), as production does, so the playback coordinator and dictation see a scripted recording hold the microphone. One line in the VN2 hook file; no VN1 file changed.
- No new engine API. The lease has no "is held" query, so the app probes it (`MicrophoneLease.isHeld` in `ios/App/Chat/VoiceNotes/VoiceNotePlayback.swift`): a free lease is acquired and released at once on the main actor, which no other holder can observe. If VN1 prefers, a one-line `public var isHeld: Bool { holder != nil }` on `MicrophoneLease` can replace the probe.

## Fix round 2 (review r1, Opus: HOLD)

Work branch `fix/r17-voice-note-ui-r2` from `origin/feat/r17-voice-note-ui` at `345b88af`
(the local `feat/r17-voice-note-ui` is checked out in another worktree, so it was not
moved; the coordinator fast-forwards it to this head at assembly).

| # | Finding | Resolution |
| --- | --- | --- |
| 1 | VoiceOver said "Starting microphone…" whenever the ledge closed | Idle's ledge now has `Middle.empty` (no status line). The announcement moved to `VoiceNotePresentation.announcement(_:)`, which returns nil for a ledge that is not shown, so the one update in which a closing ledge still draws says nothing. Tests: `testIdleHasNoStatusAndNoAnnouncement`, `testAnnouncementsFollowDesktopStatusLines`. |
| 2 | Playing a note during dictation broke dictation | `VoiceNotePlaybackCoordinator.mayPlay` reads the shared `MicrophoneLease` (no second flag; the old `captureActive` is gone). Playback is refused while anyone holds it, a playing note pauses on its next 50 ms tick if someone takes it, and the session is deactivated only when nobody holds it. Tests: `testAHeldLeaseRefusesPlaybackAndKeepsTheSession`, `testStoppingUnderALeaseHolderNeverDeactivatesTheSession`. |
| 3 | A load finishing after Record switched the session mid-recording | `mayPlay` is checked again after the download/decode and before the session is touched; `stopAll()` (Record, Record again, dictation's mic, the engine entering `.starting`) cancels every in-flight load. Tests: `testALoadThatFinishesAfterRecordingStartsNeverPlays`, `testALeaseTakenDuringTheLoadIsCheckedBeforeTheSession`. |
| 4 | The review error was squeezed into the row at AX sizes | **Decision: always on its own line under the row.** Desktop draws it inline after the player because its ledge is wide; a phone row (Discard 44 + player ≥ 176 + Send 44 pt) has no width for it at any text size, and the longer "Voice transcription is unavailable." wrapped into a sliver even at Large. Reading order is unchanged (row, then error). UI test with an AX5 screenshot: `testSendFailedAtAX5PutsTheErrorUnderTheRow` (`-AtumScriptedVoiceNoteSend fail`). |
| 5 | A failed `play()` left the session active and the coordinator pointing at the player | Every failure after `willPlay` (session activation or `play()`) releases the player and runs `coordinator.didStop`, which clears `current` and deactivates the session. Tests: `testAFailedPlayRunsTheStopPath`, `testAFailedSessionActivationRunsTheStopPath`, `testAFailedLoadReportsAndTouchesNothing`. |
| 6 | Scrolling a playing note away stopped it; the echo swap could restart it | Adopted the preferred fix. The coordinator owns the playing note (strong reference) keyed by the row's ID, which the remote copy keeps; a row scrolled back or re-created for the remote copy gets the same player from `coordinator.playback(key:)`. Views `attach()`/`detach()`; the last view going lets a non-playing note go, a playing one goes when it stops. The review preview (no key) still stops with the ledge. Leaving the chat stops it. Tests: `testAPlayingNoteOutlivesItsRowAndTheEchoSwap`, `testLeavingTheChatStopsADetachedNote`, `testTheReviewPreviewStopsWithTheLedge`. |
| 7 | Errors drew in red | Status lines and the review error use `ink`, as desktop's `text-sm`/`text-xs` spans do. The recording dot stays `danger` (desktop `bg-red-500`). |
| 8 | Admission resolved 3–4 times per render; the first created the engine in body | `ChatVoiceNotes` now has `available` (side-effect free, `LiveAppModel.admitsVoiceNotes(for:)`) and `engine` (creates and keeps it). The composer reads `available` once in `composerSurface` and passes it down (`pill(voiceStart:)`, `pillState(voiceStart:)`); `engine` is called only from the Record action. |
| 9 | Record showed while a text message was sending | `showsStart(… sending:)`; the store keeps `hasSendInFlight` with each snapshot (`VoiceNotePresentation.sendInFlight`: a local echo still `.sending`, which is desktop's tap-to-server-accept window, since the phone queues a send at once). Tests: `testStartSitsBesideSendOnlyWithNothingToSend`, `testASendInFlightIsALocalEchoStillSending`. |
| 10 | Tests | The playback core moved to `ios/Sources/AtumChat/VoiceNotePlayback.swift` behind `VoiceNoteAudioOutput`/`VoiceNoteAudioPlayer` ports (the app keeps the `AVAudioPlayer`/`AVAudioSession` adapter), so `swift test` covers it: `VoiceNotePlaybackTests` (11 cases: one at a time, refusal under a held lease, load-then-record cancellation, failure paths, detached playback). Consent UI test: `testConsentNotNowAsksAgainOnTheNextSendAndOKSends` (`-AtumScriptedVoiceNoteSend consent`). |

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

### Fix round 2 checks

Run 2026-11-30 on `fix/r17-voice-note-ui-r2`, one heavy build at a time, output on
`/Volumes/AtumTestFlight/dd/r17-vn2`.

- `swift test -j 2 --filter 'VoiceNotePresentationTests|VoiceNotePlaybackTests|VoiceNoteCopyTests|VoiceNoteEngineTests|VoiceNoteFormatTests|AtumCopyTests|ProbeAndLaunchTests|ComposerAndMenuTests'`
  (in `ios/`): exit 0, 59 test cases, 0 failures (`VoiceNotePlaybackTests` 11,
  `VoiceNotePresentationTests` 10). The filter's `ComposerAndMenuTests` matches no suite.
- `xcodebuild -project ios/AtumMobile.xcodeproj -scheme AtumMobile -configuration Debug -destination generic/platform=iOS -jobs 2 CODE_SIGNING_ALLOWED=NO build-for-testing`
  (`xcode-bft-r2.sh`): `** TEST BUILD SUCCEEDED **`, exit 0; no new warnings in the changed files.
- `VoiceNoteUITests` (now including `testSendFailedAtAX5PutsTheErrorUnderTheRow` and
  `testConsentNotNowAsksAgainOnTheNextSendAndOKSends`) were **not run locally**: swap free
  was 1.3 GB after the build (bar 1.5 GB). Hosted CI runs them; the AX5 and consent
  screenshots (`r17-vn2-send-failed-ax5`, `r17-vn2-consent`) come from that run.
- `python3 scripts/design_lint.py`: OK, 0 new findings (590 baseline findings in 44 files;
  the two "fewer than baseline" notes are in untouched files).
- `python3 -m unittest tests.test_ios_project_sources tests.test_copy_keys_in_pin tests.test_import_design_exports`: OK, 22 tests.
- `python3 scripts/public_guard.py --base origin/feat/r17-voice-note-engine --head HEAD`: exit 0 (PASS, 9 new commits at `d6403af8`; rerun at this docs commit).

### Fix round 2 gaps

- Tapping Play while dictation or a recording holds the microphone does nothing (no
  message): the lease is not observable, so the button cannot grey out. Desktop has no
  equivalent state.
- The AX5 and consent UI tests have not run yet (above).

- The `chat.voice-notes` scenario uses the synthetic cast member Minh Anh: the public
  guard reads that other cast member's constant as a LAN host name.

## One microphone (2026-12-12)

The owner asked for one microphone on 2026-12-12: a single composer mic for voice notes, with the separate dictation control retired.

- **What's gone.** The in-app dictation mic, `ComposerDictation` and `SpeechDictationEngine` are deleted. `VoiceNotePresentation.showsStart` no longer takes `dictationActive`.
- **The one mic.** `VoiceNoteStartButton` is the composer's only mic. It shows only where voice-note admission finds a transport. A Work (Mac) answered assistant, an app bot, a company room and a thread draw no mic.
- **What stays.** OS keyboard dictation and Action Button capture are unchanged.
- **Superseded.** The rows above that mention dictation describe the composer before this change.
- **Details.** `docs/session-log/2026-12-12-picker-parity-mic.md`.
