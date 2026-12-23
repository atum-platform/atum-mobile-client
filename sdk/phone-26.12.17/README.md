# Phone SDK 26.12.17 (`matrix-rust-sdk 0.21.0`)

This pack records the rebased Atum phone patch and immutable upstream source
provenance for the selected `26.12.17-atum.1` distribution:

- upstream `matrix-rust-sdk@997dd25af8db25ae7464a55f9bef20052bfb8185` (`matrix-sdk 0.21.0`)
- upstream `element-hq/matrix-rust-components-swift@26.12.17` (`178508a6f05dba697b008500b82788c464104955`)
- published Atum Swift package `atum-platform/atum-matrix-rust-components-swift@26.12.17-atum.1` (`0885b34b7964f7899cfc3ee2dd32d76c30eedc06`)
- XCFramework zip SHA-256 `4bef13e8a23978146b1126d92a1987bb082b4376034ecb179004831393f66519`

## What `atum-phone.patch` covers

1. `Room::account_data_raw(event_type)` — cached local room account-data JSON read.
2. `Room::fetch_global_account_data_raw(event_type)` — server-authoritative global account-data JSON read via `client().account().fetch_account_data`.
3. `ATUM_REQUIRED_STATE` (`io.atum.conversation`, `io.atum.app_bot.dm`, `io.atum.founder_chat`) in Room List Service Sliding Sync required state and room subscriptions.
4. Reverse-proxy HTTP `520..=529` classified as `RetryKind::Transient` for send-queue resilience.
5. Sync `Room` send-queue Tokio runtime entry guard (`is_send_queue_enabled` / `enable_send_queue`).

Combined OAuth custody and exchange recovery (`atum-oauth-custody.patch`,
SHA-256 `88380e0c24c68f7e691118cee6f8c9468ef0b451493b0ad0f6c11072f5bc4dbb`)
is applied alongside this patch when building `26.12.17-atum.1` in
`atum-platform/atum-matrix-rust-components-swift`.

## Source verification

```sh
python3 scripts/prepare-matrix-sdk.py /path/to/new/patched-source \
  --manifest sdk/phone-26.12.17/source.json
```
