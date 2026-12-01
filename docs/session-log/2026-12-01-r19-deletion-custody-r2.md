# R19 deletion replay custody, round 2, 2026-12-01

Branch `fix/r19-deletion-custody-r2` from `origin/feat/r19-integration`
`479b8542`. This round answers the cross-family review of `479b8542`, which
found that replay custody could still be lost (App Store 5.1.1(v), in-app
deletion). It follows Fix 2 in
`2026-12-01-r19-commerce-deletion-fix.md`. This lane changed only the
account-deletion files. The consent and chat files belong to the parallel
lane and were not touched.

## Findings and fixes

1. **A failed Keychain save still allowed the first POST.**
   `AccountDeletionFlow.confirm()` now requires durable custody whenever
   custody and an account ID are configured. If the save throws, or the
   channel has no bearer to keep, nothing is sent: the extra grant is
   discarded and the step becomes `.refused(.failed)`. The signed-in sheet
   shows that state as "Deletion wasn't requested. Nothing was changed. Try
   again." It now adds the privacy contact line and still offers a fresh
   confirm.
2. **A single pending slot.** `AccountDeletionPendingKeychain` stores one
   item per account and request. The item's account attribute is
   `request.<sha256(accountID ‖ 0 ‖ body)>`, and the body carries the
   idempotency key. `AccountDeletionPendingCustody` is now
   `save` / `loadAll` (newest first) / `remove(_:)` (matching request only),
   plus `live(at:)`, which drops expired records. The items keep the same
   pattern: this device only, after first unlock, never synchronised.
   `remove` matches by decoded content, so an item that an earlier build
   wrote to the shared `request` slot is still cleared.
3. **A failed receipt save still cleared custody.** On a `202`, the flow and
   the signed-out replay remove the matching record only after the receipt
   has been saved. If that save fails, the step is still `accepted` (the
   request stands and the app signs out), and the welcome entry's replay
   later recovers a receipt.
4. **Age is checked at replay time.** `retry()` and
   `AccountDeletionPendingReplay.replay` check the request's 30-day age
   again before sending. An expired request is removed and not sent, and
   the screen shows "not requested" with the privacy contact (the existing
   replay-sheet `.refused` state, and `.refused(.failed)` in the signed-in
   sheet).

Sign-in is never blocked. The welcome entry stays an overlay button, and
after closing the replay sheet it offers the next live record, if any.
Scripted hosts still pass `custody: nil`.

## Tests added (`AccountDeletionReplayCustodyTests`)

- `testNothingIsSentWithoutDurableCustody`
- `testEachAccountKeepsItsOwnRecord`
- `testRequestsForTheSameAccountAreSeparateRecords`
- `testKeychainSlotsArePerAccountAndRequest`
- `testFailedReceiptSaveKeepsTheReplay`
- `testHeldRequestPastItsAgeIsDroppedAtReplayTime`

The existing tests use a multi-record `MemoryCustody`.

## Verification

- `swift test` and xcodebuild were **not run**: swap use was about 8.7 GB,
  above the 6 GB limit. `xcrun swiftc -parse` passed on all four changed
  Swift files.
- `python3 scripts/design_lint.py` and
  `python3 scripts/public_guard.py --base origin/main --head HEAD`: see the
  commit's handoff.

## Still owed

The first compile happens in the hosted lane check. Its
`swift_filter` is `AccountDeletionReplayCustodyTests|AccountDeletionFlowTests|AccountDeletionTests`,
and the app build covers `DeleteAccountRequestSheet.swift`.

## Coordinator fix (hosted lane check 46678609585)

`DeleteAccountRequestSheet.swift:670`: inside `else if let pending`, the
`onClose` closure assigned to the shadowed `let pending`. It now uses
`self.receipt` / `self.pending` (the `@State`). No behaviour change.
