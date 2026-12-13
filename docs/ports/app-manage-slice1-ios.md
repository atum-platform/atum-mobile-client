# Integrated app panel: standard Account and Settings, slice 1 (iOS)

Owner request (2026-12-12): "yes let's do the account management and settings section too, make it
standard across all apps". Plan: account-settings plan revision 3 (coordinator session memory
`integration-seams-1212/account-settings-plan.md`, lane L4, slice 1 only). Desktop reference:
atum-desktop #359 (`main` a0e5243f), `apps/desktop/src/matrix/app-bots/account-state.ts`,
`manage-sections.tsx`, `panel-copy.ts`, and its three review rounds in
`docs/app-manage-slice1-desktop-1212.md`. **Built, not live:** committed locally on
`feat/app-manage-slice1-ios` from `origin/main` fac34d25; no push, PR, CI or release from this lane.

## What changed

Every integrated app's side panel now shows, after its pages and before the chat's tiles, Atum's
own sections. They are the same for every app and come only from declared catalog facts and live
reads. No slug, name, URL or asset appears in code; the scripted fixture's app is the only named one.

- **Account** (only when the catalog declares `link.mode = external_account`): an "Atum connection"
  row with its state as the trailing value. It pushes a screen inside the panel
  (`ChatPanelPolicy.Page.appAccount`), as the Members row does. The screen shows the state, says
  what the Atum connection is, says that signing in or out of the app, switching accounts and
  deleting the app account happen inside the app, and offers **Disconnect** only in the three
  linked states.
- **Settings › Permissions** (only when the app has a bot): the chat permission's state, the effect
  line for the declared transport, the agreement version, and **Withdraw permission** only while
  the permission is accepted at the current disclosure (`ChatPanelPolicy.Page.appPermissions`).

Not in slice 1: Connect, Reconnect or agree again, About, management routes, Remove app, Switch
account. The panel's existing single Connect button and every existing page state are unchanged.

### Client methods (`ios/Sources/AtumNativeAPI/NativeDomainClient.swift`)

- `disconnectApp(slug:dispatchGate:)`: `POST /apps/{slug}/disconnect` with exactly `{}` and a JSON
  content type, decoded into `AppDisconnectAnswer` (`state`, and `proxyCleanup` when reported).
- `revokeAppBotConsent(slug:dispatchGate:)`: `DELETE /apps/{slug}/bot/consent` with an empty
  `Data()` body (the transport requires a non-nil body for any non-GET; the platform reads zero
  bytes). It returns the status read back; the caller classifies it.
- `disconnect` was added to both app path lists (`appURL`, `isAppPath`). `perform` now applies
  `admitsAppManageMethod`: Disconnect is only a `POST` of exactly `{}`, the consent route is only
  a `POST` with a body or a zero-byte `DELETE`, and the connection is only a `GET`. A wrong method
  is refused before anything is sent.

### State and outcome rule (`ios/Sources/AtumNativeAPI/AppManageState.swift`, new)

A port of desktop `account-state.ts` and its review fixes, in the package so `swift test` covers it:

- `AppManageMapping.account` and `.permission` are the plan §4.5 tables. A failed read, including a
  403, is "Can't check" with Retry and no action, never "not connected". A kept value after a failed
  read is shown as possibly out of date, with no destructive action. Two reads that disagree are
  compared only when they come from the same reconciliation.
- `AppManageSession` (one per panel open, owned by `ChatPanelHost`) runs the reads and the two
  actions:
  - **Bind.** A confirmation captures `AppManageBinding` (account generation, installation,
    app, app version, room) when its dialog opens. The binding is re-checked at confirm, again at
    dispatch inside the `NativeDispatchGate`, and again when the answer arrives. On a mismatch the
    action or the answer is dropped silently: nothing is sent and nothing is reported.
  - **Local effects only after the dispatch check.** The gate marks the app's pages closed
    (`AppManageMemory.markWithdrawalPending`) and cancels a Connect attempt for the app, once, only
    when the binding holds right before the bytes leave.
  - **Outcomes are confirmed or unknown.** Disconnect is confirmed on `unlinked` or `never_linked`.
    Withdraw is confirmed on a status whose consent is no longer accepted. A lost answer, a 5xx, a
    decode failure or a still-accepted status is unknown: "couldn't confirm", announced as a
    status, and then the fresh read's state. When the fresh read shows the old state, the screen
    says the action did not go through and offers it again. A request that never passed its
    dispatch check closes nothing, and the fresh read decides what is shown.
  - **Reconciliation.** Every read takes a ticket. An action takes one before it sends, so a read
    begun before the mutation never lands after it. A reconciliation does not start while an
    action is running. After either action, the session reads the connection, the bot status and
    the catalog. `refreshCatalog` runs `refreshDomainReads`, which starts a new catalog revision,
    so an older catalog read cannot publish.
  - **Four facts kept apart** (`AppDisconnectResult`): `unlink` (the POST), `receipt` (the
    provider's `link.unlinked` delivery from the connection read), `proxyCleanup` (the POST's
    executor drain, `unknown` when the answer was lost) and `localCleanup` (this phone). Only
    confirmed clean-up is described. Unknown or pending clean-up stays "pending", and a successful
    read never clears it. The account's records live in `AppManageMemory`, keyed by generation,
    installation and app. A reopened panel keeps the clean-up facts but announces no outcome.
  - **No clean-up retry.** While clean-up or the provider's receipt is unconfirmed, the screen
    offers only a read-only **Check again**. A new Disconnect goes only through the linked-state
    confirmation.
- `AppManagePolicy.botAPIWithdrawEnforced = false` is the plan §4.3 fallback, the same switch as
  desktop's `BOT_API_WITHDRAW_ENFORCED`. Until the coordinator verifies migration 0630 live in
  production, Bot API apps show their permission state without Withdraw, and the session refuses
  to send one. **Superseded 2026-12-14:** 0630 is live and the flag is `true`
  (`docs/ports/app-manage-slices2-5-ios.md`).

### Page closure (`ios/App/LiveAppModel.swift`)

- `appManagePending(_:)` reads the mark. While it is set:
  - `appContentAuthority` returns nil, so an open app sheet and a launch still minting are torn
    down (`AppContentBrowserSession.authorityChanged` through its `.onChange` of the launch's
    authority), and `AppPanelActions.withdrawn` turns true, so the sheet closes through its own
    close callback instead of offering a Retry that can only fail (review R1 P1-5). This covers
    both the side panel's page sheet and the chat's route sheet.
  - `launchAppPage` refuses a new launch and a late one after its mint.
  - the panel's page rows are drawn but not openable (`AppManagePolicy.closingPages`).
  - the declared default page does not open.
- The mark is cleared only by a fresh, successful catalog read and status read after the action,
  whatever they say. A failed refresh keeps it. It is reset with the account generation.
- `appManageActions(roomID:)` builds the port from live state. `appCatalogPublishSerial` lets the
  post-mutation refresh know that a catalog begun after the action was published.

### Views (`ios/App/Chat/Views/AppManageSections.swift`, new)

- The home rows are an inset-grouped `Section` with a header. Each row is a `NavigationLink(value:)`
  whose label combines the glyph (`user-circle` or `shield-check`, through `AppPanelGlyph`), the
  label and the state as its value. The screens are grouped lists on the panel's ground, under the
  system Back.
- The reconcile `.task(id:)` hangs off the panel's stable `NavigationStack` (keyed on the catalog
  facts and the binding), and each screen's off its `List` root, never off a branch of the state.
  This is the `.task` restart lesson recorded in `docs/ports/app-side-panel-pages.md`
  (13 Dec, AS-11).
- Each confirmation is a `.confirmationDialog`, as the info sheet's Delete chat is. It is dropped
  when its screen disappears.

### Copy (locked EN and VI; PENDING-COPY only in where it lives)

`ios/Sources/AtumChat/AppManagePendingCopy.swift` holds the copywriting owner's **locked** EN and VI
values (lane L0, `account-settings-copy-l0.md`, 13 Dec), verbatim, under the same keys; desktop
adopts the same lock in atum-desktop #360 (not yet merged). It is read only while the pinned export lacks
`src.matrix.app-bots.panel-copy.manageCopy.<path>`; `AppManageCopy.text` asks
`design.copy.contains` first. Once Neon's locked table reaches desktop's copy export and the phone's
pin, those words replace these with no code change. ja, zh and zh-Hant read English, as on desktop.
`{0}` is the catalog name, or the agreement version for `disclosureVersion`. The withdrawal wording
is neutral (plan R3-A3): Atum withdrew the chat permission, with no claim that pages or messages stop.

Keys (`manageCopy.` + path; the plan §7 name is in each case's comment): `sectionAccount`,
`sectionSettings`, `unconfirmedValue`, `account.row`, `account.title`, `account.explainAtumConnection`,
`account.explainAppOwnSignIn`, `account.state.{connected, notConnected, notConnectedBotApi,
notConnectedBotApiNote, guest, finishing, needsAttention, disconnected, cleanupPending,
cleanupUnconfirmed, loading, cantCheck}`, `account.staleNotice`, `account.retry`,
`account.checkAgain`, `account.disconnect.{action, confirmTitle, confirmBody, keepsAppAccount,
guestAlsoWithdraws, botApiStillKnown, confirmAction, done, unknown, notDone, cleanupConfirmed,
cleanupPending}`, `settings.permissions`, `settings.permissionsTitle`, `settings.consent.label`,
`settings.consent.state.{allowed, notGiven, withdrawn, cantCheck}`,
`settings.consent.effect.{chat, pages, pagesMessagesStillSent, guest}`,
`settings.consent.disclosureVersion`, `settings.consent.withdraw.{action, confirmTitle,
confirmBodyChat, confirmBodyPages, confirmAction, done, unknown, notDone}`. Cancel reuses the pinned
`src.matrix.chat-copy.copies.cancel`. Desktop's `rowValue` is not needed: iOS reads a link's label and
value together. Desktop's `withdraw.cleanupPending` (manage.permission.cleanup.pending) is not
used, because the phone's pages keep no stored data (non-persistent web views), so a Withdraw has
no local clean-up to leave unconfirmed.

## Native reuse

| Need | Reused | Where |
| --- | --- | --- |
| Connection and status reads | `appConnection(slug:)`, `appBotStatus(slug:)` and their strict decoders | `NativeDomainClient.swift` (`appConnection`, `appBotStatus`); `AppOnboarding.swift` (`AppConnectionSnapshot`, `AppBotSetupStatus`) |
| Dispatch-time binding check | `NativeDispatchGate` checked in `perform` right before `operation.start` | `NativeDomainClient.swift` (`perform`) |
| Guest readiness | `AppStartPolicy.guestReady` | `AppStart.swift:80` |
| Push inside the panel | `NavigationLink(value: ChatPanelPolicy.Page…)` and `ChatPanelHost.destination` | `ChatInfoSheet.swift:695` (Members row) |
| Stable `.task` anchor | the AS-11 `VStack` fix | `AppPanelPages.swift:138` |
| Confirm dialog | `.confirmationDialog` | `ChatInfoSheet.swift:547` |
| Sheet teardown | `authorityChanged` through the launch's live authority | `SafariView.swift:548`, `:924` |
| Superseding a catalog read | `AppCatalogRefresh` revision in `refreshDomainReads` | `LiveAppModel.swift:10507` |
| Glyphs | `AppPanelGlyph.asset` over the curated Phosphor names | `AppPanelPages.swift` |
| Pending-copy pattern | `design.copy.contains` then a fallback table | `MessageFoldPendingCopy`, `NativeRichText.foldWord` |

Thin new code: the two client methods and their method guard, the state mapping and session, the
page-closure mark, the two screens, and the scripted fixture.

## Decisions taken

1. **The mapping and the session live in the package (`AtumNativeAPI`), not the app.** This
   follows `AppPanelPagesPolicy`. `swift test` covers the outcome rule, and the app target and
   simulator are not needed for that.
2. **Two `ChatPanelPolicy.Page` cases** (`appAccount`, `appPermissions`) and their destinations in
   `ChatPanelHost`, beyond the brief's file list. This is the panel's native push. PR #186 does not
   touch these files.
3. **The post-mutation catalog read reuses `refreshDomainReads`**, the same path as onboarding
   completion. It costs the other domain reads too. It was preferred over a second catalog publish
   path. A serial bump tells the session that a catalog begun after the action landed.
4. **No local clean-up fact for Withdraw.** On desktop a browser partition is cleared; on iOS the
   page web views are non-persistent, so closing the pages at dispatch (synchronous) is the whole
   local effect. `localCleanup` is kept on `AppDisconnectResult` for parity and is always
   `complete`.
5. **A request that never passed its dispatch check** (for example, an authorization failure
   before sending) closes nothing. Its outcome is unknown until the fresh read, which shows the
   old state as "didn't go through". The phone knows nothing left it, but the copy has no
   "nothing happened" class.
6. **Reads are only the panel's.** A connection and a status read happen on panel open, on a
   catalog fact or binding change, on screen open, after each action, and on Retry or Check again.
7. **Scripted fixture flag** `-AtumScriptedAppManage <linked|unknown|cantCheck|botapi|heldGate>`.
   It runs the real `AppManageSession` over scripted answers and logs to `app-manage.txt`. With the
   flag, the scripted pages close as the live model's do while the mark is set. `heldGate` holds a
   Withdraw at its dispatch check until a page launch has begun (review R1 P1-5).

## Wire fixtures expected (lane L1, not yet produced)

`spec/mobile-native-api/v1.5/fixtures/wire/`, one set captured for desktop and one for iOS, both
fed to `AppConnectionSnapshot`, `AppDisconnectAnswer` and `AppBotSetupStatus`:
`connection-linked`, `connection-never-linked`, `connection-unlinked-cleanup-pending`,
`disconnect-unlinked` (with `proxyCleanup`), `disconnect-never-linked`, `bot-status-accepted`,
`bot-status-required`, `bot-consent-revoke` (the DELETE's status), `bot-status-guest-after-unlink`
and `bot-status-guest-after-agree`. Until they land, tests use hand-built bodies from
`matrix-app-links.ts`, `app-link-state.ts`, `app-bots/user.ts` and `matrix-authority.ts`.
Acceptance against real bytes comes later.

## Verification (MacBook Air, Swift 6.4.2, Xcode 27.2; build output under the session scratchpad, removed afterwards)

| Check | Command | Result |
| --- | --- | --- |
| Package build | `swift build --target AtumNativeAPI` | pass, no warnings in new files |
| New focused tests | `swift test --filter 'AppManageStateTests\|NativeDomainClientTests/testDisconnectApp\|…/testRevokeAppBotConsent\|…/testAppManage'` | 26 pass |
| Neighbouring suites | `swift test --skip-build --filter 'NativeDomainClientTests\|AppPanelPagesTests\|AppStartTests\|AppOnboarding\|AppCatalog\|AppWorkspaceReads'` | 198 pass |
| AtumChat suites | `--filter 'AgentDeskPolicyTests\|ChatPanelPolicy\|LaunchArguments\|SidePanelCopyTests'` | 14 pass |
| Mutation checks | the gate marks before the binding check; the read ticket check is removed | each fails one test (`testABindingChangedAtDispatch…`, `testAPreActionReadFinishingLateIsDropped`); restored |
| Syntax | `swiftc -parse` on every changed app and UI-test file | pass |
| Project file | `plutil -lint`; `tests/test_ios_project_sources.py` | pass (8) |
| Copy keys | `tests/test_copy_keys_in_pin.py` | pass (9) |
| Design lint | `scripts/design_lint.py`; `tests/test_design_lint.py` | OK (baseline note about two unrelated files) |
| Public guard | `bash scripts/pre-push-public origin/main HEAD` (gitleaks 8.x) | PASS on 107e30f2: paths/modes, ancestry, identifiers, secrets, metadata |

Not run here: the app target build, `AtumMobileTests`, and `AppSidePanelUITests` (five new cases).
This Mac has no simulator runtime and about 4 GiB free, and the app needs the MatrixRustSDK package.
Use hosted `lane-check.yml` with `app_tests=""` and
`swift_filter="AppManageStateTests|NativeDomainClientTests"`, plus the UI shard for
`AppSidePanelUITests`. Live acceptance (two accounts, a second device, an interrupted network) is
plan §8.6 and is not done.

## Round 1 review fixes (Codex Sol R1 HOLD, five P1) · December 13, 2026

Review: coordinator session memory `integration-seams-1212/account-slice1-ios-review-r1.md`.
Each fix has a package test that fails when the fix is reverted. All seven reverts were run, each
failed its tests, and each was restored (table below). P1-5's app wiring also has a UI test, which
was not run here.

| Finding | Fix | Regression test(s) |
| --- | --- | --- |
| **P1-1** A panel reopened during a write could read pre-commit state, clear the page block and offer a second action | The write and its reconciliation are claimed at the shared account/app scope: `AppManageMemory.beginWrite`/`endWrite`/`isWriting`, plus a write serial. While another panel's write is out, a session reads nothing (`reconcile` returns), shows both rows as loading, refuses a confirmation (`admit` cannot claim the write), and settles nothing. A read that was out while a write began or ended is dropped (serial check in `read`). `trigger` includes "another panel is writing", so a reopened panel reads once that write ends. The owner panel's own write never changes its trigger | `testAPanelReopenedDuringAWriteNeitherReadsOffersNorSettles` (the reviewer's scenario: write held in flight, reopened panel reconciles, original refresh fails, mark stays); `testAReadOutAcrossAnotherPanelsWriteIsDropped` |
| **P1-2** The dispatch gate accepted a confirmation from a room the person had left, and one whose action was no longer offered | New port closure `activeRoomID` (the live model: `conversation?.roomID`). `holds(bound)` requires the binding **and** the open room, at confirm, at dispatch and on the answer. `offered(action)` recomputes the §4.5 mapping from the session's reads and the live catalog facts. A read still under way counts with its kept value; a completed read counts as it is. It is checked at confirm (`admit`) and inside the gate, before any local effect | `testARoomSwitchWhileAuthorizationIsSuspendedSendsNothing`, `testAConfirmationFromARoomNoLongerOpenIsDropped` (confirm and answer), `testAnActionNoLongerOfferedWhileTheDialogWasOpenSendsNothing`, `testEligibilityIsCheckedAgainAtDispatch` (disclosure moved on during a suspended authorization) |
| **P1-3** A failed follow-up read redrew Allowed or Connected beside a confirmed Withdraw or Disconnect | A confirmed answer supersedes the pre-write cache. Withdraw: the DELETE's own status becomes the kept value (`.failed(cached: answered)`), so the screen shows Withdrawn, out of date, with Retry. Disconnect: a failed connection or status read keeps nothing from before the write. The mapping shows the committed unlink from this panel's own confirmed record, marked out of date, beside "Atum ended its connection" | `testAConfirmedWithdrawWithAFailedReadNeverShowsAllowed`, `testAConfirmedDisconnectWithFailedReadsNeverShowsConnected` (both reads failing, and only the connection read failing) |
| **P1-4** A 403 on `GET …/connection` with `GET …/bot` answering `never_linked` rendered "Not connected" | In `AppManageMapping.account`, a failed connection read with nothing kept is "Can't check" + Retry. The bot status never stands in for it. The only exception is this panel's own confirmed Disconnect (P1-3). The status still drives the Permissions section. Nothing read yet is a skeleton, not "Can't check" | `testAForbiddenConnectionReadWithAStatusIsCantCheck` (the reviewer's mixed responses, plus the Bot API mapping case) |
| **P1-5** Losing page authority cancelled the launch but left the sheet open with Retry | `AppContentLaunch.withdrawn` (fed by `AppPanelActions.withdrawn`, which reads the same mark). `AppContentBrowser` closes itself through its own `dismissSheet` (session close plus the host's close callback) when it turns true, and does not start a mint when it is already true. Both the panel's and the chat's page sheets pass it. `AppManageSession.pagesWithdrawn` exposes the same observable mark | Package: `testAnOpenSheetIsToldToCloseAtDispatchAndAHeldMintOpensNothing` (the mark is observed at dispatch while the mint is held; the released mint opens nothing). UI (not run here): `AppSidePanelUITests.testAppManageWithdrawClosesAPageSheetOpenedBeforeItLeft` (`heldGate`: confirm Withdraw, go back, open a page, the request leaves, the sheet closes, no Retry) |

P2 dispositions:

- **P2-2 copy — fixed.** The table now holds the locked L0 strings verbatim. They were checked
  mechanically against the locked `manageEn`/`manageVi` block: 54 keys × 2 locales, 0
  mismatches. Changes: the Disconnect dialog says "start closing"; "done" says "Atum ended its
  connection to {app}"; clean-up still pending says so plainly; "recognise"; and the VI
  "phiên Atum giữ" wording. The pending table stays until #360 merges and the coordinator refreshes
  the pinned export.
- **P2-1 Connect readiness can leave "Finishing setup" — deferred.** Invalidating on every catalog
  publish would re-read both projections on each domain refresh, a cost on the shared read budget.
  The panel has no Connect until slice 5. Fix it with the slice 5 Connect completion signal.
  Backlog row needed.
- **P2-3 unrelated domain reads delay the action result — deferred.** A catalog-only publish path
  means extracting the catalog block from `refreshDomainReads` (onboarding cancel, Bot API direct
  start, identity refresh, workspace prefetch). That is a refactor of a 12k-line model that cannot
  be built here. The cost is a slower result, not a wrong state; the outcome rule holds meanwhile.
  Backlog row needed.

Decision recorded: while a confirmation is open and a read is still under way, its kept value
counts toward eligibility. Without this, a routine screen-open read would silently drop a
confirmation. A completed read that shows the action gone drops it.

Round 1 verification (MacBook Air, Swift 6.4.2; build under the session scratchpad, removed afterwards):

| Check | Command | Result |
| --- | --- | --- |
| Package build | `swift build --build-tests` | pass, no warnings in changed files |
| Focused and neighbouring | `swift test --skip-build --filter 'NativeDomainClientTests\|AppPanelPagesTests\|AppStartTests\|AppOnboarding\|AppCatalog\|AppWorkspaceReads\|AppManageStateTests'` | 230 pass (AppManageStateTests 32, of which 10 new) |
| Mutation checks | revert each fix in turn: the shared-write guard; the serial check; the room check; the eligibility check; the cache supersession; the 403 rule; the observable mark | each fails its named test(s) above; all restored |
| Locked copy | compare the table with the locked TS block (script) | 54 keys × EN/VI, 0 mismatches |
| Syntax | `swiftc -parse` on every changed app and UI-test file | pass |
| Project file | `plutil -lint`; `python3 -m unittest tests.test_ios_project_sources` | OK; 8 pass |
| Copy keys | `python3 -m unittest tests.test_copy_keys_in_pin` | 9 pass |
| Design lint | `scripts/design_lint.py`; `tests.test_design_lint` | OK (same baseline note); 10 pass |
| Public guard | `bash scripts/pre-push-public origin/main HEAD` | PASS on 0adda005 (3 new commits): paths/modes, ancestry, identifiers, secrets, metadata |

Not run here: the app target build, `AtumMobileTests` and `AppSidePanelUITests` (six cases now),
for the same reasons as before (no simulator runtime, little disk).

## Left for later

Update 2026-12-14: the Bot API Withdraw flip, P2-1, P2-3, the waived R2 race and failed-read
provenance, and slices 2 and 5 are done in `docs/ports/app-manage-slices2-5-ios.md`.

- Consume L1's real-bytes fixtures in `AppManageStateTests` and the client tests.
- Flip `AppManagePolicy.botAPIWithdrawEnforced` once 0630 is verified live.
- When atum-desktop #360 merges, the coordinator refreshes the pinned export; then drop
  `AppManagePendingCopy` (its values already equal the lock).
- P2-1 (Connect completion invalidation, slice 5) and P2-3 (catalog-only post-action refresh).
- Slices 2, 3 and 5 (About, management routes, Connect/Reconnect where reachable).
