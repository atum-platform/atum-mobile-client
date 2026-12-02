# TOUCH1: scroll, touch and long-press feel as in Element X

Owner request, 1 Dec 2026: the app's touch feel is not right. Resting a finger
on a bubble while scrolling makes it wobble as if long-pressed. Once the
long-press menu is open, only some taps close it. The owner treats this as
chat parity: the scroll, touch, press and hold behaviour should match Element X
iOS, across the app.

**Licence.** Element X iOS is AGPL-3.0. Nothing below is copied or translated
from it. We studied its source for *behaviour only*: which system API it uses,
timings, feedback and dismissal. Then we implemented that behaviour in our own
code, using the same Apple APIs where Element X uses a system component.
Element X citations are pinned to commit `c0102051e93be4d7fa2da3fcbd45257d8224bf06`
(abbreviated `EX@c010205` below; base URL
`https://github.com/element-hq/element-x-ios/blob/c0102051e93be4d7fa2da3fcbd45257d8224bf06/`).

## 1. Inventory: our side (before TOUCH1, on `feat/r17-integration` @ 8ec636ac)

| # | Where | What |
|---|-------|------|
| A1 | `ios/App/Chat/Views/MessageMenu.swift:212-361` (`MessageMenuModifier`) | The bubble's long press. It runs three recognizers at once on every row. |
| A2 | `MessageMenu.swift:363-423` (`MenuPressSink`) | A UIKit long press with `minimumPressDuration = 0.08 s`. It recognises **simultaneously with every other recognizer**, including the transcript's scroll pan. On `.began` it sets `pressing = true`, which shrinks the row to `0.96` (`:262-265`). The row stays shrunk until the finger drifts past `allowableMovement` (10 pt). |
| A3 | `MessageMenu.swift:310-313` | A SwiftUI `LongPressGesture(minimumDuration: 0.35)` attached with `.simultaneousGesture`. It opens the menu. |
| A4 | `MessageMenu.swift:425-470` (`MenuPressFollower`) | A second UIKit long press at 0.35 s, also simultaneous. It follows the opening finger, so you can slide onto a menu item or reaction and run it on lift ("press and slide", polish P3). |
| A5 | `MessageMenu.swift:55-118` (`MessageActionsPresenter.pressBegan/slide/release/pressCancelled`, `targetFrames`, `commitTarget`, `highlighted`) | The slide-to-select state machine behind A4. |
| A6 | `MessageMenu.swift:568-870` (`MessageActionsOverlay`), `:1048-1051` | The menu itself: a hand-rolled `fullScreenCover` with a clear background. It draws a blurred, dimmed backdrop, a lifted copy of the bubble, a glass reaction capsule and a glass menu, placed by `MessageMenuLayout` (`ios/Sources/AtumChat/MessageMenuLayout.swift`). The backdrop's `onTapGesture` (`:711-719`) and the copy's `onTapGesture` (`:643`) close it. |
| A7 | `MessageMenu.swift:281`, `:669` | Haptics: a medium impact when the menu opens, and a selection tick while sliding. |
| A8 | `ios/App/Chat/Views/ChatScreen.swift:154` | `.scrollDisabled(presenter.actionsOverlay != nil)`, so the slide in A4 cannot scroll the transcript. |
| A9 | `ios/App/Chat/Views/TranscriptView.swift:176-182`, `:1100-1170` | Transcript keyboard: `.scrollDismissesKeyboard(.interactively)`, plus two UIKit recognizers that run beside everything: a tap that hides the keyboard (owner, 11 Nov 2026) and a downward pan of more than 24 pt that hides it (Telegram's rule). |
| A10 | `ios/App/Home/HomeScreen.swift:3025`, `:3039-3060`, `:3087` | Roster rows: system `.contextMenu` and system `.swipeActions` on a plain `List`. The list has no keyboard-dismiss rule. |
| A11 | `HomeScreen.swift:1593` (Start chat list, `.searchable`) | A system `List` with no keyboard-dismiss rule. |
| A12 | `ios/App/Chat/Views/AgentPetStage.swift:526`, `ios/App/Company/ConversationViews.swift:429` | System `.contextMenu`. |
| A13 | `ios/App/Chat/Media/MediaRows.swift:103`, `:410` | `onTapGesture` to open media. It sits inside the row's long press (A1). |
| A14 | `ios/App/DesignSystem/AtumKit.swift:387`, `ios/App/DesignSystem/AtumSharedControls.swift:122` | Kit button press styles: scale 0.98 and opacity 0.65. These are button press states, not holds. |
| A15 | `ios/App/Chat/AgentScreen/AgentScreenPage.swift:311-370` | A UIKit long press that forwards touches to a remote agent screen. Element X has nothing like it, so it is out of scope. |

## 2. Element X behaviour spec (observed in source, not copied)

| # | Behaviour | Element X source |
|---|-----------|------------------|
| X1 | **The bubble long press is one UIKit `UILongPressGestureRecognizer`**, wrapped with `UIGestureRecognizerRepresentable` (their note: SwiftUI's own long press conflicts with the scroll view on iOS 18). `minimumPressDuration = 0.25 s`. `allowableMovement` is the default (10 pt). Its delegate **refuses to recognise simultaneously with any other recognizer**. So a scroll that starts first fails the press, and a press that starts first keeps the scroll from starting. | `ElementX/Sources/Screens/Timeline/View/Style/LongPressWithFeedback.swift#L130-L166` |
| X2 | **Press feedback starts only once the hold is recognised (0.25 s still).** The bubble then *grows* to 1.05 and gains two soft shadows (black 0.2 at radius 12, and black 0.1 at radius 3, on a compositing group), animated with `.spring(response: 0.7)` delayed 0.1 s. Release, cancel or fail returns it with the same spring and no delay. There is no shrink and no feedback on touch-down. | `LongPressWithFeedback.swift#L19-L33`, `#L60-L69` |
| X3 | **The menu opens 0.5 s after the hold is recognised** (about 0.75 s from touch-down), with a heavy impact haptic. Lifting the finger before then cancels it. Their comment: a shorter wait lets the press win over long-pressing links. | `LongPressWithFeedback.swift#L35-L58` |
| X4 | The bubble wires an empty `onTapGesture` before the long press (an iOS 17 workaround). The reactions under it get an empty `onTapGesture` so the long press does not steal their taps. | `ElementX/Sources/Screens/Timeline/View/Style/TimelineItemBubbledStylerView.swift#L193-L196`, `#L211-L222` |
| X5 | **The menu is a system sheet**: `.sheet(item:)` with `.presentationDetents([.medium, .large])`, `.presentationDragIndicator(.visible)`, `.presentationSizing(.page)` and an opaque canvas background. It is dismissed by **any tap on the dimmed area outside the sheet**, by swiping it down, or by an action. Nothing is hand-rolled. | `ElementX/Sources/Screens/Timeline/View/TimelineView.swift#L35-L51`, `ElementX/Sources/Screens/Timeline/View/ItemMenu/TimelineItemMenu.swift#L23-L60` |
| X6 | The sheet's content, top to bottom: a compact header (sender's avatar, name, a one-line description of the message, and the time); a divider; a scrolling body with a horizontal reaction row (a reacted emoji sits on a filled circle, plus an "add reaction" button); a divider; the primary actions; a divider; the secondary actions, with destructive ones in red. There is no lifted copy of the bubble. | `TimelineItemMenu.swift#L62-L111`, `#L113-L167`, `#L181-L190` |
| X7 | A menu row is a full-width icon-and-title button with 16 pt padding. **Pressed, it fades to 0.3 opacity.** There is no scale. | `ElementX/Sources/Other/SwiftUI/Layout/MenuSheetLabelStyle.swift#L20-L53` |
| X8 | Tapping a reaction gives a heavy impact, dismisses the sheet and toggles the reaction. An action dismisses the sheet first and then runs. | `TimelineItemMenu.swift#L153-L167`, `#L192-L202` |
| X9 | **Timeline keyboard: `keyboardDismissMode = .onDrag`.** Any drag of the timeline hides the keyboard at once, in either direction. There is no tap-to-dismiss. | `ElementX/Sources/Screens/Timeline/TimelineTableViewController.swift#L202` |
| X10 | **Room list:** a system `.contextMenu` on each room cell (a lift preview, dismissed by tapping anywhere). The cell's button style changes the background only when selected; it has no pressed scale. The list uses `.scrollDismissesKeyboard(.immediately)`. | `ElementX/Sources/Screens/HomeScreen/View/HomeScreenRoomList.swift#L38-L75`, `ElementX/Sources/Screens/HomeScreen/View/HomeScreenRoomCell.swift#L178-L187`, `ElementX/Sources/Screens/HomeScreen/View/HomeScreenContent.swift#L107` |
| X11 | **Other lists with a search field** (start chat, invite, search) use `.scrollDismissesKeyboard(.immediately)`. | `ElementX/Sources/Screens/InviteUsersScreen/View/InviteUsersScreen.swift#L22`, `ElementX/Sources/Screens/SearchScreen/View/SearchScreen.swift#L96`, `ElementX/Sources/Screens/CreateRoomScreen/View/CreateRoomScreen.swift#L52` |
| X12 | **Swipe right to reply:** a UIKit pan, not simultaneous, with a 50 pt threshold and a heavy haptic. | `ElementX/Sources/Screens/RoomScreen/View/SwipeRightAction.swift#L11-L60`, `#L151-L176` |
| X13 | Accessibility: with VoiceOver on, the long press is replaced by a named accessibility action that opens the menu. | `ElementX/Sources/Screens/Timeline/View/Style/AccessibleLongPress.swift#L17-L34` |

## 3. Diagnosis

### Bug 1: resting a finger while scrolling makes the bubble wobble

`MenuPressSink` (A2) begins after **0.08 s** of stillness. Its delegate returns
`true` for `shouldRecognizeSimultaneouslyWith`, so it keeps running beside the
transcript's scroll pan. When a finger lands on a bubble and rests for about
0.1 s before it drags (which is how people start a scroll, or how they stop a
fling), the sink begins, and the row shrinks to 0.96 with the standard motion.
The scroll pan then starts. Because the two recognise simultaneously, the scroll
does not cancel the sink. The row springs back only once the finger has
travelled past 10 pt. That shrink-then-spring while scrolling is the wobble. A
deceleration-stopping touch triggers it most often, because a finger that stops
a fling usually rests first.

Element X shows nothing until the hold is recognised at 0.25 s (X1). Its press
is not simultaneous with the scroll, so once the scroll pan starts, the press
fails before any feedback. Its visible change also waits another 0.1 s (X2).

### Bug 2: the open menu closes only on some taps

The overlay (A6) is a hand-rolled `fullScreenCover` with a clear background.
Only two views in it close the menu: the backdrop and the lifted copy. Taps on
anything else do not:

- **The glass capsule and the glass menu.** Their padding, the gaps between the
  emoji, the dividers and the rim are hit-testable, because the glass background
  is a filled shape. They have no action, so a tap there is swallowed.
- **The backdrop before it settles.** The backdrop has `.opacity(shown ? 1 : 0)`.
  SwiftUI does not hit-test a fully transparent view, so until the
  measure-then-animate pass sets `shown`, taps fall through to nothing.
- **The keyboard.** If the menu opened with the keyboard up, the keyboard window
  sits above the cover. Taps there type instead of closing the menu.
- **A stuck close.** `close()` is guarded by `closing`, which clears only in the
  animation's completion. If that completion is dropped (for example, the cover
  is torn down mid-animation), every later tap is ignored.

Element X avoids all of this with the system sheet (X5). UIKit's dimming view
covers everything outside the sheet, and any tap on it dismisses the sheet.

## 4. Gaps and planned change per surface

### Chat timeline (this change)

1. **The press: one UIKit long press, as in X1.** It is not simultaneous with
   any other recognizer, and it begins at 0.25 s. Delete `MenuPressSink`,
   `MenuPressFollower`, the SwiftUI `LongPressGesture` and the slide-to-select
   state in the presenter (A2-A5).
2. **The feedback: as in X2.** It appears only once the hold is recognised:
   scale 1.05 and two soft shadows, with a 0.7 s response spring delayed 0.1 s.
   Remove the touch-down shrink to 0.96. Under Reduce Motion, the shadow still
   shows but the bubble does not scale (our accessibility rule). Under the
   UI-test flag nothing animates (`ChatMotion.disabledForUITests`, as Element
   X's `disabledDuringTests`).
3. **The menu opens 0.5 s after recognition, with a heavy haptic, as in X3.**
   Lifting the finger earlier cancels it.
4. **The menu is a system sheet, as in X5-X8.** Use `.sheet(item:)` with
   `.medium`/`.large` detents, a visible drag indicator, `.page` sizing and the
   Kit's surface colour as the background. The content is a compact header
   (name, one-line description, time), the reaction row, the primary actions,
   then the secondary actions (report, delete in danger red). Menu rows fade to
   0.3 when pressed. The system's dimming view closes the sheet on any tap
   outside it, and a swipe down also closes it. This removes the hand-rolled
   cover, the lifted copy, the glass capsule and menu, and `MessageMenuLayout`
   with its tests (A6, A8). Items that present a sheet or move focus still run
   from the sheet's `onDismiss` (existing `afterOverlay`), so there is no timed
   wait.
5. **Keyboard: `.scrollDismissesKeyboard(.immediately)`**, the SwiftUI
   equivalent of `.onDrag` (X9). Delete the 24 pt downward-pan recognizer. Keep
   tap-to-dismiss: the owner asked for it on 11 Nov 2026, and Element X has no
   rule against it (see §6).

### Room list and Start chat (this change)

6. Roster rows already match X10: a system `.contextMenu`, system
   `.swipeActions`, and a plain button style with no pressed scale. Add
   `.scrollDismissesKeyboard(.immediately)` to the roster list and to the Start
   chat list (X10, X11).

### Composer (no change needed)

7. Element X's composer has no hold behaviour beyond its buttons. Its drag
   grabber resizes the expanded rich-text composer, which we do not have. Our
   composer buttons use button press states (A14), as Element X's do. No
   change.

### Other main scroll surfaces (no change needed)

8. The `.contextMenu` uses (A12) are already the system API. Media taps (A13)
   are fine under the new press: a tap ends before 0.25 s, so the press never
   begins.

### Deferred (next slice)

9. **Swipe right to reply (X12).** This is a new gesture, not a fix. It needs
   its own UIKit pan that never fights the navigation back-swipe, and it needs a
   device check. Planned as TOUCH2.
10. **The header avatar and the "add reaction" button (X6).** We have no emoji
    picker yet, and the avatar needs the row's `ChatFace` plumbing. Both are
    TOUCH2.

## 5. Built

| Surface | Change | Element X basis |
|---------|--------|-----------------|
| Chat bubble press | `MessageMenuModifier` now attaches one `MessageHoldRecognizer` (UIKit long press, 0.25 s, never simultaneous). `.began` sets `holding`. The bubble lifts to 1.05 with two soft shadows on a spring of response 0.7 delayed 0.1 s. A cancellable task opens the menu 0.5 s later, and a heavy `sensoryFeedback` fires on open. `.ended`, `.cancelled` and `.failed` cancel the task and drop the lift. | X1, X2, X3 |
| Chat menu | `MessageActionsSheet` presented with `.sheet(item:onDismiss:)`, with `.medium`/`.large` detents, `.page` sizing, a visible drag indicator and the Kit surface background. Content: a compact header (`menu.preview`), a horizontal reaction row (`menu.reactions`, 44 pt targets, a filled circle on mine, a heavy impact on tap), then the actions (`menu.items`) as primary and secondary groups with dividers, using `MenuSheetRowStyle` (0.3 opacity when pressed). | X5, X6, X7, X8 |
| Deleted | `MenuPressSink`, `MenuPressFollower`, the SwiftUI `LongPressGesture`, the press/slide/release state machine, `MessageMenuTarget`, `MessageActionsOverlay`, `MessageMenuPreview`, `MessageMenuImagePreview`, `HugWidth`, `MessageMenuLayout` (and its tests), and the transcript's `scrollDisabled` while the menu is up. | X5 (system sheet replaces the hand-rolled cover) |
| Transcript keyboard | `.scrollDismissesKeyboard(.immediately)`. The 24 pt pan recognizer is deleted. Tap-to-dismiss is kept. | X9 |
| Roster, Start chat | `.scrollDismissesKeyboard(.immediately)`. | X10, X11 |
| UI tests | The press-and-slide test is replaced by `testATapAnywhereOutsideTheMenuClosesIt`, which taps the dimmed area at several points above the sheet and checks that each tap closes it. The lifted-copy layout test is rewritten for the sheet's parts. `closeMenu` and the Kit board capture now tap above the sheet. | X5 |

## 6. Still differs from Element X, and why

- **Tap on the transcript hides the keyboard.** The owner asked for this on
  11 Nov 2026 (Telegram and Messages behave this way). Element X has no tap
  rule. We kept it because it cancels no touch and does not change the press
  feel.
- **No swipe right to reply, no header avatar, no "add reaction" picker.**
  These are deferred to TOUCH2 (§4, items 9 and 10).
- **Visual tokens.** The sheet uses the Kit's colours, glyphs and words, not
  Compound's. That is the same behaviour in our design language.
- **Reduce Motion.** Element X scales the bubble regardless. We keep the shadow
  and skip the scale when Reduce Motion is on. *Superseded by TOUCH2
  (`docs/plans/touch2-element-x.md`, spec M1):* Element X's hold spring turns
  itself off under Reduce Motion, so the lift and shadow just appear. We now do
  the same.

## 7. Verification (1 Dec 2026, worker run)

| Check | Result |
|-------|--------|
| `python3 scripts/design_lint.py` | OK. One raw spring is marked `design-lint: allow` (spec X2). The baseline was updated for the raw values that were removed. |
| `python3 -m unittest tests.test_design_lint tests.test_copy_keys_in_pin tests.test_ios_project_sources` | OK (24 tests). |
| `python3 -m unittest discover -s tests` | 7 failures and 34 errors, all in the SDK pin, founder-pack, longpoll and app-icon modules. None of them reads a file this change touches, and CI does not run those modules in `public-client.yml`. |
| `python3 scripts/public_guard.py --base origin/main --head HEAD` (run by itself) | Exit 0 ("PASS: 50 new commits"). |
| Local Debug compile | **Skipped.** Swap had 1.17 GB free, below the brief's 1.5 GB floor. The code was reviewed by hand against the APIs the deleted code already used (`UIGestureRecognizerRepresentable`, `sensoryFeedback`, `presentation*`). |
| Unit and UI tests | Not run locally (the brief allows no local suite). |

**Hosted lane check to dispatch** (see `docs/ci-lane-check.md`):

```sh
gh workflow run lane-check.yml --ref main -f ref=wip/touch1 \
  -f app_tests="S6PresentationTests S2StateTests" \
  -f swift_filter="AssistantTurnStopTests|AssistantTurnSignalTests|AssistantTurnStopControllerTests"
```

The pull request's UI shards then cover `ComposerAndMenuUITests` (including
the new `testATapAnywhereOutsideTheMenuClosesIt` and
`testTheMenuSheetShowsTheMessageReactionsAndItems`), `KitBoardCaptureUITests`,
`ChatKindsUITests` and `TranscriptKeyboardAndFoldUITests`.

**Device check (owner or coordinator):**

1. Scroll a chat with a finger resting on a bubble, then stop a fling on a
   bubble. Expected: no wobble.
2. Hold a bubble. Expected: it lifts at about 0.35 s and the sheet opens at
   about 0.75 s with a heavy tick.
3. Tap the dim at several places, and swipe the sheet down. Expected: each
   closes it.
4. Drag the transcript with the keyboard up. Expected: the keyboard hides at
   once.
