# r20 combined sign-in SDK consumer

Mobile base `e7ee8093`. The Swift consumer follows SDK source
`7ef9af254ecc3275f95792057dc98b9ffca26ad1`, including the combined authorization
builder, required ID-token verifier, pending-exchange flag and cleanup recovery
outcome. The project and lockfile still select the authentic RC2 package at
`60db161abd5fce4c768dcdec2881db1a16c87dce`.

Fresh combined sign-in validates the SDK URL before browser handoff. It
requires the expected MAS endpoint, client, callback, response type, scope
set, account-choice prompt and S256, with distinct state, nonce and challenge.
The SDK stages the issued token pair for revocation before it calls the app
verifier. The app uses the MAS JWKS URL agreed by discovery and Matrix auth
metadata, on the pinned MAS HTTPS origin. The verifier checks the signature,
issuer, audience, validity period, nonce and any `c_hash` and `at_hash` claims
against the exchange inputs. A receipt binds the verified identity to the
exact bearer in memory. The same subject must pass `/me` and Matrix binding
before `whoami` and the ready custody write.

The exchange Keychain record persists the cleanup-only flag. Existing records
for the combined client are cleanup-only even if the field is absent or
false. On status sign-out, the app moves an unresolved combined exchange to an
attempt-specific Keychain archive after archiving the installation. The exact
Keychain update preserves the original bytes and protection. If interrupted
before that update, the pending slot still owns the exchange and status
sign-out can finish the move. The archive leaves the active slot available
for a new installation.

Launch and foreground retry archived custody independently of session restore.
RC2 can hand off a known pair to revocation. With RC3, a replay uses the
original attempt and generation with a cleanup-only SDK client. An ambiguous
`invalid_grant` or a nil journal callback without a staged pair preserves the
record. The revocation journal fences an already-staged pair while the exchange
archive exists. After exact archive removal, the existing revocation drain
delivers the pair. If interrupted between staging and removal, the next pass
verifies the staged pair and completes the handoff before spending the code
again. Legacy exchange replay, ordinary status sign-out and restore of
previously admitted custody keep their existing paths.

## Local verification

- A one-job macOS SwiftPM fixture package compiled the working-copy
  `AtumNativeAPI`, `AtumChat` and app exchange store. All 107 tests passed
  across sign-in, binding, custody, HTTP contracts, revocation and local
  sign-out. Coverage includes the combined grant's ready write, restore,
  rotation and cleanup, refused nonce and token hashes, pinned JWKS fetch,
  subject disagreement at `/me` and binding, and bearer substitution.
- The two host journal fixtures exercised the actual app store with an
  in-memory Keychain. They verified flag persistence, old records with
  missing or false flags, legacy replay eligibility, readback failure,
  downgrade refusal and attempt-specific clearing. The store also passed a
  Swift 6 host type check.
- A local probe linked to the SDK's cached OAuth2 5.0.0 dependency confirmed
  the expected query names and the generated state, nonce and PKCE challenge
  encodings. The iOS app and AppTests source passed frontend parsing for
  the device Release and simulator Debug configurations, each with the new
  compilation condition on and off. `git diff --check` passed.

### Status sign-out follow-up

- A one-job macOS SwiftPM harness passed 99 XCTest cases with zero failures
  using the current native modules, app exchange store and in-memory Keychain.
  Its two archive fixtures verified a failed relabel after marker archival,
  restart with the original bytes and protection, a second archived attempt
  beside a replacement installation's pending slot, and a restart after pair
  staging. They also verified the staged-pair, legacy and corrupt-record
  sign-out paths.
- The exchange store passed Swift 6 host type checking. The changed iOS
  sources and `MatrixSecurityTests` parsed for device Release and simulator
  Debug with the SDK condition on and off. `git diff --check` passed.
- The iOS AppTests were added to the existing SDK exchange fixture. The
  screenshot build occupied the Xcode build lane, so this pass used macOS
  execution and iOS source parsing. iOS AppTests execution, linkage against
  the matched RC3 binary, and real SDK replay remain integration checks.

### Replacement sign-in and archived revocation

The targeted review confirmed that status sign-out preserves the original exchange.
It also found that one pending replacement exchange prevented the app from releasing
any completed archived handoff to the revocation queue. Reconciliation now excludes
the unresolved active and archived attempts and protects the installation generation
currently admitting a session. A completed handoff for an older installation can
proceed even while the replacement exchange is pending. The replacement-installation
AppTest calls the same reconciliation method as the app and verifies that the new
pair is still staged when the old pair becomes eligible for revocation.
All 100 focused macOS XCTest cases passed, including the replacement-generation
and unresolved-attempt regression. Changed Swift sources parsed for simulator
Debug and device Release with the RC3 condition enabled and disabled.

The SDK PR build at `7ef9af2` passed Rust tests and the simulator link. The coordinator
verified the candidate archive checksum, both arm64 slices, all nine generated Swift
source hashes and both patch hashes against the receipt. The generated verifier,
combined URL and callback signatures match the staged consumer. The release pin
still requires the separately published assets from the merged SDK build.

## SDK integration gate

The SDK repository's tags and published releases still end at RC2. The
`feat/r20-combined-nonce` source checkout at `7ef9af254ecc3275f95792057dc98b9ffca26ad1`
still declares the RC2 artifact and checksum in its SwiftPM manifest.
Use the published RC3 Swift bindings only after verifying their paired
XCFramework, checksum and build receipt. Update the revision in
`ios/project.yml`, the generated `AtumMobile.xcodeproj/project.pbxproj` and the
project workspace's `Package.resolved` in the same change. Set
`ATUM_MATRIX_SDK_COMBINED_OAUTH` for both `AtumMobile` and `AtumMobileTests`
in Debug and Release, and keep `ATUM_IOS_COMBINED_SIGN_IN` unset. Build and
test both target configurations against the matched release.
Verify the generated signatures for `urlForCombinedOauth`,
`loginWithCombinedOauthCallback`, `OAuthCombinedIdTokenVerifier.verify`,
`OAuthPendingExchange.cleanupOnly` and `OAuthExchangeRecovery.stagedForCleanup`.
Run the iOS fixtures and verify the real SDK callback with a local responder.
Cover valid token admission, missing or misbound ID tokens, and replay of
both old and new combined journals through the SDK. Verify that replay stages
the pair for revocation without making an SDK session ready, including after
status sign-out and installation replacement. The physical
iPhone and server-side activation checks in the preceding r20 note still
apply before enabling the production setting.
