# READ1: one read signal (desktop #89)

Lane READ1, 2026-12-01, branch `feat/read1-one-read-signal`, based on
`origin/feat/r18-integration` (r18, PR #130).

Desktop PR atum-platform/atum-desktop#89, "fix(chat): one read signal — drop
the check marks, keep the seen avatar" (owner 2026-11-19). On desktop:

| State | Desktop renders |
| --- | --- |
| Sending | The time and a clock in the bubble's corner (`role=status`, "Sending") |
| Delivered, unread | The time only. No tick, no "Sent" for screen readers |
| Read | The time, plus the readers' faces under the message (16 px, 5 px corners, 6 px overlap, at most 3, then "+N") |
| Failed | "Not sent…" and Try now, unchanged |

The faces' `aria-label` is "Seen" in an assistant's chat (`room.assistant`)
and "Seen by N" in every other room, including a person's chat and an app
bot's chat. The faces draw only on my own settled, non-redacted messages whose
public `m.read` receipts sit on that exact event (`readBy`).

## Starting point

Most of the port had already landed on main in `eab49fe7` (wave 4,
`docs/ports/w4-read-signal.md`). That commit removed `DeliveryMark.sent`, the
check glyph and the "Đã gửi" mark. READ1 re-audited the phone against desktop
as rendered and fixed what still differed.

## Inventory: where the phone draws read or send state

| Place | File | What it draws now |
| --- | --- | --- |
| Projection mark per row | `ios/Sources/AtumChat/Delivery.swift:63` (`mark(for:)`), `:84` (`marks(for:context:)`), `:24` (`DeliveryMark.seen`) | `.sending`, `.failed`, `.seen(readerCount)` when another member's receipt sits on this item. A settled unread message gets `.none`. No sent case |
| Projection switch | `ios/Sources/AtumChat/Projection.swift:14` (`ProjectionOptions.marksSeen`, renamed from `marksSentAndSeen`) | Turns on Seen marks for the S1 build |
| Bubble corner | `ios/App/Chat/Views/BubbleMeta.swift:39` (`showsClock`), `:44` (`isSending`) | "đã sửa", the time, and the sending clock. No tick |
| Line under the bubble | `ios/App/Chat/Views/DeliveryLine.swift:23` (`DeliveryLine`), `:72` (`hasMark`), `:142` (`.seen` case) | The failed mark, or the readers' faces. In a flat team-space run, also "đã sửa" and the sending clock |
| Seen faces | `ios/App/Chat/Views/DeliveryLine.swift:162` (`ReaderAvatarMarks`), label at `:247` | 16 pt faces, 6 pt overlap, 3 shown then "+N", tap lists names. Label "Đã xem" in an assistant chat, "Đã xem · N" elsewhere |
| Assistant Seen slot | `ios/App/Chat/Views/DeliveryLine.swift:47` (`ReservedSeenSlot`), `:59` (`seenSlotRowID`) | An empty line's height under my newest message in my assistant's chat, so the agent's receipt does not move rows (r16 anti-blip). Draws nothing |
| Bubble accessibility label | `ios/App/Chat/Views/ChatRowView.swift:278` (`ChatRowText.delivery`) | "Đang gửi", "Chưa gửi được", or the faces' Seen wording. Nothing for a settled unread message |
| Roster preview | `ios/App/Home/HomeScreen.swift:2819` (`sendStateGlyph`), label at `:2888` | A clock while my latest message sends and a warning if it failed. Nothing once sent, so no tick |
| Forward picker | `ios/App/Chat/Actions/ForwardPicker.swift:317` | A check after a forward goes out. That is the forward dialog's state, not a receipt (desktop keeps "Sent" there too). Lane TOUCH2's area, so not touched |
| Notifications and Share | `ios/Notifications`, `ios/Share` | No read or send state at all |

## What changed

- **Seen wording in a person's or an app's chat.** `ChatRowText.delivery` said
  "Đã xem" for every room except groups, while the faces' own label
  (`ReaderAvatarMarks`) said "Đã xem · N" for everything except an assistant
  chat. Desktop says "Seen by N" everywhere but an assistant's chat. The row
  now follows the same rule as the faces and as desktop. Groups and assistant
  chats are unchanged. This is a VoiceOver-only change; nothing visible moves.
- **Dead code.** Deleted `ChatCopyKey.sent`, which nothing on the phone uses
  (the copy key stays in the pinned export, so no repin). Renamed
  `ProjectionOptions.marksSentAndSeen` to `marksSeen`. Corrected the
  `DeliveryMark.seen` and `Projection.rows` comments, which still described
  a Sent mark and an "or a later one" receipt rule that the code no longer
  follows.
- **Tests.** `S6PresentationTests.testABubbleSaysReadOnlyThroughItsReadersFaces`
  now also asserts "Đã xem · 1" for a person's chat and an app bot's chat.
- **Docs.** `docs/ports/w4-read-signal.md` records the follow-up, the deleted
  copy key, and that the "time under the bubble" difference was resolved by
  Polish P7.

No visual change. Check marks were already gone. The faces' size, overlap,
count and placement already matched desktop, so they were left alone.

Out of scope and untouched: root headers and search (SMALL1), the message
menu and gestures (TOUCH2), screenshots (REL-SHOTS).

## Verification

| Check | Result |
| --- | --- |
| `python3 scripts/design_lint.py` | OK (553 baseline findings in 43 files, none new) |
| `swiftc -typecheck` of `ios/Sources/AtumChat` (dependency-free module) | Clean, peak RSS about 260 MB |
| `python3 scripts/public_guard.py --base origin/main --head HEAD` | See the commit's lane report |
| Local Debug build, AppTests, `swift test` | **Skipped.** Swap had 667 MB free, below the 1.5 GB floor, so no local build ran. The hosted lane check below covers them |
| UI tests | Not run locally. The PR's UI shards cover `ComposerAndMenuUITests` U4/U4b and `S1MatrixUITests.testSendThenSeen`, which already assert no "Đã gửi" and the Seen face in an assistant chat |

**Hosted lane check to dispatch** (see `docs/ci-lane-check.md`), after the
branch is pushed:

```sh
gh workflow run lane-check.yml --ref main -f ref=feat/read1-one-read-signal \
  -f app_tests="S6PresentationTests" \
  -f swift_filter="DeliveryS1Tests|TimelineParityTests|ScriptedTests|ConversationCoreTests|ChatCopyContractTests"
```

## Next step

The coordinator pushes the branch, dispatches the lane check above, and
assembles READ1 into the release integration branch.
