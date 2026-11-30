# AUTH-A1 slice 1 · SDK Matrix login pilot

The Debug-only `-AtumSDKMatrixLogin` launch argument selects the pilot entry point. AUTH-A3b opens browser admission with the SDK exchange journal described below. Flag-off sign-in and existing installs use the ordinary Matrix custody path. The candidate flow follows `docs/plans/2026-11-30-auth-sdk-oauth-feasibility.md` and the proof described in `spec/native-auth-http/v1/matrix-binding.md`.

## Sign-in and custody

- The pilot first signs in to the independent Atum account and stages its verified grant in the existing private Keychain. The Matrix client uses the pinned homeserver, static public iPhone registration and the existing Apple HTTPS callback presenter. The app preflights homeserver auth metadata against MAS discovery and checks the SDK authorization URL's endpoint, static client, callback, PKCE method, scopes and state before opening the browser. The app validates callback origin, encoded path and supplied issuer. The SDK generates and consumes its own state, verifier and authorization code.
- The SDK opens the existing encrypted store layout for one new installation generation. The app stages the exact SDK pair in Keychain and reads it back before sending the empty `POST /api/matrix/v1/auth/matrix-binding`. The A1 proof decoder originally admitted only the contracted fields and status bodies. Its issuer, account subject, Matrix client, intended device and time window must match. The same Matrix access token must then return the SDK MXID and requested device in Matrix `whoami`. The proof supplies the access-token expiry. The ordinary account `/me` path binds the account before the app reads the actual SDK device keys and promotes custody.
- The SDK delegate's void save never authorizes storage or releases a session. An unexpected save poisons the delegate. A pending ticket cannot resume or commit without proof. The app reads back the staged pair, the proven pair and the ready envelope before exposing the runtime. The existing archive and revocation journal retain exact credentials for offline cleanup. Failure routes to the status screen with Sign out and Retry. Retry uses the same lossless local sign-out path before starting fresh. The two browser legs use the same presenter and existing account grant.
- A1 kept admission closed pending an OAuth exchange bridge. Its SDK pin lacked fallible cleanup custody before its first authenticated operation and verification of its cached secret-bearing endpoints. The pilot removed the original direct SDK callback exchange and SDK logout calls.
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

## AUTH-A3 phone integration

- The Xcode project and SwiftPM lock pin [SDK release 26.10.15-atum.3-rc1](https://github.com/atum-platform/atum-matrix-rust-components-swift/releases/tag/26.10.15-atum.3-rc1) at `b79c41cc668edc8fec0646593595b34c71a03352`. Its arm64 device and simulator bundle contains the fallible Swift custody callback. XcodeGen produced the new package revision. The tracked project carries that generated revision with its existing target membership and object IDs.
- The pilot calls `loginWithOauthCallbackWithCustody` with the saved issuer, authorization, token and revocation endpoints. The SDK compares all four strings with its saved state before the POST and refuses redirects. The endpoint gate from review round 1 is resolved.
- The callback creates an attempt-keyed, cleanup-only record in the private ThisDeviceOnly Keychain journal. It requires exact byte readback and rechecks the installation marker before returning. Swift reports `CustodyFailed` when insertion, readback or the installation check fails. The SDK then leaves session tokens uninstalled. The app matches the returned SDK session to the staged pair before proving or promoting it.
- The revocation drain skips held records during admission. On return or relaunch, reconciliation retires a held record if its generation and exact pair match a ready SDK envelope. Absent or uncommitted custody releases the held record for revocation. Unreadable or conflicting ready custody keeps it held. The SDK cohort's envelope retains the validated revocation endpoint through refresh and archive. Cleanup retries require the same endpoint and use the existing redirect-denying transport.
- `-AtumSDKMatrixLogin` still stops before discovery, either browser and installation creation. MAS has yet to implement attempt-bound cleanup for an issuance committed before the phone receives and durably stores the pair. The known-pair journal can recover only credentials that reached Keychain. MAS recovery and the lost-response and crash checks remain prerequisites for opening the pilot.

The slice removes zero handwritten legacy authorization or exchange lines. The 115 inventory lines in the first Deletions table still serve the flag-off path. These cover the legacy grant and exchange wrapper, Matrix-specific authorization scopes and device projection, pre-SDK `whoami`, the grant-to-prepared path, and the legacy preparation and cleanup call sites. The placeholder SDK exchange closure and its in-memory issuance handoff were replaced by the custody API.

The phone fixtures cover a failed Keychain add, a mismatched readback, an endpoint mismatch against the RC binary with zero callback requests, held and ready custody reconciliation, and explicit flag-off sign-in through the legacy #126 fixture. The package checks exercise restart and a changed revocation endpoint. [The RC's hosted Rust tests](https://github.com/atum-platform/atum-matrix-rust-components-swift/actions/runs/46392797295) cover all four endpoint comparisons, redirect refusal and a rejected custody callback with no installed tokens or authenticated requests. The previous phone lane's Swift diagnostic in the session delegate was addressed by qualifying the fields in its locked read. Debug and Release Swift parsing passed once the Mac had 1,586.56 MiB of free swap. The hosted lane check builds the unsigned phone app and runs the focused package and simulator tests for this commit.

## AUTH-A3b exchange recovery

The app, notification extension and other Xcode targets resolve the same SDK revision, `60db161abd5fce4c768dcdec2881db1a16c87dce`. The release manifest pins the XCFramework SHA-256 `c5a49dd643423151cef826218fbbd0abbe255230c019e41b0d5d6973d7515c52`. The Rust SDK owns code exchange, the pre-POST journal callback, replay timing, pinned endpoint comparison and token installation order. [rc2 release](https://github.com/atum-platform/atum-matrix-rust-components-swift/releases/tag/26.10.15-atum.3-rc2) · [Release manifest](https://github.com/atum-platform/atum-matrix-rust-components-swift/blob/60db161abd5fce4c768dcdec2881db1a16c87dce/Package.swift) · [Recovery implementation and Rust tests](https://github.com/atum-platform/atum-matrix-rust-components-swift/blob/60db161abd5fce4c768dcdec2881db1a16c87dce/patches/atum-oauth-custody.patch)

- The SDK writes one pending exchange through `OAuthExchangeJournal`; Swift binds that record to the exact installation and attempt. The record uses the same main-app-only access group, data-protection Keychain and `WhenUnlockedThisDeviceOnly` class as A3's issued-pair revocation journal. The app checks exact byte readback after insert or update and confirms absence after delete. The SDK aborts if custody fails. The NSE and share extension continue to use their existing session and App Group boundaries. The journal and SDK registration decoders accept additional fields. The account binding parser accepts additional noncredential fields while continuing to reject duplicate required facts and validate the required values.
- Launch checks the exchange before ordinary session restore or Welcome, even when pilot admission is off. A known staged pair takes precedence over replay and goes through the existing ready-custody reconciliation and revocation path. A pending exchange with the current marker goes to `recoverLostOauthExchange` on a fresh in-memory SDK client. The app supplies the independently discovered and verified token endpoint, the configured Matrix client and the fixed callback URI. The pending attempt stays fenced from a separate known-pair drain during this work.
- The app uses a successful replay for cleanup. Its temporary SDK client has no admitted encrypted store or recoverable proof for the independently staged Atum account grant. The app queues the recovered Matrix pair for the existing revocation drain, opens the status screen, and offers a fresh sign-in through Try again. `freshSignInRequired` also opens that screen and requires an explicit fresh attempt after the local sign-out archive. `deferred`, `unresolved`, an unreadable journal and a replay failure keep the status actions available. Try again reloads the current record and lets the SDK decide whether to replay. Sign out archives local custody and clears the abandoned exchange after archiving. Ordinary ready sessions and AUTH-F2 domain refresh and grant revocation use their existing paths.
- `createFromSDK` passes configured `additionalScopes` to `urlForOauth` and checks the same set alongside the SDK's Matrix API and device scopes. This slice uses the existing Matrix client and `openid`. AUTH-1B can supply client `01MDQW96M08CJ0D1ZS9C69PAMX` and `additionalScopes: ["openid", "urn:atum:account"]` when it changes the admissions contract. The Release build has no pilot sign-in entry point.

This slice deletes `requireSDKLostResponseRecovery`, its unconditional pre-browser failure call, the `lostResponseRecoveryUnavailable` error and diagnostic branch, and the gate-only AppTest scenario. It replaces the pilot's custody-only exchange call with the SDK's journaled API and removes the fixed three-scope URL guard and closed SDK registration dictionary check. The proof parser replaces the exact object-field and total-key-count checks with typed required fields and duplicate checks for those facts. The legacy flag-off fresh sign-in remains the rollback path, including the 115 lines identified above.

The rc2 SDK spaces recovery by at least 180 seconds after the last armed exchange and stops automated replay for a record aged six days. Stock MAS 1.24 expires unused codes at ten minutes and terminates the linked session for reuse past its 20-second grace. A commit delayed beyond the SDK's allowance can make HTTP 400 `invalid_grant` ambiguous. If the cleanup response is lost, a later HTTP 500 leaves the journal pending. Local Sign out can abandon such an attempt and reach Welcome. It cannot establish whether MAS retired a session whose tokens never reached the phone.

The focused auth fixtures exercise rc2 journal write refusal before the exchange, add and readback failures, record reload and clear, pending outcome mapping, ambiguous invalid grant, the SDK error delivered to Swift for a 500 replay, updated retry timestamps, staged custody and corrupt storage. Every settled recovery case exercises the status Sign out action. The SDK's Rust suite covers the actual HTTP 500 response. Local simulator and device verification are tracked below.

### AUTH-A3b local verification

- The downloaded rc2 XCFramework SHA-256 matches the release manifest. XcodeGen generated the new source membership and SDK revision. The tracked Xcode project retains the existing target IDs and unrelated settings. `plutil -lint ios/AtumMobile.xcodeproj/project.pbxproj` exited 0.
- Debug and Release Swift parsing, `git diff --check`, `python3 scripts/design_lint.py`, `python3 scripts/verify-native-auth-fixtures.py` and `python3 -m unittest tests.test_copy_keys_in_pin` exited 0. Fixture provenance covered 24 HTTP responses and the copy-key suite ran eight tests.
- The host binding smoke check exercised additive success and refusal fields and duplicate required fields, including escaped keys. The host journal smoke check used the production Swift store, the rc2 exchange record and injected Keychain operations to verify protection attributes, rejected readback, reload, timestamp update, stale-attempt rejection and verified deletion. Both exited 0.
- `python3 scripts/public_guard.py --base origin/main --head HEAD` exited 0 on the implementation commit.
- The unsigned Debug build-for-testing resolved SDK revision `60db161abd5fce4c768dcdec2881db1a16c87dce` and exited 0. The state-test scheme built the app, extension targets and AppTests.

```sh
TMPDIR=/Volumes/AtumTestFlight/tmp lockf -k /Volumes/AtumTestFlight/.heavy-build.lock \
  xcodebuild -project ios/AtumMobile.xcodeproj -scheme AtumMobileStateTests \
  -configuration Debug -destination 'platform=iOS Simulator,id=CB24FAE2-75F9-4E19-A856-0F5A9F036C0B' \
  -destination-timeout 60 -derivedDataPath /Volumes/AtumTestFlight/auth-a3b/dd \
  -clonedSourcePackagesDirPath /Volumes/AtumTestFlight/auth-a3b/spm -jobs 2 \
  CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO build-for-testing
```

The focused `test-without-building` run used the same lock, simulator, DerivedData, SDK checkout and two-job limit. `/bin/zsh /Volumes/AtumTestFlight/auth-a3b/focused-auth-tests.zsh` exited 0 with 13 selected `MatrixSecurityTests` passing. Coverage included the rc2 callback refusing a failed journal write before session installation, recovery and status actions, and the inherited domain refresh and sign-out cases. The exact XCTest selectors are recorded in `/Volumes/AtumTestFlight/auth-a3b/focused-auth-tests.log`. Live MAS and physical-device browser acceptance remain pending.

## AUTH-A3b review r1 (Opus, 1 Dec): MERGE, P3 dispositions

- **P3-2 fixed (coordinator).** Try again on the can't-connect screen could silently do nothing when the fresh
  sign-in's sign-out needed the unsaved-recovery-key confirmation. `retryFromStatus()` now returns `true` on that
  `.failed` result and the status screen opens the existing sign-out confirmation (`beginStatusSignOut`).
- **P3-1 accepted risk.** If MAS issued a token pair whose response was lost before `stage()` saved it, recovery
  reports `unresolved`; a Sign out then discards the code and verifier, so that orphan Matrix session/device is never
  revoked from the phone. The user is never stuck. Follow-up: one best-effort recovery call before `discard()`.
- **P3-3 deferred (DEBUG pilot only).** Cancelling the browser in the pilot shows can't-connect instead of Welcome.
  Fix before the pilot flag turns on: on `.cancelled` with an empty journal, clean up and return to `.signedOut`.
- **P3-4 accepted.** Release now reads the exchange journal before the marker; a Keychain error there lands on
  can't-connect (Try again / Sign out) instead of continuing. Only likely after a DEBUG pilot build ran on the device.
- **Merge condition:** the Matrix Rust SDK rc2 repin touches every Release Matrix path (sync, crypto, refresh): hosted
  lane check + PR CI green on the current head, then a TestFlight sign-out → sign-in check before release.

## AUTH-1B combined iPhone grant

The existing `-AtumSDKMatrixLogin` Debug pilot selects the combined iPhone registration. Flag-off fresh sign-in and Release use the existing Matrix and Atum account registrations. A Debug build can reopen an existing combined session after the launch argument is removed. Release can replay its cleanup journal or archive its stranded custody without opening a combined session.

Shell `/me` establishes the subject, then Matrix binding and `whoami` check the issuer, subject, combined client, expiry, SDK user and exact requested device. The binding POST sends only the combined bearer. The pilot requires the platform's binding endpoint because it supplies the admitted access-token expiry. The active Matrix record is the only usable credential pair. Shell and Drive read that record on demand, including after a Matrix or notification-extension refresh. The account identity is re-established from `/me` on bootstrap. A definitive resource 401 opens the status screen without starting a domain-only authorization or a separate refresh.

Sign-out revokes the pair through the existing durable MAS cleanup journal. Offline cleanup can continue after the phone reaches Welcome. A recovery-preserving sign-out also removes the combined access and refresh tokens from the history archive after the journal takes ownership. The archive retains the encrypted store's passphrase.

The rc2 SDK owns the authorization state, PKCE challenge and verifier, code exchange, and issued-pair journal. Its request adds both `openid` and `urn:atum:account` because this pin supplies only the Matrix API and device scopes. The phone validates the exact scope set and puts it in contract order while preserving the other encoded parameters. The combined browser always requests `prompt=select_account`, omits `login_hint`, and uses a fresh ephemeral session, including the first login and each login after sign-out.

The platform contract lists an OIDC nonce. The pinned rc2 SDK uses its OAuth code builder, which generates state and S256 PKCE and exposes no nonce input or verification seam. The phone uses the pinned bearer proofs above for admission. Resolve that contract discrepancy before activation. [Pinned Rust OAuth code builder](https://github.com/matrix-org/matrix-rust-sdk/blob/97a1589b70bd122c1d66e0d68ea008d8554076a5/crates/matrix-sdk/src/authentication/oauth/auth_code_builder.rs#L135-L166).

The broader bearer reaches the notification extension through existing Matrix custody. The rc2 lost-response risk still applies when MAS issues a pair that never reaches the phone. Keep the server audience disabled pending hosted app-unit checks and an installed-phone check against the disposable MAS realm covering the S256 exchange, one system browser handoff, account choice, Drive and Shell admission, refresh, and revocation.
