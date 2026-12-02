# R19 fix round: AI consent gaps, 2026-12-01

Branch `fix/r19-consent`, from `feat/r19-integration` `dadc7f85`. A
cross-family review (Sol) of `dadc7f85` returned BLOCK on REL-B2 (App Store
5.1.2(i)) consent gaps, and the hosted lane check failed to compile AppTests.
A parallel lane owns chat link commerce routing, account-deletion replay and
`ui-tests.yml`; this round does not touch them.

## What changed

0. **AppTests compile.** `AppSidePanelStateTests` used
   `AtumLaunchArguments` (package module `AtumChat`) without importing it.
   Added `import AtumChat`; no product change.
1. **Threads and retries meet the consent rule.** Both focused-thread hosts
   (`GroupThreadScreen`, the Team Space `CompanyThreadScreen`) now pass
   `aiConsentAllow`, decided by `AIProviderConsentPolicy` with the thread
   store's own context (`LiveConversationStore.aiConsentContext`), so a
   thread bound to the company agent asks first. Every store the model makes
   (main chat and both thread kinds) carries a dispatch fence
   (`aiConsentDispatch` → `LiveAppModel.aiConsentAdmitsDispatch`) that runs
   right before a text send, a media send, a voice note, a failed send's
   retry (`.repair`) and the queue wake after "Xóa"
   (`SendQueueRules.abort(wakesQueue:)`). A refused send goes back to the
   composer.
2. **Unknown membership fails closed.** `AIProviderConsentMembership`
   (`known`/`unknown`) replaces "empty list means people only". The room
   row's `membersConfirmed` decides the sync gate (Share picker and final
   delivery, Forward scope); the dispatch fence, Share delivery (`prepare`)
   and Forward (`validate`) prove members with the voice-note SDK read, now
   shared as `LiveMatrixSession.provenMemberUserIDs(of:)`. The composer
   itself does not show the card on unknown members, so a people chat never
   shows the AI question while its members load; its sends still meet the
   fence, which proves the members first.
3. **Off on another iPhone stops this one.** The account copy is now read
   from the homeserver (`serverGlobalAccountData`, `GET
   /user/{me}/account_data/io.atum.ai_provider_consent`), with the SDK store as
   the offline fallback for the post-sign-in question only. A successful
   server read (or an accepted own write) is the account proof; assistant
   dispatch needs Allow plus a proof younger than
   `AIProviderConsentPolicy.accountProofLifetime` (120 s). The phone reads
   again on session readiness, initial sync, sync recovery and foreground
   return (which also drops the proof), and before an assistant send whose
   proof is stale. The SDK's `observeAccountDataEvent` only takes the
   standard `AccountDataEventType` cases, so it cannot watch this custom
   type. Sign-in and people chats never wait on this read.
4. **App chat `+` manifest read.** The chat keys the read by
   `AppComposerReadKey` (room, app, version, `needsWorkspace`, whether the
   account can read) instead of the presentation, so it starts when the app
   or account becomes ready. The shared `AppWorkspaceReads` fetch and the
   3/10/30 s retries are unchanged. A composer route launch and a panel page
   launch only open in the chat that asked.

## Decisions and trade-offs

- The proof lifetime (120 s) bounds how long a cached Allow can outlive an
  Off from another device while this phone stays in the foreground. A send
  after that waits for one server read.
- Fail closed means an allowed user who is offline for over 120 s cannot
  queue a message to an assistant (it returns to the composer). A declined
  user offline in a people room whose members were never synced also cannot
  send there. People rooms with synced members are unaffected.

## Verification

- Swap was 7.8–8.1 GB used (above the 6 GB limit) and the heavy-build lock
  file was present, so `swift test` and builds were not run.
- `xcrun swiftc -typecheck` of the `AtumChat` module: OK. With `AtumChat` and
  `AtumNativeAPI` modules emitted to scratch, the new and changed package
  tests (`AIProviderConsentDispatchTests`, `SendQueueRulesTests`,
  `AppComposerActionsTests`) type-check.
- `xcrun swiftc -parse` on every changed app and AppTests file: OK.
- `python3 scripts/design_lint.py`: OK.
- App-target code (`LiveAppModel`, stores, hosts) needs the hosted lane check.

Hosted commands for the coordinator:

```sh
gh workflow run lane-check.yml --ref main -f ref=<pushed branch> \
  -f app_tests="AppSidePanelStateTests AIConsentDispatchFenceTests" \
  -f swift_filter="AIProviderConsentTests|AIProviderConsentScopeTests|AIProviderConsentDispatchTests|SendQueueRulesTests|AppComposerActionsTests|ShareQueueTests"
```

## Follow-ups

- `SessionLifecycle` wakes every room queue (`enableAllSendQueues`) on
  session start and sync recovery. A message queued before an Off could go
  out then. This is outside the store fence.
- The Agent Screen entry checks the cached choice only, not the account
  proof.
