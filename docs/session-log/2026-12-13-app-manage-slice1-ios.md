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
