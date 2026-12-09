# v1.0.12 S1: typing and composer at 120 Hz

`REQ-MOBILE-SMOOTHNESS-LEAN-01`, slice S1 (Typing & Composer 120 Hz). Branch
`perf/v1012-s1-typing-composer`, base `origin/main` `f97017b3`. No version bump and no
`project.pbxproj` change.

## Problem

Every keystroke re-ran the whole ~100-line `ChatComposer.body`, including its photos picker, file
importer, glass pill and model chip. The composer read `store.draft` through `canSend`,
`pillState`, `showsVoiceNoteStart`, `chatChipFacts` and `lineState` (the mention suggestions were
computed twice). Each key also made an SDK `room.membership()` call and cancelled and recreated the
typing-pause `Task`.

Two more paths re-rendered too often:

- In assistant chats, `latestAnswerFallback` read `snapshot.rows`, so the composer re-rendered on
  every streaming token.
- In an empty first-run chat, `FirstRunGreetingView` read a draft binding inside `ChatScreen.body`,
  so each key re-ran the whole chat screen.

## Design

`LiveConversationStore` is still the only owner of the draft. There is no second copy. Drafts,
edits, replies, mentions, dictation, starter chips, refused-send restore and B6 still share one
code path. The change is only in who observes what.

- **Store mirrors** (`ios/App/Chat/Stores/ConversationStore.swift`):
  - The store has three new observed properties: `draftHasText` (`ComposerRules.canSend`),
    `draftIsEmpty` (raw emptiness) and `mentionQuery` (`MentionRules.activeQuery`, gated on
    `editTarget == nil` and `ComposerRules.offersMentions(kind:)`).
  - A private `draftDidChange()` sets each one only when its value changes.
  - It runs from every draft writer: the `draft` setter, `restoreDraft`, `init`, `updateRoomInfo`
    (a kind change), and `sync()` when the core's draft or `editTarget` changed. That covers
    `send`, `beginEdit` and `cancelEdit`, refused-send restore and `restoreUnsent`. `pickStarter`,
    `pickMention`, `pickRoomMention` and dictation go through the setter.
  - `mentionSuggestions` and `offersRoomMention` now read `mentionQuery`.
- **`latestAnswerFallback`** is now a stored mirror. `sync()` recomputes it when the snapshot
  changes, and `updateRoomInfo` recomputes it when the agents change. It is written only when its
  value differs.
- **Typing out**:
  - `TypingNoticePolicy.draftChanged(_:now:isJoined:)` asks for membership only when a notice
    would go out. A room that is not joined keeps the policy unchanged and sends nothing.
  - `TypingController` uses it, and re-arms the pause through one stored deadline. One sleeping
    task wakes up, sees a later deadline and sleeps again, instead of being cancelled and recreated
    for every key.
- **Views**:
  - `ComposerField` (private, in `Composer.swift`) is the only view that reads `store.draft`. It
    takes the composer's `FocusState<Bool>.Binding`, so reply, edit, starter-chip and widget focus
    requests work as before. It keeps the paste bridge and `.id(dynamicTypeSize)`.
  - `canSend`, `pillState`, the voice-note start and the chips strip read the mirrors.
    `VoiceNotePresentation.showsStart` now takes `draftHasText:`.
    `AppBotChatChipsPolicy.StripFacts` now takes `draftIsEmpty:`.
  - `lineState.mentions` short-circuits on `mentionQuery == nil`. Inside an `@word` it keeps the
    old exact rule (suggestions or the room row), so the picker still fades out when no name
    matches.
  - `ChatScreen` hosts the greeting in a private `FirstRunGreetingHost` leaf that reads only
    `draftHasText`. `FirstRunGreetingView` now takes a `Bool`.

Accessibility identifiers, layout and visuals are unchanged.

## Known tradeoff

When the person keeps typing within 3 s after leaving a room (throttled keys, no notice sent), the
pause deadline now still moves. Before, membership was checked first and the deadline stayed put.
Either way the 6 s pause ends the notice. A notice that would actually go out (`typing` or
`stopped`) still checks membership.

## Verification (MacBook Air, no `xcodebuild`)

- `swiftc -parse -swift-version 6` on every changed Swift file.
- `swift test --package-path ios -j 2` (SPM). New tests in `TypingTests`:
  - membership is asked only for a notice;
  - a room that is not joined leaves the policy unchanged;
  - a joined room gives the same calls and state as before over a mixed edit script, for every
    room kind.
- `VoiceNotePresentationTests` and `AppBotChatChipsTests` are updated to the new signatures.
- New Xcode-only `ComposerDraftMirrorTests` in `ios/AppTests/ChatViewsOptimizationTests.swift`,
  left to hosted CI and the Mac mini. They cover:
  - `withObservationTracking` invalidation contracts for `draftHasText`, `draftIsEmpty`,
    `mentionQuery` and `latestAnswerFallback`;
  - B6 (`send()` clears the draft and `draftHasText` before it returns);
  - refused-send restore, `restoreDraft`, `pickStarter`, `pickMention`, `beginEdit` and
    `cancelEdit`, and a store opened with a saved draft.
- `python3 scripts/design_lint.py`, `scripts/pre-push-public`, `git diff --check`.

## Next

- Run the AppTests and the §4.2 body-count gates on CI or the Mac mini.
- Then do S2b, which shares `ConversationStore.swift` and `ChatScreen.swift`.
