# 2026-12-13: Standard Account and Settings in every app panel (iOS, slice 1)

- **What changed:** every integrated app's side panel now has an Account section
  (the Atum connection, with Disconnect while linked) and a Settings › Permissions
  section (the chat permission, with Withdraw while allowed). Both come from
  declared catalog facts and live reads, with no per-app code. iOS gains
  `disconnectApp` (`POST …/disconnect`, body `{}`) and `revokeAppBotConsent`
  (`DELETE …/bot/consent`, empty body), with client-side method guards. The full
  design and native-reuse table are in `docs/ports/app-manage-slice1-ios.md`.
- **Why:** owner request of 2026-12-12 ("make it standard across all apps"),
  account-settings plan revision 3, lane L4 slice 1. The desktop slice shipped
  first in atum-desktop #359, and its three review findings are built in here:
  reads begun before an action never land after it; there is no clean-up retry;
  dialogs are bound and checked again at dispatch; local effects run only after
  the dispatch check; outcomes are confirmed or unknown; the four disconnect
  facts stay apart.
- **Decisions:** the state and session are in `AtumNativeAPI`, so `swift test`
  covers them. There are two new `ChatPanelPolicy.Page` cases. The
  post-mutation catalog read reuses `refreshDomainReads`. Bot API Withdraw is off
  (`AppManagePolicy.botAPIWithdrawEnforced = false`) until 0630 is verified live.
  The words are PENDING-COPY (desktop's provisional EN/VI) until the copy lock.
- **Verified:** package build; 26 new Swift tests and 212 neighbouring tests pass;
  two mutation checks are caught; Swift parse on every changed app and UI-test
  file; project-source, copy-key and design-lint checks pass; and the public
  guard (`scripts/pre-push-public origin/main HEAD`: PASS on 107e30f2). Not run: the app target build, AppTests and the new
  `AppSidePanelUITests` cases. This Mac has no simulator runtime and is short on
  disk, so hosted lane-check and the UI shard are the verdict.
- **Next:** real-bytes fixtures from platform lane L1, the copy lock, the 0630
  switch, then slices 2, 3 and 5.

## Round 1 review fixes (Codex Sol R1 HOLD, five P1)

- **What changed:** P1-1: a Disconnect or Withdraw and its reads now hold
  the account and app in `AppManageMemory`. While one is in flight, a
  reopened panel reads nothing, offers nothing and settles nothing, and a read
  that was out across a write is dropped. P1-2: a new port closure,
  `activeRoomID`. A confirmation must still match the open room, and its
  action must still be offered, both at confirm and at dispatch. P1-3: a
  confirmed answer supersedes the pre-write cache, so a failed follow-up read
  never redraws Allowed or Connected. P1-4: a failed connection read with
  nothing kept is "Can't check"; the bot status never stands in for it. P1-5:
  `AppContentLaunch.withdrawn` closes an open page sheet (panel or chat) when
  the pages close, instead of leaving Retry. P2-2: the copy is now the locked
  L0 EN and VI, verbatim. P2-1 and P2-3 are deferred, with reasons in the port
  doc.
- **Why:** review `account-slice1-ios-review-r1.md`; plan §4.2 and §4.5.
- **Verified:** package build with tests; 230 tests pass (AppManageStateTests
  32, of which 10 new). Seven mutation reverts each fail their tests and are
  restored. The locked copy matches by script (54 keys × 2, 0 mismatches).
  `swiftc -parse` passes on the changed app and UI-test files. Project sources
  (8), copy keys (9) and design lint (10) pass. Public guard PASS on 0adda005. Not run:
  the app target build, AtumMobileTests and AppSidePanelUITests (the new
  `testAppManageWithdrawClosesAPageSheetOpenedBeforeItLeft` included). There is
  no simulator here; the coordinator runs these on the Mac mini.
- **Next:** the coordinator's app-target and UI run. After #360 merges, refresh
  the pinned export. Backlog rows for P2-1 and P2-3.

## Coordinator compile fix (December 13)

The Mac mini build of `b28ad6c1` (Xcode 27, iOS 27 simulator) failed in `AppManageSections.swift:41` and `:60`: "'switch' may only be used as expression in return, throw, or as the source of an assignment". The state-to-key switch was passed as a function argument. The account value now uses a private `accountKey(_:)` helper, and the permission value switches with a `text(...)` call per case. No behaviour change. `swiftc -parse` passes; the coordinator re-runs build-for-testing, AtumMobileTests and AppSidePanelUITests on the Mac mini on the new head.

## Coordinator UI-test fix (December 13)

The Mac mini run on `9dc82d9c` passed:
- build-for-testing
- AtumMobileTests (1159 tests, 1 skipped)
- 10 of the 11 AppSidePanelUITests

It failed `testAppManageWithdrawClosesAPageSheetOpenedBeforeItLeft` at `:318`: the page sheet was never observed. Diagnosis: test timing, not product behaviour. In scripted `heldGate` mode, the Withdraw waits for the page's launch to begin and then passes its dispatch gate within about 100 ms. The gate marks the withdrawal pending, and the sheet's `withdrawn` signal then dismisses it before its presentation completes, so XCUITest never sees `app-content.close`. That is the P1-5 behaviour working. The scripted Withdraw now holds for 2 seconds after the launch begins, so the test can observe the sheet first and then see it close. The fix touches only the debug-only `ScriptedAppPanel.swift`.

## UI-test handshake replaces the 2-second hold (December 13)

The diagnosis above stands: in `heldGate` mode the Withdraw passed its gate about 100 ms after the launch began, and the sheet's `withdrawn` signal closed it before XCUITest saw `app-content.close`. A fixed 2-second hold only narrows that race; on a busy Mac mini simulator, `page.tap()` and its idle wait can take longer than that.

The scripted Withdraw now uses the probe-folder release handshake the suite already uses for B13 (`release-moon-answer`) and R16 (`release-room-info`). It waits until the launch has begun and the test has written `release-withdraw`. The wait is bounded at 30 s, so it never hangs. The test writes that file only after it has seen the sheet, and it now also asserts that no `withdraw` was logged before then. The launch hold is raised to 40 s, so it always outlasts the Withdraw's wait. All the earlier assertions remain: the sheet closes by itself, with no Retry or failed notice, and `launch began` comes before `close pages`. The changes are confined to the debug-only `ScriptedAppPanel.swift` and the UI test.

Verified on the Air: `swiftc -parse` on both files, and `swift test` (1430 XCTest, 0 failures). The coordinator re-runs AppSidePanelUITests on the Mac mini.
