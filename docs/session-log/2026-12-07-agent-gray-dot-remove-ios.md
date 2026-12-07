# Remove the quiet gray dot from agent rows on iOS

`REQ-AGENT-GRAY-DOT-REMOVE-01` (P1, live v1.0.2 feedback). Before this change, an assistant row on Home showed an 8 pt gray dot for routine background activity that did not notify, and it set the agent's name in semibold. The owner wants that mark and every nudge it causes removed. Real unread counts, mentions and the user's own mark-unread stay.

## Audit (base `23622a03`)

- **Policy.** `Badge.mark(for:)` (`ios/Sources/AtumChat/Badge.swift`) turned `hasUnreadActivity`, and muted notifications, into `.quietDot` for every row.
- **Input.** `HomeRow.init(row:)` and `HomeRow.init(product:)` (`ios/App/Home/HomeScreen.swift`) passed `hasUnreadActivity: unreadCount > 0` for agent rows too.
- **Where it showed:**
  - **Dot.** `HomeBadgeView` drew the gray dot for `.quietDot`.
  - **Name weight.** `HomeRowView.nameFont` set the name in semibold whenever `badge != .none`.
  - **VoiceOver.** The row label announced "new messages" for `.quietDot`.
  - **Row actions.** `hasBadge` turned the swipe and menu action into "Mark read".
  - **Unread filter.** `ChatRoomListFilter.unread` matched any mark other than `.none`, so a quiet agent appeared under Unread and kept the Unread chip offered.
- **Not affected:**
  - `Badge.appIconCount` already skips `.quietDot`.
  - `RootTabs` badges only the Team Space tab, and only for mentions. The Chats tab has no badge.

## What changed

- **Policy flag.** `Badge.Input` gains `isAgent` (default `false`). When none of a notifying count, a mention or mark-unread applies, `Badge.mark` returns `.none` for an agent instead of `.quietDot`. That covers both routine activity and muted activity.
- **Where the flag is set.** `HomeRow.init` sets `badgeInput.isAgent = kind.isAssistant` (Atum and assistants), so each caller does not have to. The dot, the semibold name, the VoiceOver copy, the row action, the Unread filter and its chip all follow from this one change.
- **Unchanged.** People, groups, apps, Team Space channels and conversations keep the existing quiet-dot behaviour. Their inputs never set `isAgent`.

## Decisions and follow-ups

- **Why a flag.** The flag lives in the pure policy, so the dot, the name weight, VoiceOver, the filter and the app icon cannot drift apart. The roster data stays as it is: the snapshot still records `unreadCount`, and only the agent row's display changes.
- **App rows.** `.app` rows are not agents (`kind.isAssistant` excludes them) and keep the quiet dot, as the brief scoped.
- **Follow-up.** The Team Space Chief of Staff direct message goes through `CompanyRoomSignals`, not `HomeRow`. It can still show a quiet dot inside Team Space. That is outside this lane's file ownership (Team Space badges stay as they are). If the owner wants the same rule there, a follow-up can set `isAgent` on the CoS row's input.
- **No app build here.** `xcodebuild` and the AppTests and UITests bundles were not run locally, so the new AppTests case `testAgentRowRoutineActivityDrawsNoQuietDotAndIsNotUnread` was not run either. It was checked only with `swiftc -parse`.

## Verification

- **Swift tests:** `swift test --package-path ios` ran 2,736 tests with 0 failures: AtumDesign 1,503, AtumChat 1,156, Drive 48, Telemetry 16 and VoiceNote 13. The new suite is `AgentQuietDotTests` (5).
- **Syntax:** `xcrun swiftc -parse` passed for every changed Swift file, in default and Swift 6 modes.
- **Lint:** `design_lint.py` passed against its baseline. `git diff --check` was clean.
