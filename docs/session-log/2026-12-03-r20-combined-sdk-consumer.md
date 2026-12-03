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

## SDK publication gate at the RC2 checkpoint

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

## Published RC3 consumer

The project spec, Xcode project and workspace lockfile pin the published
`26.10.15-atum.3-rc3` Swift package at
`b76612d8cda402f43b926b45c73304f5ec170c89`. Its manifest selects the release
XCFramework with SHA-256
`2692fb1249f1ddd7ccd49d2fe7d8dc8cd6deb39e4d88b3e4c762043cf1954e6f`.
The downloaded archive matched the tagged manifest and published build
receipt. The nine generated Swift files and both patches matched the receipt.
The XCFramework declares arm64 slices for iOS devices and simulators.
`ATUM_MATRIX_SDK_COMBINED_OAUTH` is enabled in Debug and Release for the app and
AppTests. Release app compilation inherits no scripted conditions. The
`ATUM_IOS_COMBINED_SIGN_IN` activation setting stays unset.

The [hosted RC2 run](https://github.com/atum-platform/atum-mobile-client/actions/runs/47092038281)
built and linked Debug and ran 42 MatrixSecurityTests. The launch recovery
fixture threw `CustodyFailed` after logging successful combined status
sign-out. Its replacement custody was configured with the production legacy
client ID, while `pendingExchange` fell back to the synthetic client ID from
`custodyConfiguration()`. The replacement journal now uses its custody
owner's client ID. Every scenario reports its name if it throws. Fixtures
exercise the missing and false RC2 journal flags alongside a new combined
journal across sign-out, relaunch, and replacement sign-in.

The reviewed change `8553bac6` isolates fixture HTTP routes and revocation
counters per transport. The RC2 job passed the ready-write retry test, and
the recorded failing path reaches an attempt/client check before it would
make an HTTP request. Transport isolation is included for the separate
revocation race. The callback fixtures use the published FFI to check that
combined authorization refuses mismatched endpoints and failed durable journal
writes before exchanging the code. The RC2 journal fixture also asks RC3 to
recover an expired record and checks that custody survives without a session
or a staged token pair.

The Rust job in the [published build](https://github.com/atum-platform/atum-matrix-rust-components-swift/actions/runs/47089027899)
passed 26 OAuth tests, including verification before admission, denial when
the authorization mode does not match, and cleanup-only replay. Local Swift 6
probes compiled and linked the full `MatrixLiveRuntime`, app exchange store,
and browser presenter with the published bindings and static library for
Debug arm64 simulator and optimized Release arm64 device. These probes
exercise the actual callback and recovery signatures at compile and link
time. They build an isolated dylib from the app sources, without starting or
using the screenshot simulator.

The Debug preflight callback and old-journal AppTest excerpts also compiled
and linked against the RC3 simulator build. The isolated macOS harness passed
102 XCTest cases. The added host check called the app's custody write with
the synthetic client from the hosted fixture and reproduced `CustodyFailed`.
The production client ID passed the same write and preserved replacement
custody while releasing an archived pair. The check covered missing, false
and true stored cleanup flags. The transport regression sent both revocation
requests to the originating script and left its pair queued after HTTP 503.
The 25 project, SDK selection and source provenance tests passed. The
selection tests now check the published RC3 revision and archive checksum.
Both notices carry the same attribution and phone patch checksum. Native
auth fixture provenance and `git diff --check` passed.

Hosted verification should run `lane-check.yml` from `main` with the exact
consumer commit as `ref` and `MatrixSecurityTests` as `app_tests`.
`public-client.yml` also builds the entire unsigned Release device app and
tests the Debug app on a simulator. Verify that the built Release
`AtumCombinedSignIn` value does not activate the combined path. The producer
Rust tests cover successful token exchange and cleanup-only replay. Consumer
execution of a successful TLS token exchange and replay through the iOS SDK,
plus the physical iPhone and server-side tests, remain acceptance checks.

### Focused published RC3 loopback fixture

The Debug AppTest `testPublishedCombinedOAuthAdmissionAndInterruptedCleanup`
extends the existing loopback homeserver. Its authorization codes, bearer
pairs, user, ID token signing key and TLS identity are synthetic. The SDK
uses HTTPS on `127.0.0.1` for Matrix metadata, both token exchanges and its
own `whoami`. The responder checks the client, redirect URI, code and S256
proof. The real app verifier checks the signed nonce and token hashes.
The app's `URLProtocol` fixture supplies JWKS, `/me`, Matrix binding, the
app-side `whoami` and revocation responses. The test checks that the SDK
session has the exact issued pair and device, prepared custody is unreadable
as a current session, and the ready write makes the pair readable.

The cleanup case returns HTTP 503 after the SDK arms the journal and before
the responder issues tokens. It sets both saved timestamps 181 seconds in the
past to model elapsed downtime, archives the original installation and
exchange, and creates a replacement marker. Public SDK replay on a fresh
client must return `.stagedForCleanup` with no SDK session and no second SDK
`whoami`. The archive must clear and stage revocation against the original
generation. An interrupted revocation drain leaves the pair queued across
journal recreation, and a successful retry clears it while the replacement
marker remains current and the session reader stays empty. The test expects
three SDK token POSTs total, one SDK `whoami`, and two failed plus two
acknowledged app-side revocation POSTs.

Local verification reused the published arm64 simulator libraries. The
XCFramework archive matched SHA-256
`2692fb1249f1ddd7ccd49d2fe7d8dc8cd6deb39e4d88b3e4c762043cf1954e6f`.
The focused Swift 6 XCTest excerpt compiled and linked with the published
RC3 SDK and app custody code. The full changed Swift file parsed for Debug
simulator and Release device. The macOS transport probe used the same
listener, imported the generated PKCS#12 in memory, and passed the TLS
handshake, 503-to-200 PKCE exchange and authenticated `whoami` twice.
The runner preflight also passed with both Xcode test specification formats
using stand-ins for the simulator commands, Xcode and its result summary.
`shellcheck` and `git diff --check` passed. The project, SDK provenance and
native-auth projection unittest selection reported 15 passes and two skips
for the absent full provider pack.

The screenshot device was the only booted simulator and its Xcode job was
active. The local checks used no simulator or Xcode build lease. The new
AppTest still needs a passing iOS run with the disposable root trusted by the
simulator. The coordinated hosted job at `e62e4bd4` predates this fixture.
The test changes leave production TLS validation, the Release activation
setting and the original SDK pin intact.

After one standard hosted Debug `build-for-testing` of this commit, use its
`.xctestrun` and the same disposable iPhone simulator. The runner generates a
one-day root and a loopback-only leaf, installs trust only on that simulator,
selects the single AppTest and requires one pass with no skips. Use a fresh
hosted simulator with the normal unconfigured reporting settings.

```bash
scripts/test-rc3-combined-oauth.sh "$XCTESTRUN" "$SIMULATOR_UDID" "$RUNNER_TEMP/rc3-combined-oauth.xcresult"
```

The public client AppTests job now runs this focused check on its disposable
iPhone after the existing Debug build. It passes the generated test specification
and selected simulator to the runner. The earlier hosted run on `e62e4bd4`
passed its Debug build, focused Swift package tests and MatrixSecurityTests.
That run predates the dedicated TLS fixture.

### Integration with the pet and swipe fixes

The release integration combines the RC3 consumer at 9bcaa806 with the pet
PR head at 7ff6670f. The sole merge conflict was in the retry-fixture log.
The longer log includes both the original verification and the later pet PR
evidence. The combined Matrix runtime, native auth sources, security tests
and RC3 workflow match 9bcaa806. The pet and swipe sources and regression
tests match 7ff6670f.

The hosted run for 9bcaa806 passed the dedicated iPhone fixture and the
full AppTests step. On the combined tree, 25 project, SDK and projection
tests passed. Two tests require the separate provider source pack and skipped.
Swift parsing, shellcheck, design lint and the staged diff check passed.
The combined candidate still needs exact-head PR checks after the pet PR
lands, followed by signed archive verification and installed acceptance.

The pet PR merged at 8647364c after all ten checks passed on 7ff6670f.
Merging that main revision into the RC3 candidate produced the same file
tree as d86e7d03 before this log update. The signed archive, installed
acceptance and production activation remain pending.

## Hosted Agent Desk test recovery

On r20 integration head `0547e7cf`, hosted UI shard 2 failed in the
Vietnamese light-mode Agent Desk pass. The sheet and Files section were
present, but XCTest's three-second wait for the lazy Reports row expired.
The five Stop tests passed in the same run. [Hosted UI shard 2](https://github.com/atum-platform/atum-mobile-client/actions/runs/47129446582)

Adopted the test-only hunk from `602ab412` for the same assertion failure.
It gives the row ten seconds to materialize, then uses the existing
scroll-to-visible helper. The folder open, file check and Back assertions
still execute. The test file matches the one exercised on `409c3267`,
whose hosted failures were in Home and Phone Approvals. [Prior hosted run](https://github.com/atum-platform/atum-mobile-client/actions/runs/47042148802)

Swift parsing and the whitespace check passed. After the build Mac
restarted, signed archive and local export passed for this revision.
Hosted UI verification ran on the repair at `171c7a2e`.

## Hosted create-company test recovery

On `171c7a2e`, the Agent Desk test passed in all four locale and appearance
combinations. Shard 2 failed at the final dismissal assertion in the
Team Space create-company test. The Studio channel list appeared after
submitting the name, but the test queried the create form once while the
sheet was still dismissing. [Hosted UI run](https://github.com/atum-platform/atum-mobile-client/actions/runs/47151264965)

The harness now waits up to five seconds for the form to disappear, using
the XCTest wait already used by the other sheet tests. The test still
requires the Studio channel list and exactly one create request carrying the
typed name.

The focused Debug XCTest passed on the build Mac's disposable iPhone
simulator on iOS 27.0, with one test executed and no skips or failures.

## Hosted Chats search accessibility audit

Eight checks passed on `171c7a2e`. Shard 1 ran 103 tests with one skip and
one failure, the AX5 roster-only search contrast control. Shard 2 failed the
create-company dismissal assertion above. [Hosted UI run](https://github.com/atum-platform/atum-mobile-client/actions/runs/47151264965)

The retained XCResult shows that the contrast finding carried Luna's covered
roster preview as its label. Its frame actually contains Lan's timestamp
and unread badge in the visible search result. Running the existing Swift
pixel measurement against both the reported rectangle in the app capture
and the attached element capture gave 5.45:1 for the time and 16.86:1
for the badge count. The audit now admits an inset rectangle whose top
falls within the visible row's lower half. It still measures both pairs in
that rectangle and requires at least 4.5:1 for each.

The local contrast-only retry returned the covered roster's unread count as
the label for the visible Assistants tab's text. Its attached crop contains
the start of “Assistants”. The same crop measured 5.65:1 for tab text against
glass. The control verifies that case only when the reported center lies
inside the identified tab and its two dominant colors pass 4.5:1. The
Team Space dismissal test passed again on the same simulator.

The final AX5 control compiled and passed on the iOS 27.0 iPhone 16e
simulator, with one test and no skips. That run returned an untargeted
finding, so the saved captures provide the evidence for the two measured
paths. Swift parsing and the whitespace check passed. Both repairs are
confined to UI tests and go through one fresh hosted run on the release PR.

## Hosted Drive and reaction test recovery

On `fd044651`, nine checks passed, including the repaired Team Space
dismissal and Chats search shards. Shard 0 ran 50 tests and reported two
failures. The English dark Drive capture timed out looking for List after
opening View Options. The reaction test verified that the palette added
my 😂, but XCTest still saw the chip three seconds after tapping it.
[Hosted UI run](https://github.com/atum-platform/atum-mobile-client/actions/runs/47174156588)

The Drive capture uses the existing hittable toolbar helper, waits for the
localized List option and only reopens the toolbar when the option is absent.
The reaction test waits for both the menu items and the palette to leave
before tapping the chip. It keeps the selected/count checks, asserts
removal after one tap and checks that the message itself still exists.

Both focused tests passed on the iOS 27.0 iPhone 16e simulator. The Drive
walkthrough captured all four language and appearance combinations and
the reaction test removed both my 😂 and my 👍. Swift parsing and the
whitespace check passed.
