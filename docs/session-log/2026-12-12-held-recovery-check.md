# 2026-12-12 · Held recordings: "Check and send" resolves, and the auth herd shares one renewal

Branch `fix/ios-held-recovery-check` (from `main` `e76b9c7a`), target TestFlight 1.0.19.

## Owner report

On 1.0.18 (TestFlight build of 2026-12-11 20:16, iPhone 16 Pro) at 08:57 ICT, the owner wrote: "I clicked 'Check and send' on the
recordings pending since yesterday and nothing is happening." Three held recordings for Raymond from
Dec 11 each showed "Couldn't check right now. Try again in a moment." Tapping the button left the row
exactly as it was.

## Root cause

### 1. Auth herd: an expired bearer was reported as missing storage (confirmed in code)

- The cause is in `NativeDomainClient.init(combinedStore:…)`
  (`ios/Sources/AtumNativeAPI/NativeDomainClient.swift`, the pre-fix authorization at lines 145–148). With no
  rejected bearer, it resumed custody and threw `OIDCGrantFailure.storageUnavailable` whenever the stored
  Matrix bearer had **expired**. It did not renew the bearer and did not wait for a renewal.
- The phone had slept overnight, well past the bearer's 300 s lifetime. On foreground,
  `refreshDomainOnForeground` started every domain read at once while the keep-alive renewal was still
  running. Each read hit line 147 and failed immediately. `domainAuthenticationFailed`
  (`LiveAppModel.swift`) logged each failure as `phase=domain_refresh_unavailable
  code=grant_storage_unavailable` (88 lines at 08:56:22), one second before `refresh code=success`.
- There was no Keychain race. "Storage unavailable" was a misclassified expiry. `resume(marker:)` itself did
  not fail: that would log a `MatrixCustodyFailure` code instead.
- The agents read in that herd failed (`refreshAgentRoster` → `agentsRead.fail(...)`). Nothing read agents
  again after the renewal succeeded, so `agentsRead.condition` stayed non-`.fresh` until the next
  foreground or launch.

### 2. Every Check and send returned `.checking` (inferred from code and log; no device repro here)

- `captureRecoveryRoster()` reports `settled` only when `agentsRead.condition == .fresh` and the room list
  is `.synced`.
- `syncObservedAt` also resets to nil on every runtime renewal: `installCaptureSession` creates a new
  `LiveCaptureSession`.
- `CaptureDelivery.evaluateHeldRecovery` returned `.blocked(.checking)` with no log line. It did so for an
  unsettled roster, for a missing sync checkpoint on an unconfirmed send, and for several transient lookups.
- The check never refreshed anything itself, so every tap re-read the same stale inputs and produced the
  same text.
- The device log does not say which `.checking` branch fired on the owner's phone. The new logging records
  it on every check.

## What changed

### A. Check and send ends in a definite result

- `CaptureDelivery` (`ios/App/Capture/CaptureDelivery.swift`):
  - Every `.checking` exit now carries a `HeldRecoveryWait` reason: `roster_unsettled`, `sync_checkpoint`,
    `reconcile_failed`, `reconcile_incomplete`, `room_check_failed`, `transcription_lookup`,
    `progress_changed`, `consent_changed`, `busy` or `send_room_missing`.
  - When the reason is refreshable, `checkHeldRecovery` and `confirmHeldRecovery` call the injected
    `refresh` once and evaluate exactly once more. They never loop.
  - Confirm keeps every gate:
    - the fresh proposal must `confirms()` the one shown, or the result is `.changed`;
    - consent revision and journal snapshot are fenced;
    - the release happens in one main-actor step.
  - A check never sends or releases anything. The old `Date?` overloads remain for callers that don't
    refresh.
- `LiveAppModel.refreshForHeldRecovery`, bounded to 12 s in total by `MobileBoundedWait`:
  1. If `agentsRead` is not fresh, read agents again through the existing `refreshAgentRoster(using:)`.
  2. Wait for the room list to report `.synced`.
  3. Take a catch-up sync checkpoint through `captureCatchUpCheckpoint`. This is the same `captureHistory`
     read `runCaptureWork` uses, extracted so both paths share it, with `force: true`.

  `syncObservedAt` is passed as a closure, so the second pass sees the new checkpoint.
- Settings (`VoiceCaptureSettingsModel` / page):
  - The button shows its spinner during the refresh.
  - A check or confirm that still ends blocked records `heldRecoveryCheckedAt`. The row then shows
    "Last checked at {time}" with seconds, so each tap visibly lands.
  - The button stays a working retry.
  - New copy key `settings.hermes.recovery.lastChecked` in five locales, marked PENDING-COPY for the
    Neon lock.

### B. The auth herd shares one renewal

- `MobileSharedFlight<Value>` (`ios/Sources/AtumNativeAPI/MobileChatSessionPolicies.swift`) is the throwing,
  value-returning sibling of the existing `MobileSingleFlight`, which already owns the Matrix renewal
  (`LiveAppModel.matrixRenewal`). Callers that arrive during a run share its result. `onSettled` fires once
  with the caller count.
- `NativeDomainClient.init(combinedStore:…)` no longer fails an expired bearer. It renews it once through
  `renewExpiredBearer`, defaulting to `refreshRejectedBearer`, and rejects the expired token. That is the
  existing journaled, lease-guarded 401 path: a successor already stored is reused, never spent twice.
  Concurrent requests join through `MobileSharedFlight`. A client with no renewal path (cleanup) still
  fails closed.
- `LiveAppModel.makeCombinedDomainClient` supplies `renewExpired`:
  - It waits at most 8 s for a keep-alive renewal already in progress (`matrixRenewal.joinIfRunning()`), so
    the two never race a spend.
  - The wait is bounded so nothing can deadlock if the renewal itself awaits a domain read.
  - It then calls the same `refresh` closure.
- Re-reads after recovery:
  - `domainAuthenticationFailed` (non-reauthentication failures) and the `beginProduct` domain-resume
    failure block set `domainReadsAwaitAuthRecovery`.
  - A successful shared renewal or a `.renewed` keep-alive then runs `refreshDomainOnForeground` once
    (`retryDomainReadsAfterAuthRecovery`). That covers agents, apps, official accounts, Store, wallet,
    lifecycle and pointers.
  - It first waits up to 30 s for any refresh already running. One re-read is scheduled at a time.

### C. Logging

Logs use `os.Logger` (subsystem `com.atum.mobile`). Each line also goes to the Sentry breadcrumb trail
through `AtumDiagnostics.sessionFlow`. They contain closed tokens only: no room, user or event IDs, no
names and no content.

- `atum.capture stage=held_check|held_confirm`:
  - `started`;
  - `pass1_<outcome>` and `pass2_<outcome>`, with `code=<wait reason>` and detail
    `settled=0/1 assistants=N agents=<condition> rooms=<provenance> sync=<age bucket|none>
    send=<state> send_attempts=N attempt_age=<bucket> target=pinned|room|primary room_changed=0/1
    reconcile=found|absent|incomplete|error`;
  - the final outcome.
- `atum.capture stage=held_refresh`: `started` with the trigger reason, `agents_read <condition>`,
  `checkpoint observed|unavailable`, and `finished` or `timed_out` with an elapsed bucket.
- `atum.capture stage=delivery`:
  - a pass summary: `retryable`, `held_room_changed`, `held_consent`, `held_too_large` and the sync age
    bucket, logged when it changes or every 10 min;
  - per item: `item_delivered`, `item_waiting` (`backoff`, `sync_checkpoint`, `admission`, `deferred`) or
    `item_failed` with the manifest token.
- `atum.auth_herd`:
  - `renewal_shared callers=N` or `renewal_failed callers=N code=…`;
  - `joined_keep_alive` or `keep_alive_wait_timeout`;
  - `reread_scheduled code=bearer_renewed|matrix_renewed`;
  - `reread_finished code=agents_<condition>`.

## Decisions

- Refresh once per tap, bounded to 12 s, and never retry in a loop. The owner sees a spinner, then a
  definite answer or a "Last checked at" line, and can tap again.
- Reuse the existing 401 rejected-bearer refresh, the custody lease and journal, `refreshAgentRoster`,
  the `runCaptureWork` checkpoint read and `LiveFlowLog`. The only new primitives are `MobileSharedFlight`
  (a value-returning single flight; `MobileSingleFlight` returns `Void` and doesn't throw) and
  `MobileBoundedWait`.
- Expiry renewal is on by default whenever a client has a renewal path. Before this change an expired
  bearer could never succeed, so no working path changes.
- Not done: handling `MatrixCustodyFailure.refreshRequired`, which `resume` throws while another process
  has a spend journaled. The owner's log never showed it, and it needs a rejection token this path doesn't
  have.

## Known risks and follow-ups

- If a domain-path renewal is mid-spend when the keep-alive starts, the keep-alive can fail once and back
  off 30 s. This race already existed with any domain 401. The `refresh` closure wakes the keep-alive once a
  successor is stored.
- `refreshForHeldRecovery` waits for `.synced` by polling every 250 ms (at most 10 s) because the room list
  has no async observation API.
- Copy `settings.hermes.recovery.lastChecked` is pending the Neon lock.

## Verification

| Check | Result |
| --- | --- |
| `swift test` (all package test bundles) | Pass: 0 failures (the 1,430 count was `AtumChatTests`, not `AtumDesignTests`; see Review round 1 for current totals) |
| New package tests | `ChatSessionPolicyTests`: shared flight (N callers → 1 run, failure fan-out, re-run), bounded wait. `OIDCSignInTests`: expired combined bearer, 12-request herd → 1 token request, all get the successor; cleanup client fails closed |
| `xcrun swiftc -parse -swift-version 6` on changed App and AppTests files | Pass |
| `python3 scripts/design_lint.py` | OK, no new findings |
| `python3 -m unittest tests.test_copy_keys_in_pin tests.test_design_lint tests.test_app_review_hygiene tests.test_ios_project_sources` | 44 passed |
| `git diff --check` | Clean |
| App build and AppTests | **Not run here** (no `xcodebuild` on the Air); coordinator runs them on the Mac mini. New AppTests: 4 in `CaptureHeldRecoveryTests` (unsettled roster refresh → `.confirm`; refresh that can't settle → `.checking` after one refresh, no send; missing sync checkpoint → reconciled `.delivered`, no resend; confirm after refresh never retargets). 1 in `VoiceCaptureSettingsStateTests` (every unresolved tap updates "Last checked"; a resolved check clears it) |

App-target files not compiled here: `ios/App/Capture/CaptureDelivery.swift`, `ios/App/LiveAppModel.swift`,
`ios/App/LiveAuthDiagnostics.swift`, `ios/App/Account/VoiceCaptureSettings.swift`,
`ios/App/Capture/CaptureCopy.swift`, `ios/AppTests/CaptureDeliveryTests.swift`,
`ios/AppTests/VoiceCaptureSettingsStateTests.swift`.

No owner recordings or device data were touched.

## Review round 1 (Sol R1 on `3dc34bac`: HOLD, one P1)

### P1: a foreground renewal could discard a successful roster read (fixed)

The ordering:

1. The agents read captured runtime A.
2. Its authorization waited for the keep-alive renewal.
3. The keep-alive installed runtime B.
4. The read succeeded with the stored successor.
5. The runtime guard in `refreshAgentRoster` discarded the response.

Authorization had succeeded, so no failure flag was set and nothing scheduled a reread. The roster stayed
stale. A held check tapped during the same renewal was tied to the retired capture session and exited at
`requireCurrent()` before its second evaluation.

- **Guards kept; a swap now asks for a reread.**
  - `MobileDomainReadPublication.decide` (AtumNativeAPI) returns `.rereadAfterRuntimeSwap` when the
    installation and client are unchanged but the runtime is not.
  - `LiveAppModel.domainReadSuperseded` calls it from both guards in `refreshAgentRoster` and from the
    post-read guard in `refreshDomainReads`, then requests one coalesced reread.
  - The response is never published to the new runtime.
- **Coalesced reread.**
  - `MobileDomainRereadGate` replaces the two booleans. `markFailed()` records an auth failure, which waits
    for recovery. `request()` handles a discarded response and schedules at once. `trigger()` fires on
    recovery.
  - Any number of requests while one is pending or scheduled run as one.
  - A request stays pending until a reread actually starts (Sol P2b): `start(busy:)` keeps it pending when a
    refresh is still running after the 30 s wait, or when the stage is not signed in.
- **The held check survives a capture-session swap.**
  - Check and confirm run through `MobileSessionSwapRetry.run(current:)`. When the step fails and the
    current session for the same owner is now a different one, the step runs exactly once more, from the
    start, on the replacement.
  - Every gate runs again there. A confirmation still has to `confirms()` the exact proposal shown or it
    returns `.changed`, so nothing is retargeted and nothing sends without the owner's confirmation.
  - `refreshForHeldRecovery` takes its catch-up checkpoint on whichever session is live
    (`currentCaptureSession(owner)`) instead of skipping it.

### P2: the delivery log re-scanned the queue after a send (fixed)

The `deliverToAssistant` logging re-read `ownedItems()` after a successful send. If that read threw after
the item was removed, the catch block recorded a failure on a removed item and aborted the pass.

- Delivery now logs from what the pass did: `finishAssistantDelivery` inserts into `deliveredInPass`.
- `recordFailure` returns the token it recorded. There is no re-scan.

### Optional P2s

- (a) Done. A late caller on an expired bearer first joins an active shared renewal
  (`MobileSharedFlight.joinIfRunning()`) before reopening custody, so it never hits `refreshRequired` while
  the spend is journaled.
- (b) Done, as part of `MobileDomainRereadGate` (above).
- (c) Skipped. `MobileSingleFlight` returns `Void`, doesn't throw, and reports ran-or-joined as a `Bool` to
  four existing renewal call sites. Generalizing it would change the Matrix-renewal API for no behaviour
  gain. `MobileSharedFlight` stays its value-returning sibling.

### Round 1 verification

| Check | Result |
| --- | --- |
| `swift test`, all bundles | Pass, 0 failures: AtumDesignTests 1,642; AtumChatTests 1,430; AtumDriveTests 51; AtumTelemetryTests 50; AtumRichTextTests 33; AtumVoiceNoteTests 24 |
| New package tests (`ChatSessionPolicyTests`) | A successful response after a runtime swap → reread, never publish; the reread gate coalesces and stays pending until a read starts; the swap retry runs exactly once more, only on a replacement; a late caller joins the shared renewal |
| New AppTest (`CaptureHeldRecoveryTests`) | `testHeldCheckSurvivesACaptureSessionSwapDuringItsRefresh`: session A retires mid-refresh, the check reruns on B and confirms; confirming on B releases only the shown destination; nothing sends. **Not run here** (coordinator) |
| `swiftc -parse -swift-version 6` on changed App and AppTests files | Pass |
| `design_lint`, the 44 Python tests, `git diff --check` | See the final report |

## Hosted UI flakes (coordinator)

UI shard 1 failed twice on this branch, each time on a different test. Each of those tests passed in the other run, and both are scripted UI tests that don't reach the domain, auth or capture code changed here:
- `TranscriptKeyboardAndFoldUITests.testALongAnswerFoldsAndOpens` checked `isHittable` straight after Show less, before the collapse had finished scrolling the footer back into view. It now waits with `eventually(3)`.
- `ChatInfoUITests.testAssistantRoutineCreatesAndShowsAuthenticatedRunHistory` swiped for Run before the routine page had settled. Each swipe now waits up to 1.5 s for Run, with at most 5 swipes.

These are test-only changes. Following CI policy (one rerun, then fix), there was no second rerun.
