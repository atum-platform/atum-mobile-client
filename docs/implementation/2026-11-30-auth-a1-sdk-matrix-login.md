# AUTH-A1 slice 1 · SDK Matrix login pilot

The Debug-only `-AtumSDKMatrixLogin` launch argument selects the pilot entry point. With the current SDK pin, that entry point stops at preflight before discovery, either browser, or installation writes. Flag-off sign-in and existing installs use the ordinary Matrix custody path. The candidate flow follows `docs/plans/2026-11-30-auth-sdk-oauth-feasibility.md` and the proof described in `spec/native-auth-http/v1/matrix-binding.md`.

## Sign-in and custody

- The pilot first signs in to the independent Atum account and stages its verified grant in the existing private Keychain. The Matrix client uses the pinned homeserver, static public iPhone registration and the existing Apple HTTPS callback presenter. The app preflights homeserver auth metadata against MAS discovery and checks the SDK authorization URL's endpoint, static client, callback, PKCE method, scopes and state before opening the browser. The app validates callback origin, encoded path and supplied issuer. The SDK generates and consumes its own state, verifier and authorization code.
- The SDK opens the existing encrypted store layout for one new installation generation. The app stages the exact SDK pair in Keychain and reads it back before sending the empty `POST /api/matrix/v1/auth/matrix-binding`. The proof decoder accepts exactly the contracted fields and status bodies. Its issuer, account subject, Matrix client, intended device and time window must match. The same Matrix access token must then return the SDK MXID and requested device in Matrix `whoami`. The proof supplies the access-token expiry. The ordinary account `/me` path binds the account before the app reads the actual SDK device keys and promotes custody.
- The SDK delegate's void save never authorizes storage or releases a session. An unexpected save poisons the delegate. A pending ticket cannot resume or commit without proof. The app reads back the staged pair, the proven pair and the ready envelope before exposing the runtime. The existing archive and revocation journal retain exact credentials for offline cleanup. Failure routes to the status screen with Sign out and Retry. Retry uses the same lossless local sign-out path before starting fresh. The two browser legs use the same presenter and existing account grant.
- Admission requires an OAuth exchange bridge. The pinned SDK exposes neither fallible cleanup custody before its first authenticated operation nor verification of its cached secret-bearing endpoints. The app has removed both direct SDK callback exchange and SDK logout from the pilot.
- The app and notification extension keep the existing Matrix refresh owner, lease, journal and write/readback. The custody envelope adds an optional marker so the same writer checks the stable SDK scopes for this cohort and the original MSC2967 scopes for earlier grants. Turning the flag off stops new SDK grants. A build with this compatibility change remains the rollback target for pilot sessions. SDK refresh, proactive refresh, notification SDK ownership and teardown fencing belong to later slices.

## Deletions

These are the baseline ranges from `docs/plans/2026-11-30-auth-native-inventory.md`. The first table lists the old fresh Matrix authorization pieces that can leave after the pilot proves cleanup and closes fresh-login rollback. Shared account exchange, Matrix `whoami` field validation, store layout, readback and manual refresh still serve the active paths.

| Range | Lines | Code eligible after rollback |
| --- | ---: | --- |
| `ios/Sources/AtumNativeAPI/OIDCSignIn.swift:3–13,53–72` | 31 | Legacy grant result, browser orchestration and grant exchange call |
| `ios/Sources/AtumNativeAPI/OIDCFlow.swift:72,77,111–114` | 6 | Matrix-only `.matrix` case on line 72, device projection and MSC2967 authorization URL branch |
| `ios/Sources/AtumNativeAPI/MASHTTP.swift:103–116` | 14 | Matrix-only pre-SDK `whoami` wrapper |
| `ios/Sources/AtumNativeAPI/MatrixCustody.swift:15–22,69–100` | 40 | Legacy signed-grant receipt and grant-to-prepared entry point |
| `ios/App/LiveAppModel.swift:5719–5728,5772–5774,5784–5790,5830–5833` | 24 | Legacy runtime preparation and pre-admission grant disposal call sites in the inventory's `signIn()` range |

The slice removes six fixture-only adapters, 69 inventory lines. The account contract and binding fact decoders, 79 lines, moved to the test target.

| Range | Lines | Replacement coverage |
| --- | ---: | --- |
| `ios/Sources/AtumNativeAPI/OIDCSignIn.swift:74–82` | 9 | Real prepared-to-ready Matrix ticket followed by domain authorization |
| `ios/Sources/AtumNativeAPI/OIDCFlow.swift:78–80` | 3 | Authenticated `whoami` and custody mismatch tests |
| `ios/Sources/AtumNativeAPI/OIDCIdentity.swift:196–224` | 29 | Ready-ticket checks, account pending binding and `/me` reconciliation |
| `ios/Sources/AtumNativeAPI/OIDCDomainKeychain.swift:263–277,330–337` | 23 | Real `stageBinding`, `completeBinding` and archive replay |
| `ios/Sources/AtumNativeAPI/MASHTTP.swift:120–124` | 5 | Staging rejects a Matrix bearer as account authority |
| `ios/Sources/AtumNativeAPI/OIDCContract.swift:1–56` and `ios/Sources/AtumNativeAPI/OIDCIdentity.swift:228–250` | 79 moved | Existing fixture coverage in `ios/Tests/OIDCContract.swift` |

## Verification

Package tests cover strict success and refusal bodies, both credential headers, an empty request body, issuer/subject/client/device and Matrix user mismatches, staging and proof readback failures, and refresh scope selection. The ready-write test forces the first Keychain read to fail, then creates a fresh store owner against the same Keychain and restores the exact pair. The app fixtures exercise the production gate, cancellation, all four binding refusals, a Matrix `whoami` mismatch, failed RFC 7009 revocation, foreground activation, and the real status Retry and Sign out actions. The hosted lane runs the package filter and builds the unsigned Debug app and tests. Its empty `app_tests` input skips simulator execution. The previous hosted run caught a fixture that expected storage unavailability for a simulated Keychain lock. The test now expects the reader's existing `keychainLocked` error. Local Swift tests were skipped with 1,199.62 MiB of swap free against the 1.5 GB threshold. Debug and Release Swift parser checks and `git diff --check` passed.

## Review round 1

| Finding | Disposition |
| --- | --- |
| P1 · Issued credentials can escape cleanup | **Gated.** The pinned `Client.loginWithOauthCallback` bundles code exchange, token installation, `whoami` and encryption. Its session delegate cannot veto the spend or supply a pair before `whoami`. The entry point requires the exchange bridge below before it starts either browser. |
| P1 · Unvalidated SDK OAuth endpoints | **Gated.** The generated FFI exposes the authorization URL, while Rust reads the token URI from its own saved metadata and rediscovers revocation metadata for logout. The app no longer calls those SDK methods. The bridge must enforce exact metadata and reject redirects before this gate can open. |
| P1 · Foreground relaunch | **Fixed.** Foreground can request bootstrap only. A fenced pre-ready failure requires the explicit status Retry action, which first uses the existing local sign-out archive. |
| P1 · Ready custody revoked after a read failure | **Fixed.** `commitPrepared(onReadyWrite:)` transfers ownership before readback. A later failure routes Retry to bootstrap and skips revocation. An ambiguous commit also goes to bootstrap unless a fresh read proves the exact prepared ticket is still current. |
| P2 · Escape actions wait on logout | **Fixed.** The failed runtime fences its delegate synchronously and schedules local SDK teardown. The model journals the exact issued pair, publishes the status actions, and starts asynchronous MAS revocation. MAS bounds each POST to an eight-second resource timeout and checkpoints each acknowledged token. A failed POST preserves the outstanding token for replay. |
| P2 · Raw SDK errors at the runtime boundary | **Fixed.** Client build, OAuth URL, exchange and session reads return closed pilot error codes or cancellation. Teardown errors stay within the runtime. |

The status screen's common Retry handler now calls the explicit model action. With the flag off, that action forwards to the original bootstrap retry. The legacy runtime, custody, transport and sign-out implementations are unchanged by this review round.

### Follow-up in the SDK fork and MAS

Work from Rust revision `97a1589b70bd122c1d66e0d68ea008d8554076a5` and regenerate the fork's `Sources/MatrixRustSDK/matrix_sdk_ffi.swift` and XCFramework together. The [pinned Rust OAuth implementation](https://github.com/matrix-org/matrix-rust-sdk/blob/97a1589b70bd122c1d66e0d68ea008d8554076a5/crates/matrix-sdk/src/authentication/oauth/mod.rs#L976-L1098) and [generated Swift interface](https://github.com/atum-platform/atum-matrix-rust-components-swift/blob/66c18d378d44d9ad61946f08b926514cccb14fb5/Sources/MatrixRustSDK/matrix_sdk_ffi.swift) establish the current boundary.

1. In `bindings/matrix-sdk-ffi/src/client.rs`, add `async fn login_with_oauth_callback_with_custody(&self, callback_url: String, endpoints: OAuthValidatedEndpoints, attempt_id: String, custody: Arc<dyn OAuthIssuedTokenCustody>) -> Result<(), OAuthError>`. Export a UniFFI record `OAuthValidatedEndpoints { issuer, authorization_endpoint, token_endpoint, revocation_endpoint }` with string fields and a fallible callback `async fn OAuthIssuedTokenCustody::stage(&self, attempt_id: String, access_token: String, refresh_token: Option<String>) -> Result<(), OAuthError>`. Use a closed error for custody failure. Keep the existing FFI entry point for other consumers.
2. In `crates/matrix-sdk/src/authentication/oauth/mod.rs`, add `OAuth::finish_login_with_custody` and pass the verified endpoints, attempt ID and callback into `finish_authorization`. Compare all endpoint strings against the exact saved metadata for the consumed state before sending the POST. Use the validated token URI with a redirect-denying HTTP client. Immediately after response decoding, await the Swift write and readback of a private cleanup-only record through the callback, then call `set_session_tokens` and `load_session`. A callback error stops token installation, `whoami`, and encryption. Swift uses the recorded validated revocation endpoint on replay and refuses changed metadata and redirects. Keep the record fenced from draining during admission and reconcile it with the exact ready envelope before deciding whether to discard or revoke it.
3. A server-issued pair can be lost before Rust reads its response. Before dispatch, durably record the attempt ID and validated endpoint. MAS needs an exchange attempt ID bound to the client and the authorized PKCE spend, with an authenticated way to revoke that attempt's issued grant family after a response loss or a crash before custody readback. Plain retry of the authorization code cannot establish that cleanup happened. Exercise a dropped successful response, crash before the callback, failed custody write/readback, wrong endpoint, and redirect. Verify early failures make no authenticated SDK calls and the orphaned grant family is revoked on recovery. Keep the app gate closed until both the SDK hook and this server recovery path are verified.
