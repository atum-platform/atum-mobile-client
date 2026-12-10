# Apple integrations S4m-Bridge: to-device bridge, EventKit/Contacts service, UI seams, ledger store

`REQ-APPLE-INTEGRATIONS-01` Wave 3 (iPhone Calendar, Reminders, Contacts), lane `S4m-Bridge`.
Branch `feat/apple-integrations-s4m-bridge`, from S4m-Core R2 `907b9e73` (Sol R2 `APPROVE`). The commit
is local only. There was no push, no PR and no `xcodebuild` (MacBook Air). `project.yml` and
`project.pbxproj` are unchanged; see "Assembly" below.

**Binding inputs:**
- `audit-f4-ios-todevice-apple-20261210.md` §1, §2.2, §2.3, §3.1 and the §6 F4-0 addendum;
- `plan-apple-integrations-20261208.md` §7 (P0-1…P0-3, P1-3…P1-5, OD-1…OD-4);
- the S4m-Core R2 hand-off (`2026-12-10-apple-integrations-s4m-core.md`).

## Runtime effect on `main`: none (default OFF)

`AppleSourcesFeatureFlag.isEnabled` compiles to `false` in Release. When it is false:

- `AppleSourcesEngine.bind` returns false and touches no file;
- `LiveMatrixSession` never builds a bridge, so there is no SDK subscription and no to-device send;
- `LiveAppleSourcesService` creates no `EKEventStore` or `CNContactStore`, because both are created on first use.

A founder's Debug build turns the flag on with the launch argument `-AtumAppleSourcesBridge YES`. That is
the F4 live-proof path. The flag must stay off until S4u and F4 pass.

## What landed

| File | Owns |
|---|---|
| `ios/App/Apple/AppleDeviceBridge.swift` | The feature flag and the `AppleToDeviceTransport` seam, with its live `MatrixSDKAppleToDeviceTransport` wrapping `sendEncryptedToDeviceMessage`, `subscribeToCustomToDeviceMessages` and `subscribeToSendQueueUpdates` (`sentEvent` only). `AppleSourcesEngine` is the account-scoped state: gate (own-send log and replay guard), ledger store, sources state, prompt queue, and inputs read fresh. `AppleDeviceBridge` is the per-session-epoch flow. `AppleDeviceResults` is the result encoding. |
| `ios/App/Apple/AppleSourcesService.swift` | `AppleSourcesProviding` and the `actor LiveAppleSourcesService`, over native EventKit and Contacts only (details below). |
| `ios/App/Apple/AppleSourcesState.swift` | `@MainActor @Observable AppleSourcesState`, the frozen S4u Settings seam. Rows (`off`/`on`/`needsPermission`/`limited`/`restricted`), `setSwitch`, `recordNotNow`, `refreshAuthorization`, `originHintSources(aiConsentGranted:)`, per-account and per-device file persistence, and `purge()`. |
| `ios/App/Apple/ApplePromptQueue.swift` | `@MainActor @Observable ApplePromptQueue`, the only S4u chat seam. FIFO, one prompt at a time, a 90 s deadline from enqueue. Prompts are `.consent`, `.confirm(preview)` and `.pickContact`. Methods: `enqueue` (async), `resolve`, `cancel`, `cancelForOwnerEvent`, `cancelAllForBackground`, `cancelAllForSignOut`. Value types only, no copy. |
| `ios/App/Apple/AppleWriteLedgerStore.swift` | The durable `AppleWriteLedger`, plus the `AppleProtectedFile` helper (details below). |

`LiveAppleSourcesService` in detail:
- `authorizationStatus` never prompts; `requestAccess` asks for full access (Calendar, Reminders) or Contacts access.
- Authorization is checked before every read and write.
- Calendar: `predicateForEvents` with a row cap. No notes are returned.
- Reminders: `predicateForIncompleteReminders`, wrapped once in `withCheckedContinuation`.
- Writes go to the OS default calendar or list. A destination is verified personal only when it is `.local`, not subscribed and `allowsContentModifications` (G4).
- Saves use `commit: true`, with no attendees and no delete. A save that throws reports `saveFailed`, which the bridge answers with `outcome_unknown`. A refusal made before saving reports `notSaved(status)`.
- Contacts uses fixed keys only (given name, family name, organization, phones, emails), never the notes key. Labels come from `CNLabeledValue.localizedString`, and `.limited` access is honoured.

`AppleWriteLedgerStore` in detail:
- The file is JSON in the app container under `Application Support/AppleSources/<sha256(account)>/`. It is never in the App Group, so the NSE never sees it.
- One file per installation generation.
- Written atomically with `.completeFileProtectionUntilFirstUserAuthentication` and excluded from backup.
- Loading runs `markInFlightAsOutcomeUnknown()` and persists the result at once.
- `begin` persists `pending` before it returns `.proceed`.
- `purge` removes the account folder. After a purge, a write still in flight cannot recreate the file.

**Hooks**, about 60 lines in total:

| File | Change |
|---|---|
| `ios/App/LiveMatrixSession.swift` (+29) | `appleSources` (the engine) and `appleBridge` properties. `startAppleBridge(sessionEpoch:)` runs after `lifecycle.start()` and the epoch guard in `establishSession`. It is gated by the flag, its `sessionIsCurrent` is epoch-bound, and its room proof is `requireVoiceNoteAssistantRoom` with encrypted rooms only. The bridge is stopped in `fenceCallbacksForTeardown` and `discardLiveResources`, which covers `stop`, restart and runtime replacement. |
| `ios/App/LiveAppModel.swift` (+25) | `let appleSources = AppleSourcesEngine()`. `liveMatrix` `didSet` binds the engine to the session's account, device and installation generation. The engine reads three inputs fresh: the own-assistant set (`agentsRead`), `agentForRoom`, and AI consent (`AIProviderConsentPolicy.allowsAssistantContent`). Sign-out cancels prompts before `liveMatrix.stop()`, and `purge(accountID:)` runs on the success and rollback paths, which also covers `signOutAfterAccountDeletion`. A Stop on a turn target calls `appleSources.cancelPending(ownerEventID:)`. |
| `ios/App/Chat/VoiceNotes/VoiceNoteMatrix.swift` (+8) | `VoiceNoteMatrixSend.onRawSendCompleted(roomID, eventID)` after `room.sendRaw`. Voice-note and capture raw sends skip the client send queue, so this is how they get an origin hint. |

**Tests** (`ios/AppTests/`, 46 tests):
- `AppleDeviceBridgeTests.swift`, 29 tests. It uses in-memory transport and service doubles and covers every path named in the brief.
- `ApplePromptQueueAndLedgerStoreTests.swift`, 17 tests.

## Decisions made in-lane

- **The engine is account-scoped and the bridge is session-scoped.** A token renewal builds a new `LiveMatrixSession`, so the own-send log, replay guard and ledger live in `AppleSourcesEngine`. A turn sent before a renewal can still be served. `bind` does nothing more for the same account and generation, so a renewal never reloads the ledger in the middle of a write.
- **Prompts in flight are cancelled on session replacement.** The old client cannot answer, so the phone records `done(cancelled)` and the platform waiter times out. **F4 should measure how often renewals overlap a 90 s prompt.**
- **Re-check before releasing data or saving.** Before any data leaves the phone and before any save, the bridge reads these again:
  - the session;
  - the scene, where anything except `.background` passes, so an OS permission dialog that leaves the scene `.inactive` survives (F4-11c);
  - AI consent;
  - the source switch and the OS grant;
  - Stop or cancel.

  Admission still requires `.active`, as gate check 8 does.
- **Write outcomes.** Each case below has a known outcome, is recorded as `done(status)` with nothing saved, and is answered with that status:
  - confirm dismissed or cancelled: `cancelled`;
  - confirm timed out: `confirm_required`;
  - a refusal from the re-check, or `notSaved` from the service: that status;
  - ledger file unwritable at `begin`: nothing runs, the answer is `unavailable`, and the record stays `outcome_unknown` in memory.
- **Contacts ambiguity.** The args carry no requested kind, so ambiguous means more than one contact, or one contact with more than one phone or more than one email. A single contact with at most one of each is answered directly. Otherwise the picker sends only the one chosen value. A dismissed or timed-out picker answers `cancelled`.
- **Consent outcomes.** On Allow, the bridge turns the switch on, which shows the OS dialog if iOS has not asked yet, and then runs the operation. Not now records the 30-day suppression and answers the original status. Stop answers `cancelled`. `.osPermission` (row on, iOS has not asked) shows the OS dialog directly after `progress {waiting: consent}`. `.openSettings` answers the plain status.
- **Presence and origin addressing.** Presence goes to `"*"` of each assistant this phone sent a turn to in the last 10 minutes. It carries no Apple data, and the phone knows no exact assistant device before a request arrives. Requests, progress and responses always use the exact `(attested sender, sender device)`.
- **`fg` reflects the real scene phase** when `sentEvent` fires. It is not hard-coded `true`, so a send that finishes in the background tells the platform the truth.
- **A corrupt or foreign ledger file fails closed.** It throws `unreadable`, and writes answer `unavailable` until sign-out purges the file. The store never forgets effects silently.
- **Result shapes are proposed, not locked.** `status`, `calendar.events`, `reminders.list`, `contacts.search` and the save echo follow plan §2.2. They must be checked against the shared `device-protocol` fixtures when those are locked.

## Verification (MacBook Air, Swift 6.4.2)

1. **Typecheck of the new code.** A scratch SwiftPM harness compiles `App/Apple/*.swift` and the two test files against the real `AtumChat` sources. It also compiles a stub `MatrixRustSDK` whose signatures are copied from the pinned bindings (`b76612d8`; checksum `2692fb12…` matches `Package.swift`) and a verbatim copy of `LiveScenePhaseRelay`. Results:
   - macOS build, Swift 6 mode with `-strict-concurrency=complete`: 0 errors and 0 warnings in these files.
   - iOS Simulator 27.2 SDK build (`--triple arm64-apple-ios26.0-simulator`, with tests): complete.
   - `swift test` ran the 46 new tests three times: 46/46 each time.
   - `swiftc -parse` (iOS Simulator SDK, Swift 6) passes on all 10 new and modified files.
   - **Not done on the Air:** a full typecheck of the three hook files against the real SDK. That runs on the mini or CI.
2. `swift test --package-path ios --filter AtumChatTests`: 1,384 tests, 0 failures.
3. `python3 -m unittest tests.test_app_review_hygiene -v`: 17/17 OK.
4. `python3 scripts/design_lint.py`: OK. The note about baseline improvements concerns pre-existing files outside this lane.
5. `bash scripts/pre-push-public main HEAD`: see the commit hand-off.

## Assembly (coordinator, required before any Xcode build)

- `AtumMobile.xcodeproj/project.pbxproj` lists source files explicitly. **Until it is regenerated, the App target does not compile**, because `LiveAppModel` references `AppleSourcesEngine`.
  - Run `cd ios && xcodegen generate` (XcodeGen 2.46.0, installed on the Air) once on the assembled tree.
  - A dry generation into scratch confirmed the globs pick up all seven new files with no `project.yml` change.
  - The same dry run showed the tracked pbxproj at `907b9e73` already lacks `App/…/MacCompanionBridgeCard.swift`. That is pre-existing drift, and the same regeneration fixes it.
- Then on the mini: `xcodebuild` the App and `AtumMobileTests`, including `AppleDeviceBridgeTests` and `ApplePromptQueueAndLedgerStoreTests`.

## Follow-ups (not built; not P0/P1 for a default-off landing)

- `requireVoiceNoteAssistantRoom` reads the state of every joined room for each request. Cache the proof per room for the session if F4 shows latency.
- S4u still has to build:
  - the views over `ApplePromptQueue` and `AppleSourcesState`;
  - the Neon copy;
  - the purpose strings and the `PrivacyInfo` Contacts entry;
  - hiding the section while `isFeatureEnabled` is false.
- Lock the wire fixtures, including result shapes, and add a fixture round-trip test.

## R2: Sol R1 fixes (5 P1 + 1 P2) and two `spec/apple-device/v1` rules

Branch `feat/apple-integrations-s4m-bridge-r2`, from `4b973127`. Local commit only: no push, PR or
`xcodebuild`. `project.yml`, `project.pbxproj`, `ios/Notifications/*` and `ios/Sources/AtumChat/Apple*.swift` are
unchanged. No new files, so the R1 assembly note (`xcodegen generate`) is unchanged.

| Finding | Fix |
|---|---|
| **P1 #1**: the final write check ran before the hop to the service actor | `AppleRequestFence` is a new lock-backed (`OSAllocatedUnfairLock`, no actor) snapshot. It holds AI consent, the switches that are on, and a table of admitted requests with `cancelled` and `backgroundInvalidated` flags. The main actor updates it synchronously on: a consent revision (`LiveAppModel.aiConsentRevision` `didSet`), a switch change (`AppleSourcesState`), Stop, a remote cancel, the background, a bridge `stop()`, and sign-out (`beginSignOut`/`purge` call `revokeAll`). The three service writes take `authorize: AppleWriteAuthorization` and call it on the actor's executor right before `EKEventStore.save`, after the OS grant and writability checks. A refusal throws `notSaved(status)`, nothing is saved, and the ledger records `done(status)`. An unknown request ID fails closed with `phone_not_open`. |
| **P1 #2**: data could leave after authorization ended | `respond` builds the content separately for each send attempt, the retry included. A response carrying `result` is re-checked first: the session, the fence, the scene, consent, the switch and the OS grant. A torn-down session drops the message. A refused read sends only the status. A refused echo of a committed save sends `outcome_unknown` with no result, and its ledger record stays `done`. |
| **P1 #3**: backgrounding left in-flight requests eligible | On `.background`, every admitted request is marked `backgroundInvalidated`. The mark is sticky, so a request suspended across a return to the front is still refused. `.inactive` never sets it (F4-11c). `announce` re-checks liveness after `progress` with no suspension before the enqueue or the OS dialog. Reads, writes and every data send go through `releaseBlock`, which includes the fence. |
| **P1 #4**: a successful sign-out could leave Apple files | `AppleSourcesEngine.purge() throws` deletes the whole `AppleSources` folder. Already absent is success; any other removal error throws. A `UserDefaults` marker (`AtumAppleSourcesPurgePending`) is set before removal and cleared only after it succeeds. The purge is wired into ordinary `signOut`, account deletion (same path) and contextless `signOutFromStatus`; in each, it runs before the irreversible local purge or archive, so a failure fails the sign-out. A resumed sign-out transaction in `performBootstrap` purges again, and `resumePendingPurge()` runs at every bootstrap. |
| **P1 #5**: the Contacts limit bypassed disambiguation | `searchContacts` returns `AppleContactsSearchResult {candidates, totalMatchCount}`. The count is taken before any limit, and candidates are capped at `max(limit, 25)`. The bridge answers directly only when exactly one contact matches with at most one phone and one email. Every other case goes to the picker. |
| **P2**: Stop ran Apple work with the flag off | The Stop hook is guarded by `AppleSourcesFeatureFlag.isEnabled`. `engine.cancelPending` and `aiConsentDidChange` also do nothing while the engine's flag is off. |
| Spec `rules.recorded_write` (coordinator steer) | A write that the gate (or the first release re-check) would refuse with one of `limit_reached`, `unavailable`, `phone_not_open`, `source_off` or `needs_permission` checks the ledger first. If the ledger already has a record for the same owner event, operation and arguments digest, the answer is `outcome_unknown` with no result. This is a read-only lookup: `begin` is never called. |
| Spec `{contacts, picked}` (coordinator steer) | `picked: true` only for the picker's single chosen value. A direct answer has `picked: false`, and so does no match (`{contacts: [], picked: false}`). |

**Decision: post-save revocation answers `outcome_unknown`.** Sol R1 asked for `cancelled`/`source_off`/`phone_not_open` here. `spec/apple-device/v1` §5.1–§6 says something different: once a save has committed, the phone never answers `source_off` for that write again, and a cancel never hides a save. `outcome_unknown` with no result satisfies both: no data leaves, and the phone never claims that nothing was saved. A refusal before the save still answers the precise status.

**Not done (out of this brief):** the spec's write-echo shape (`saved`, `destination: {name, verified_personal}`, `confirmed`) differs from the R1 echo. It stays a follow-up for the fixture-lock row. Also, if `requireCurrent()` invalidates a session without a bridge `stop()`, the fence sees that only at the next main-actor re-check. Every teardown path we know of calls `stop()`.

### R2 verification (MacBook Air)

- **Scratch harness.** `AtumChat`, the pinned SDK stub and `App/Apple`. Swift 6 with `-strict-concurrency=complete -warnings-as-errors` on the app and test targets: 0 diagnostics. The only warning is the pre-existing `AtumChat/ObservedMemo.swift`, which is outside scope. `swift test` passed 65/65 three times (46 R1 tests and 19 new). The iOS Simulator SDK build (`arm64-apple-ios26.0-simulator`, with tests) completed.
- **Mutation check.** Each fix was disabled in turn (fence always allows, no per-attempt re-check, no background invalidation, recorded-write lookup off, match count ignored). The matching new tests fail every time.
- **Other checks.**
  - `swiftc -parse` (iOS Simulator SDK, Swift 6): all 6 modified files OK.
  - `AtumChatTests`: 1,384/0.
  - App review hygiene: 17/17.
  - Design lint: OK.
- **Not run on the Air.** The `LiveAppModel` hooks were not typechecked against the real SDK; that needs the mini or CI.
