# AUTH-A1 slice 1 · SDK Matrix login pilot

The `-AtumSDKMatrixLogin` launch argument selects fresh SDK Matrix OAuth in a Debug app. It defaults off and Release builds exclude the opt-in launch path. Existing installs still restore through the ordinary Matrix custody path. The implementation follows `docs/plans/2026-11-30-auth-sdk-oauth-feasibility.md` and the proof described in `spec/native-auth-http/v1/matrix-binding.md`.

## Sign-in and custody

- The pilot first signs in to the independent Atum account and stages its verified grant in the existing private Keychain. The Matrix client uses the pinned homeserver, static public iPhone registration and the existing Apple HTTPS callback presenter. The app preflights homeserver auth metadata against MAS discovery and checks the SDK authorization URL's endpoint, static client, callback, PKCE method, scopes and state before opening the browser. The app validates callback origin, encoded path and supplied issuer. The SDK generates and consumes its own state, verifier and authorization code.
- The SDK opens the existing encrypted store layout for one new installation generation. The app stages the exact SDK pair in Keychain and reads it back before sending the empty `POST /api/matrix/v1/auth/matrix-binding`. The proof decoder accepts exactly the contracted fields and status bodies. Its issuer, account subject, Matrix client, intended device and time window must match. The same Matrix access token must then return the SDK MXID and requested device in Matrix `whoami`. The proof supplies the access-token expiry. The ordinary account `/me` path binds the account before the app reads the actual SDK device keys and promotes custody.
- The SDK delegate's void save never authorizes storage or releases a session. An unexpected save poisons the delegate. A pending ticket cannot resume or commit without proof. The app reads back the staged pair, the proven pair and the ready envelope before exposing the runtime. The existing archive and revocation journal retain exact credentials for offline cleanup. Failure routes to the status screen with Sign out and Retry. Retry uses the same lossless local sign-out path before starting fresh. The two browser legs use the same presenter and existing account grant.
- The pin exchanges the code and uses the bearer for SDK `whoami` before Swift can capture the pair. The app aborts the SDK attempt on failure and invokes SDK logout after callback submission, including when SDK `whoami` fails. When `session()` exposes the pair, the existing journal also revokes both tokens. If the SDK never exposes the pair and logout fails or the process dies first, Swift has no credentials to journal. The pilot needs an installed-device failure rehearsal before rollout. The SDK independently obtains and caches its metadata, so the public preflight and browser URL check do not expose the exact SDK-held token endpoint to Swift.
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

Package tests cover strict success and refusal bodies, both credential headers, an empty request body, issuer/subject/client/device and Matrix user mismatches, staging and proof readback failures, and refresh scope selection. The app test covers an unconfirmed session presented to the void delegate. Local Swift builds were gated on 1.5 GB of free swap. The verification attempt measured 893.69 MiB and skipped the local test build. The hosted lane is the package test and unsigned app build check for this branch. The pilot still needs a signed phone run against a realm with binding enabled.
