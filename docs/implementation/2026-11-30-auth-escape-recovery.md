# Phone authentication recovery after AUTH-H1

This change builds on the AUTH-H1 hotfix from PR #126. It covers audit findings F2, F4 and F8.

## Behavior

- Domain Retry, failed domain authorization cleanup and local sign-out use the same exact-generation Keychain relabel operation. The inventory uses attributes, and the move preserves the item bytes and protection class. A failed domain delivery can also be journaled directly in the private archive when active storage never accepted it. Ready unbound grants with an attributable generation, issuer and client can replay revocation after restart. An HTTP failure or a lost acknowledgement leaves the record pending. Both RFC 7009 token requests can be repeated, and only an acknowledged, unchanged item is deleted. Bound, malformed and weakly protected records remain archived.
- Bootstrap inventories the local installation before discovery. Welcome loads missing discovery metadata on Continue and checks local custody again before the browser and before device creation. A late survivor routes to existing recovery actions. Sign out and Sign In Again can archive a malformed marker, orphan recovery root or an interrupted sign-out journal offline. Recovery takes the Matrix runtime out of service before moving the active records. The encrypted SDK store stays with its old generation, and recovery keys and receipts keep their original attribution. A failed archive returns to the status screen with Retry and Sign out. Keychain and filesystem refusal still require local storage to become writable.
- Both sign-in notices carry closed distinctions for cancellation, provider refusal, throttling, transport, schema and storage. The existing screens map these to their existing copy. MAS parses only bounded, allowlisted token endpoint errors. Retry-After accepts delta seconds or an HTTP date and is clamped to 1–300 seconds with a 30-second fallback. Release unified logging under `com.atum.mobile` / `session` records fixed phase and outcome strings for Matrix and domain sign-in, discovery, token exchange, JWKS, identity reads, refresh, pending revoke and local recovery.
- Initial domain cleanup rechecks the active app installation and on-disk marker before install and binding. Sign-out fences that check before suspension. A stale browser callback can enter independently replayable cleanup without reinstalling active custody. Pending replay respects provider throttling and lets later records proceed after an item-level refusal.

Existing Account sign-out uses its S6 transaction and its existing confirmed teardown semantics. The lossless status and Start over actions archive encrypted history. Ordinary MAS sign-out revocation and refresh-token rotation are handled by the parallel workstream.

## Upstream behavior

Element X explicitly aborts pending SDK authorization on user cancellation, restores navigation on failed authorization and separates scoped session removal from SDK logout. Atum adopts those behaviors through its existing presenter, session checks and lossless archive. The referenced Element X iOS revision is AGPL v3 and was used as a behavioral reference. [Element X presenter](https://github.com/element-hq/element-x-ios/blob/0d44399dc25d469677b5a495eba693430efa0e78/ElementX/Sources/Screens/Authentication/OAuthAuthenticationPresenter.swift#L89-L119) · [Session manager](https://github.com/element-hq/element-x-ios/blob/0d44399dc25d469677b5a495eba693430efa0e78/ElementX/Sources/Services/UserSession/UserSessionManager.swift#L217-L280) · [Element X license](https://github.com/element-hq/element-x-ios/blob/0d44399dc25d469677b5a495eba693430efa0e78/LICENSE)

The Apache-2.0 Matrix Rust SDK consumes one-time callback state, matches the authenticated Matrix identity and scopes server logout to its OAuth session. Atum continues to use its SDK runtime for Matrix session custody. The app-specific code coordinates the independent Atum domain grant and leaves remote cleanup replayable after local quarantine. [Matrix Rust SDK callback](https://github.com/matrix-org/matrix-rust-sdk/blob/d32b8ed773d8697e5a2d4776c87ceba34ce073a1/crates/matrix-sdk/src/authentication/oauth/mod.rs#L976-L1006) · [SDK logout](https://github.com/matrix-org/matrix-rust-sdk/blob/d32b8ed773d8697e5a2d4776c87ceba34ce073a1/crates/matrix-sdk/src/authentication/oauth/mod.rs#L1379-L1404) · [SDK license](https://github.com/matrix-org/matrix-rust-sdk/blob/d32b8ed773d8697e5a2d4776c87ceba34ce073a1/LICENSE)

## Stage coverage

`MatrixSecurityTests.testEveryLiveAuthStageCanEscapeAndSignInFresh` uses the debug model, real OIDC exchange and binding code with scripted transports, in-memory Keychain and an isolated loopback Matrix SDK runtime.

| Stage | Injected condition | Exit used in the test |
| --- | --- | --- |
| Booting | Offline at launch, with and without a marker | Empty launch reaches Welcome directly. A marker routes to local recovery. |
| Signed out | Offline discovery and custody arriving after launch | Continue reports the network failure or opens local recovery. |
| Authorizing Matrix | OS browser cancellation | Return to Welcome. |
| Preparing device | Storage failure after marker and prepared custody | Archive from recovery. |
| Authorizing domain | `/me` and revoke return 503 | Settle to domain status with cleanup pending. |
| Domain required | Malformed or revoking grant | Retry can complete the domain leg. Offline Sign out archives the active installation. |
| Signed in | Offline before sign-out or unreadable recovery custody | Account sign-out reaches Welcome offline. Damaged custody routes to lossless status sign-out. |
| Recovery required | Corrupt marker, orphan root or refused archive | Move to status on archive failure. Preserve and exit after storage recovers. |
| Unavailable | Unreadable sign-out journal | Archive the journal and remaining local inventory. |

Each row verifies a clean Welcome before restoring network and completing a new two-leg sign-in. Package tests fault the grant add, binding, move and purge on either side of the mutation, fail the second revoke request, verify a late callback cannot reinstall a grant, and assert unrelated generations stay untouched. The real local sign-out coordinator also runs offline against unbound, revoking and malformed domain custody. The S6 scripted UI case checks the expired status Sign out affordance.

The app tests use DEBUG-only fixture directories for unsigned simulator runs. Those directories enforce the same attribution, readable-file, permission and rename checks. The product continues to require iOS data protection and backup exclusion.

## Local verification

- Repository SwiftPM filters for OIDC sign-in, Keychain, OIDC contracts, MAS HTTP, domain recovery, local sign-out and stranded archive passed 78 tests with exit 0. The run used SwiftPM's native build engine after the default engine stalled on the same host.
- Design lint and Swift parse checks for Debug and Release passed.
- The simulator app and UI tests, device smoke and live Release logging remain unverified. Xcode was skipped with free swap below 1.5 GB and the shared build lock occupied.
