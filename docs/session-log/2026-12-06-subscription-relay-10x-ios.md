# REQ-SUBSCRIPTION-RELAY-10X-01 — Mobile Slice 3A

December 6, 2026. Implemented Mobile Slice 3A on `feat/subscription-relay-10x-ios` from `main` (`7f46cc7d`), eliminating the 8-stage serial model-chip waterfall and 4 s `sourceLimit` plan-starvation bug while adding a durable 0 ms SWR chip cache and shared account-scoped `LiveModelBootstrapStore` with a clean Slice 3B seam for Platform's upcoming consolidated `GET /api/matrix/v1/agents/model-bootstrap` endpoint.

## Implementation

- **Parallel plan reads & independent per-source timeouts (`SubscriptionAccount.swift`, `PhoneModelPickerWorkSelection.swift`, `PhoneModelPickerProjection.swift`):**
  - Updated `PhoneModelPickerRead.withinSource` to give each independent source/plan read its own `sourceLimit` window starting when that read begins (capped by `overallDeadline`) rather than sharing a single fixed `start + 4 s` clock.
  - Replaced the serial `for plan in plans` `readMachines` loop in `PhoneModelPickerWorkSelection.refreshMachines` with parallel `withTaskGroup` execution.
  - Removed the `state.planEligibility = nil` wipe on `reload()` and preserved verified `planEligibility` and `planMachines` across transient refresh failures while surfacing explicit `.failed` / stale status (`isEligibilityStale`, `planMachineStates`, `failedMachinePlans`) and keeping write eligibility fail-closed (`eligibility == .unknown`, rows read-only when stale).
- **Durable account-scoped SWR chip cache & 0 s / 4 s hold cap (`AgentModelBootstrapCache.swift`, `WorkStartupHold.swift`, `PhoneModelPicker.swift`, `Composer.swift`):**
  - Added `AgentModelBootstrapCache` in `AtumNativeAPI` persisting full verified chip faces per `(accountID, agentPrincipal)` (`displayName`, `route` / `plan` / `source`, `model`, `effort`, `providerMark`, `connectionLabel`, `machinesSummary`, `selectionRevision`, `savedAt`) with safe backwards-compatible fallback from legacy `ModelPickerPreferencesStore.ResolvedModel` keys and strict per-account / sign-out wiping.
  - Added optional `effort` support on `PhoneModelPickerProjection.ChipFace` / `chipEffort` so `ComposerModelChoiceButton` paints provider mark + model name + reasoning effort immediately at frame 0 (`< 50 ms`).
  - Removed the 60 s `WorkStartupHold` whenever a durable cached face exists (`hasCachedFace == true` → 0 s hold) and capped true first-ever cold hold (`WorkStartupHold.grace`) to 4 s with explicit failed-state alert/retry handling.
- **Shared account-scoped `LiveModelBootstrapStore` & parallel fan-out (`LiveModelBootstrapStore.swift`, `ChatInfoSheet.swift`, `Composer.swift`, `PhoneModelPicker.swift`, `AssistantCard.swift`, `LiveAssistantProjections.swift`, `LiveAppModel.swift`):**
  - Introduced `LiveModelBootstrapStore` with 30 s TTL, bidirectional in-flight request coalescing (across composer chip, model picker sheet, assistant card, and `LiveAssistantProjections`), immediate invalidation on model/destination/Work/consent writes, fail-closed AI consent revocation (`revokeWorkAccess()`), and clean reset on sign-out/account switch.
  - Replaced sequential 4-stage reads in `ComposerModelChoiceButton` and `AssistantCard` with concurrent fan-out (`models`, `model-destinations`, `work`, `accountState`).
  - Shared `PhoneModelPickerAccount` and per-agent `PhoneModelPickerWorkSelection` instances across `ComposerModelChoiceButton`, `PhoneConversationModelPicker`, `PhoneModelDestinationsPicker`, and `AssistantCard` so opening the sheet hydrates immediately without re-firing 10 HTTP calls.
  - Pre-warmed account-level subscriptions and parallel plan machine reads inside `LiveAppModel.refreshDomainReads()` alongside `refreshAgentRoster()`.
  - Exposed `ModelBootstrapTransport.fetchBootstrap` and `LiveModelBootstrapStore.applyBootstrap(_:)` as the Slice 3B integration seam (falls back transparently on `nil` or `.unsupported`).
  - Kept `ios/AtumMobile.xcodeproj/project.pbxproj` untouched by placing new pure-Swift files in `ios/Sources/AtumNativeAPI/` and `ios/Tests/`, and kept `Composer.swift` edits strictly inside `ComposerModelChoiceButton` (`lines 738+`).

## Verification

- `swift test --package-path ios` passed **2,670 tests** with 0 failures across 5 targets (`AtumVoiceNoteTests`: 13, `AtumTelemetryTests`: 16, `AtumDriveTests`: 48, `AtumDesignTests`: 1,478 including 5 new tests in `SubscriptionRelay10xBootstrapTests` and updated `WorkStartupHoldTests`, `AtumChatTests`: 1,115).
- `swiftc -parse` (default and `-swift-version 6`) passed on all 6 modified App Swift files.
- `python3 scripts/design_lint.py` passed with 0 new findings.
- `python3 tests/test_ios_project_sources.py` (8/8 OK) and `plutil -lint ios/AtumMobile.xcodeproj/project.pbxproj` (OK) passed with `project.pbxproj` untouched.
- `bash scripts/pre-push-public 7f46cc7d HEAD` passed on the committed candidate.

---

# Sol Round 1 Fixes + Mobile Slice 3B (`GET /api/matrix/v1/agents/model-bootstrap` & `0606` Heartbeat Liveness)

December 6, 2026. Merged `main` (`5316f882`, PR `#153` `WORK-CONSENT-UX-IOS`), resolved all 5 Sol Round 1 P1 blockers + P2 cold-Work cue note, and wired Slice 3B against the refreshed Platform Slice 1 contract (`dbad08522`).

## Fixes (Sol Round 1 P1 #1–#5 + P2)

1. **[P1 #1] Swift 6 / iOS Simulator concurrency cleanliness:**
   - Replaced every `group.addTask { @MainActor in ... }` in `LiveModelBootstrapStore`, `PhoneModelPickerWorkSelection`, and `SubscriptionRelay10xBootstrapTests` with `@Sendable` task-group children invoking `@MainActor` helpers (and `OSAllocatedUnfairLock` in the test `URLProtocol` stub).
   - Routed scripted `async let` view reads in `ComposerModelChoiceButton` and `AssistantCard` through `@MainActor` helpers returning `Sendable` results, and typed `AssistantModelActions.isCurrent` / `AssistantModelDestinationActions.isCurrent` as `NativeDispatchGate`.
   - Verified with `-Xswiftc -strict-concurrency=complete` (0 warnings/errors across all modified files) and `xcrun --sdk iphonesimulator swiftc -target arm64-apple-ios18.0-simulator -swift-version 6 -parse`.
2. **[P1 #2] Late-ack fencing, account-switch purge & consent revocation:**
   - Added `workGeneration` (bumped on `resetInMemory` and `revokeWorkAccess()`) alongside `scopeGeneration` and fenced every async completion, `applyBootstrap`, `workSelection`, `planMachines`, `warmAccount`, and durable cache write with both captured generations and live `isScopeCurrent()` / `allowsWorkReads()`.
   - Returned an empty `AgentEntry()` on every scope-loss / cancellation path in `LiveModelBootstrapStore.bootstrap` (never returning the new/current account's entry).
   - Purged the departing account's durable `AgentModelBootstrapCache` (and `ModelNameMemory` in `LiveAppModel`) on account switch.
   - Checked each view's originating room/agent scope (`isCurrent()`) and live AI consent before adopting async results, and suppressed rendering rich durable `.work` faces in `Composer`, `AssistantCard`, and `LiveModelBootstrapStore.durableChipFace` whenever AI consent is revoked.
3. **[P1 #3] Account-and-agent shared picker gate + per-write room-and-sheet lifetime gate:**
   - Changed `LiveModelBootstrapStore.sharedWorkSelection(for:)` to use strictly an account-and-agent gate (never capturing the first caller's room/sheet closure).
   - Added `isWriteCurrent: NativeDispatchGate` to `PhoneModelPickerWorkSelection.save` and `changeEffort` and passed a fresh `ModelPickerLifetime` + room scope gate (with task cancellation in `retire()`) into every Work model-switch and effort-change write in `PhoneConversationModelPicker` and `PhoneModelDestinationsPicker`.
4. **[P1 #4] Preserved `base.efforts`, pre-write read invalidation & PR `#153` consent writes:**
   - Stopped calling `recordConfirmedSelection` inside the Work transport `write` wrapper before `performSave` settles; instead published the reconciled snapshot (preserving `base.efforts`) via `onSaveCompleted` strictly after `performSave` finishes, and cancelled pre-write in-flight reads + cleared conditional ETags/revision on every write (`recordOffer`, `recordDestination`, `recordWorkSelection`, `onWriteInvalidated`).
   - Wired `modelBootstrapStore.invalidateAccount()` (and `clearDurableWorkFaces()` on revoke) into PR `#153`'s `setWorkAccountConsent` / `revokeWorkAccountConsent` / `workConsentActions().allow` write paths in `LiveAppModel.swift`.
5. **[P1 #5] Zero machine-read starvation:**
   - Added `PhoneModelPickerRead.scopedWithinSource` for `offer` and `destination` reads so neither can exhaust the overall 8 s budget.
   - Launched parallel per-plan `planMachines` fan-out immediately inside `readEligibilityAndMachinesBounded` the instant `eligibility` settles (concurrent with `offer`, `destination`, `workSelection`, and `account`).
6. **[P2] Cold Work failure cue (`Composer.swift`):**
   - Added `coldWorkReadFailed` to `coldReadFailed` so cold Work failure still surfaces `.alertCircle` and tap-to-retry even when `destination` succeeded.

## Slice 3B (`GET /api/matrix/v1/agents/model-bootstrap` + `0606` Heartbeat Liveness)

- **`ios/Sources/AtumNativeAPI/AgentModelBootstrap.swift` & `NativeDomainClient.swift`:**
  - Implemented strict decoder for `atum.agent-model-bootstrap/1` (`AgentModelBootstrapWire`), `atum.work-account-snapshot/1`, `AgentHomePlacementSummary`, `WorkPlanEligibilityWithMachines16`, `WorkSnapshotAccountConnectionsSchema` (Work/model providers only — zero Google/non-model rows), 64-fact-per-plan cap, and recursive `withoutSecrets` rejection.
  - Added `NativeDomainClient.agentModelBootstrap(principals:includeAccount:sinceRevision:etag:isCurrent:)` handling `200 OK` (with `ETag` extraction), `304 Not Modified` (allowing RFC 9110 bodyless responses without `Content-Type`), and `404` / `501` → `.unsupported` seamless fallback to Slice 3A.
  - Scoped conditional `If-None-Match` ETags per `(principals, includeAccount)` in `LiveModelBootstrapStore` and wired `fetchBootstrap` in `LiveAppModel.configureModelBootstrapStore`.
- **`ios/Sources/AtumNativeAPI/WorkPlanMachines.swift`:**
  - Added `WorkLivenessState` (`online | degraded | sleeping | offline`), `WorkLivenessSource` (`heartbeat | legacy_fact`), and `WorkHeartbeatThresholds` (`30 s` / `90 s` / `300 s` / `5,400 s` / `600,000 ms`).
  - Honored server-owned `liveness` directly when present (`online` / `degraded` reachable, `sleeping` / `offline` unreachable) while preserving the 90-minute `observedAt` fallback cleanly for legacy facts.

## Verification (r2 + Slice 3B)

- `swift test --package-path ios` passed **2,712 tests** with 0 failures (`AtumVoiceNoteTests`: 13, `AtumTelemetryTests`: 16, `AtumDriveTests`: 48, `AtumDesignTests`: 1,506 including 12 in `SubscriptionRelay10xBootstrapTests` and 4 in `WorkPlanMachinesTests`, `AtumChatTests`: 1,129).
- `swift build --package-path ios --build-tests -Xswiftc -strict-concurrency=complete` passed with 0 warnings/errors across all modified and new files.
- `swiftc -parse` (default) and `xcrun --sdk iphonesimulator swiftc -target arm64-apple-ios18.0-simulator -swift-version 6 -parse` passed on all 15 modified/new Swift files.
- `python3 scripts/design_lint.py` (0 new findings), `python3 tests/test_ios_project_sources.py` (8/8 OK), and `plutil -lint ios/AtumMobile.xcodeproj/project.pbxproj` (OK, `project.pbxproj` untouched) passed.
- `bash scripts/pre-push-public main HEAD` passed on the final commit.
