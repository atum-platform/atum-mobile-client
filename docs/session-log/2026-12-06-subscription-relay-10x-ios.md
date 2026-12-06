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
