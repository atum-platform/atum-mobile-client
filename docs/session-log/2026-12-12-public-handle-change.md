# 2026-12-12: Settings › Account › Public handle (claim and rename)

- **What changed:** the person can now choose a first public handle or change
  it from Settings › Account. The calls are `GET aliases/current`, a debounced
  `GET aliases/check`, and `POST aliases/claim` or `aliases/rename`, all with no
  `assistantId`. The full design is in
  `docs/ports/account-public-handle-change.md`.
- **Why:** the platform approved public handles in production
  (`spec/public-handles/v1`, 0208 renames). Until now the phone only showed the
  handle.
- **Decisions:**
  - Reused the assistant editor's patterns, copy and `aliasChange` transport.
  - Added person-only request types so no owner or target can be sent.
  - A rename's cooldown is separated from check budgets by
    `details.reason == alias_rename_too_soon`.
  - A change with no known answer keeps its request ID and body for resend.
  - Live state updates through `VerifiedHandleStore.adoptOwnHandle`, which is
    scoped to the bound account.
- **Verified:** Swift parse checks on all touched files, an AtumChat module
  typecheck and `git diff --check`. Package and app tests are written but not
  run: no builds on the Air or mini in this lane. The selectors are in the
  port note.
- **Next:** the coordinator runs the selectors and an app build, then merges
  alongside #185 (no overlapping hunks).
- Assembled with the photo editor. Forty targeted alias, directory and cache tests passed. Aligned spacing and field radius with the phone kit.

## Review-fix pass (same day)

- **What changed:** a confirmed claim or rename is now written to a per-account
  file before it is sent. It survives navigation and a relaunch, is resent with
  its exact UUID and body only when the person presses Retry, and is cleared on
  a definitive answer or on account deletion. Own-handle reads and changes run
  on one model-level lane, so an editor's answer can't land over a newer one.
  A replayed answer reads `current` fresh instead of being published.
  `VerifiedHandleStore` holds background own reads while a change is out.
  Photo upload and removal run in order, so an earlier upload can't undo a
  later removal. Refresh after a failed availability check asks about the
  same handle again.
- **Why:** these were the cross-family review's blockers on the assembled branch
  at `234eda82`.
- **Decisions:** the logic lives in the model (`AccountHandleChanges`,
  `AccountWriteLane`), not in the editor's `@State`, so it outlives any one
  editor. The file store is modelled on `LiveListingHireStore`. Sign-out keeps
  the kept change, because the answer is still owed to that account. A failed
  file removal at deletion is logged and does not hold sign-out (the file has
  no secret).
- **Verified:** `VerifiedHandleStoreTests` (23) and `AccountHandleChangesTests`
  (11) passed as standalone `xctest` bundles (details in the port note).
  Touched files were parse-checked and `git diff --check` was clean. No app
  build, simulator or production action was run.
- **Next:** the coordinator's app build and test run with the selectors in the
  port note.
- A 401 can precede directory replay. Keep the same confirmed request through authentication failure, and preserve failed availability checks when Refresh is tapped during a server pause. All 12 standalone account-ordering tests passed, including lost response → 401 → relaunch → same UUID/body.
