# W4-AC2 phone desk and model picker

Parity target is [desktop #147](https://github.com/atum-platform/atum-desktop/pull/147). The phone uses the existing native reads and model write contracts.

- `AgentDeskModel.swift:25` publishes separate schedule and files states for unsupported, loading, empty, ready, failed and retrying. `listFolder` (line 123) preserves the confirmed path while a requested folder loads or fails, and `retryFiles` retries the failed path. `readSchedule` (line 169) retains the existing busy retry and control reconciliation. Pause stays visible for the hosted route and can be used once a nonempty schedule is confirmed.
- `AgentDeskLive.swift:18` reuses the transport and completion fences for each request. Account generation, client identity and the current Hermes principal must still match. Closing the desk cancels its tasks and their cooldown retries.
- `LiveAppModel.swift:402` and `ModelChoice.swift:81` reuse the per-agent W4-T store, revision settlement and idempotent replay. The composer observes the submitted choice. The W4-X load and consent tokens still retire on dismissal, while an already submitted write can finish, read back a conflicting snapshot and revalidate ChatGPT consent before retrying. An ambiguous destination write gets one server readback while the replay key remains available. The chip and reopened picker follow authoritative snapshots as they settle.
- Tests cover independent desk retries and empty results, cached folder continuity, stale desk replies, and a submitted picker choice surviving dismissal through conflict readback and consent revalidation. A transport-failure test checks that the pending chip yields to the server's choice. The store uses SwiftUI Observation on iOS and retains the package's macOS 13 compatibility.

The UI handoff is in `AgentDeskPage.swift:34`, `:177` and `:292`. Once W4-C9 updates the pin, use the exported `nothingScheduled`, `scheduleUnavailable`, `noFiles`, `filesUnavailable` and `tryAgain` keys, update the pin coverage, and apply the Opus row and status treatments. The current page uses the existing pinned Pause, Files and generic retry labels, with temporary English status strings borrowed from desktop.

## Review fixes

- A 1.1 pick carries the destination revision from submission. The picker and composer reconcile its receipt against the latest destination before publishing Current. An overlapping read can replace a write receipt only when the server response has a strictly higher revision.
- The composer marks a submitted name as Saving or Reconciling with pinned copy and no provider mark. Both pickers suppress Current until settlement. A lost reply and failed readback keep the name pending. A fresh authoritative read or an idempotent replay can settle it. A scripted UI test holds the write while the picker closes and the composer sends a message.
- The desk's navigation destination now has a view identity keyed by principal and account generation. A hosted SwiftUI test changes both while staying in one room. A separate host-state test holds a failed folder's retry until navigation to another folder completes.

Review fixes passed 257 focused Swift package tests, 13 standalone macOS desk host-state tests and seven copy-pin checks. The iOS AppTests and focused UI suites run under the shared simulator build lock.

The first locked Debug build caught assignments inside the SwiftUI result builder for the pending chip. Its display state now resolves before the view builder runs. The second build compiled the app and caught a nested test fixture whose observation macro needs file-level access.

The next locked Debug build passed, as did all 28 focused AppTests and all three picker UI tests. The desk UI test hit the same half-height sheet with collection and grabber gestures on iOS 27. It now uses the suite's scroll-to-control helper to exercise the desk at its current detent.

A slower simulator pass reached the desk's routine controls and timed out on the Pause tap and picker status. The desk test activates the native switch after the list stops moving, before scrolling into More. The picker test waits for the scripted store to start its held write before dismissing.

## Integration with main at 2077449

The merge keeps the Work picker, composer label and assistant card from #115.
The existing per-agent stores settle cloud writes and accept strictly newer
overlapping readbacks. The Work engine still owns Work eligibility, revision
checks and retry ordering. An effort-only cloud write requires the matching
Work revision at dispatch. Once dispatched, its receipt can settle in the
account store even if the sheet closes.

The composer shows a pending cloud choice ahead of a cached Work model. Both
pickers withhold Current while the cloud write is unresolved, and the composer
refreshes Work after settlement to recover from a lost cloud receipt. A saved
cloud default remains selectable when Work is answering, for both Atum models
and eligible subscriptions. The scripted held write clears Work at the
revision it commits. The desk retains its independent retries and resets when
the room resolves to a new principal.

The focused Swift package run uses external scratch and covers model picker
projection, Work eligibility and revisions, native writes, desk policy and
composer rules. The integration adds cases for pending chip priority and
switching from Work back to an already saved cloud choice. Design lint,
copy-pin checks, project lint and Swift syntax parsing of the conflicted files
passed. The app target and simulator remain for hosted verification.
