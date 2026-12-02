# TOUCH2: swipe to reply, menu header face, reaction picker, Reduce Motion

Owner request, 1 Dec 2026: "look at Element X's code surrounding this kind of
behavior - do it exactly like them ... the scroll/touch/hold/press etc.
dynamic of the app in general". TOUCH1 (`docs/plans/touch1-element-x-gestures.md`)
matched Element X's long press and moved the message menu to a system sheet.
TOUCH2 builds the four items TOUCH1 deferred: swipe right to reply, the
sender's face in the menu header, the "add reaction" picker, and Element X's
Reduce Motion behaviour for the held bubble.

**Licence.** Element X iOS is AGPL-3.0. We studied its source for behaviour
only: thresholds, haptics, gesture arbitration and presentation. We wrote our
own code on the same Apple APIs. No Element X code is copied or translated.
Citations are pinned to commit `c0102051e93be4d7fa2da3fcbd45257d8224bf06`,
as in TOUCH1. Base URL:
`https://github.com/element-hq/element-x-ios/blob/c0102051e93be4d7fa2da3fcbd45257d8224bf06/`.

## 1. Element X behaviour spec

### Swipe right to reply (S)

| # | Behaviour | Element X source |
|---|-----------|------------------|
| S1 | The bubble carries a `swipeRightAction`, attached outside its long press. It is offered only when the item can be replied to and selection mode is off. Its action is the menu's own Reply. | `ElementX/Sources/Screens/Timeline/View/Style/TimelineItemBubbledStylerView.swift#L211-L232` |
| S2 | Numbers: the action fires past **50 pt** of bubble travel. The bubble travels at most **100 pt**, eased over **1000 pt** of finger travel. A **heavy** impact fires once each time the bubble crosses 50 pt going out, and the generator is prepared when the drag starts. | `ElementX/Sources/Screens/RoomScreen/View/SwipeRightAction.swift#L12-L16`, `#L33-L40`, `#L89-L96` |
| S3 | The bubble follows the finger only while the finger moves more sideways than vertically. Travel is eased out on a quarter circle (`sqrt((2 - t) * t)`, the standard circular ease-out). Every offset change is animated with `.interactiveSpring().speed(0.5)`, and the release springs back to 0 the same way. The reply icon sits in a 50 pt frame at the bubble's leading edge. It slides out with the bubble (`-50 + min(offset, 50)`) and fades in as `offset / 50`. | `SwipeRightAction.swift#L41-L55`, `#L68-L87`, `#L101-L105` |
| S4 | The gesture is a UIKit `UIPanGestureRecognizer` (their note: SwiftUI's `DragGesture` conflicts with the scroll view on iOS 18). Its delegate **refuses simultaneous recognition**, and **begins only when the horizontal velocity exceeds the vertical**, so a vertical scroll is never captured. | `SwipeRightAction.swift#L151-L184` |
| S5 | On `.ended`, `.cancelled` or `.failed`, the action runs if the bubble is past 50 pt. The offset then returns to 0. | `SwipeRightAction.swift#L56-L63` |

### Menu sheet header (H)

| # | Behaviour | Element X source |
|---|-----------|------------------|
| H1 | The header is one row, top-aligned: the sender's avatar at the timeline avatar size, at least 8 pt of space, a column with the sender's name and a one-line description of the message, at least 16 pt of space, then the time. The avatar is hidden from accessibility, and the row reads as one element. | `ElementX/Sources/Screens/Timeline/View/ItemMenu/TimelineItemMenu.swift#L62-L93` |

### Reaction picker (R)

| # | Behaviour | Element X source |
|---|-----------|------------------|
| R1 | The menu's reaction row is a horizontal scroll of quick reactions, followed by an **"add reaction" button** outside the scroll (the `reactionAdd` icon, labelled "React"). Tapping it dismisses the menu, then opens the emoji picker after a 0.1 s delay, to avoid "a sheet is already presented". The timeline's reaction chips also end with an add-more button that opens the same picker. | `TimelineItemMenu.swift#L113-L151`; `ElementX/Sources/Screens/Timeline/View/Supplementary/TimelineReactionsView.swift#L69-L74`, `#L266-L276` |
| R2 | The picker is Element X's own sheet: a navigation stack with a Cancel button, an always-visible search field, and an adaptive grid of emoji by category, with the **frequently used** emoji first. It uses `.medium` and `.large` detents. The emoji data comes from `matrix-org/emojibase-bindings`. Emoji I already reacted with sit on a filled circle. | `ElementX/Sources/Screens/EmojiPickerScreen/View/EmojiPickerScreen.swift#L23-L75`, `#L90-L105`; `ElementX/Sources/Screens/EmojiPickerScreen/EmojiPickerScreenViewModel.swift#L62-L79`; `project.yml#L96-L97` |
| R3 | Tapping an emoji gives a **heavy** impact. The emoji is marked frequently used and toggles the reaction (adding it, or removing mine), and the picker dismisses. | `EmojiPickerScreen.swift#L21`, `#L30-L32`; `EmojiPickerScreenViewModel.swift#L113-L120`; `ElementX/Sources/Screens/Timeline/TimelineInteractionHandler.swift#L599-L629` |

### Reduce Motion (M)

| # | Behaviour | Element X source |
|---|-----------|------------------|
| M1 | The held bubble's lift (scale 1.05 and two shadows) uses `.spring(response: 0.7).delay(…)` with `.disabledDuringTests()`. That helper returns `.noAnimation` both under tests **and when Reduce Motion is on**. So under Reduce Motion the bubble still lifts to 1.05 with its shadows, at once, with no spring. | `ElementX/Sources/Screens/Timeline/View/Style/LongPressWithFeedback.swift#L60-L69`; `ElementX/Sources/Other/SwiftUI/Animation/ElementAnimations.swift#L22-L32` |
| M2 | The swipe-to-reply spring has no Reduce Motion handling. It animates the same way either way. | `SwipeRightAction.swift#L47`, `#L55` |

TOUCH1's §6 said Element X "scales the bubble regardless". That is true of the
scale, but it missed M1: the spring itself is turned off under Reduce Motion.

## 2. Built

| Item | Where | What | Basis |
|------|-------|------|-------|
| Swipe rules | `ios/Sources/AtumChat/SwipeToReply.swift` (`SwipeToReply`) | Pure rules: the 50 / 100 / 1000 pt numbers, `offset(translationX:translationY:)` (zero unless more sideways than vertical, quarter-circle ease-out, written as `sqrt(1 - (1 - t)^2)`), `replies(offset:)`, `iconOpacity(offset:)`, `shouldBegin(velocityX:velocityY:)`, the `backSwipeEdge` strip, `isAvailable(menuItems:)` (only where the menu offers "Trả lời"), and a `Tracker` that ticks once per outward crossing. | S1–S5 |
| Swipe on the row | `ios/App/Chat/Views/ChatRowView.swift` (`messageSwipeToReply`, `MessageSwipeToReply`, `MessageSwipeRecognizer`) | Attached in `ChatRowMenu`, outside the TOUCH1 hold, on every row that has a menu with Reply. The bubble is offset by the rule. The reply glyph (the menu's own `arrowBackUp`) sits in a 50 pt frame at the leading edge, sliding out and fading in. A shared heavy `UIImpactFeedbackGenerator` is prepared on `.began` and fires on each crossing. On `.ended` past 50 pt, it calls `ChatActions.reply`, the same action as the menu's "Trả lời", so the composer shows the reply chip and focuses (`Composer.swift`, `onChange(of: store.replyTarget)`). | S1–S5 |
| Gesture arbitration | `MessageSwipeRecognizer.Coordinator` | A UIKit pan, never simultaneous, that begins only for a rightward, mostly sideways velocity (S4). In addition: **(a)** it does not receive a touch that lands within 24 pt of the screen's leading edge, and **(b)** it requires the system's `UIScreenEdgePanGestureRecognizer` (the edge back swipe) to fail, so swiping back from the edge always works. **(c)** It makes the iOS 26 full-width content back swipe (`UINavigationController.interactiveContentPopGestureRecognizer`) wait for it to fail: a sideways swipe on a message replies, and anywhere else it still goes back. | S4, plus the brief's "must not fight the system back swipe" |
| Menu header face | `ios/App/Chat/Views/MessageMenu.swift` (`MessageActionsSheet.header`), `ios/App/Chat/Views/ChatFaces.swift` (`ChatFace.menuSender`) | `ChatFaceView` at 32 pt, before the name, summary and time. The row hands over the face and the Matrix thumbnail loader in `MessageOverlayRequest`, because the sheet is presented outside the chat's environment modifiers. An incoming sender uses `ChatFace.incoming`, the same face as the transcript. My own message uses my member photo, or else the event's profile, and never the room's face. My own message without a name on the event now says "Bạn" (Element X always names the sender). | H1 |
| Add reaction | `MessageActionsSheet.reactions` | The quick reactions scroll as before (`menu.reactions`). The add button sits after them, outside the scroll (`menu.addReaction`, labelled with `ChatCopy.Key.react`, "Bày tỏ cảm xúc", 44 pt target). It closes the menu and opens the picker from the sheet's `onDismiss` (`afterOverlay`), not after a fixed delay. | R1 |
| Reaction picker | `MessageMenu.swift` (`EmojiReactionPicker`, `EmojiKeyboardField`, `EmojiKeyboardTextField`), `ios/Sources/AtumChat/SwipeToReply.swift` (`EmojiReactionInput`) | A small sheet: a navigation bar with Cancel (`ChatCopy.Key.cancel`), its name kept but not drawn (`phoneScreenName`, the app's rule), over the **system emoji keyboard**. A caretless text field takes focus when it reaches a window. Its `textInputMode` picks the active input mode whose `primaryLanguage` is `"emoji"`, else the current keyboard. The first emoji typed toggles my reaction through `ChatActions.toggleReaction` (the menu's own path), with a heavy tick, and the sheet dismisses. Later input is ignored, and so is non-emoji text. | R2, R3 |
| Reduce Motion | `MessageMenuModifier` | The held bubble now lifts to 1.05 under Reduce Motion as well. The lift animation is `nil` under Reduce Motion (and under the UI-test flag), so the lift and shadow appear at once. | M1 |

### Why the system emoji keyboard, not a library or a hand-rolled grid

The brief's order of preference was: a system or native approach, then a
mature permissive library, then a hand-rolled grid.

- **System (chosen).** iOS has no public emoji-picker view. The system emoji
  keyboard is the native picker. It already has everything Element X's sheet
  has: search, frequently used first, categories, plus skin tones, which
  Element X's grid lacks. It stays current with each iOS Unicode update and
  needs no data file. Apple's Messages opens this keyboard from its own
  tapback row. The code is about 60 lines of public UIKit:
  `UITextField.textInputMode`, `UITextInputMode.activeInputModes` and
  `primaryLanguage`.
- **Libraries considered.** `matrix-org/emojibase-bindings` (Element X's
  choice) is data only, so we would still hand-roll the grid, search and
  recents. MIT UIKit pickers such as `ElegantEmojiPicker` and `MCEmojiPicker`
  each add an SPM dependency, a licence entry and a second emoji dataset to
  keep current. They also bring their own visual language, which we would
  restyle to the Kit. None of them beats the system keyboard on parity or
  upkeep.
- **Hand-rolled.** Not needed.

**Copy.** All the picker's words are exported keys: `src.matrix.chat-copy.copies.react`
(button label and the picker's name) and `src.matrix.chat-copy.copies.cancel`.
The swipe glyph has no words (it is hidden from VoiceOver, where the menu's
accessibility actions already offer "Trả lời"). **No copy gaps.**

## 3. Still differs from Element X, and why

- **The picker is the system emoji keyboard, not Element X's grid sheet.** See
  above. Element X marks the emoji I already reacted with on a filled circle.
  The keyboard cannot, but picking one of them still removes it (a toggle, as
  in Element X). If a person has removed the emoji keyboard, their current
  keyboard appears and its text is ignored. They can switch to emoji with the
  globe key.
- **No add-more button on the timeline's reaction chips** (Element X R1,
  `TimelineReactionsView.swift#L69-L74`). It would change the transcript's
  rendering beyond the menu, which needs a desktop-parity check first. It is a
  follow-up.
- **The add button's glyph is the Kit's smiley**, not a smiley-plus. The
  vendored Phosphor subset has no smiley-plus (`AtumGlyph`). Adding one means
  regenerating the symbol set (`scripts/generate-phosphor-symbols.py`).
- **The swipe replies only on `.ended`.** Element X also replies on
  `.cancelled` or `.failed` past the threshold (S5). A system interruption,
  such as a call or a notification pull, should not send a person into a
  reply.
- **Only a rightward pan starts the swipe.** Element X begins for any
  mostly-horizontal pan and ignores leftward travel. Ours does not take a
  leftward pan at all, so it can never swallow one.
- **Back-swipe arbitration (S4 additions a–c).** Element X does nothing
  explicit here. Its rooms pass a back swipe through the same table-view
  recognizers. We make it explicit because a 1:1 bubble starts 16 pt from the
  screen edge, inside the system edge zone, and because iOS 26 adds the
  full-width content back swipe.
- **Swipe under Reduce Motion.** Element X animates its follow spring either
  way (M2). The phone's motion rule (`ios/App/DesignSystem/Motion.swift`) is
  that nothing springs under Reduce Motion. So under Reduce Motion the bubble
  tracks the finger directly and returns with the 0.15 s Reduce Motion ease.
- **Avatar size.** 32 pt, Element X's timeline avatar size, rather than our
  24 pt transcript face. This matches its header's proportions.

## 4. Verification (1 Dec 2026, worker run)

| Check | Result |
|-------|--------|
| `python3 scripts/design_lint.py` | OK. One new raw spring is marked `design-lint: allow` (spec S3). |
| `python3 -m unittest tests.test_design_lint tests.test_copy_keys_in_pin tests.test_ios_project_sources` | OK (24 tests). |
| Pure rules, as a standalone `swiftc` script over `SwipeToReply.swift` | Matches the spec. 120 pt of finger travel gives 47.5 pt of bubble travel (no reply); 150 pt gives 52.7 pt (reply); 1000 pt gives 100 pt. The emoji filter keeps 👍, 😂, 👍🏽, ❤️, 🇻🇳 and 1️⃣, and rejects "chào 123 #*" and a text-style ❤. The tracker ticks `[false, true, false, false, true]`. |
| `python3 scripts/public_guard.py --base origin/main --head HEAD` (run by itself) | Exit 0, recorded in the commit's session note. |
| Local Debug build | **Skipped.** Swap had 573 MB free, below the brief's 1.5 GB floor. The new SwiftUI and UIKit code was reviewed by hand against the APIs TOUCH1 already uses (`UIGestureRecognizerRepresentable`, the delegate pattern, `presentation*`). |
| Unit tests (`SwipeToReplyTests`) and UI tests | Written, not run locally. See the dispatch below. |

New tests:

- `ios/Tests/AtumChat/SwipeToReplyTests.swift`: the swipe exists only where
  the menu offers Reply; only a rightward, mostly sideways pan starts; the edge
  strip; the eased offset and its maximum; the threshold; the icon fade; one
  tick per crossing; and the picker's emoji filter.
- `ios/UITests/ComposerAndMenuUITests.swift`, `MessageMenuUITests`:
  - `testSwipingAMessageRightRepliesToIt`: a swipe sets the reply chip, and
    the chat stays open.
  - `testASwipeFromTheLeftEdgeStillGoesBack`: an edge swipe level with a
    message still pops the chat, and no reply is set.
  - `testTheAddReactionButtonOpensThePickerAndSendsTheReaction`: the add
    button opens the picker; typing 🎉 sends my reaction; Cancel sends
    nothing.

**Hosted lane check to dispatch** (`docs/ci-lane-check.md`). It builds the app
and its test targets, and runs the swift rules:

```sh
gh workflow run lane-check.yml --ref main -f ref=wip/touch2 \
  -f app_tests="S6PresentationTests AvatarArtTests" \
  -f swift_filter="SwipeToReplyTests|MessageMenuRulesTests"
```

**UI tests.** The lane check runs no UI tests. Run the three new tests
locally, under the heavy-build lock, or on the PR's UI shards. **Pre-existing
gap, found here and not changed:** `ui-tests.yml` builds its shard selectors
from UI test *file* names
(`-only-testing:AtumMobileUITests/<file stem>`). The classes in
`ComposerAndMenuUITests.swift` are `ComposerUITests`, `MessageMenuUITests`,
`TurnStopUITests` and `PhoneModelPickerVisualsUITests`. No class is named
`ComposerAndMenuUITests`, so the hosted shards probably select none of them.
That includes TOUCH1's menu tests and these three. Run them explicitly:

```sh
xcodebuild … test-without-building \
  -only-testing:AtumMobileUITests/MessageMenuUITests/testSwipingAMessageRightRepliesToIt \
  -only-testing:AtumMobileUITests/MessageMenuUITests/testASwipeFromTheLeftEdgeStillGoesBack \
  -only-testing:AtumMobileUITests/MessageMenuUITests/testTheAddReactionButtonOpensThePickerAndSendsTheReaction
```

**Device check (owner or coordinator):**

1. Swipe a bubble right slowly. Expected: it follows the finger, gets heavier
   to move, a reply arrow fades in, and a heavy tick fires at about 134 pt of
   finger travel. Lift: the reply chip appears, the keyboard comes up, and the
   bubble springs back. Lift before the tick: no reply.
2. Scroll the chat vertically with a finger starting on a bubble, including
   diagonally. Expected: it scrolls, and the bubble never shifts.
3. Swipe from the very left edge level with a bubble. Expected: the chat
   goes back. Swipe right on empty space between rows (iOS 26 content back
   swipe). Expected: it also goes back.
4. Hold a bubble, open the menu. Expected: the header shows the sender's
   face (mine on my own messages). Tap the smiley at the end of the reaction
   row. Expected: the menu closes, a short sheet with Cancel opens above the
   emoji keyboard, and the keyboard shows its search and frequently used
   emoji. Pick one: it shows as my reaction, and the sheet closes.
   **Verify that the short sheet sits above the keyboard.** If it does not,
   raise its detent (`EmojiReactionPicker.barHeight`).
5. With Reduce Motion on, hold a bubble. Expected: it lifts at once, with no
   spring.
