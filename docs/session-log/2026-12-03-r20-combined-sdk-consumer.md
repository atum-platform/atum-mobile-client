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
false. RC2 retains an unresolved cleanup-only record for explicit sign-out
or recovery with the matching SDK. An already-staged pair still takes the
existing revocation route. With RC3, `stagedForCleanup` schedules ordinary
revocation and leaves the app requiring a fresh sign-in. Legacy exchange
replay and restore of previously admitted custody use the existing paths.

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

## SDK integration gate

The RC3 bindings and the matching binary checksum and build receipt are
required before changing the SwiftPM pin. The dependent calls are isolated
behind `ATUM_MATRIX_SDK_COMBINED_OAUTH`. Leave this compilation condition and
`ATUM_IOS_COMBINED_SIGN_IN` unset in production. With the matched release, build
the app and AppTests with the compilation condition in Debug and Release.
Verify the generated signatures for `urlForCombinedOauth`,
`loginWithCombinedOauthCallback`, `OAuthCombinedIdTokenVerifier.verify`,
`OAuthPendingExchange.cleanupOnly` and `OAuthExchangeRecovery.stagedForCleanup`.
Run the iOS fixtures and verify the real SDK callback with a local responder.
Cover valid token admission, missing or misbound ID tokens, and replay of
both old and new combined journals through the SDK. Verify that replay stages
the pair for revocation without making an SDK session ready. The physical
iPhone and server-side activation checks in the preceding r20 note still
apply before enabling the production setting.
