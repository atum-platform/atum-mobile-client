# v1.0.1 desktop chat parity: UI and UX

Lane 2 draws the Lane 1 contract (`2026-12-05-v101-desktop-ux-parity-eng.md`) for desktop `atum-desktop` #227, #245 and #250. The branch is `feat/v101-desktop-ux-parity` on top of Lane 1's `3b564447`.

## Adopt and reuse inventory

| Existing primitive | Use |
| --- | --- |
| Desktop `apps/desktop/src/styles.css:4358-4419` (`@keyframes atum-typing-dot`, `.atum-typing-bubble`, `.atum-typing-dots--sm`) and `src/matrix/typing-indicator.tsx` (`TypingDots`, `TypingBubble`, `RosterTypingIndicator`, `MatrixTypingIndicator`) | The metrics, timing, layout and inset rules below are copied from these. |
| `ios/App/Chat/Views/AtomMark.swift:29` (`AtomWait`) | Its `TimelineView(.animation)` pattern, Reduce Motion and `ChatMotion.disabledForUITests` rest are reused by `TypingDots`. `AtomWait` remains only for Home's joining state. |
| `ios/App/Chat/Views/MessageBubbleRow.swift:218`, `:832` | The incoming bubble's `surface` fill and `atumKitElevation(.one)` lift. |
| `ios/App/Chat/Views/ChatFaces.swift:44`, `:116`, `:138` (`ChatFace.incoming`, `memberFace`, `ChatFaceView`) | `ChatFace.typing` follows the same member-first rule. `ChatFaceView` (`AtumSourcedAvatar`, `AtumAvatar`) draws the faces. An empty name falls back to the `?` initial (`AvatarMonogram.text`), never a Matrix ID. |
| `ios/App/Chat/AgentScreen/AgentScreenHost.swift:91` (`AgentScreenWatchButton`) | Watch is still placed at the end of the line and stays outside the status element. |
| `ios/Sources/AtumChat/WorkingLineText.swift:8` and the former `AgentWorkingLayout` step card | `WorkingLineSteps` keeps the same step parsing and step card. The atom slot is removed. |
| `ios/Sources/AtumChat/ComposerRules.swift:65` (`typingCopy`) and `ChatCopyKey.typingOne/Some/Many` | Used by the transcript and roster VoiceOver labels through `TypingCopyText`. |
| `ios/App/Home/HomeScreen.swift` `HomeBadgeView`, `AgentPlaceGlyph` (`AgentPlaceGlyph.swift:73`), `AppSeal`, `HomeTimeText`, `RowTime` | Home now arranges these existing pieces in a new order. It adds no new tokens. |

New code: `TypingDotsMotion` (pure, unit-tested), plus `TypingDots`, `TypingBubble`, `TypingFaces` and `RosterTypingIndicator` in the existing `TypingRow.swift`. There are no new app files and no `project.pbxproj` changes.

## What changed

- **Transcript.** Every joined chat ends with one `row.typing` footer, an incoming bubble with three dots:
  - Bubble: 18 pt continuous corners, at least 36 pt tall, 10 by 14 pt inset.
  - Dots: 6 pt, 4 pt apart.
  - Motion: a 1.2 s wave with a 160 ms stagger. Opacity runs 0.34 to 0.95, with a 2 pt rise and scale 0.92 to 1. Reduce Motion holds the dots still at 0.68.
  - Groups and Team Space flat runs add the first three typers' faces: one 28 pt face, or 24 pt faces overlapping by 8 pt with a 2 pt ground ring. They also add the compact names ("Quân, Huy +2") above the bubble.
  - An assistant's live working line sits under the bubble, and Watch stays level with the bubble. A retry or a no-answer row hides the dots (`showsTypingDots`).
  - VoiceOver reads the typing sentence and then the working line's words. A 1:1 chat, an app bot or an assistant reads "{name} đang soạn tin…". A group uses the one/some/many copy.
- **Composer.** The `composer.typing` line, `ComposerTypingLine`, and the dead `ConversationStore.typingLine` requirement are deleted.
- **Home rows** use the Telegram two-line layout:
  - Line 1 shows the name, its seal and the timestamp. The timestamp appears only when `showsRosterTime(searching:)` allows it. The atom appears only while joining.
  - Line 2 shows the small dots (4 pt, 3 pt apart), plus a group's compact names, in place of the preview and send state. The muted bell and the badge move down to this line. An assistant's place glyph sits in a 20 pt trailing slot under the time.
  - The accessibility-size layout uses the same order, stacked.
  - VoiceOver reads the typing sentence instead of the stale preview.
  - The unused `HomeCopyKey.working` was removed.
- **Fixtures and tests.**
  - `-AtumDebugWorking` now types in an assistant row, a person row and a group row (Minh, Hoa).
  - `-AtumUITestGroupTyping` makes four members type in `chat.bubbles-group`.
  - Debug-only accessibility values expose the facts the UI tests check: `faces:N;names:…` on the footer, and `joining;typing;time` on Home rows.
  - UI tests now look for `row.typing` in person, group, app-bot and assistant chats, and for the new roster facts.

## Verification

| Check | Result |
| --- | --- |
| `swift test --package-path ios --jobs 4` | 1084 tests, 0 failures (includes 4 new `TypingDotsMotionTests`) |
| `swiftc -parse` default and `-swift-version 6` on every changed Swift file | clean |
| `python3 scripts/design_lint.py` | OK, no new findings (Composer padding 14 → 13) |
| `git diff --check` | clean |
| `bash scripts/pre-push-public <merge-base> HEAD` | PASS (paths, ancestry, identifiers, gitleaks); fixture user IDs avoid the guard's `.lan` host pattern |
| Xcode build, AppTests, UI tests, simulator screenshots | not run locally (about 8 GiB free on the build Mac). Hosted CI must run them. |

## Known follow-ups (P2)

- `TypingBubble` uses the phone's own incoming fill. It does not yet follow a chat look's incoming bubble colours (`ChatBubbleLook`).
- In a cluster of faces the ground ring is a circle, including behind an app's squircle face.
- A group whose typers have no names yet reads "many" in the roster, because `RosterTypingState` carries names, not a participant count.
