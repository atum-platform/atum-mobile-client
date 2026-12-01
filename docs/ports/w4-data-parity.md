# iPhone live data parity

## Model choice

[Desktop #24](https://github.com/atum-platform/atum-desktop/pull/24) defines the retry and ordering rules in `apps/desktop/electron/matrix/cloud-model-choice.ts:319,420,511` and `model-destinations.ts:954,1035` at merge `3b01704c`. Platform `apps/shell/src/lib/managed-model-authority.ts:37–56` and the `spec/model-choice/v1.1/fixtures/error-{revision-conflict,policy-changed}.response.json` fixtures carry the extra revision or digest alongside the conflict reason. The existing iPhone equivalents were `LiveAppModel.readAssistantModels`, the offer, destination and subscription save actions, and `ModelWriteRequests`.

The offer and destination states fence reads by adopted writes and retain the highest revision observed. Picks bind to the current account, agent and latest intent for that state. A write retries the owner's pick once after an explicit `revision_conflict` or `policy_changed`, using a fresh request ID and the refreshed snapshot's revision and digest. The destination path reads back after a second fence conflict, as on desktop. The offer path retains the snapshot used for its retry. Other refusals end the attempt immediately. Model writes have a route-specific error decoder so the rest of the domain API keeps its closed error envelope.

The r17 port already covers the conflict readback and the retry. This follow-up passes the same account, selection and latest-intent check through to transport dispatch for the offer, destination and subscription routes. This mirrors the desktop's `current()` checks at `apps/desktop/electron/matrix/cloud-model-choice.ts:485–513` and `model-destinations.ts:1056–1075` on `a43bea60`. A newer pick can supersede a retry while the older request waits for authorization. Work saves keep their own retry and reconcile path in `ios/Sources/AtumNativeAPI/PhoneModelPickerWorkSelection.swift`.

The package tests cover changed revision or policy, refreshed request IDs, final readback, unrelated refusals, older reads, and a retry superseded during authorization.

## Roster previews

[Desktop #92](https://github.com/atum-platform/atum-desktop/pull/92) uses `apps/desktop/src/matrix/message.ts:189` and `room-preview.ts:115–120,178–193` at merge `a685d579` to skip a same-sender `Turn ended` redaction. The phone already has `ClearedWorkingLine.matches` and `ItemMapper` for the transcript, as documented in [Cleared working lines](cleared-working-line.md).

`LiveMatrixSession` checks the cached Matrix timeline when the roster's event is redacted. The [pinned Matrix SDK listener](https://github.com/matrix-org/matrix-rust-sdk/blob/97a1589b70bd122c1d66e0d68ea008d8554076a5/bindings/matrix-sdk-ffi/src/timeline/mod.rs#L313-L331) supplies the current items in its initial reset. The phone uses the same raw redaction predicate as the transcript, walks back through the recent cache, and takes the prior preview with its sender and timestamp. A confirmed cleared line with no older candidate in the cache gives an empty preview. Ordinary deletes retain the deletion placeholder. The SDK read does not paginate or write receipts. Watch is absent on iPhone.

The SwiftPM `ClearedWorkingLineTests` now exercises the same `RowPreview.LatestEvent` selection used by the live roster. It covers consecutive clears, empty messages, the previous answer and its metadata, missing history, normal deletion and redaction by another sender. The cache lookback counts up to 60 events as desktop does at `apps/desktop/src/matrix/room-preview.ts:19,191–196` on `a43bea60`. SDK date dividers and read markers do not consume those slots.

## Wallet projection 1.4

Platform #910 and migration `0522_hermes_live_balance.sql` define live balance in `docs/operations/wallet-live-balance.md:48–81`. The Shell validates the pair in `apps/shell/src/lib/matrix-wallet.ts:67–75`. The existing iPhone equivalents were `WalletResponse`, `NativeDomainClient.wallet()`, the product balance display and `LiveAppModel.freshWalletAvailable` for purchase checks.

The decoder accepts the legacy five-balance-key payload and the 1.4 payload. It ignores additive fields at the wallet, balance and allowance levels, including the extra principal in the historical provider's reject fixture. Known keys retain their type, nullability and ledger validation. The live fields must arrive together, both null or both valid safe integers, with the spendable value equal to the clamped remainder. The wallet read sends `X-Atum-Wallet-Projection: 1.4`. The product balance prefers spendable and falls back to available ledger balance when the projection is absent. Purchase affordability reads the ledger. Top-up offers present the combined Proton total and StoreKit's localized price.

The package tests cover legacy and null fallback, a spendable zero, a reduced balance alongside the ledger amount, malformed projections, unknown keys at each level, and the header on the wallet route only.

## r17 follow-up verification

- `swift test` compiled the package and all test sources in `/Volumes/AtumTestFlight/w4-b-spm/build` with the native engine, one job, indexing disabled and a temporary compiler module cache. The default linker stalled. The classic linker could read the host SDK but the full bundle needed a newer Swift runtime symbol from `MatrixNotificationSession`.
- A focused bundle linked the same SwiftPM objects for the parity tests and their dependencies with the host SDK. `swift test --skip-build` stalled loading the bundle from the test volume. XCTest ran a copy of that bundle and its resources from local temporary storage and passed **58 tests with zero failures**, including the picker retry, roster preview and additive wallet regressions. The log is `xctest-focused.log` in the SwiftPM scratch directory's parent.
- The edited app files passed `swiftc -parse`. `python3 -m unittest tests.test_ios_project_sources` passed all six checks.
- Direct smoke checks passed for additive wallet fields and the roster's self-redaction and ordinary-deletion cases.
- The full SwiftPM run, hosted app build and live Matrix and wallet verification remain with the assembly lane.

## Prior port verification

The verification batch used the shared build lock, two build jobs, the shared package clones and one iPhone 17 simulator running iOS 27. Logs and result bundles are under `/Volumes/AtumTestFlight/dd-w4-data-parity/`.

| Check | Result | Evidence |
| --- | --- | --- |
| `swift test --filter AtumDesignTests` | 897 passed, 0 failed on the corrected wallet transport | `package-final.log` |
| App unit tests | 95 passed, including the cleared-working-line roster case | `app-tests.xcresult`, `app-tests.log` |
| Picker UI, four selected `ChatInfoUITests` | 4 passed | `ui-tests.xcresult`, `ui-tests.log` |
| Roster UI, `S1MatrixUITests.testRoster` | 1 passed after supplying the appearance helper and remounting the build volume | `ui-roster-resumed.xcresult`, `ui-roster-resumed.log` |

The first package run exposed the transport's fixed extra-header allowlist. The corrected route permits projection 1.4 only on the wallet GET. The app build used that correction. The first roster UI attempt stopped in setup because the public checkout lacked the appearance helper. A temporary helper serviced the retry, which the build-volume disconnect interrupted. The resumed roster test passed and the batch shut down the simulator. The build intermediates were removed and the result bundles retained.

The public guard exited 0 on implementation head `a49df76`. Live Matrix sync, live platform billing and switching from a live ChatGPT plan to Atum in the composer remain unverified. This port applies the retry rules to the phone's existing model routes. The phone composer prefers its 1.1 offer when present, while `writeMatrixCloudAtumChoice` on desktop uses the destination route when configured.

## Hosted lane check fix (1 Dec)

Lane check 46574660027 failed to compile when the app forwarded the Swift 5 package's gate to a destination write closure expecting the implicitly Sendable Swift 6 `@MainActor () -> Bool` type. The write closure now takes `NativeDispatchGate` directly.

`NativeDispatchGate` now declares `@Sendable` explicitly in the Swift 5 package. The offer, destination and subscription writers forward the same main-actor check, which the transport evaluates after authorization so a superseded retry cannot send.

The extracted app save wiring passed Swift 6 strict-concurrency type-checking against the package. The focused SwiftPM run passed 233 tests, including the authorization supersession regression and the Work and pet gate tests.
- 1 Dec (coordinator, r3): lane check 46578881640 then failed on exclusivity (`LiveAppModel.swift:3258`, a non-escaping gate parameter passed to a non-escaping function parameter). The gate is now `@escaping NativeDispatchGate` in both `write` closure types (`ModelChoice.save` and `saveAssistantDestinationChoice`); it was already an escaping local. Focused SwiftPM: 166 tests, 0 failures.
