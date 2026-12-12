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
