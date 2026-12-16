# 2026-12-16 — Clickable company bot profile on iOS (REQ-TEAMSPACE-BOT-PROFILE-HEADER-CLICK-01)

Owner, 2026-12-16 10:10 ICT: "trợ lý skinexa? I thought we decided the name is
Evelyn. And I cna't click on her profile like on Slack?"

Built by Claude Opus 5.5 on `t3/ios-bot-profile-clickable`, on top of the v1.0.24
release (`6ca48aba`). Committed locally only: no push, PR or CI.

## Audit

- **Profile in the bot's DM.** In a verified `privateCos` room, the
  company bot is not one of the account's personal agents, so the open chat's
  kind fell back to `.person`. Tapping the header or `…` opened the generic
  "Conversation info" panel. It showed a monogram face, not the Pack 1 preset,
  and had no bot card or owner editor. Report could also be offered for the
  bot.
- **Stale name.** The store read the bot profile only while `idle`. Team Space
  pull-to-refresh re-read it only when a profile was already held. After a
  failed first read, or an earlier read from before the server rename, the
  chat kept the Matrix room name ("Trợ lý Skinexa", "SKINEXA CoS") until
  Settings › AI was opened.
- **Live title path.** No change was needed. `LiveConversationStore.title` and
  `ChatInfoPresentation.title` read `CompanyWorkspaceModel.openCompanyBotIdentity`
  through the store's `companyBotProvider`. The workspace is `@Observable`, so
  `LiveChatHost` and `ChatScreen` redraw when the identity changes. The missing
  piece was the re-read.

## What changed

- **Pure rules** (`AtumNativeAPI/CompanyBotProfileDisplay.swift`,
  `CompanyBotChatPolicy`):
  - `admits` gives a chat the bot only when the chat is a verified room of
    the open company. It never does so for an unverified bot-DM claim
    (`neutralRoomFace`), a Personal chat or another company's room.
  - `isBotSender` never matches your own messages. In the bot DM, every
    incoming message is the bot's. The DM's bot can be a private principal.
    Elsewhere, a message matches only the profile's `agentUserId`, and only
    when the profile was returned for this company.
  - `senderName` uses the canonical profile name instead of a stale Matrix
    name. Without a profile, it uses the Matrix name, then the legacy label.
- **Panel page.** The pushed owner editor uses `ChatPanelPolicy.Page.companyBot`.
  Pushing it raises the panel to the large height.
- **Chat context.** `CompanyBotChatContext` and `CompanyBotChatRows` live in
  `CompanyBotProfileViews.swift`. `RootShell.companyBotChatContext` builds the
  context only for a `.privateCos` or `.company` room of the open company.
  `openDirectMessage` reuses the Direct messages route, now shared as
  `RootShell.openCompanyBotDirectMessage`, and is nil inside the DM.
- **Bot DM.** `ChatTitleCapsule`, the empty greeting and `ChatInfoHome` draw
  `CompanyBotFace`: the `mxc://` portrait, otherwise the company's
  deterministic Pack 1 preset. `ChatInfoHome` shows the bot header: face, name,
  `@handle`, company and any state line. Next comes
  `CompanyBotChatProfileSection`:
  - Owners get a read-only handle row and a "Customize bot" link to the
    existing `CompanyBotProfileEditor`, plus the naming nudge while unnamed.
  - Members and admins get only the handle row.
  - When the profile is disabled or forbidden, the section is not drawn.

  The DM panel then shows the conversation controls, Shared and the assistant
  access note. It offers no Report, Block or Delete. The profile is read again
  when the panel opens.
- **Flat runs** (`MessageBubbleRow`): in channels, company threads and the
  bot DM, a bot message's 36 pt face is `CompanyBotFace` and its name is the
  canonical one. Both the face and the name are tappable. VoiceOver gets one
  button, the name, with the existing "info open" hint; the face is hidden
  from VoiceOver. The message body, its menu and its speech are unchanged.
  Human senders are unchanged.
  - In the DM, a tap opens the panel.
  - In a channel or thread, a tap opens `CompanyBotProfileSheet`:
    - The sheet has medium and large detents, a drag indicator and the panel's
      close button.
    - Message closes the sheet and the thread sheet, then opens the bot DM.
    - Owners also get the editor.
    - The sheet refreshes the profile when it opens. It closes when the
      account, room or company changes.
- **Live sync.** `LiveChatHost` re-reads the profile, single-flight, whenever
  a bot DM or channel opens. Pull-to-refresh re-reads it for any bound
  company, including after a failed first read.
- **Copy.** No new strings. The code reuses `CompanyBotProfilePendingCopy`
  (`namingNudgeAction`, `namingNudgeBody`, state lines),
  `assistantCardCopies.message`, `shared.matrix-alias-copy.copy.handle`,
  `ChatCopy.infoOpen`, `DirectMessagesCopy.chiefOfStaff`, and
  `ChatPanelCloseButton`.
- `project.pbxproj` was not changed and no new app source files were added.

## Decisions

- **DM matching.** In the DM, any incoming message counts as the bot's. The
  room is the bot pair by binding, and the DM's agent can be a private
  principal rather than the channel bot's `agentUserId`.
- **Company conversations and "You".** Company DMs between people and "You"
  get no bot context, so they cannot show a profile sheet that does not belong
  there.
- **Re-read on every open.** Each chat open re-reads the profile instead of
  using an age-based cache. The read is single-flight and small, and it avoids
  adding store state.

## Verification

- `swift test --filter 'CompanyBotProfile|CompanyBotChatProfile|CompanySpacePolicy|ChatPanelPolicy|Conversation'`
  passed 164 of 164 tests (AtumDesignTests 93, AtumChatTests 71), with no
  warnings in the touched package files. The new tests are the 10 in
  `CompanyBotChatProfileTests` and one in `ChatPanelPolicyTests`.
- `swiftc -parse -swift-version 6` passed on all 13 touched Swift files.
- `python3 scripts/design_lint.py` passed with no new raw values.
- `python3 -m unittest tests.test_company_bot_portraits` passed 2 of 2.
- `project.pbxproj` is unchanged.
- Run `public_guard.py --base main --head HEAD` against the final commit.

The app target was not compiled or type-checked against the iOS SDK on this
host, because the MacBook Air runs no `xcodebuild`. The coordinator's build
lane must compile it.

## Follow-ups

- The typing row (`TypingRow`) still uses the Matrix face for the bot.
- Push notification titles still use the Matrix sender name, which is outside
  M2 scope.
