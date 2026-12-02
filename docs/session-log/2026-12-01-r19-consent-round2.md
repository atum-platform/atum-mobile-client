# R19 consent fence, round 2, 2026-12-01

Branch `fix/r19-consent-r2`, from `feat/r19-integration` `479b8542`. A
cross-family review of `479b8542` returned BLOCK on the AI-provider consent
fence (App Review 5.1.2(i)). This round fixes P0, F2, F3, F4 and F6 from that
review. The account-deletion files belong to a parallel lane and are not
touched here.

## What changed

- **P0, AppTests compile.** `reconcileAIProviderConsent` built its shared
  read as `Task { … await self?.sync… }`. That closure infers `Task<Void?,
  Never>`, which does not match the stored `Task<Void, Never>`. The read is now
  an explicit `Task<Bool, Never>` that returns whether the homeserver copy was
  read. The other new Task closures in this round use more than one statement
  and do not hit the same inference.
- **F2, automatic recovery meets the fence.**
  - `SessionLifecycle` no longer calls `enableAllSendQueues(true)` on
    session start, foreground or sync recovery. It asks the app for a
    `SendQueueWakeScope` (`LiveAppModel.aiConsentSendQueueScope`), and that
    consent read runs outside the SDK call queue, so `stop()` (sign-out) never
    waits on it. `all` is returned only for an Allow that a server read
    confirmed now. Otherwise every known room's queue is registered and put to
    sleep (`enableAllSendQueues(false)`), and only rooms proven to have no
    assistant are woken.
  - Room, roster and answer changes call `aiConsentInputsChanged`, which
    re-evaluates the queues: newly admitted rooms wake, and rooms that now
    reach an assistant without Allow sleep. Only rooms the last wake
    registered get a per-room call, so no call reaches a cold SDK queue. A
    later successful server read reports through
    `SessionLifecycle.consentAnswerRead`, which can promote the queues to
    `all` without starting a read loop.
  - The token-parked retry in `SDKTimelineSource` asks the owning store's
    fence (`parkedRetryAdmits` → `LiveConversationStore.admitsQueuedDispatch`).
    A refused request stays parked with "Thử lại".
  - Text edits go through the fence. A refused edit puts its text back in the
    composer.
  - Forwarding media wakes the destination's queue only after the fence
    admits that room.
- **F3, freshness.** The 120 s proof (`accountProofLifetime`,
  `AIConsentAccountProof`, `admitsDispatch`) is gone. Every assistant handoff
  calls `aiConsentFreshAnswer()`, which reads `GET /account_data` now. The read
  is shared only with a read already in flight. A device answer newer than the
  server copy (an Allow whose upload is still in flight) wins by timestamp,
  exactly as in `AIProviderConsentSync`. If the read fails, the item goes back
  to the composer whole (decision c). The Agent Screen entry
  (`AgentScreenDriving.swift`) and its continuation
  (`LiveAppModel.agentScreen`) use the same gate.
- **F4, classification.**
  - `AIProviderConsentPolicy.reach` returns `none`, `assistant` or `unknown`.
    "No assistant" requires a complete member list **and** the `/agents`
    roster, so a roster that is still loading counts as `unknown`.
  - `dispatch(reach:freshAnswer:)` maps that to `admit`, `restore` or `hold`.
  - When members are unresolved, the fence first waits up to 3 s for the SDK
    member read (`aiConsentMemberReadTimeout`).
  - A text whose room is still `unknown` stays as a held row
    (`ConversationCore.holdSend`). It is retried when the answer, members or
    roster change (`retryHeldDispatch`), and on a 2/4/8/15/30 s backoff. It is
    never bounced, and a later send waits behind it. Media in the same
    situation returns to the composer whole, because there is no held media
    row.
  - The consent card, Share picker and Forward scope now gate only on
    **positive** identification (`aiConsentGatesRoom`, without the
    `unknownMembersGate` flag). Share and Forward check rooms that are still
    unresolved at delivery.
- **F6, whole-item restore.** `LiveConversationStore.UnsentSend` carries the
  text or caption, the reply target and the media. A refused item is restored
  whole: into the open composer, or after Back to the app (`keepUnsent`: room
  draft, `mediaDrafts`, and `unsentReplies` applied on the next open). Focused
  threads use `ThreadUnsentDrafts`, which restores into the thread's open
  store or its next one. A held send returned on leaving keeps its reply
  target. Thread hosts now close the store before they save its draft, so held
  sends are not lost. `ChatMediaComposerState.restore` dedups by ID, and the closed
  store does not restore media into its own composer, so nothing is restored
  twice.

## New user-facing strings

None. Held sends reuse the existing sending row (clock).

## Decisions and trade-offs

- With Not now (or an Allow that could not be read), recovery leaves the
  queues of rooms that are not yet classified asleep until their members and
  roster load. A reaction or edit in such a room waits too. A new send still
  wakes its room after the fence (`SendQueueRules.send`).
- An allowed account pays one server read per assistant send. People rooms
  with known members and roster never read.
- If `/agents` keeps failing for an account that answered Not now, people
  sends stay held and keep retrying. The reviewer chose this ("unknown, not
  absent") over a bounce.

## Verification

- Swap was 8.7 to 9.0 GB used, so `swift test` and `xcodebuild` were not run.
- `xcrun swiftc -typecheck` of the `AtumChat` module: OK. With the module
  emitted to scratch, `ConversationCoreTests`, `AIProviderConsentDispatchTests`,
  `AIProviderConsentTests` and `AIProviderConsentScopeTests` type-check.
- `xcrun swiftc -parse` on every changed app and AppTests file: OK. A Swift 6
  probe of the new concurrency shapes (the member-read race, the explicit
  `Task<Bool, Never>`, the weak-capture setters) type-checks.
- App-target code (`LiveAppModel`, stores, `SessionLifecycle`) needs the
  hosted lane check:

```sh
gh workflow run lane-check.yml --ref main -f ref=fix/r19-consent-r2 \
  -f app_tests="AIConsentDispatchFenceTests AppSidePanelStateTests" \
  -f swift_filter="AIProviderConsentTests|AIProviderConsentScopeTests|AIProviderConsentDispatchTests|ConversationCoreTests|SendQueueRulesTests|AppComposerActionsTests|ShareQueueTests"
```

## Follow-ups

- On-device check: with Not now, send in a people chat right after launch (no
  card, no bounce). Turn Off on a second phone, then send to an assistant
  (the item comes back). Relaunch with a queued assistant message after Off
  (it stays queued).
