# 2026-12-01: TOUCH1, scroll, touch and hold feel as in Element X

Branch `feat/touch1-element-x-gestures`, based on `origin/feat/r17-integration`
(release PR #129) at `8ec636ac`. The plan, the Element X behaviour spec (with
file:line citations) and the diagnosis are in
`docs/plans/touch1-element-x-gestures.md`.

## Why

Owner, 1 Dec 2026: resting a finger on a bubble while scrolling makes it wobble
as if long-pressed. With the long-press menu open, only some taps close it. The
owner asked for the scroll, touch, press and hold behaviour to match Element X
iOS, as part of chat parity.

**Licence.** Element X is AGPL-3.0. We read it for behaviour only (APIs,
timings, feedback, dismissal). All code here is our own, built on the same
Apple APIs.

## What changed

- **Chat bubble hold** (`ios/App/Chat/Views/MessageMenu.swift`). There is now
  one UIKit long press at 0.25 s, and it never recognises simultaneously with
  other recognizers. A scroll that starts first fails it, so a resting finger
  shows nothing. Once the hold is recognised, the bubble lifts to 1.05 with a
  soft double shadow (a spring with 0.7 s response, delayed 0.1 s). The menu
  opens 0.5 s later with a heavy haptic. Lifting the finger earlier cancels it.
- **Message menu.** It is now a system sheet (`.sheet(item:)`, `.medium` and
  `.large` detents, drag indicator, `.page` sizing). The system's dim closes it
  on any tap outside, and a swipe down closes it too. The sheet holds a compact
  header, the reaction row (44 pt targets, heavy haptic), the primary items,
  then Report and Delete. Rows fade to 0.3 opacity while pressed.
- **Deleted:**
  - the 0.08 s press sink (the cause of the wobble);
  - the press-and-slide follower and its presenter state;
  - the hand-rolled full-screen overlay, the lifted copy and its image preview;
  - `AtumChat.MessageMenuLayout` and its unit tests;
  - the transcript's `scrollDisabled` while the menu was up.
- **Keyboard.** `.scrollDismissesKeyboard(.immediately)` (Element X's `.onDrag`)
  now applies on the transcript, the empty-chat greeting, the chat info sheet,
  the model picker, the roster and Start chat. The transcript's 24 pt
  downward-pan recognizer is deleted. Tap-to-dismiss stays, because the owner
  asked for it on 11 Nov 2026.
- **UI tests** (`ios/UITests/ComposerAndMenuUITests.swift`,
  `KitBoardCaptureUITests.swift`):
  - `testPressAndSlideOntoAReactionRunsItWithoutASecondTap` is replaced by
    `testATapAnywhereOutsideTheMenuClosesIt`, which taps three points on the dim
    and checks that each closes the menu;
  - `testTheLiftedMessageShowsOnceAndNothingCoversIt` is replaced by
    `testTheMenuSheetShowsTheMessageReactionsAndItems`;
  - `closeMenu` taps above the sheet and waits for it to go.
- **Docs.** `docs/ports/chat-menu-and-stop.md` (A1) and
  `docs/ports/polish-p3-chat-feel.md` (Issue 5) are marked as superseded.

## Decisions and trade-offs

- **The sheet replaces the Kit's FlowPhone3 floating overlay.** This is the
  largest visual change. The owner asked for Element X's behaviour "exactly",
  and Element X uses a system sheet, which removes every dismissal bug at once.
  Inside the sheet, the Kit's colours, glyphs and words are unchanged. If the
  owner wants the floating overlay back, restore the overlay views from
  `f4344d84^` and keep `MessageHoldRecognizer`: the press fix does not depend
  on the sheet.
- **No press-and-slide.** Element X has none, and it needed three recognizers
  running simultaneously, which caused the wobble.

## Verification

See `docs/plans/touch1-element-x-gestures.md` §7 for the run record.
