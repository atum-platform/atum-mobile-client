# 2026-12-14 — Inline voice-note transcript (REQ-VOICE-CAPTURE-STREAMLINE-01 Wave V2b)

Branch `feat/ios-voice-capture-streamline-v2a`, on top of Wave V2a (`69ef3eef`,
`atum.voice-transcript/1` parsing and timeline folding). Committed locally only:
no push, no PR.

## What changed

- **The transcript is drawn inside the voice-note bubble.** `VoiceNoteBubble`
  (`ios/App/Chat/VoiceNotes/VoiceNoteViews.swift`) draws the row's folded
  `ChatItem.voiceTranscript` below the player. A faint hairline in the bubble's
  own ink (0.18) separates it from the player, so it reads on the own (ink)
  bubble and on `surface`, in light and dark. Flat Team Space runs draw voice
  notes through the same bubble, so they get the transcript too.
  - `.ready(text)`: `Text(verbatim:)` in `.subheadline`. This is literal plain
    text: never Markdown or HTML (`spec/voice-transcript/v1`).
  - `.failed`: one muted caption, `transcriptUnavailable`, in `.caption` and
    the corner-meta inks (`BubbleMeta.ownOpacity` on own, `ink-3` elsewhere).
    The pinned export key `src.matrix.voice-note.copy.copies.transcriptUnavailable`
    wins when the pin carries it. Until then the 5-locale
    `VoiceTranscriptPendingCopy` table is used. No hardcoded strings.
  - `.empty` or no transcript: nothing. The bubble is unchanged.
- **Long transcripts fold.** A transcript longer than 6 lines shows its first
  6 (`lineLimit`) with the chat's existing `MessageFoldToggle` (Show more /
  Show less, `MessageFoldPendingCopy`). Notes of 1 to 6 lines show in full with
  no toggle. The fold is decided before layout, as message bodies are
  (`MessageFoldMeasure.transcriptFolds`, a cached TextKit measure at the
  bubble's wrap width). `lineLimit` applies only when the measure says the text
  folds, so a low estimate can never hide text without a toggle. The open or
  closed choice lives in the session `MessageFoldBook`, under
  `VoiceTranscriptPresentation.foldID(rowID:)`, apart from the row's own fold.
  The toggle calls `chatRowInteractions.opening/folded`, as the message fold
  does, so the transcript keeps its scroll hold.
- **Copy.** The message menu offers Copy on a voice note with a ready
  transcript (`MessageMenuRules.items`). `ConversationStore.copy` puts the
  literal transcript on the pasteboard (`VoiceTranscriptPresentation.copyText`).
- **Accessibility.** The transcript (or the caption) is its own child element in
  the bubble, `voiceNote.transcript.<rowID>`. VoiceOver reads the full
  transcript even when it is folded. Existing voice-note identifiers are
  unchanged. Type scales through AX5.
- **Capture overlay.** V2a's instant-release Stop settles `.sending` in place
  to `.sent` or `.needsAction`. The badge, title, detail and action pill
  changed in one frame, and the detail's new length re-centred the stack.
  `VoiceCaptureOverlay.finishedView` now animates that change with the
  `.quick` motion token, which respects Reduce Motion. No copy changed.
- New `ios/Sources/AtumChat/VoiceTranscriptPresentation.swift` holds the
  decisions: line kind, fold threshold, fold key, copy text and the
  unavailable-caption resolution.

## Verification

- `swift test --package-path ios --filter 'VoiceTranscript|AtumChatTests'`,
  wrapped in a trap that removes `ios/.build`:
  - `VoiceTranscriptPresentationTests`: 9 tests, 0 failures (new). They cover
    `.ready` literal preservation of `**not bold** [link](https://example.com)`
    and more, `.empty`/nil, `.failed`, the 5-locale caption, the pinned-export
    preference, the 6-line threshold, fold-key isolation and menu Copy.
  - `VoiceTranscriptContractTests`: 7 tests, 0 failures.
  - `AtumChatTests`: 1595 tests, 0 failures.
- Swift 6 `swiftc -frontend -typecheck`, `arm64-apple-ios26.0-simulator`
  (iPhoneSimulator 27.2 SDK), against the package modules built for the
  simulator (`swift build --triple … --sdk …` into a scratch path):
  - Primaries: `VoiceNoteViews.swift`, `MessageBubbleRow.swift`,
    `MessageFoldViews.swift` and `VoiceCaptureOverlay.swift`.
  - Secondaries: every app-target source that does not import
    MatrixRustSDK/Textual/Sentry, plus stand-ins for `LiveMediaFile`,
    `ParsedBody`, `SelectTextSheet` and a Textual-free copy of `MessageMenu.swift`.
  - Result: 0 errors, 0 warnings.
  - The check is real: one injected type error per changed file was reported
    at each site, then reverted.
- `swiftc -frontend -parse -swift-version 6` on all 287 `ios/App` Swift files: OK.
- `python3 scripts/design_lint.py`: OK (only existing below-baseline notes).
- `python3 -m unittest tests/test_ios_project_sources.py tests/test_info_plist_localization.py`: 17 OK.
- `python3 scripts/public_guard.py --base main`: OK.
- `project.pbxproj` untouched; `ios/.build` absent.

## Not verified here

- `ConversationStore.swift` imports MatrixRustSDK, so its 3-line `copy`
  change was not compiled here. It calls only the package API covered by the
  tests above.
- No `xcodebuild` and no AppTests/UI tests (MacBook Air rule).
- For the device pass:
  - Transcript contrast on the own bubble and on `surface` (light, dark,
    Increase Contrast).
  - A 32,000-scalar transcript folding to 6 lines, then Show more and Show less
    with the transcript keeping its place.
  - AX5 wrapping.
  - VoiceOver order: player, position, time, transcript, toggle.
  - Copy from the long-press menu.
  - The overlay's `.sending` → `.sent` ease.
