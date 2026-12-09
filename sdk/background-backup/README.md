# Background backup test packs

These Apache-2.0 SDK patches are unselected. Apply the custody, lease-fence,
lease-binding, live-lease, protected-tasks and publication-cancellation chain
to the pinned upstream revision. The baseline branch applies baseline.patch;
the correction branch independently applies operation.patch then renewal.patch.
Do not apply operation.patch on top of baseline.patch.

`public-acceptance.json` binds the public patch hashes and source postimages
to Cargo 1.96.0 acceptance: one stale-ack baseline test, four operation/renewal
tests and fifteen upstream backup controls passed using encrypted SQLite and
loopback MockServer HTTP. The room keys are fresh synthetic v1 exported Megolm
fixtures, generated with scripts/public-megolm-fixture.

Run `cargo test --locked -j 2 -p matrix-sdk --no-default-features --features
e2e-encryption,bundled-sqlite --lib` with the selectors recorded in the receipt.
This is source/test acceptance only. It does not select a runtime SDK, prove
physical iOS/NSE behavior or grant release authority. Historical private logs
and reviews do not establish acceptance of these public bytes.

## Retired chain packs (2026-12-09, `M-C6`)

The lease-fence, lease-binding, live-lease, protected-tasks,
publication-cancellation, longpoll-ownership and operation-handoff packs were
removed from `sdk/` because no build, CI job, test or the selected
`26.10.15-atum.3-rc3` pin reads them. Their paths in `source.json` and
`public-acceptance.json` are kept unchanged so the recorded hashes stay valid.
Retrieve the exact bytes from commit `f97017b3d747e4c91e09528b8e3f551448cc9ea0`,
for example `git show f97017b3:sdk/lease-fence/atomic-writer.patch`. This pack
stays because the public client CI job reads `baseline.patch` and
`operation.patch` through `scripts/public-megolm-fixture/verify.cjs`.
