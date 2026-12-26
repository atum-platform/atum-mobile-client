# Phone SDK 26.12.17 (`matrix-rust-sdk 0.21.0`)

This pack records the rebased Atum phone patch and immutable upstream source
provenance for the selected `26.12.17-atum.2` distribution:

- upstream `matrix-rust-sdk@997dd25af8db25ae7464a55f9bef20052bfb8185` (`matrix-sdk 0.21.0`)
- upstream `element-hq/matrix-rust-components-swift@26.12.17` (`178508a6f05dba697b008500b82788c464104955`)
- published Atum Swift package `atum-platform/atum-matrix-rust-components-swift@26.12.17-atum.2` (`a315f858275b9889e1f02caf2276921fbeddd601`)
- XCFramework zip SHA-256 `3523cfc0555de6b4dc95703937a3aa9221d3280df23ce75dcc9a7ee5e8cbeeeb`

## What `atum-phone.patch` covers

1. `Room::account_data_raw(event_type)` — cached local room account-data JSON read.
2. `Room::fetch_global_account_data_raw(event_type)` — server-authoritative global account-data JSON read via `client().account().fetch_account_data`.
3. `ATUM_REQUIRED_STATE` (`io.atum.conversation`, `io.atum.app_bot.dm`, `io.atum.founder_chat`) in Room List Service Sliding Sync required state and room subscriptions.
4. Reverse-proxy HTTP `520..=529` classified as `RetryKind::Transient` for send-queue resilience.
5. Sync `Room` send-queue Tokio runtime entry guard (`is_send_queue_enabled` / `enable_send_queue`).

Combined OAuth custody and exchange recovery (`atum-oauth-custody.patch`,
SHA-256 `88380e0c24c68f7e691118cee6f8c9468ef0b451493b0ad0f6c11072f5bc4dbb`)
is applied alongside this patch when building `26.12.17-atum.2` in
`atum-platform/atum-matrix-rust-components-swift`.

## External refresh contract

The producer applies a third patch, `atum-oauth-external-refresh.patch`
(SHA-256 `a8f8ba8f09da8d5421b7033d23c70545fb2b42f5c42ce155dcdb9957e04a515c`).
The [release](https://github.com/atum-platform/atum-matrix-rust-components-swift/releases/tag/26.12.17-atum.2)
uses distribution input `d51565fb3b513241b0157c9f21f6181e50dc1177`.
Its `atum-build-receipt.json` SHA-256 is
`8a887463caf00f79e48dc62fd0f7dfeb0984debb0e7a80d531aa6a9f752d5e3b`.
The phone patch SHA-256 is
`c5bd3ac4a67f224c669dd80478ed3dd7a90f26222f153932f32b251bb99a1ad8`.

The main app installs one `OAuthTokenRefresher` through
`ClientBuilder.setOauthTokenRefresher(refresher:)`. A combined login retains
the pair through the verified admission and custody write. The app then calls
`activateExternalOauthRefresh()` and checks that the SDK holds no refresh
token. Restore and reload supply access-only sessions. Publication binds
the callback to that installation and runtime. Call
`retireExternalOauthRefresh()` synchronously before retiring the client.

On a rejected access token, Rust requests a successor. Swift checks the
installation, identity, journal and rejected bearer, and can return a ready
successor even in the background. Only a foreground app flight can start a
new app exchange. `OIDCGrantRefresh.rotate` owns the lease, pending write,
token request and checked commit. A matching token-endpoint invalid grant
under the lease can return `sessionRejected`. Unavailability throws and
preserves the live account. The extension retains its separate bounded path.

Only a published runtime has an authority that follows custody. Before
publication the legacy domain continuation and the recovery-key operations
still require the exact stored record, unexpired and without a journal. A
rotated record gets a new client, as before this contract. Sign-out leaves
the runtime unpaused until `pause()`, after the second recovery receipt
check, so an unfinished recovery setup can still store its key.

The **refresher must not call authenticated SDK APIs**. That can deadlock
on the SDK refresh lock. Never wait for sync shutdown, sign-out or a
synchronous main-actor hop inside the callback. Deliver terminal events
after the Swift flight settles and recheck the original owner. Do not log
bearers, rejection digests or request bodies.

Run `scripts/test-rc3-combined-oauth.sh` with the Debug test bundle, disposable
simulator UDID and a new result path. All six cases must pass without skips.
For SDK upgrades recheck login, restore, reload, failure mapping, send queues
and retirement. For MAS upgrades recheck lost-response replay semantics.
Rollback reverts the client and package pin together. The persisted envelope
format is unchanged.

## Source verification

This local manifest verifies the phone patch against upstream. The producer
receipt records the two additional OAuth patches and the published binary.


```sh
python3 scripts/prepare-matrix-sdk.py /path/to/new/patched-source \
  --manifest sdk/phone-26.12.17/source.json
```
