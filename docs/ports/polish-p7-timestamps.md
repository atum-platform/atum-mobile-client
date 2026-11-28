# Polish P7: the time in the bubble's corner

Lane P7 of the iPhone polish wave covers UX polish audit issue 4, which the
owner approved on 28 Nov 2026. Each chat bubble had a timestamp/caption row
under it. The phone now draws the time where desktop already draws it: inside
every bubble's corner. Desktop has had this since `1b035c601` (18 Nov 2026,
`timeEligible` and `bubbleMeta` in `apps/desktop/src/matrix/app.tsx`,
`.matrix-bubble-meta` in `styles.css`). Desktop itself does not change here.
This lane brings the phone to desktop as rendered (reference: desktop `main`
`69185d92`). The meaning is the same: the same times, edit marks and delivery
marks, and every bubble's VoiceOver label still says its time.

The branch is `feat/polish-p7-timestamps`, from `main` at `f923168`, merged
with `main` at `236b918` for review r2.

## What changed

| Before | After |
| --- | --- |
| `DeliveryLine` sat under the last bubble of every run with "14:05 · đã sửa", and under every answer of my agent. | The time and "đã sửa" sit **inside the bubble's trailing corner** (`BubbleMeta`), on **every settled bubble** (desktop `timeEligible`): not sending, not failed, not undecryptable. Team-space flat runs keep the run header's time. |
| My message showed a clock under it while sending. | While sending, the corner shows **the time with a clock glyph after it** (desktop app.tsx 1273-1287). When the message settles the clock goes and the time stays, so the bubble keeps its size. |
| `DeliveryLine` held the time, the edit mark and the delivery mark. | `DeliveryLine` holds only **"Chưa gửi được" (failed) and the Seen faces**. A flat run's sending clock and "đã sửa" stay there too, since a flat run has no corner. A message that sends and settles unread draws no line at all, so its row never changes height. |
| The newest answer in an assistant or app chat had its own Copy icon (`answer.copy`, `LatestAnswerCopyRow`). | Removed. The long-press menu's "Sao chép" (`MessageMenuRules.items`) is the only Copy. |

### Projection (`ios/Sources/AtumChat/Grouping.swift`)

- `RowGrouping.showsTime` is `Grouping.showsTime(item)` on every bubble, not
  `position.endsRun`. Runs (`runGap`, `continuesRun`) still decide sender
  lines, faces and corner shapes, but not the time.
- A deleted message keeps its time, mine included, because desktop draws the
  corner after `MatrixDeletedMessage`. Undecryptable placeholders show none.
- `RowGrouping.showsEdited` (TL-5) still decides "đã sửa".
- VoiceOver: `ChatRowText.speech` is unchanged. The corner is hidden from
  accessibility, and its room is drawn but never read (`CornerRoomText`,
  r4 below).

### Placement (`ios/App/Chat/Views/BubbleMeta.swift`), as desktop does it

- **The room.** Desktop ends the last text run with an invisible `::after`
  spacer as wide as the corner (`--matrix-meta-room`, styles.css 3816-3827).
  The phone does the same with `BubbleMeta.room`: an `AttributedString` of the
  corner's own characters in the corner's font, coloured clear. It is a
  breakable space, a figure space of air, the corner glued with no-break
  spaces, and three figure spaces for the sending clock. It is appended to:
  - my plain text, also when search highlights it;
  - the last block of a person's markdown, when that block is a paragraph,
    heading, list item or continuation (`NativeRichText.endsInText`);
  - an image caption;
  - a placeholder.

  Every one of these draws through `CornerRoomText` (`BubbleMeta.swift`),
  which labels the text with the text alone whenever a room is drawn (r4).

  If the last line has room, the corner stays beside the last word. If not,
  the spacer wraps and takes the corner to a line of its own. Every other line
  keeps the bubble's full width. The old layout narrowed every line by the
  corner's width, which caused about 70% wraps in the chat-actions
  screenshots.
- **The corner** (`BubbleCornerLayout`). `.inline` places the meta over that
  room, baseline to baseline with the content's last line. `BubbleStack` now
  reports its last part's `lastTextBaseline` through `explicitAlignment`. The
  meta sits at the trailing edge, or at the leading edge when the last
  paragraph is right to left (`BubbleMeta.endsRightToLeft`: Hebrew or Arabic
  first strong letter), because that is where an RTL last line ends.
  `.row` gives it a line of its own under the content. This matches desktop's
  `data-matrix-meta-flow='row'` and is used for a code block, table, quote or
  rule last, a fold toggle, Bot API buttons, or a file card without media.
- **Files.** A media file card puts the corner at the far end of its second
  (kind) line, as desktop's `MatrixFileCard` puts it on the size line
  (`MediaFileContent.meta`).
- **Photos** without a caption: `ink` on a `glass` capsule in the corner.
- **Layout cost.** Neither layout narrows or re-measures content for the
  corner. Both `BubbleCornerLayout` and `BubbleStack` cache their frame by
  the offered width and by the resulting width, because SwiftUI re-offers a
  bubble its own width. They place with the frame worked out while sizing.
  The old single-width `BubbleStack` cache thrashed between the two widths.
  The transcript is an eager `ScrollView` + `VStack` (`TranscriptView`), so
  this runs for every row.
- **Type and spacing.** `.caption2` with tabular digits (desktop 11 px), 3 pt
  between parts (desktop `gap: 0.1875rem`), no "·" separator. The corner is
  inset `s3` from the side; on its own row, `s2` from the bottom.
- **Colours.**
  - On my bubble: `on-bubble-own` at 0.66, desktop's own-bubble opacity.
    Against `bubble-own` that is about 7.9:1 in light and 5.2:1 in dark.
    Desktop's own-bubble inks are changing on its `feat/dark-own-bubble`
    branch; recheck when that lands.
    It is used only where the fill really is `bubble-own`: my text and my
    captioned photo. My deleted message (a stroke over `ground`, no fill) and
    my file card (`surface`) take the people's ink, since `on-bubble-own`
    there was about 1.05:1 in light (r2 review P1).
  - On a person's bubble, a placeholder or a file card: Kit `ink-3`, the
    quietest **text** ink (`ink-4` is "icons and strokes only, never text",
    `AtumKit.swift`). Measured with the vendored tokens: on `surface` 5.95:1
    light / 6.34:1 dark; on `ground` 5.45:1 / 6.92:1. **Desktop differs on
    purpose:** it draws `--atum-ink-faint` (#9096A0 / #666B74, about 3.0:1).
    The phone follows the Kit token contract instead of matching that
    fainter ink. (`ink-4` measured 3.25:1 / 3.41:1 on `surface`, below the
    text floor.)
- **The 3 pt gap.** `BubbleMeta.innerGap = 3` is desktop's `0.1875rem`. The
  Kit's 4-pt grid has no 3 pt step, so the line carries a
  `design-lint: allow` note rather than a token.

### The time rule: every settled bubble (revertible in one line)

The phone follows desktop's `timeEligible`: every settled bubble shows its
time. The coordinator is confirming this with the owner. Going back to the
run-end rule is one line: `ios/Sources/AtumChat/Grouping.swift:155`,
`result[index].showsTime = showsTime(item)` becomes
`result[index].showsTime = showsTime(item) && result[index].position?.endsRun == true`
(the comment above it says so). The tests that assert every bubble's time
(`GroupingTests`, `BubbleGroupingTests`, `ProjectionS1Tests`) would flip with
it.

### Deferred / differences kept

- If a message both failed and was edited, the corner shows "đã sửa" alone.
  Desktop shows that "edited" outside the bubble. The phone has no separate
  edited line for bubbles.
- Desktop gives a bot's text or a Chief of Staff answer card the `row` flow.
  The phone keys `row` on Bot API buttons and on non-text last blocks only.
- The RTL check uses the last paragraph's first strong letter, which is the
  base direction SwiftUI's text uses. Mixed-direction paragraphs follow that
  rule.

## Tests

- `GroupingTests`:
  - `testEverySettledBubbleCarriesItsOwnClockMineIncluded`
  - `testMyAgentsAnswersAndAnAppsMessagesCarryTheirTimeLikeAnyone`
  - `testADeletedMessageKeepsItsTimeMineIncluded`
  - `testNoClockWhileSendingFailedOrUndecryptableAndNeverOnNotices`
    (unchanged)
- `BubbleGroupingTests`: every bubble's `showsTime` is true.
- `ProjectionS1Tests`: every bubble's `showsTime` is true.
- `S6PresentationTests`:
  - `DeliveryLine.shows` drops a bubble's sending clock and keeps a flat
    run's.
  - `BubbleMeta.shows` while sending, also inside a run, and not when failed.
  - `BubbleMeta.endsRightToLeft`.
- UI tests:
  - `ScriptedSendReceipt.assertUnread` now asserts that a settled unread
    bubble has no `delivery.line.<id>` at all. It used to look inside a line
    that no longer exists, so it passed vacuously.
  - The dead `answer.copy` exclusions are gone from `S1MatrixUITests`,
    `ChatKindsUITests` and `ComposerAndMenuUITests`.
- Two scripted scenarios, each a 1:1 with Huy, sized so that everything is on
  the bottom-anchored first screen (r3 split them; in r2 the photos were
  scrolled off the top):
  - `chat.corners`: a photo without a caption, my photo with a caption, his
    file card with media, my file card without media, his deleted message,
    my deleted message.
  - `chat.corners-text`: "Ok", a wrapped Vietnamese message, Arabic,
    Chinese, my edited message, my Hebrew message, a failed message, then
    one still sending.

## Verification

See the session log at the end of this file.

## Session log

- 2026-11-28: implemented. Design lint OK (baseline locked in: the removed copy
  row took one padding and one font size with it).
- 2026-11-28: self-review fix. An image caption now spans the card, so its
  corner time sits in the card's corner and not right after a short caption.
- 2026-11-28: self-review fix. `BubbleStack` is a custom `Layout` and reports
  no text baseline. When the content reports none, the inline meta's bottom
  now meets the last line's box instead of the bubble's bottom edge.
- 2026-11-28 verification:
  - Design lint OK.
  - `swiftc -parse` of every changed Swift file OK.
  - `public_guard.py --base origin/main --head HEAD` exit 0.
  - `git diff --check` clean.
- The one locked run (`/Volumes/AtumTestFlight/polish-p7/locked-run.sh`:
  AtumChatTests, Debug simulator build, `S6PresentationTests`, and light/dark/
  AX-L screenshots of `chat.people`, `chat.bubbles-group` and `chat.actions`)
  was queued at 15:18 +07. At 16:44 +07 it was still waiting on the heavy-build
  lock. Its results will land in `/Volumes/AtumTestFlight/polish-p7/logs/`
  (`run.log` ends with an `EXIT swift=… build=… apptests=… shots=…/9` line) and
  `/Volumes/AtumTestFlight/polish-p7/screens/`. Not run yet: compile, unit
  tests, screenshots. UI tests are left to the hosted shards.
- 2026-11-28 review r1 (Opus) findings fixed in r2:
  1. Every settled bubble carries its time (desktop `timeEligible`).
  2. The sending clock is in the corner.
  3. The desktop-style room replaces the narrowed lines, which also fixes
     RTL placement (finding 9).
  4/5. Caches by offered and resulting width, and placement from the sizing
     frame.
  6. `ink-4` / 0.66 inks.
  7. The `chat.corners` scenario.
  8. The "·" is gone.
  10. The unread assertion is no longer vacuous, and the `answer.copy`
     exclusions are removed.

  Verification:
  - `swift test` (all 822) exit 0.
  - `design_lint.py` exit 0.
  - `swiftc -parse` of every changed Swift file exit 0.
  - `git diff --check` clean.
  - The app could not be type-checked outside the heavy-build lock, which
    was held. The r2 locked run (`locked-run.sh`, launchd
    `io.atum.lock.p7r2`, log `logs/run-r2.log`, screenshots in `screens/r2/`)
    covers the Debug build, `S6PresentationTests` and light/dark/AX-L shots
    of `chat.people`, `chat.bubbles-group`, `chat.actions` and
    `chat.corners`.
- 2026-11-28/29 review r2 (Opus, HOLD) findings fixed in r3 (`b200cc9`):
  1. P1: `withMeta(onOwnFill:)` (`MessageBubbleRow.swift` ~365-377). A
     placeholder and a media-less file card pass `false`, so my deleted
     message and my file card use `ink-3`, not `on-bubble-own`.
  2. P2: the people's corner uses `ink-3` (`BubbleMeta.swift` `color(_:)`).
  3. P3: `chat.corners` now holds only photos, files and deleted messages
     (both sides) and fits the first screen. The text kinds moved to
     `chat.corners-text`.
  4. P3: `innerGap` carries a `design-lint: allow` note (no 3 pt token).

  Contrast, measured from the vendored `atum-kit-tokens.json`:
  - `ink-3`: on `surface` 5.95:1 light / 6.34:1 dark; on `ground` 5.45:1 /
    6.92:1.
  - `on-bubble-own`@0.66 on `bubble-own`: 7.96:1 light / 5.24:1 dark.
  - Before the fix, on `ground` it was 1.06:1 in light.

  Verification:
  - Locked run (launchd `io.atum.lock.p7r3`, head `b200cc9`; log
    `logs/run-r3.log`, `logs/r3/`):
    - `swift test` AtumChatTests: 822 tests, exit 0. They include
      `GroupingTests`, `BubbleGroupingTests`, `ProjectionS1Tests` and
      `ProbeAndLaunchTests`. A separate focused run was killed while still
      waiting on the lock, so this run is the evidence.
    - Debug build-for-testing exit 0.
    - `S6PresentationTests` (8 tests) exit 0.
    - 12/12 screenshots in `screens/r3/`, of `chat.people`,
      `chat.bubbles-group`, `chat.corners` and `chat.corners-text`.
  - Checked by eye:
    - My deleted message and my file card read clearly in light and dark.
    - The photo capsule is visible, and so is the captioned photo's corner.
    - At AX-L the photos scroll above the first screen; files and deleted
      messages stay visible.
  - `design_lint.py` exit 0. `public_guard.py` exit 0.
- 2026-11-29 CI fix r4 (hosted run 46183978648 on `456356b`, shard 0):
  `Wave2MediaBotUITests.testBotJoinPaintsProgressThenTranscriptAndFailureRetries`
  could not find `staticTexts["Moon đã sẵn sàng trò chuyện."]`. The failure's
  hierarchy shows the `rich-text.paragraph` StaticText labelled
  `Moon đã sẵn sàng trò chuyện.  20:55`: the room is real characters, so the
  text element's label was the message plus the corner. The bubble's own
  element ignores its children (`rowSpeech`), but XCUITest, and anything else
  that walks the tree, still sees the child text.

  Options weighed:
  - **Chosen: a label override, only when a room is drawn.** `CornerRoomText`
    draws `text + room` and sets `.accessibilityLabel(Text(text))` from the
    same linked `AttributedString` without the room. With no room it is a
    plain `Text` and keeps the system's own label. The layout is the same
    characters as before, so it cannot move.
  - A room of width-only characters measured to the corner: still characters
    in the label (spaces), and it trades a wrap that is exact by construction
    for a measured guess at every text size and script. Rejected.
  - An `AttributedString` attribute that hides a run from accessibility: there
    is none in SwiftUI or UIKit. Rejected.
  - Drawing the room as a separate view: that loses the line-breaking that
    makes it work like desktop's `::after`. Rejected.

  Links: in every place that has a room the bubble's element already ignores
  its children and carries the links as its own actions
  (`spokenMessage`'s `accessibilityActions`), so VoiceOver's link actions are
  unchanged. The label is the linked text, so its links stay in it. A
  caption is `accessibilityHidden` (the image carries the speech). Places
  checked: my plain text (also when search paints it), a person's markdown
  paragraph, heading, list item and continuation, an image caption, a
  placeholder, the edited mark, RTL text and the sending clock (the room
  differs, the label does not). A file card and the photo capsule have no
  room.

  UI queries: the only exact-label query on a bubble's text is this one
  (`Wave2MediaBotUITests.swift:142`). Its sibling `:131` ("no StaticText
  contains đã sửa") is also protected now, since an edited bubble's room
  carried "đã sửa". Other exact `staticTexts[...]` queries are sheets,
  banners and the composer's refusals, which have no room.

  Shard 3's `AssistantsWave3UITests` failures (duplicate-name sheet, routine
  swipe) start from `launchHome()` and touch no transcript view; nothing P7
  changes renders there.

  Test: `S6PresentationTests.testTheCornersRoomIsDrawnButNotRead` (edited
  and sending rows: drawn with the room, read without the time or "đã sửa",
  links kept; no room: system label).

  Verification r4:
  - Locked run (`locked-run.sh`; r3's script is kept as `locked-run.r3.sh`;
    log `logs/run-r4.log`, `logs/r4/`; head `f61f23d`), lockf exit 0:
    - `swift test` for `GroupingTests`, `BubbleGroupingTests` and
      `ProjectionS1Tests`: 27 tests, exit 0.
    - Debug build-for-testing exit 0.
    - `S6PresentationTests`: 9 tests, including the new one, exit 0.
    - The hosted failure rerun alone, exit 65, **with a different symptom**.
      The local transcript never drew a row: the recording shows the bot
      hero and spinner, then an empty transcript to the end. The final
      hierarchy has a `transcript` element with no children and no
      `message.body.*`. The room fix cannot cause that, because it only
      changes the label of a text inside a bubble that is already drawn. So
      this local run neither proves nor disproves the fix. It looks like the
      scripted join's timing on the loaded local simulator (the source
      attaches 3 s after the scripted start; the test checks at 3.5 s and
      waits 15 s). The hosted shard is the evidence for this test.
  - `design_lint.py` exit 0. `public_guard.py --base origin/main --head HEAD`
    exit 0. `swiftc -parse` of the changed files exit 0. `git diff --check`
    clean.
