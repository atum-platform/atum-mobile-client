# Long-message fold: Show more on the time row, fold later, no reflow

- **Request (owner, 2026-12-11, verbatim):** "small UI thing: when a message is
  long and we have the truncation with "show more" like this, i think the
  footer is too thick and unneccessary - see Whatsapp there, how the Read more
  text is on the same row as the timestamp? I do like the little translucent
  fade we have. Also I think we truncate too soon - see how Whatsapp truncates:
  the message ran almost 2 screen lengths before truncation. Also when I click
  Show more, when the text expands, there is still a shift in the text body -
  meaning the part before the truncation does not stay exactly as I already
  read it, but shifts a little (probably due to re-organization of the text
  with the added text untruncated) and this breaks the reading flow from UX
  perspective - we don't want that. Look at Element X code see how they do it."
- **Branch:** `feat/ios-message-fold-polish`, from `main` (`7777beca`).
- **Built by:** Claude Opus 5.5 (UI/UX implementation sub-agent). Local commit
  only: no push, no PR, no CI.

## What changed

### A. "Show more" shares the time row (no extra footer row)

- `ios/App/Chat/Views/BubbleMeta.swift`: `BubbleCornerLayout` takes an optional
  accessory part, marked with the new `BubbleCornerAccessory` layout value. The
  accessory goes on the corner's own row at the leading edge, inset 14 pt to
  line up with the text. The time stays trailing, and the two text baselines
  are level. With no time to draw (`.hidden`), the accessory has the row to
  itself.
- `ios/App/Chat/Views/MessageFoldViews.swift`: `MessageFoldToggle` now lays out
  at the height of its words, so it no longer reserves a 44 pt row. It keeps a
  44 pt button frame for touch, VoiceOver and the accessibility audit's
  hit-region rule, padded out by 12 pt and pulled back in with
  `.padding(.vertical, -12)`. That reach overhangs the fade line above and the
  bubble's bottom padding below, but does not make the row thicker. The toggle
  always reserves the width of the wider word ("Show more" or "Show less"), so
  the time row and the bubble keep the same width when it flips.
- `ios/App/Chat/Views/MessageBubbleRow.swift`: text bubbles, both plain and
  quoted, and both mine (plain and `rendersOwnRichText`) and people's, pass the
  toggle to `withMeta(…, accessory:)`. There are two exceptions:
  - With Bot API buttons, the toggle stays stacked above the buttons in its
    full 44 pt row (`stackToggle`). Putting "Show more" under the buttons would
    sit it away from the text it opens, and its reach would overhang the
    buttons' own tap targets.
  - In a team space's flat runs there is no in-bubble time row, so the toggle
    keeps a full 44 pt row of its own.
- The fade (the mask's one-line gradient) is unchanged. So are the copy and its
  keys (`MessageFoldPendingCopy`, the `mobileChatCopy.showMore` /
  `mobileChatCopy.showLess` export keys). No new strings.

### B. Fold later, by height

- `ios/Sources/AtumChat/MessageFold.swift`: the fixed 20-line threshold with 12
  lines shown is replaced by `MessageFold.rule(screenHeight:lineHeight:)`.
  - A body folds when it is taller than **2.25 screen heights**.
  - When folded it shows **1.75 screen heights**, rounded down to whole body
    lines so the clip lands on a line edge. WhatsApp runs almost two screens
    before its Read more.
  - Slack: a fold always hides at least `minimumHiddenLines` (8) lines, and in
    practice about half a screen. A folded body never shows fewer than 12
    lines.
  - On an iPhone 15 (852 pt window, 21 pt body lines) this is 71 lines shown,
    folding past 91 lines (tested).
- `MessageFoldMeasure.rule(_:)` / `foldedHeight(_:)` work this out from the
  **window** height and the Dynamic Type body line height.
- The measure cache key now includes the threshold, so a window height change
  (rotation, Stage Manager) measures again.
- The short-text shortcut now uses half the threshold.
- `TranscriptView.noteReading` puts its fold line at the same `foldedHeight`.
  The rule that a message the reader is reading below its fold line stays open
  once final is unchanged (`MessageFoldBook`).

### C. No reflow on Show more

- **Cause found.** Every text bubble is a `BubbleStack(tightens: true)`. The
  tight hug (`BubbleGeometry.tightWidth`) narrows a wrapped bubble by up to one
  space, to the narrowest width at which every part keeps its height. A folded
  body is a fixed-height clip, so at any width its height "kept", and the
  folded bubble always took the full one-space trim. The open bubble only
  trimmed as far as the full text's line breaks allowed. So the folded text
  wrapped up to about 6 pt narrower than the open text, and Show more re-broke
  the lines near the edge. The reader sees this as a shift in the text already
  read.
- **Fix.** `MessageFold.tightensBubble(showsToggle:)` turns the trim off for any
  message that can fold, in both states. Both states now lay the text out at
  the one width the text sets. `messageFold(_:size:)` also applies
  `.fixedSize(horizontal: false, vertical: true)` before the clip frame. The
  frame therefore never proposes a shorter height to the text, and the full
  text is always laid out once and clipped. Expanding only grows the frame. The
  cost is that a long bubble can end up to one space wider than its words,
  which is invisible on a 2+ screen message that is already at the widest
  bubble.
- **Scroll.** No change was needed. `rowOpening` already holds the toggled
  row's top (`scratch.anchor`, `pendingHold`) through `viewport.scroll.command`
  (`ScrollCommandSlot`), so the row's top stays where it was on screen. With
  identical line breaks above the fold, every already-read line keeps its y.
  No `.scrollPosition` binding was added.

### Fixtures and tests

- `ScriptedChats.twoScreenAnswer(seed:)` was renamed to `longAnswer(seed:)`
  and is now a two-week plan (about 4 screens). At about 2 screens the old
  answer sat on the new threshold, and the UI tests (`TranscriptKeyboardAndFold`,
  `TranscriptUITests` U2, `GScrollUITests` check 8) and `chat.bubbles-live`
  need it to fold.
- Quân's message in `chat.bubbles-group` (about 1 screen) no longer folds. The
  doc comment says so. It is not asserted anywhere, and the App Store capture
  scenario is unchanged.
- `ios/Tests/AtumChat/MessageFoldTests.swift`:
  - The rule: numbers, window and text-size scaling, and the floor with slack.
  - `tightensBubble`.
  - A CoreText test. For widths 240–340 pt, the lines a fold clip shows are
    exactly the open layout's first lines, break for break. The same text laid
    out one space narrower (the old trim) re-breaks somewhere in the range.
- `ios/AppTests/ChatViewsOptimizationTests.swift`: the "long" bodies grew from
  25 to 160 paragraphs, and the threshold now comes from
  `MessageFoldMeasure.rule(.large)`.

## Element X findings (adopt-before-build)

Read at `element-hq/element-x-ios` `develop` `1fa8603f` (2026-12-10).
**Licence: AGPL-3.0-only OR LicenseRef-Element-Commercial**, not Apache-2.0.
The repo `LICENSE` is GNU AGPL v3, and every source header carries the SPDX
tag. Under the playbook, **no code was copied or adapted**. Only the layout
principle is reused, and it is credited in comments.

- **Element X has no long-message fold.** It has no "Read more", line limit or
  height cap on message bodies. A long message renders in full.
- **Message text always lays out at its ideal height.**
  `ElementX/Sources/Screens/Timeline/View/TimelineItemViews/FormattedBodyText.swift`
  (around lines 103–107) applies `.fixedSize(horizontal: false, vertical: true)`
  to each plain-text component inside `TimelineBubbleLayout`, so no container
  ever proposes a shorter height to the text. We reuse this principle in
  `messageFold`: fixed size first, then clip.
- **Timestamp on the last line.** `FormattedBodyText` passes a
  `trailingReservedSize` to the last plain-text component only (around lines
  70–105). TextKit then decides whether the overlaid timestamp fits on the last
  line or goes to a new one. When the body ends in a block (quote or code), an
  empty plain-text component is appended to reserve the space. Our
  `BubbleMeta.room` / `CornerRoomText` already does the same thing.
- **Expandable content.** `DetailsView` (`FormattedBodyText.swift`, around line
  171) and `CollapsibleRoomTimelineView.swift` toggle `@State isExpanded` and
  insert the content below. They never re-lay out what is above, which is the
  same principle as ours.
- **Bubble width.** `ElementX/Sources/Screens/Timeline/View/Style/TimelineBubbleLayout.swift`
  measures greedy parts (quotes, code) hidden at their natural size so that
  they do not widen the bubble. Our `BubbleStack.hugWidth` already does this.
  Element X does no "tight hug" trim, which is the step that caused our reflow.

## Decisions

- **Window height, not the transcript's visible height.** The measure runs
  before layout (G-scroll: no geometry feedback), and the transcript's height
  changes with the keyboard. Basing the threshold on the transcript would
  refold messages whenever the keyboard came up.
- **1.75 / 2.25 screens.** These match "almost two screens" for what is shown
  and keep at least half a screen hidden, so a fold is never pointless.
- **Toggle ink and weight unchanged** (semibold `subheadline`, bubble ink).
  WhatsApp uses its accent colour, but the Kit rule is that links and actions
  are ink, never iOS blue (`NativeRichText` §0.2). A look pack's ink and the
  own-bubble ink keep their measured contrast this way. Copy is unchanged; no
  copy change is needed.
- **Trim off for foldable bubbles rather than teaching the trim about clips.**
  This is one boolean with a test. The alternative was to probe the unclipped
  height through the layout, which would add custom layout plumbing for an
  invisible gain.

## Verification

| Check | Result |
| --- | --- |
| `swift build --package-path ios --target AtumChatTests` (scratch build path) | Passed |
| `xctest AtumChatTests.MessageFoldTests` | 16 tests, 0 failures |
| `xctest AtumChatTests` (whole bundle, incl. `ScriptedTests`) | 1430 tests, 0 failures |
| `swiftc -typecheck -swift-version 6`, iOS 26 Simulator SDK: new `BubbleCornerLayout` accessory row, `MessageFoldToggle` and `messageFold` (app types stubbed) | Clean (a deliberate bad file errors, so the check is live) |
| macOS `ImageRenderer` harness: the real `BubbleCornerLayout` + `BubbleStack` + `messageFold` + toggle, folded vs open | New: **0 bytes** differ by more than 2/255 above the fold (only ±1 mask-compositing noise). Old trimmed layout: **304,323** bytes differ (the reflow reproduced). The footer renders as one row: Show more leading, time trailing. |
| `xcodebuild build` (iOS Simulator, arm64, scratch DerivedData) | **Not completed.** Stopped by a disk guard at 1 GiB free: the MacBook Air had about 4 GiB, and DerivedData reached 5.1 GiB while it was still compiling the MatrixRustSDK module, before the app target. DerivedData deleted afterwards. |
| AppTests / UI tests | Not run (they need the app build) |

The harness lives in the session scratchpad only, not in the repo. The renders
are attached to the hand-off report.

## Follow-ups

- **Run `xcodebuild build` and the AppTests on the Mac mini build host.** This
  is the first full compile of the app-target edits: `MessageBubbleRow`,
  `TranscriptView` and `ChatViewsOptimizationTests`.

- Run on device or simulator to confirm by eye that the toggle's baseline sits
  level with the time at the largest Dynamic Type sizes.
- Run the UI tests on the build host: `TranscriptKeyboardAndFoldUITests` (it
  asserts the toggle is still ≥ 44 pt and that Show more leaves the body's top
  in place), U2, and G-scroll check 8.

## Review round 1 (Sol R1 on `8b7c59ce`: HOLD, two P1s) — fixes

1. **Show less scrolled past the folded footer.** `TranscriptView.rowFolded`
   brought the folded message's *top* into view. That was fine for a 12-line
   fold, but a folded body is now about 1.75 screens tall, so the fade and the
   Show more / time row landed about a screen below the view, which breaks
   `TranscriptKeyboardAndFoldUITests` ("the folded answer is out of view").
   - **Fix:** in a detached chat, Show less now scrolls the row's *bottom* into
     view (`scrollTo(id:anchor: .bottom)`, still through
     `viewport.scroll.command`, `ScrollCommandSlot`). The fade and the toggle
     the reader just tapped stay on screen.
   - While following, nothing changes: the bottom stays pinned and the rows
     under the message keep the footer in place.
   - The old "only if its top is above the view" guard was dropped. With a
     2.25-screen expanded body that was always true whenever the toggle was
     tappable.
2. **Footer overlap at accessibility text sizes.** In a narrow bubble, Show
   more and the time no longer fit on one baseline.
   - **Fix:** `BubbleCornerLayout.accessoryRow` checks the side-by-side width
     against the bubble's widest width. When it does not fit, the two stack:
     Show more on its own row at the leading edge, and the time under it at the
     trailing edge, as before 2026-12-11.
   - The fallback lives in the layout that already measures both parts, rather
     than in a `ViewThatFits` wrapper, which would measure the bubble twice.
   - The native `Button` and its 44 pt frame are unchanged.
- **P2 (b), done.** `ChatViewsOptimizationTests.testAFoldedBubbleTakesTheSameWidthAsTheOpenOne`
  sizes the real `BubbleStack` and `messageFold` with `UIHostingController`.
  At widths from 240 to 330 pt, the folded and open bubbles take the same
  width. This is a regression test at the width-proposal level; it runs with
  the AppTests on the build host.
- **P2 (a), deferred.** `UIWindow.bounds` is read without a SwiftUI dependency,
  so an iPad height-only resize can leave the fold threshold stale until the
  row re-renders for another reason. The cache key includes the threshold, so
  the next render measures correctly. This is rare and harmless (only the fold
  point is off), so it is left as a backlog item.

**R1 verification**
- The updated `BubbleCornerLayout`, toggle and fold typecheck clean under
  Swift 6 against the iOS 26 Simulator SDK.
- The macOS `ImageRenderer` harness shows:
  - at accessibility-sized fonts in a 260 pt bubble, the footer stacks with no
    overlap;
  - at normal size in the same bubble, it stays on one row;
  - the no-reflow pixel check still finds 0 bytes differing by more than 2/255
    above the fold.
- `xcodebuild` / AppTests run on the Mac mini (coordinator).
