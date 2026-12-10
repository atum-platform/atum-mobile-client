# Team Space M1: flat Slack runs for the bot DM and "You" notes

- **Request:** `REQ-TEAMSPACE-SLACK-UX-NAMED-BOT-01`, Wave 0 slice **M1** (iOS).
- **Branch:** `feat/teamspace-m1-flat-layout`, from `main` `c5b0a342`.
- **Plan:** coordinator session memory `plan-teamspace-slack-ux-named-bot-20261210.md`
  (Rev 4) §1.1, §2 RC1, §3.1, §3.2, §5.1, §5.3.
- **Built by:** Claude Opus 5.5 (implementation sub-agent). Local commit only:
  no push, no PR, no CI, no `xcodebuild`.

## Root cause (RC1, iOS half)

`ChatScreen` turned on `chatFlatRuns` only for a company channel
(`info.company`), a company conversation (`conversationChat`), or an explicit
`teamSpaceChat` (company threads). The Team Space bot DM (`.privateCos`) and the
verified "You" notes room (`.notesSelf`) have neither, so `LiveChatHost` opened
them as bubbled personal chats with round faces, even though
`RoomRootDestination.authoritative` already routes both to Team Space.

## What changed

- `ios/App/AppRoot.swift`: `RoomRootDestination.flatTeamSpaceChat(_:)` is true
  for `.privateCos` and `.notesSelf` only (exhaustive switch, so a new
  classification must choose). `LiveChatHost` passes it as `teamSpaceChat`
  from `companyWorkspace.roomClassification(roomID)`, the same classification
  that routes the room.
- `ios/App/Chat/Views/ChatScreen.swift`: `teamSpaceChat` now also selects the
  Team Space avatar surface (squircle faces), matching channels and
  conversations. Company threads already passed `teamSpaceChat: true`, so their
  faces become squircles too, as the owner's 2026-12-01 rule for company
  channels asks.
- `ios/App/Chat/Views/DayDividerRow.swift`: in flat runs the day hairline bleeds
  past the transcript's side margin (`ChatLayout.sideMargin`) to run edge to
  edge, its own row and never inside a message's tint. The pill, colours and
  Dynamic Type behaviour are unchanged; bubbled personal chats keep the line
  inside the column (`ruleBleed(flat: false) == 0`). The rule is
  `accessibilityHidden`; the label keeps its header trait.

Layout only: threads (`offersCompanyThreads`), reply-opens-thread, info panel,
actions, exits and the bot's name and face are untouched and keep their own
verified checks (plan §3.1).

## Not changed (and why)

- `ReadMarkerRow` (new-messages line) is already its own hairline row; it is
  outside M1's file ownership.
- `LiveAppModel.swift`, `project.pbxproj`, M2 files: not touched (zero overlap
  with PR #177 and Wave 2 M2).

## Verification

See the commit's verification table in the coordinator handoff. Test:
`ConversationTests.testTeamSpaceBotDMAndNotesSelfReadAsFlatRunsWhilePersonalChatsStayBubbled`
(Xcode test target; not run here because `xcodebuild` is not allowed on the
MacBook Air). Remaining step: run the AppTests target on the Mac mini / CI at assembly.
