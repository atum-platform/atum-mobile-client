# Apple integrations S4m-Core: pure AtumChat wire, gate, ledger and sources policy

`REQ-APPLE-INTEGRATIONS-01` Wave 3 (iPhone Calendar, Reminders, Contacts), lane `S4m-Core`.
Branch `feat/apple-integrations-s4m-core`, from `main@c5b0a342`. Commits are local only: no push,
no PR, no `xcodebuild`, no version bump, no `project.yml` or `project.pbxproj` change.

**Binding inputs:**
- `plan-apple-integrations-20261208.md` §7 (Rev 2: P0-2, P0-3, P1-3, P1-4, P1-5, OD-2);
- `audit-f4-ios-todevice-apple-20261210.md` §2.2, §2.3 and §3.1.

## What landed

Four pure Swift files in the `AtumChat` SPM target. They have no SDK, UIKit, EventKit or Contacts import and no display copy. `Package.swift` is unchanged because SPM discovers the files automatically.

| File | Owns |
|---|---|
| `ios/Sources/AtumChat/AppleDeviceWire.swift` | `AppleSource`; the closed `AppleDeviceOperation` map (7 ops; unknown → `unknownOperation`); the exact status vocabulary; `AppleDeviceJSON`, which keeps `true` and `1` distinct. Exact-key parse and canonical encode of `io.atum.origin`, `io.atum.device.request`, `.progress`, `.response`, `.presence` and `.cancel`. Inbound payloads are capped at 4 KiB; a response over 64 KiB is re-encoded as `unavailable` with no result. |
| `ios/Sources/AtumChat/AppleDeviceGate.swift` | The nine-check gate as `AppleDeviceGate.evaluate` over injected transport and context facts. `screen`/`screenCancel` run the stateless checks 1–3 and 9 before the async room proof. Also `OwnSendLog` (10-minute window, 256 entries, cleared on sign-out) and `RequestReplayGuard` (seen set of 1,024; at most 20 served per owner event; the 21st gets `limit_reached`). |
| `ios/Sources/AtumChat/AppleWriteLedger.swift` | Effect-ID state machine `pending → done | outcome_unknown`. A repeat of a `done` effect returns the stored outcome; a repeat of a pending or unknown effect gets `outcome_unknown`. `markInFlightAsOutcomeUnknown()` runs at launch. Three completions per owner event (W2). OD-2 `decide` returns auto-save or confirm, with the reason; under G4, only a `.local`, unsubscribed destination counts as personal. |
| `ios/Sources/AtumChat/AppleSourcesPolicy.swift` | Per-account, per-device switches (all off by default); the OS authorization → row state projection; 30-day "Not now", cleared by turning the row on in Settings. Builds the origin hint's `apple` list (it may be `[]`). Decides the contextual prompt (foreground turn on this phone, AI consent first). `purge()` on sign-out. |

Tests: `ios/Tests/AtumChat/Apple{DeviceWire,DeviceGate,WriteLedger,SourcesPolicy}Tests.swift`, 72 tests.

## Decisions made in-lane (no fixture set existed locally)

The platform's Apple `device-protocol` fixtures are not on this Mac (searched `atum-app`, `atum-platform`, `atum-desktop-*`). Argument keys and bounds therefore follow plan §2.2. **They must be checked against the shared fixture set when it is locked:**

- **`expires_at`:** integer milliseconds since 1970, the Matrix timestamp convention.
- **Instants:** ISO 8601 with an explicit offset (`Z` or `±hh:mm`); fractional seconds are accepted.
- **`calendar.events`:** `{start, end, limit?}`. `end > start`, a span of at most 31 days, `limit` 1–50 (default 50).
- **`calendar.create`:** `{title, start, end, all_day?, location?, notes?, external_content_read_in_turn}`. `end ≥ start`, span ≤ 31 days. Titles ≤ 200 characters, location ≤ 200, notes ≤ 2,000.
- **`reminders.list`:** `{scope: open|due, days? 1–30, limit? 1–50}`.
- **`reminders.create`:** `{title, due?, notes?, repeat?, external_content_read_in_turn}`. `due` is either a timed instant or a date-only `YYYY-MM-DD`. `repeat` is `daily|weekly|monthly|yearly`.
- **`reminders.complete`:** `{id, external_content_read_in_turn}`. Exactly one reminder per call, as in plan §2.2. The three-per-turn W2 cap is enforced by the ledger per `owner_event_id`.
- **`contacts.search`:** `{query, limit?}`. The trimmed query is 2–80 characters; `limit` is 1–10.
- **`status`:** `{}`.
- **Effect IDs:** writes require a non-empty `effect_id`. Reads may omit it or send `null`.
- **The OD-2 flag:** `external_content_read_in_turn` is required on every write, so a missing flag never reads as "no external content".
- **Response:** `result` must be an object and travels only with `ok`.
- **Replay and limits:** a request dropped at checks 1–6 does not consume its ID. A request admitted at check 7 counts as served even if check 8 then answers `phone_not_open`, `source_off` or `needs_permission`. A request refused with `limit_reached` is not remembered (R2).
- **Failed parse:** a malformed request, or one with an unknown operation, is **dropped** with no answer. The platform shares the closed map, so it never sends one.
- **Ledger edge cases:**
  - An effect ID reused for a different operation or owner event returns `conflict` and never runs.
  - A confirm the person cancelled is recorded as `done(cancelled)`, a known outcome with nothing saved.
- **OD-2 when the turn is not live:** returns `confirmRequired(.notLiveOwnerTurn)`. On the phone this cannot be reached past gate check 5; W1 refusal of scheduled and delegated runs is enforced by the platform.

## Verification (MacBook Air, Swift 6.4.2)

- `swift test --package-path ios --filter AtumChatTests.Apple`: 72 tests, 0 failures.
- `swift test --package-path ios --filter AtumChatTests`: 1,368 tests, 0 failures.
- Strict concurrency, two checks:
  - The four files type-check standalone with `swiftc -swift-version 6 -strict-concurrency=complete -warnings-as-errors`: exit 0.
  - `swift build --target AtumChat -Xswiftc -strict-concurrency=complete` reports 0 warnings in these files.
- `python3 scripts/design_lint.py`: OK. Its note about pre-existing baseline improvements concerns files outside this lane, so the baseline was not updated.
- `bash scripts/pre-push-public main HEAD`: PASS (1 new commit; paths, ancestry, identifiers, secrets, metadata; gitleaks found no leaks).

## Next

- **S4m-Bridge (mini, `xcodebuild`):** build `App/Apple/AppleDeviceBridge.swift`, `AppleSourcesService.swift`, `AppleSourcesState.swift`, `ApplePromptQueue.swift` and `AppleWriteLedgerStore.swift` on these types, following audit §3.1.
- **Coordinator:** lock the §2.3 wire fixtures in the platform `device-protocol` set, copy them to `ios/Tests/AtumChat/Fixtures/apple-device-v1/`, and add a fixture round-trip test.

## R2: Sol R1 fixes (branch `feat/apple-integrations-s4m-core-r2`, from `03ffd7d7`)

Sol R1 returned four P1 blockers and two P2 follow-ups. All six are fixed, each with regression tests. Commits are local only.

| Finding | Fix |
|---|---|
| **P1 #1** Ledger eviction could drop a live record, allowing a second save or a fourth completion | `AppleWriteRecord` now stores `turnExpiresAt`. It defaults to `now + 10 min`, which is never earlier than the real turn end; the bridge passes the own send + 10 min. `prune` reclaims only terminal (`done`/`outcome_unknown`) records with `turnExpiresAt <= now`, oldest first. A pending record is never reclaimed. When the ledger is full and nothing can be reclaimed, `begin` returns the new `.unavailable` (status `unavailable`) and evicts nothing. |
| **P1 #2** A changed write was accepted as a retry | Follows Desktop's `UtilityWriteLedger` (`write-ledger.ts:33-57`). Every record carries `argumentsDigest`: SHA-256 (CryptoKit) over the sorted-key canonical JSON of `{"args", "op"}` built from the validated `AppleDeviceArgs`. The effect ID must match on owner event, operation and digest. Any mismatch returns `conflict`, in any state. `begin` now takes `args:` instead of `operation:`; `begin(_ request:)` is a convenience. |
| **P1 #3** The replay guard could forget an admitted ID while its turn was live | Only admitted IDs enter the seen set; a `limit_reached` request takes no slot. Each ID and per-turn counter stores `turnExpiresAt` (the own send + 10 min, passed by the gate). Entries are reclaimed only when `now >= turnExpiresAt`. A guard full of live entries returns `.unavailable`, which the gate answers with `unavailable`. It evicts nothing. The fixed `retention` constant is removed. |
| **P1 #4** An already-enabled source skipped the AI-consent prerequisite | `contextualPrompt` returns `notNeeded` only when the source is ready **and** AI consent is on. Otherwise it returns `aiConsentFirst`, or `none(noPromptAuthority)` without prompt authority. `capableSources` and `originHint` take a required `aiConsentGranted`, and while it is false the list is `apple: []` (still `apple_capable: true`). `AppleDeviceContextFacts` has a required `aiConsentGranted`. Check 8 enforces it after `phone_not_open` and before the source switch, answering `source_off` for **every** operation, `status` included. |
| **P2 #1** Timestamps lost fractional seconds | `AppleWireTime.string` writes whole seconds bare. Any sub-second part is written as milliseconds, the precision the parser keeps, so a parsed fractional instant re-encodes without loss. The digest therefore also distinguishes sub-second changes. |
| **P2 #2** A cancel was not bound to the pending request's sender | `screenCancel` now takes `expectedSenderID` and `expectedDeviceID` (the pending `AppleDeviceAdmission`'s reply address). It returns `Result<AppleDeviceCancel, AppleDeviceGateDrop>`; a different sender or device is dropped with the new `cancel_mismatch`, using a constant-time compare where empty never matches. |

**Decisions:**

- **Consent-off status.** The wire has no consent status, and the brief requires one consistent with it, so consent off answers `source_off`. The origin hint already advertises `apple: []`, and the phone can still show the AI-consent prerequisite card, because a `respond` verdict past check 8a implies prompt authority. `status` is blocked as well, so no source state leaves the phone without consent.
- **`AppleDeviceJSON` and `AppBotMessage.JSONValue` stay decoupled.** `JSONValue` is internal and `Decodable` only, and its integers are `Int`; about 20 call sites in `BotAPIRichMessage.swift` rely on that. `AppleDeviceJSON` is public, `Codable`, `Hashable` and `Sendable`, and its integers are `Int64`. Sharing them would either widen the public API or change the internal integer type the chat parsers rely on, which is not a change under 15 lines with zero risk. Adding `Encodable` to `JSONValue` alone would remove no duplication.
- **Pending ledger records past their turn are still never reclaimed.** `markInFlightAsOutcomeUnknown()` at launch turns them terminal, and after that they can be reclaimed. A ledger full of pending records fails closed.
- **`AppleWriteRecord` gained two persisted fields** (`argumentsDigest`, `turnExpiresAt`). No persisted ledger exists yet: `AppleWriteLedgerStore` is S4m-Bridge work, so no migration is needed.

**Verification (MacBook Air, Swift 6.4.2):**

- `swift test --package-path ios --filter AtumChatTests.Apple`: 88 tests (72 → 88), 0 failures.
- `swift test --package-path ios --filter AtumChatTests`: 1,384 tests, 0 failures.
- The four sources pass `swiftc -swift-version 6 -strict-concurrency=complete -warnings-as-errors -typecheck` with exit 0.
- `swift build --build-tests -Xswiftc -strict-concurrency=complete` reports 0 warnings in the eight Apple files.
- `tests.test_app_review_hygiene`: 17/17 OK. `design_lint`: OK. `pre-push-public main HEAD`: see the commit hand-off.

**S4m-Bridge must:**

- pass `aiConsentGranted` (read per request) into the gate facts and into `originHint`;
- pass `turnExpiresAt = ownSend.sentAt + 10 min` to `AppleWriteLedger.begin`;
- call `screenCancel` with the pending admission's `replyUserID` and `replyDeviceID`.
