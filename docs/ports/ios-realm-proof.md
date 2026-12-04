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
installation marker, OAuth custody and journals, Matrix stores, notification and share files
and Drive cache. Ordinary builds retain their existing storage names. Keep the
same hosts through sign-out so the proof build can finish revocation. Push
registration and reporting are disabled in the proof build.

For a later device proof, use the platform realm described in
`deploy/drive/synthetic-realm/README.md` with its combined iPhone client,
active synthetic Drive mappings and Shell binding enabled. Use
two synthetic sign-in attempts and record whether S256 challenges differ, each
matching verifier exchanges successfully, and each account agrees across Matrix
`whoami`, Shell `/me` and binding, and Drive. Keep the receipt to parameter names
and outcomes. The installed receipt requires a reachable authorized realm and
separate execution on the test phone.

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
