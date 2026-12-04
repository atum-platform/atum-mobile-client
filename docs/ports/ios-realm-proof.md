# iOS disposable realm proof

`AtumMobileRealmProof` uses the `RealmProof` build configuration with the r20
combined Matrix SDK authorization flow. The ordinary `AtumMobile` scheme uses
the shipped MAS, Matrix, Shell and Drive origins. Its combined sign-in flag
keeps the existing explicit opt-in. The client registration and HTTPS callback
are identical in both builds.

Use a dedicated test iPhone with no production Atum installation or data. The
existing callback association authorizes the existing app ID, so the proof build
uses that ID and can replace an installed copy. The app and both extensions use
the existing development signing identities and entitlements. Check that the
local provisioning profiles cover the test phone before building for it.

Create `ios/App/AtumRealmProofLocal.xcconfig` with the four service hostnames
for one authorized disposable realm. The file is ignored by Git. Replace all
four reserved example names with the supplied hostnames. Enter lowercase DNS
names with no scheme, port, path or other URL component.

```xcconfig
ATUM_IOS_REALM_MAS_HOST = mas.example.test
ATUM_IOS_REALM_MATRIX_HOST = matrix.example.test
ATUM_IOS_REALM_SHELL_HOST = shell.example.test
ATUM_IOS_REALM_DRIVE_HOST = drive.example.test
```

Build `AtumMobileRealmProof` with `-configuration RealmProof` for
`generic/platform=iOS`, using the existing local development profiles for the
app, Notifications and Share.

```sh
xcodebuild -project ios/AtumMobile.xcodeproj -scheme AtumMobileRealmProof \
  -configuration RealmProof -destination 'generic/platform=iOS' build
```

Inspect the built app and both extension Info.plists
for `AtumRealmProof=YES` and the same four host values. The app Info.plist
should also contain `AtumCombinedSignIn=YES`. Keep build settings and artifacts
containing real proof hosts private. For a compile-only check, use the reserved
example names and `CODE_SIGNING_ALLOWED=NO`.

The four hosts are required as a set. An invalid proof configuration stops
before it opens a session. MAS discovery endpoints must remain on the chosen
issuer and agree with Matrix auth metadata before sign-in. `/me`, binding and
Drive account lookup use the chosen Shell. The Drive client accepts the
advertised server only on the chosen Drive host. The four hosts also scope the
installation marker, OAuth custody and journals, Matrix stores, notification and
share files, Drive cache and native display snapshots. A proof display root is a
sibling of the shipped `AtumNativeDisplay` directory, so activation and sign-out
cleanup stay within the selected realm. Share intake still works. The proof app
skips outgoing interaction donation and reconciliation of the shipped donation
index. The notification extension skips incoming interaction donation. Push
registration and reporting are disabled. The purchase coordinator stays
unavailable for the whole proof process, with no StoreKit subscription, account
binding, transaction replay or checkout. Ordinary builds retain their existing
storage names, donation identities and commerce behavior.

For a later device proof, use the platform realm described in
`deploy/drive/synthetic-realm/README.md` with its combined iPhone client,
active synthetic Drive mappings and Shell binding enabled. Use
two synthetic sign-in attempts and record whether S256 challenges differ, each
matching verifier exchanges successfully, and each account agrees across Matrix
`whoami`, Shell `/me` and binding, and Drive. Keep the receipt to parameter names
and outcomes. The installed receipt requires a reachable authorized realm and
separate execution on the test phone.

## Verify revocation before rollback

1. Keep the original proof build and its four hosts on the unlocked test phone.
   From macOS Console, select the connected iPhone, start streaming, and filter
   for subsystem `com.atum.mobile`, category `session`. Capture the UTC
   interval for each synthetic sign-in and sign-out. Complete each cleanup
   before starting the next attempt so it can be correlated with its receipt.
2. Sign out in the proof app and keep it open and online. If cleanup is pending,
   return the proof app to the foreground to retry the existing revocation
   journal. For an interrupted exchange before sign-in completes, relaunch
   the same proof build to allow its archived exchange recovery to run. Look
   for `sign_out_local_complete` after an ordinary sign-out and subsequent
   `atum.auth revocation=acknowledged` events. Pending delivery, unreadable
   journal records, unresolved exchanges and rotation-unconfirmed events keep
   cleanup unconfirmed. A local sign-out removes the phone's active session.
   MAS may acknowledge revocation of an already-unknown token, so confirm the
   server state separately.
3. Have the disposable realm operator use private MAS administration to read
   `GET /api/admin/v1/oauth2-sessions` with `filter[user]` set to the synthetic
   MAS user, `filter[status]=active`, and all pages read. Record the active
   OAuth session count before sign-out and again after the drain. Require zero
   for each dedicated proof account, including attempts that failed after
   exchanging the code. Correlate the readback and device events by attempt
   and UTC interval. Only then restore the ordinary build or remove the proof
   build.
4. If the phone cannot reach the realm or the result stays unconfirmed, have
   the realm operator retire the dedicated synthetic account. In private
   realm administration, deactivate the synthetic MAS identity, end its
   sessions and withdraw its synthetic Drive mapping. Verify deactivation,
   zero active OAuth sessions and the withdrawn mapping. If the disposable
   realm is being dismantled, follow its platform teardown runbook and record
   the verified teardown instead. If the operator also cannot reach the
   realm, leave the proof build installed and keep the realm out of service.
   Confirm retirement or teardown before rolling the phone back.

Record the build revision, attempt number, UTC timestamps, local sign-out
outcome, exact revocation outcome labels or counts, MAS active-session count
before and after, and the operator's teardown outcome when applicable. Keep
only those fields. Exclude account and session identifiers, hostnames, tokens,
authorization codes, PKCE values, Keychain contents and raw request or log dumps.

| Build | Attempt | UTC interval | Phone sign-out | Revocation | Active OAuth sessions |
| --- | --- | --- | --- | --- | --- |
| `<example proof revision>` | 1 | 03:00–03:02 UTC | `purged` | `acknowledged` × 1 | 1 → 0 |

## Local verification

- Xcode 27 resolved all four reserved example hosts and combined sign-in in
  `RealmProof`. `Release` resolved with the proof file absent and the original
  signing settings. The app and both extensions retained their bundle IDs and
  entitlements. All three development profiles from the r20 archive were valid
  and present locally.
- All 84 focused macOS tests passed, covering realm configuration, MAS HTTP,
  Matrix custody, native auth contracts, OAuth revocation and sign-in.
- Swift parsing, plist lint, the public source guard and its 27 fixture tests
  passed.
- The resumed generic iOS build from `a03f0f2d` succeeded with reserved example
  hosts, incremental compilation at `-Onone`, and `CODE_SIGNING_ALLOWED=NO`.
  The app and both embedded extensions contain iPhoneOS arm64 executables.
  All three built Info.plists contain `AtumRealmProof=YES` and identical proof
  hosts. The app also contains `AtumCombinedSignIn=YES`. This is an unsigned
  build receipt. The signed build and installed sign-in receipt remain pending.

### Review follow-up, 2026-12-04

- Xcode 27 rebuilt the RealmProof app and both extensions for generic iOS at
  `-Onone` with signing disabled. All three arm64 executables and their proof
  Info.plists were verified. The build used reserved example hosts.
- The ordinary Release scheme also built for generic iOS at `-Onone` with
  signing disabled and the proof config file absent. All three arm64 bundles
  kept their original IDs and reported `AtumRealmProof=NO`. The app's Release
  build settings matched the earlier baseline for signing, entitlements and
  realm selection.
- All 85 focused SwiftPM tests passed. Coverage includes ordinary purchase
  behavior, the proof coordinator refusing an otherwise eligible StoreKit
  setup, preservation of legacy display snapshots, proof display isolation,
  configuration, local sign-out and revocation.
- All 11 focused Share and outgoing suggestion tests passed on the iOS 27
  simulator, including the shipped donation index and intent identifiers.
- All 12 communication notification tests passed on the iOS 27 simulator.
  The proof case kept plain notification content and made no donation.
- Swift parsing, plist lint and all 27 public guard fixture tests passed. The
  guard fixtures ran with the host's global Git hooks disabled inside their
  temporary repositories.
- The device checks above are compile and bundle checks. A signed installation
  and live sign-out and revocation receipt still require the dedicated phone
  and the authorized disposable realm.
