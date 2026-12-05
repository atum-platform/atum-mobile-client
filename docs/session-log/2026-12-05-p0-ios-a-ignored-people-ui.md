# P0-iOS-A: Ignored people error, retry and unignore-failure states

Step 1 (`511655aa`) replaced the permanent DM/group creation latches and added `IgnoredPeopleLoad`, `IgnoredPeopleState` and `IgnoredPeopleController` (`ios/App/Account/IgnoredPeopleState.swift`). No view used the controller yet.

Step 2 binds `IgnoredPeopleList` to `IgnoredPeopleController`. The view used to collapse a `nil` read from `actions.ignoredPeople` into `[]`. Offline, signed-out and failed reads therefore showed "No one is blocked". A `false` result from `setIgnored` was dropped without feedback. The view now has four states:

- `.loading`: the existing `AtomWait` row (`account.ignored.loading`).
- `.failed` (nil read or missing action): `security-copy.copies.error` (`account.ignored.failed`) with a bordered capsule `security-copy.copies.retry` button (`account.ignored.retry`) that reloads. This is the same `AnyLayout` row as the failed-devices row in `AccountSettingsDetail`, and it stacks vertically at accessibility Dynamic Type sizes. It uses no glyph-column inset because these rows have no glyph column.
- `.loaded([])`: the existing `moderation-copy.copies.empty` (`account.ignored.empty`). It appears only when the read actually returned an empty list.
- `.loaded(people)`: the existing rows. Every Unblock button is disabled while any unignore is in flight. A failed unignore keeps the row and shows `conversation-copy.copies.error` (`account.ignored.unignore.error`), matching desktop `ignored-people.tsx`.

All copy keys already exist in `ios/Vendor/AtumDesign/Localizable.xcstrings`. No keys were added.

Verification: `python3 scripts/design_lint.py` passed with 552 baseline findings. Its existing note about `MediaViewer.swift` is unrelated and was not changed. `xcodebuild build-for-testing` on the `AtumMobileStateTests` scheme for the generic iOS Simulator (arm64, no signing, throwaway DerivedData that was deleted afterwards) printed `TEST BUILD SUCCEEDED` with no warnings in `IgnoredPeopleList.swift`. Step 1's `AccountSettingsStateTests` cover the controller's state logic. The view states have not yet been checked visually on a simulator.

Follow-ups: `ios/App/Chat/ChatMenuModel.swift:47` still maps a nil ignored-people read to `[]`. It was out of scope for this step.

## Step 3: Cross-family R1 review fixes (`Verdict: HOLD`, five P1s)

The R1 review of `9f18393a` (Sol) raised five P1 blockers. Four were fixed. The fifth (Korean) was declined because its premise is wrong; the reasons are below.

1. **A group retry could open the wrong conversation** (`LiveRosterRows.swift`, `LiveAppModel.swift`). A confirmed `roomID` is now authoritative. `RoomCreationRetryGate.nextAction` opens a `.created` entry only once that exact room is visible; it no longer falls back to a name match. `waitForGroup` and `waitForDirectRoom` wait only for `preferredRoomID` when they have one. When there is no confirmed ID (an ambiguous create), `HomeGroupPolicy.matchingRoomID` requires the name, a room outside the baseline, AND exactly the selected participants (`hasExactParticipants`). An unconfirmed member list is the SDK's hero sample, which sliding sync caps at five. A capped sample is accepted only as a subset with the exact `memberCount`. A confirmed member list must equal the selection.
2. **An older retry could erase a newer confirmed create** (`LiveRosterRows.swift`). Every gate record now carries a monotonically increasing attempt token. Waiters clear only through `clear(key:token:)`, which is a no-op once a newer attempt has replaced the record. `recordAmbiguousFailure` never overwrites a `.created` record. An ambiguous attempt that finds one waits for that exact room instead. A definite failure no longer clears the key: the attempt recorded nothing, and clearing could erase a concurrent attempt's confirmed ID.
3. **Cancellation before dispatch could still create a room and send invites** (`LiveMatrixSession.swift`). `RoomCreationSingleFlight` now runs the first caller's operation inline, in that caller's task, so the caller's cancellation reaches the create path. Joiners wait on continuations for the owner's outcome. A caller that is already cancelled neither starts nor joins an attempt (`.definiteFailure`). `try Task.checkCancellation()` runs immediately before `createRoom` in `reuseOrCreateDirectRoom` (plain and private DMs) and in `runGroupCreation`. The `RoomCreationRetryController` `.create` branch also returns without calling `create` once the caller is cancelled.
4. **An app-bot retry lost duplicate protection after an ambiguous create** (`LiveAppModel.swift` `AppStartChatPort.createPlainChat`). The arbitrated path now goes through its own `RoomCreationRetryController` (`appBotCreationRetry`, keyed by bot user ID, reset on sign-out). A confirmed ID is returned at once because the platform registers it by ID, so no sync wait is needed. An ambiguous create records its baseline. A retry then reuses the bot's new direct room once sync delivers it, outside the baseline, so an older or encrypted DM with the bot is never handed to arbitration. It creates again only after sync advanced without the room or the 15 s cooldown passed. `AppStart.swift` is unchanged: the port now owns the retry safety.
5. **"Korean falls back to English": declined, not a regression.** Korean is not a shipped locale. The vendored export has no `ko` entry in any of its 4,468 keys. `manifest.json` pins `locales` to `en, vi, ja, zh, zh-Hant`, plus a SHA-256 of `Localizable.xcstrings` that `scripts/import-design-exports` enforces. The Xcode `knownRegions` has no `ko`. `LiveDesignLocaleSelection.normalized` maps every unsupported identifier to `en` by design. An existing test, `PhoneApprovalPendingCopyTests`, already asserts that `ko` reads English. Hand-adding `ko` to eight keys would break the vendored manifest hash and would still leave the rest of the app in English. Adding Korean is a catalog-wide design-export change, tracked as a product follow-up, not part of this slice. `AccountSettingsStateTests.testKoreanDeviceNegotiatesToTheEnglishExport` now pins the current behaviour.

Tests added to `RoomCreationRetryTests` (`AtumMobileStateTests`): exact-participant matching and the hero-capped sample; a confirmed ID is never swapped for another matching room; stale tokens do not clear a record and an ambiguous result never replaces a confirmed one; an older ambiguous waiter cannot erase a newer confirmed create; a definite failure leaves a concurrent attempt's record alone; an already-cancelled caller neither starts nor joins a create; the owner's cancellation reaches the operation before dispatch; a cancelled caller never calls `create` through the gate; and app-bot ambiguous create, early retry, reuse with no duplicate create, and a clean create returned without a sync wait. The two existing tests were updated for the participant-aware matcher and the token-carrying `Decision`.

Follow-ups: adding Korean to the design export (product decision); `ChatMenuModel.swift:47`, unchanged from Step 2; and the legacy non-arbitrated `createChat` path, which keeps its session-long `attemptedAppBotChatTargets` latch. That latch never duplicates a room, but it never retries either.

Verification (Step 3): `xcrun simctl list runtimes` lists no runtimes on this Mac, so `xcodebuild test` cannot run, and these tests are compiled but not executed. `python3 scripts/design_lint.py` passed: `design lint: OK (552 baseline findings in 43 files)`, plus the existing `MediaViewer.swift` note. `xcodebuild build-for-testing -project AtumMobile.xcodeproj -scheme AtumMobileStateTests -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/atum-p0-ios-a-fix-dd -skipPackageUpdates -onlyUsePackageVersionsFromResolvedFile ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO` printed `** TEST BUILD SUCCEEDED **`, with no new warnings in the changed code or the new tests. A first attempt without `ARCHS=arm64` failed to link: the pinned `MatrixRustSDK` binary has no x86_64 simulator slice, so the `_uniffi_ruma_events_*` symbols were missing for x86_64. That failure is environmental. The throwaway DerivedData was deleted afterwards. `git diff --check 10a71382..HEAD` passes. Next: run `AtumMobileStateTests` on a Mac that has an iOS Simulator runtime, then the cross-family R2 review.

## Step 4: Cross-family R2 review fixes (`Verdict: HOLD`, three P1s)

R2 (Sol) confirmed that the attempt tokens and the Korean exclusion are correct (0 P0s). It raised three P1s against `bbf6d191`:

1. **A group retry could create a duplicate before full membership synced.** The roster mapper threw away incomplete member reads, and the matcher demanded five sampled IDs. `LiveMatrixRoomRow` now carries `sampledMemberUserIDs`: the partial cache read plus the room's heroes, without this account, and empty once membership is confirmed. `retainConfirmedMembers` clears it. `HomeGroupPolicy.hasExactParticipants` has two rules. A confirmed member list must equal the selection. An unconfirmed room needs the exact `memberCount`, a non-empty sample, and no sampled member outside the selection. The five-ID minimum is gone. Sol's probe (count 6, 3 known invitees) now reuses the room.
2. **Cancelling a private DM or group could still send the create and its invites.** Both private paths keep an unstructured task in a map, so a retry joins the same attempt. `RoomCreationCancellation.value(of:cancelsWithCaller:)` bridges the caller's cancellation into that task through `withTaskCancellationHandler`. Only the caller that started the attempt cancels it; a cancelled joiner never cancels someone else's create. Both paths call `try Task.checkCancellation()` before starting or joining. The private group task now calls it immediately before `createRoom`, as the DM path (`reuseOrCreateDirectRoom`) already did. `requirePrivateCreation` also refuses a cancelled task.
3. **An app-bot retry could hand arbitration the wrong DM.**
   - The baseline is now `LiveMatrixSession.knownRoomIDs()`: the published list plus every room in the SDK store, so a room counts as pre-existing even if the list never paged it in or its membership hadn't loaded. People DMs and groups use the same baseline.
   - The arbitrated `createPlainChat` calls `createDirectRoom(inviting:reuseExisting: false)`. It always creates a new room, in its own single-flight lane (`<bot>\nfresh`), so the shared creator can never return an older DM.
   - Recovery matching uses `HomeAddFriendPolicy.newPlainRoomID`. It takes only a direct room with at most two members, outside the baseline, with `isEncrypted == false`, so encrypted rooms and rooms whose encryption is still unknown are refused. It finds the bot through confirmed members or the sample.
   - The non-arbitrated `createAppBotChat` keeps reuse.

Tests added to `RoomCreationRetryTests`:
- `testRosterSampleKeepsIncompleteMembersAndHeroesWithoutThisAccount`
- `testGroupWithPartialSampleBelowFiveAndExactCountMatches`
- `testAmbiguousGroupRetryReusesPartiallySyncedRoomInsteadOfCreatingAgain` (count 6, 3 of 5 invitees known, no second create)
- `testCancellingThePrivateCallerStopsDispatchForDirectAndGroup`
- `testCancelledJoinerDoesNotCancelTheOwnersPrivateCreate`
- `testAppBotRecoveryRefusesPreexistingAndEncryptedRooms`
- `testAppBotRetryWithLateLoadedOlderDMCreatesFreshInsteadOfReturningIt`

`AppStart.swift` is untouched, and there is no overlap with PR #146.

Verification (Step 4): no simulator runtime is installed, so the tests compiled but did not run. `python3 scripts/design_lint.py` reported `design lint: OK (552 baseline findings in 43 files)`. `xcodebuild build-for-testing -project AtumMobile.xcodeproj -scheme AtumMobileStateTests -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/atum-p0-ios-a-fix-dd ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO` failed first on a test-only error (`sampledMembers` was declared on the listener type), and the app code compiled. After the helper moved onto `LiveMatrixRoomRow`, an incremental rerun (adding `-skipPackageUpdates -onlyUsePackageVersionsFromResolvedFile`) printed `** TEST BUILD SUCCEEDED **`. The changed app code produced no new warnings. The only test warnings are the existing capture-mutation pattern in Step 1's tests. The throwaway DerivedData was deleted with `shutil.rmtree`. Next: run `AtumMobileStateTests` on a Mac with a simulator runtime, then R3 verification.

## Step 5: Cross-family R3 review fixes (`Verdict: HOLD`, two P1s)

R3 (Sol) confirmed that all three R2 reproductions now pass and that nothing overlaps PR #146. It raised two nearby sync edge cases:

1. **A group retry could still create a duplicate before membership loaded.** Any newer roster publication expired the ambiguous record early, and a candidate whose sample was still empty did not match.
   - The gate no longer reads `roomPublication`; the parameter is gone from the gate, the controller and all callers. An ambiguous record now expires only after `ambiguousCooldown` (15 s), so an unrelated roster update cannot expire it.
   - Even after the cooldown, the record holds while `unresolvedCandidate` reports a possible match. For groups that is `HomeGroupPolicy.hasUnresolvedCandidate`: a new room outside the baseline, with the same name and the exact member count, whose members are not known yet (unconfirmed, no members, empty sample).
   - When the candidate's members arrive, it either matches (and opens) or shows an outsider. An outsider rules it out, and the cooldown then decides.
   - People DMs and app bots pass no unresolved-candidate check (it defaults to false).
2. **App-bot recovery could hand arbitration an older DM.** A pre-existing DM that was missing from the SDK store when the attempt began could sync in during the wait and pass the baseline filter.
   - `LiveMatrixRoomRow` now carries the cached `m.room.create` sender and server timestamp (`createSenderUserID`, `createdAtMilliseconds`).
   - `HomeAddFriendPolicy.newPlainRoomID` requires both: the room was created by this account, and no earlier than the attempt start minus `creationClockSkewMilliseconds` (120 s). Missing create state is refused.
   - `createPlainChat` records the attempt start (`appBotCreateStartedAt`, reset on sign-out) when it dispatches the create, and uses the same proof check in both the existing-room lookup and the sync wait.
   - Trade-off: if the phone's clock runs more than 2 minutes fast, the phone may not recognise its own landed room. The gate then allows a fresh create after the cooldown, and arbitration settles the duplicate. A wrong older room can never be returned.
   - `AppStart.swift` is untouched.

Tests changed in `RoomCreationRetryTests`:
- The publication-expiry test became `testAmbiguousFailureIgnoresUnrelatedSyncAndExpiresOnCooldown`.
- New: `testAmbiguousGroupRetryWaitsForAnUnresolvedCandidateInsteadOfDuplicating`. It covers a retry at 11 s and at 100 s with a count-6, empty-sample group (no second create), then opens the group once its members arrive.
- New: `testUnresolvedCandidateRequiresNameCountAndUnknownMembers`.
- New: `testAppBotRecoveryRefusesALateSyncedPreexistingDM` (an older `!old-bot`, a bot-created room, missing create state, and the skew boundary).
- Rewritten: `testAppBotRetryWithLateSyncedOlderDMsCreatesFreshInsteadOfReturningThem`.
- The bot-recovery tests now set create sender and timestamp.

Verification (Step 5): no simulator runtime is installed, so the tests compiled but did not run. `python3 scripts/design_lint.py` reported `design lint: OK (552 baseline findings in 43 files)`. `xcodebuild build-for-testing -project AtumMobile.xcodeproj -scheme AtumMobileStateTests -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/atum-p0-ios-a-fix-dd ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO` printed `** TEST BUILD SUCCEEDED **`, with no new warnings in the changed code. The throwaway DerivedData was deleted with `shutil.rmtree`. Next: run `AtumMobileStateTests` on a Mac with a simulator runtime. R3 was the final review round under the 3-round ceiling, so remaining non-P0/P1 feedback goes to the coordinator to adjudicate.

## Step 6: Cross-family R4 review fixes (`Verdict: HOLD`, one P1 plus a sign-out gap)

R4 (Sol) passed the group retry, private cancellation, attempt-token and locale checks. This round is past the 3-round ceiling, but the item was a genuine P1 (P0/P1 always block), so it was fixed:

1. **App-bot recovery could still return an older DM.** The 2-minute backward clock-skew allowance admitted `!old-bot` made 30 s before the attempt. `creationClockSkewMilliseconds` is removed, and `HomeAddFriendPolicy.newPlainRoomID` now requires `createdAtMilliseconds >= attemptStart` with no backward allowance. A phone clock running ahead of the homeserver can miss its own room. The gate then creates again after the cooldown and arbitration settles the extra room, which is safe. An earlier room can no longer reach arbitration or its leave.
2. **Sign-out left creation state in memory.** The seven fields now live in one `RoomCreationSessionState`: `attemptedInvites`, the `direct`, `group` and `appBot` retry gates, `createdAppBotChats`, `attemptedAppBotChatTargets` and `appBotCreateStartedAt`. `LiveAppModel` calls `roomCreation.clear()` in `beginProduct` and on both local sign-out paths: the successful `.signedOut` path and the `.rollbackIncomplete` path.

Tests:
- `testAppBotRecoveryRefusesALateSyncedPreexistingDM` now refuses rooms made 30 s, 1 s and 1 ms before the attempt, and accepts one made exactly at the start.
- New: `testRoomCreationSessionStateClearForgetsEverything`.
- Driving a full sign-out needs the `MatrixSecurityTests` fixtures. The wiring is the two direct `roomCreation.clear()` calls in those paths, verified by review.

Verification (Step 6): no simulator runtime is installed, so the tests compiled but did not run. `python3 scripts/design_lint.py` reported `design lint: OK (552 baseline findings in 43 files)`. `xcodebuild build-for-testing -project AtumMobile.xcodeproj -scheme AtumMobileStateTests -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/atum-p0-ios-a-fix-dd ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO` printed `** TEST BUILD SUCCEEDED **`, with no new warnings in the changed code. The throwaway DerivedData was deleted with `shutil.rmtree`. Next: run `AtumMobileStateTests` on a Mac with a simulator runtime.

## Step 7: Cross-family R5 review fixes (`Verdict: HOLD`, two P1s)

Both were genuine P1s (P0/P1 always block, past the round ceiling):

1. **A phone clock behind the homeserver could still pass an older bot DM off as new.** In Sol's case `!old-bot` was made 30 s before the attempt in server time, with the phone 31 s behind, so its create timestamp read 1 s after the local start. A timestamp can't prove ordering across clock skew, so recovery now also needs a clock-independent proof.
   - Each arbitrated attempt records `AppBotAttempt.baselineComplete`: whether the roster was `.synced` when the baseline was taken. `.synced` means initial sync completed, the SDK store holds exactly the server's joined/invited room count, and the published IDs match, so no pre-existing room can be missing from the baseline.
   - `HomeAddFriendPolicy.appBotAttemptRoomID` recovers nothing without that proof. When it does recover, the room must be new to the baseline and also pass the creator and timestamp checks.
   - Without proof, an ambiguous create recovers nothing. After the cooldown the gate creates a fresh room, and arbitration settles the extra room. An older conversation is never offered, and so never left.
   - Residual: a room that this account's other device created in the seconds between the last room-list response and this attempt. The platform's own arbitration owns that room, and it is not this phone's to leave.
2. **A stale bot create could refill the cache after sign-out.**
   - `RoomCreationSessionState` now has a `generation` that every `clear()` bumps.
   - `createPlainChat` and `createChat` capture it before they await, and cache their room only through `recordAppBotChat(_:for:generation:)`, which refuses a stale generation. `leave` and the attempt record check it too.
   - `roomCreation.clear()` now also runs in the contextless `signOutFromStatus` path, `endStrandedSession` and `prepareRecoveryBootstrapRetry`, alongside `beginProduct`, the `.signedOut` path and the `.rollbackIncomplete` path.
   - The retry gates were already protected: every gate write is behind `liveMatrix === session`, and their tokens keep increasing across `reset()`.

Tests:
- `testPhoneClockBehindServerCannotRecoverALateSyncedOlderBotDM`
- `testIncompleteRosterAttemptNeverReturnsTheLateSyncedOlderBotDM`
- `testStaleAppBotCallCannotRefillAfterSignOutOrNewSession`
- The clear test now also checks the generation bump.

Running the XCTests on this Mac's "Designed for iPad" destination was tried and refused. Ad-hoc signing is not allowed for the iOS 27.2 SDK, and there is no Apple Development identity or provisioning profile on this Mac. `-allowProvisioningUpdates` was not used, because it would change the owner's developer account.

Instead, a standalone Swift probe ran on the macOS host. `make_probe.py` extracts the live `RoomCreationOutcome`, `RoomCreationRetryGate`, `RoomCreationRetryController` and `RoomCreationSessionState`, plus `HomeAddFriendPolicy.existingRoomID`, `appBotAttemptRoomID` and `newPlainRoomID`, from the sources, with a minimal row stub. It was compiled with `swiftc -swift-version 6 -parse-as-library`. Both exact R5 scenarios passed, including a control showing that the R4 timestamp-only rule admits `!old-bot`: `ALL PASS`, exit 0. The `createChat` flow in the probe mirrors `AppStartChatPort.createChat`, because the nested port can't be extracted on its own.

Verification (Step 7): `xcodebuild build-for-testing -project AtumMobile.xcodeproj -scheme AtumMobileStateTests -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/atum-p0-ios-a-fix-dd -skipPackageUpdates -onlyUsePackageVersionsFromResolvedFile ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO` printed `** TEST BUILD SUCCEEDED **`, with no new warnings. `python3 scripts/design_lint.py` reported `design lint: OK (552 baseline findings in 43 files)`. The throwaway DerivedData was deleted with `shutil.rmtree`. Next: run `AtumMobileStateTests` (the test target is `AtumMobileTests`) on a simulator runtime, or on a Mac with an Apple Development signing identity.

## Step 8: Cross-family R6 review fixes (coordinator ruling, two P1s)

R6 (Sol) found two P1s on `448d18f1`. The coordinator ruled how to close both permanently; `AppStart.swift` stays untouched.

1. **Arbitrated bot DM recovery is removed.** A synced roster plus another device's DM plus a lagging clock still beat the completeness and timestamp heuristic. `AppStartChatPort.createPlainChat` now keeps the retry gate, so a confirmed `.created` ID is cached and an ambiguous create is held for the 15 s cooldown. It never recovers an unconfirmed room from sync (`existingRoom: { _ in nil }`, `waitForRoom: { preferred, _ in preferred }`).
   - Removed as dead code: `AppBotAttempt`, `appBotAttempts`, `HomeAddFriendPolicy.appBotAttemptRoomID` and `newPlainRoomID`, the row's `createSenderUserID` and `createdAtMilliseconds`, `waitForDirectRoom(matching:)`, and the heuristic-only tests.
   - Defence in depth: `RoomCreationSessionState.confirmedCreatedAppBotRooms` (cleared by `clear()`) holds only IDs that `createPlainChat` received as confirmed creates, recorded through `recordAppBotChat(..., confirmedCreated: true)`. `AppStartChatPort.leave` refuses to call `session.leave` unless the port is current and `mayLeaveAppBotRoom(roomID)` is true. After the leave, if still current, `forgetAppBotRoom` drops the room from both records.
2. **`AppStartChatPort` is pinned to its construction generation.**
   - The port carries `let generation`, set at both call sites. `isCurrent` means `model.liveMatrix === session` and the generation still matches.
   - All seven port methods check it on entry, and again after every `await` before touching `model.roomCreation` or `model.hiddenRooms`. The bot gate's `isSessionCurrent` is `port.isCurrent`.
   - `openDirectPerson` and `createGroup` capture the generation before `run` and check both the session identity and the generation.
   - `endStrandedSession` and `prepareRecoveryBootstrapRetry` now detach `liveMatrix` and call `roomCreation.clear()` before awaiting `stop()`. `localSignOut` calls `roomCreation.clear()` right before `stop()`, keeping the later clears too.

Tests:
- Converted: `testAppBotAmbiguousCreateIsNotResentBeforeTheCooldown`.
- New: `testArbitrationMayLeaveOnlyAConfirmedCreatedBotRoom`.
- New: `testAmbiguousBotCreateNeverHandsArbitrationAnUnconfirmedRoom` (Sol's R6 repro 1).
- New: `testAmbiguousResultDuringStopDoesNotRepopulateTheGate` (R6 repro 3).
- Updated: the stale-refill and clear tests, for `confirmedCreated` and `confirmedCreatedAppBotRooms`.

Probe: the standalone Swift probe (`make_probe.py` extracts the live `RoomCreationOutcome`, gate, controller and `RoomCreationSessionState`; `Port` mirrors `AppStartChatPort`) ran all three R6 repros: `ALL PASS`, exit 0.
- Repro 1 (synced roster, other device's DM, 31 s lag): 0 submissions, 0 leaves, 1 create inside the cooldown.
- Repro 2 (a stale port enters `createChat` after sign-out and `beginProduct`): returns nil, with 0 `attemptedAppBotChatTargets` inserts.
- Repro 3 (an ambiguous result during `await stop()`): 0 gate repopulation.

Verification (Step 8): `xcodebuild build-for-testing -project AtumMobile.xcodeproj -scheme AtumMobileStateTests -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/atum-p0-ios-a-fix-dd ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO` printed `** TEST BUILD SUCCEEDED **`, with no new warnings. `python3 scripts/design_lint.py` reported `design lint: OK (552 baseline findings in 43 files)`. The DerivedData was deleted with `shutil.rmtree`. `AppStart.swift` is unchanged versus `10a71382`. Next: run `AtumMobileTests` (scheme `AtumMobileStateTests`) on a simulator runtime, or on a Mac with an Apple Development identity.

## Step 9: Cross-family R7 review fixes (coordinator Round-8 ruling, two P1s)

1. **Every app-bot write and multi-step port call is fenced at dispatch and after each await.**
   - `AppStartChatPort.isCurrent` now also requires `!Task.isCancelled`.
   - `LiveMatrixSession.writeAppBotChatRecords`, `createAppBotChat` and `join(roomID:isCurrent:)` take an `isCurrent` fence (it defaults to true, so other callers are unchanged). `createAppBotChat` checks it before the create, before the records and before returning. `join` checks it on entry, before `joinRoomById` and after it.
   - `AppBotChatRecords` stores the fence and throws `CancellationError` both immediately before and immediately after each SDK call (marker and pointer). `AppBotChatRecipe.finalize` therefore stops at once, with no retry and no pointer write, even after its backoff sleep swallowed a cancellation.
   - The port passes `{ port.isCurrent }` into `join`, `writeAppBotChatRecords` and `createAppBotChat`. It checks it inside the `join` and `appears` closures, at dispatch in `createPlainChat`'s `create`, and before and after the `createChat` `waitForDirectRoom` fallback.
2. **An unconfirmed partial group roster never matches, and unresolved candidates are resolved actively.**
   - `HomeGroupPolicy.hasExactParticipants` now requires `membersConfirmed` and `Set(memberUserIDs) == participants`. A `{Alice}` sample can't tell `{Alice, Bob}` from `{Alice, Eve}`.
   - New `unresolvedCandidateIDs` covers unconfirmed rooms with the same name and exact count and no known outsider; `hasUnresolvedCandidate` is built on it.
   - `waitForGroup` is fenced by the creation generation, and requests full membership once per unresolved candidate (`session.members(roomID:enrichRoster:)`), so lazily loaded rooms resolve to a confirmed list.

Tests:
- Rewritten for the strict rule: the unconfirmed-sample, partial-sample and partially-synced retry tests, plus the final step of the R3 candidate test.
- The test row helper now defaults `membersConfirmed` to `!memberUserIDs.isEmpty`, matching production, where `memberUserIDs` comes only from a confirmed list.
- New: `testPartialAliceSampleNeverMatchesALateSyncedAliceEveGroup`.
- New: `testBotChatRecordsStopWhenTheGenerationClearsDuringTheMarkerWrite` and `testBotChatRecordsStopWhenTheTaskIsCancelledDuringBackoff`. Both run the real `AppBotChatRecipe.finalize` with a writer that has the same fence.

Verification:
- `xcrun swiftc -frontend -parse` passed on all four changed Swift files.
- `python3 scripts/design_lint.py` reported `design lint: OK (552 baseline findings in 43 files)`, and `git diff --check` passed.
- The standalone probe compiled and passed (`ALL PASS`, exit 0) with `swiftc -swift-version 6`. It extracts the live `LiveRosterRows` group policy and `RoomCreationSessionState`, and the unchanged `AppStart.swift` recipe.
  - R7-1: `pointerCalls == 0` both under generation invalidation and under task cancellation during backoff, with no marker retry.
  - R7-2: `{Alice}` stays pending and never matches; its membership is requested; confirmed `{Alice, Eve}` is neither matched nor pending, and a fresh group is created after the cooldown; confirmed `{Alice, Bob}` matches.
- `xcodebuild build-for-testing` was **not** run. `/System/Volumes/Data` had 2.0 GiB free at the start of this round and 884 MiB at commit time, below the ruling's 6 GiB floor. The `LiveAppModel.swift` and `LiveMatrixSession.swift` edits are therefore syntax-checked and reviewed, not type-checked. A build is the next step once disk allows. `AppStart.swift` is untouched.

## Step 10: Cross-family R8 review fixes (coordinator Round-9 ruling, four P1s)

1. **An SDK error after the caller went stale becomes `CancellationError`.** `AppBotChatRecords.writeMarker` checks the caller fence before throwing for a missing room, and wraps `sendStateEventRaw` in `do`/`catch { try requireCaller(); throw error }`. `writePointer` wraps `setAccountData` the same way. A transport error that arrives after cancellation or a generation clear therefore ends `AppBotChatRecipe.finalize` with no backoff sleep, no retry, no pointer write and nothing logged.
2. **The direct-room create path is fenced end to end.**
   - `createDirectRoom`, `runDirectRoomCreation`, `reuseOrCreateDirectRoom` and `rememberDirectRoom` take `isCurrent`; the default is true, so other callers are unchanged.
   - `reuseOrCreateDirectRoom` throws `CancellationError` at entry, after the reuse lookup and right before dispatch, and writes `m.direct` only while still current. `rememberDirectRoom` checks at entry, after the account-data read and before the write.
   - `join` reports an accepted invite only while current.
   - The fence is passed from `createAppBotChat`, from the port's `createPlainChat` (`port.isCurrent`), and from the people-DM gate (session identity plus creation generation).
3. **Start-task and attempt ownership.**
   - A new `appOnboardingTaskID` identifies the Bot API direct-start task. It is cleared in `cancelAppOnboarding`, `completeAppOnboarding` and `failAppOnboarding`, and wherever `appOnboardingTask` is replaced.
   - `AppStartChatPort` gains an optional `isAttemptCurrent`, which is part of `isCurrent`. `beginBotAPIDirectChat` mints a task ID and passes `appOnboardingTaskID == taskID`. Its success and generic-failure paths act only while the task is not cancelled, still owns `appOnboardingTaskID`, and the session and account generation are unchanged.
   - `runGuestStart` passes `isCurrentAppAttempt(attemptID, client:)`.
4. **A retained, stale roster never matches.**
   - `hasExactParticipants` also requires `membersCurrent`.
   - `unresolvedCandidateIDs` includes a confirmed-but-not-current room (a roster kept by `retainConfirmedMembers`) as well as unconfirmed subset samples, so `waitForGroup` enriches it rather than matching or ignoring it.

Tests:
- `makeRoomRow` gains `membersCurrent`, defaulting to the confirmed state.
- The fenced test writer now follows the production `do`/`catch` ordering.
- New: `testSDKErrorAfterInvalidationDuringMarkerStopsTheRecipe` (1 marker attempt, 0 pointer attempts, 0 sleeps, nothing logged).
- New: `testSDKErrorAfterInvalidationDuringPointerStopsTheRecipe`.
- New: `testRetainedStaleRosterNeverMatchesAndStaysACandidate`, which uses the real `retainConfirmedMembers`.

Verification:
- `xcrun --no-cache swiftc -frontend -parse` passed on all four changed Swift files.
- `python3 scripts/design_lint.py` reported `design lint: OK (552 baseline findings in 43 files)`, and `git diff --check` passed.
- The standalone Swift 6 probe compiled and passed (`ALL PASS`, exit 0). It extracts the live `RoomCreationSessionState`, group policy and `retainConfirmedMembers`, and the unchanged `AppBotChatRecipe`.
  - R8-1 marker: `markerAttempts 1, pointerAttempts 0, sleepCalls 0, pointerCalls 0, logged []`.
  - R8-1 pointer: `pointerAttempts 1, sleepCalls 0, pointerCalls 1, logged []`.
  - R8-4: retained `[Alice, Bob]` (confirmed, not current) does not match and stays a candidate; refreshed `[Alice, Eve]` is neither matched nor pending; refreshed `[Alice, Bob]` matches.
- The probe files were deleted afterwards.
- `xcodebuild` was **not** run: `/System/Volumes/Data` had 3.0 GiB free, below the 6 GiB floor. The `LiveAppModel.swift` and `LiveMatrixSession.swift` changes are syntax-checked and reviewed, not type-checked. `AppStart.swift` is untouched.

## Step 11: Cross-family R9 review fixes (coordinator Round-10 ruling, two P1s)

1. **A stop before dispatch never latches the bot or fails a live waiter.**
   - New `RoomCreationFlightResolution` (`.settled(outcome)` or `.stoppedBeforeDispatch`). `RoomCreationSingleFlight.run(key:isCurrent:resolving:)` loops. A cancelled or stale caller returns `.definiteFailure`. A waiter whose leader stopped before dispatch becomes the next leader and runs its own operation. The leader clears the entry before resuming its waiters.
   - The outcome-returning `run(key:operation:)` stays for `createGroup` and the existing tests.
   - `runDirectRoomCreation` maps a `CancellationError` raised before dispatch to `.stoppedBeforeDispatch`.
   - `createAppBotChat` now returns `RoomCreationOutcome`.
   - `AppStartChatPort.createChat` validates the bot ID first and no longer pre-inserts into `attemptedAppBotChatTargets`. It applies the outcome through the new `RoomCreationSessionState.noteLegacyAppBotCreate`: a created room is remembered, an ambiguous outcome latches the bot, and a definite failure (including a stop before dispatch) latches nothing. Only an existing latch makes it observe sync rather than create.
2. **A fresh sample survives retention, and an outsider rules a stale row out.** `retainConfirmedMembers` no longer clears `sampledMemberUserIDs`. `unresolvedCandidateIDs` keeps a confirmed-but-not-current room only while its fresh sample is a subset of the selection. A retained `[Alice, Bob]` row with a fresh `[Eve]` sample therefore frees the gate for a retry after the cooldown.

Tests:
- `testLiveWaiterTakesOverWhenTheLeaderStopsBeforeDispatch`
- `testStaleWaiterDoesNotTakeOverAfterAStopBeforeDispatch`
- `testLegacyBotCreateLatchesOnlyAnAmbiguousOutcome`
- `testRetainedRosterKeepsItsFreshSampleAndAnOutsiderRulesItOut`

Verification:
- `xcrun --no-cache swiftc -frontend -parse` passed on the four changed Swift files.
- `python3 scripts/design_lint.py` reported `design lint: OK (552 baseline findings in 43 files)`, and `git diff --check` passed.
- The standalone Swift 6 probe compiled and passed (`ALL PASS`, exit 0); its files were deleted afterwards. It extracts the live single-flight, resolution, gate, controller, session state, group policy and `retainConfirmedMembers`.
  - R9-1: the cancelled leader dispatches nothing, the live replacement leads and gets `created("!dm")` with one dispatch, `attemptedAppBotChatTargets` stays empty, and a post-dispatch ambiguity latches.
  - R9-2: the `[@eve]` sample survives, gives `candidates: []`, and the retry proceeds past the cooldown; empty and subset samples stay candidates.
- `xcodebuild` was **not** run: 2.9 GiB was free, below the 6 GiB floor. The app-file edits are syntax-checked and reviewed. `AppStart.swift` is untouched.

## Step 12: Cross-family R10 review fix (coordinator Round-11 ruling, one P1 plus a test handshake)

**A retry while bot chat records were being written could create a second room.** The legacy `createChat` remembered its room only after `createAppBotChat` returned, which was after the marker and pointer writes and their retries. A retry in that window saw no cached room, nothing in sync and nothing in `m.direct`, so it created again.
- `LiveMatrixSession.createAppBotChat` gains `onCreated` and `onRecordsWritten` callbacks. `onCreated` runs on the main actor right after the create returns the room ID, before the records are written. `onRecordsWritten` runs only when both records were written.
- `writeAppBotChatRecords` now returns `true` only when both records were written and the caller and session are still current. It is `@discardableResult`.
- `RoomCreationSessionState` gains `recordedAppBotChatRecords` and `noteAppBotRecordsWritten(_:generation:)`. The set is generation-fenced, cleared by `clear()` and included in `isEmpty`.
- `AppStartChatPort.createChat` validates the bot ID first. It records the room through `onCreated` using `noteLegacyAppBotCreate(.created(roomID))`, and notes written records through `onRecordsWritten`. On a cache hit whose records aren't written yet, it writes them and does not create.
- The arbitrated `writeChatRecords` also notes records it wrote successfully.
- Names in the ruling were mapped onto the code: there is no `noteCreatedAppBotChat` (the existing `noteLegacyAppBotCreate(.created(...))` is used), and the "current session" check is the existing `isCurrent` fence plus `runtime.requireCurrent()`.

**Test handshake:** `RoomCreationSingleFlight` takes an optional `onWaiterEnqueued`, called as a waiter joins. The two coalesced-waiter tests now wait on a `WaiterHandshake` continuation instead of ten `Task.yield()` calls.

**New test:** `testRetryDuringParkedRecordWritesNeverCreatesASecondRoom`. The first create is parked in its record writes while the room is in neither the room list nor `m.direct`. The superseding retry returns the same room, dispatches no second `createRoom`, and finishes the records (2 record writes, 1 create).

Verification:
- `xcrun --no-cache swiftc -frontend -parse` passed on the four changed Swift files.
- `python3 scripts/design_lint.py` reported `design lint: OK (552 baseline findings in 43 files)`, and `git diff --check` passed.
- A throwaway Swift 6 probe compiled and passed (`ALL PASS`; deleted afterwards). It used the live `RoomCreationSessionState` and `RoomCreationSingleFlight`, and checked: 1 `createRoom`, both calls get the room, the records completed, and the waiter handshake works.
- `xcodebuild` was not run: 3.9 GiB was free, below the 6 GiB floor. `AppStart.swift` is untouched.

## Step 13: Cross-family R11 review fixes (coordinator Round-12 ruling, two P1s)

1. **Records are keyed by room, and a late create never overwrites a recorded room.**
   - `recordedAppBotChatRecords` now holds room IDs; `noteAppBotRecordsWritten(_ roomID:generation:)` takes a room ID.
   - `noteLegacyAppBotCreate(.created(roomID))` sets `createdAppBotChats[bot]` only when the bot has no room yet.
   - `forgetAppBotRoom` also drops the room's records.
2. **R11-1: `existingChat` repairs records for a room that synced before them.**
   - After the resolver returns a room, `existingChat` writes its records when the room is either this session's created room or a room an ambiguous create may have made (the bot is latched and the pointer doesn't name the room), and the room isn't recorded yet. It notes the room on success and rechecks `isCurrent`.
   - `writeChatRecords` notes the room ID.
   - In `createChat`, the cache-hit path checks and notes `made`. The latched and ambiguous `waitForDirectRoom` paths run the same repair on the observed room through a small `repairObserved` closure.
3. **R11-2: a retired Matrix runtime never overwrites the replacement's room.**
   - `reuseOrCreateDirectRoom` now always calls `runtime.requireCurrent()` after the `m.direct` write, not only for encrypted rooms.
   - `createAppBotChat` skips `onCreated` when its runtime is no longer current. A superseded caller on the same runtime still reports the room. `onRecordsWritten` now passes the room ID.
   - The port's `onCreated` and `onRecordsWritten` act only while `model.liveMatrix === session`.

Tests:
- The R10 fake and mirror were reworked for room-keyed records, runtime liveness and `onRecordsWritten(roomID)`.
- New: `testExistingChatRepairsTheRecordsOfARoomThatSyncedBeforeThem` (R11-1).
- New: `testRetiredRuntimeNeverOverwritesTheReplacementRuntimesRoom` (R11-2, which also covers the no-overwrite and forget rules).

Verification:
- `xcrun --no-cache swiftc -frontend -parse -swift-version 6` passed on the four changed Swift files.
- `python3 scripts/design_lint.py` reported `design lint: OK (552 baseline findings in 43 files)`, and `git diff --check` passed.
- A throwaway Swift 6 probe compiled and passed (`ALL PASS`, deleted afterwards). It used the live `RoomCreationSessionState` with stand-ins for the runtime and the port.
- `xcodebuild` was not run: 4.4 GiB was free, below the 6 GiB floor. `AppStart.swift` is untouched.

## Step 14: Cross-family R12 review fixes (coordinator Round-13 ruling, two P1s)

1. **R12-1a: no window where a dispatched or created room escapes repair.**
   - `RoomCreationSessionState.dispatchedAppBotChatTargets` (generation-fenced through `noteAppBotCreateDispatched`, cleared by `clear()`, part of `isEmpty`) records bots whose legacy create reached `createRoom`.
   - `createDirectRoom`, `runDirectRoomCreation` and `reuseOrCreateDirectRoom` thread `onDispatchCreateRoom` (run right before `createRoom`) and `onRoomCreated` (run right after it returns and the runtime check passes, before the `m.direct` write suspends).
   - `createAppBotChat` passes its `onCreated` as `onRoomCreated`, and still calls `onCreated` after the create returns. That second call is idempotent, so a reused room is reported too.
   - `createChat` notes the dispatch, but only for the current session.
   - `existingChat` repairs records when the room is this session's created room, or when the bot is latched or dispatched, and the room isn't recorded.
2. **R12-1b and R12-2: repair is driven by the recorded set, and only eligible rooms are repaired.**
   - The `appBotPointers[appID] != roomID` skip is gone from `existingChat` and `repairObserved`. A marker failure with a successful pointer is repaired until the room is recorded.
   - New `LiveAppModel.waitForAppBotRoom` waits on the `verifiedChat` selector (`botChatChoice`, action `.open`). It replaces both of `createChat`'s `waitForDirectRoom` calls, because `HomeAddFriendPolicy` accepts encrypted and retired DMs.
   - `repairObserved` re-verifies that the observed room is the `.open` choice before writing anything.

Tests:
- The fake gains a dispatch callback, the two park points (before `onCreated`, and inside the `m.direct` write after it) and scripted record-write results. The `existingChat` copy matches the new rule.
- New: `testExistingChatRepairsWhileTheFirstCreateIsParkedAroundOnCreated` (R12-1a, both windows).
- New: `testPartialRecordWriteIsRepairedEvenWhenThePointerNamesTheRoom` (R12-1b).
- New: `testAmbiguousRecoveryAcceptsOnlyAnEligibleBotRoom` (R12-2, through the real `LiveRosterRows.botChatChoice`).

Verification:
- `xcrun --no-cache swiftc -frontend -parse -swift-version 6` passed on the four changed Swift files.
- `python3 scripts/design_lint.py` reported `design lint: OK (552 baseline findings in 43 files)`, and `git diff --check` passed.
- A throwaway Swift 6 probe compiled and passed (`ALL PASS`, deleted afterwards). It built `AtumNativeAPI`'s `MobileAppBotRooms.swift` and `MobileAppBotRoomAccountData.swift` unchanged, plus the live `RoomCreationSessionState` and `LiveRosterRows.botChatChoice` chain, and covered R12-1a (both windows), R12-1b and R12-2.
- `xcodebuild` was not run: free space was 6.2 GiB at the start of the round and 5.4 GiB at verification, below the floor. `AppStart.swift` is untouched.

## Step 15: Cross-family R13 review fix (coordinator Round-14 ruling, one P1)

**`existingChat` could repair and return an ineligible room on retry through the pointer fallback.** When the selector rejected an encrypted or retired room, `AppBotChatResolver.resolve` fell back to the account pointer, joined it and returned it. `existingChat` then wrote the bot's records to it because the bot was latched or dispatched.

- The decision now lives in `LiveAppModel.resolveExistingAppBotChat(...)`, an internal `@MainActor` static helper. Every effect is passed in: `isCurrent`, `refreshPointer`, `currentChoice`, `pointerRoomID`, `join`, `appears`, `writeRecords` and `unhide`.
- `AppStartChatPort.existingChat` only wires those effects and calls the helper, so nothing is duplicated and tests drive the production path.
- Without an earlier or in-flight create for the bot, the resolver's answer is returned unchanged: unhidden, no record writes.
- With one (`createdAppBotChats[bot] != nil`, a latched ambiguous create, or a dispatched create), a joined invitation is first awaited in the room list. The resolved room must then be the `.open` choice of the `verifiedChat` selector. Only then are missing records written and the room unhidden and returned. Otherwise the helper returns nil and the caller takes the guarded create path.

Tests: five new cases call the real helper, wired to the real `AppBotChatResolver.resolve`, `LiveRosterRows.botChatChoice` and `RoomCreationSessionState`, with no copied guard logic.
- An encrypted pointer room with a dispatched, attempted, or elsewhere-created prior create: nil, 0 writes, 0 unhides.
- A retired pointer room: nil, 0 writes.
- An eligible pointer room: repaired once and returned; a second call doesn't rewrite.
- An invitation choice: awaited and verified (repaired if eligible; nil if encrypted once joined).
- No prior create: the resolver's answer is kept, with 0 writes.

Verification:
- `xcrun --no-cache swiftc -frontend -parse -swift-version 6` passed on both changed Swift files.
- `python3 scripts/design_lint.py` reported `design lint: OK (552 baseline findings in 43 files)`. `git diff --check` passed, and `git diff --exit-code origin/main -- ios/Sources/AtumNativeAPI/AppStart.swift` exited 0.
- A throwaway Swift 6 probe compiled and passed (`ALL PASS`, deleted afterwards). It built the live `resolveExistingAppBotChat`, the live `AppBotChatResolver`, the `LiveRosterRows.botChatChoice` chain and `RoomCreationSessionState`, together with `AtumNativeAPI`'s bot-room files unchanged, and ran all five cases.
- `xcodebuild` was not run: about 2 GiB was free, below the floor.

## Step 16: Cross-family R14 review fix (coordinator Round-15 ruling, one P1)

**A Bot API retry could repair and reopen an ineligible room through DM reuse and `createChat`'s cached-room branch.** The legacy create reused DMs, and `reusableDirectRoom` checks encryption only for private rooms. So it could cache an encrypted or retired DM, and a retry repaired and opened that room once `existingChat` (correctly) declined it.

- **Root cause:** `LiveMatrixSession.createAppBotChat` now calls `createDirectRoom(inviting:reuseExisting: false, …)`. It always creates a fresh plain direct room, as `createPlainChat` does. The existing-chat step already checked the eligible local and pointer rooms, and generic DM reuse doesn't reject encrypted or retired bot rooms.
- **Second line of defence:**
  - New `LiveAppModel.isSyncedAppBotRoomDisqualified(_:appID:botUserID:)`. It disqualifies encrypted rooms, claimed conversation types, rooms retired for this bot (and app, when known), rooms with more than two members, and rooms with members other than the bot. Rooms whose encryption state or direct flag hasn't arrived yet are not disqualified.
  - New `LiveAppModel.repairCachedAppBotChat(...)`, which `createChat`'s cached-room branch now calls. It returns nil for a synced, disqualified room (no writes, no open). Otherwise it writes the missing records once and returns the room.
  - `verifiedChat` offers a cached room only when its synced row isn't disqualified. `createPlainChat` returns nil instead of a cached room whose synced row is disqualified.

Tests:
- Two end-to-end tests drive the real `AppBotDirectStart.run` through a port wired to the real `resolveExistingAppBotChat` and `repairCachedAppBotChat`, with the real resolver, selector and session state.
  - A cached encrypted room and a cached retired room (each named by the pointer and synced) make the start throw `AppStartFailure.noChat`, with 0 record writes, 0 opens and 0 unhides.
  - A cached fresh plain room, either unsynced or synced with metadata still pending, gets its records written once, is opened and is returned.
- `testSyncedAppBotRoomDisqualification` covers every rule.
- `makeRoomRow` gains a `roomType` parameter.

Verification:
- `xcrun --no-cache swiftc -frontend -parse -swift-version 6` passed on `LiveMatrixSession.swift`, `LiveAppModel.swift` and `RoomCreationRetryTests.swift`.
- `python3 scripts/design_lint.py` reported `design lint: OK (552 baseline findings in 43 files)`. `git diff --check` passed, and `git diff --exit-code origin/main -- ios/Sources/AtumNativeAPI/AppStart.swift` exited 0.
- A throwaway Swift 6 probe compiled and passed (`ALL PASS`, deleted afterwards). It built the live `AppBotDirectStart`, `AppBotChatPort` and `AppBotChatResolver` from `AppStart.swift`, the three live `LiveAppModel` helpers, `RoomCreationSessionState` and the selector chain, together with `AtumNativeAPI`'s bot-room files unchanged, and ran the end-to-end and disqualification cases.
- `xcodebuild` was not run, as the ruling asked; XCTest runs in hosted CI.
