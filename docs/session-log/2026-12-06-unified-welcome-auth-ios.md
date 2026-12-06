# REQ-AUTH-UNIFIED-WELCOME-01, slice 2 (iPhone): unified Welcome and auth

December 6, 2026. Branch `feat/unified-welcome-auth-ios` from `main` @ `7f46cc7d` (v1.0.1). Built to the Opus blueprint
`unified-welcome-auth-blueprint-20261206.md` §4. Owner request (2026-12-06): fold sign-in into Welcome, with no separate
Continue step and no zoom or shifting on mobile. **State: built locally, not live.** The app target build, UI tests and
device checks are still to run (see Caveats).

## What changed

- **Contract (`atum_entry`).** `AtumNativeAPI.SignInEntry` (`apple | google | email`) and
  `MASProduction.withEntry(_:_:)` append exactly one `atum_entry=<entry>` item. Every other item keeps its exact
  percent-encoding and order, and any existing `atum_entry` is replaced rather than repeated. The combined SDK path appends it
  **after** `checkedCombinedAuthorizationURL`, which still allows only the SDK's nine parameters. The SDK's output with
  an `atum_entry` is refused (`CombinedSDKAuthorization.browserURL`, `MatrixLiveRuntime.createFromSDK`). The legacy
  `OIDCFlows.begin(_:clients:metadata:entry:)` and `OIDCSignIn.matrix(…, entry:)` carry it too.
  `LiveAppModel.signIn(entry:)` → `signInWithSDK(entry:)`. Sign in again, retry-from-status and domain sign-in pass nil,
  so re-authentication never sends an entry. The parameter is inert until slice 1 (the MAS `templates.py` patch in
  atum-platform) is live. Until then MAS ignores it and shows today's chooser.
- **Welcome (`S6AuthViews.swift`).** The single "Tiếp tục" (`live-sign-in`) is gone. Three ways in, in this order:
  Continue with Apple (`live-sign-in-apple`: black/white per HIG, `apple.logo`), Continue with Google
  (`live-sign-in-google`: white with Google's #747775 edge and #1F1F1F text in both themes, four-colour "G"), Continue
  with email (`live-sign-in-email`: Atum outline, Phosphor `Mail`). Each button is a capsule with `minHeight: 50` and
  `lineLimit(2)`, with no fixed height and no label scaling. `SignInWithAppleButton` is not used, because MAS 1.24 cannot
  redeem native Apple ID tokens.
- **Busy, with zero shift.** `AppRoot` remembers the tapped `SignInEntry` through every busy stage. The tapped
  button keeps its label laid out but hidden under `AtomWait`, so its frame is identical at every text size, and its
  VoiceOver label becomes "Đang đăng nhập". The other two stay in place, disabled, at 0.6 opacity (which keeps them
  near 4.5:1 for the accessibility audit). A busy state without an entry (re-auth) shows the wait in the notice slot.
- **Fit.** Notices sit above the flexible spacer and fade with `Motion.quick`, so the button cluster never moves.
  At heights under 700 pt (the iPhone SE, or a compact vertical size class), the mark shrinks from 112 to 72, the
  title from `.largeTitle` to `.title`, and the gaps to `s3`/`s4`. The estimated SE stack is about 626 pt of a
  647 pt viewport at Large. At larger sizes the existing `ScrollView` + `.scrollBounceBehavior(.basedOnSize)` scrolls.
  The cluster is capped at `maxWidth: 400`.
- **Copy.** No new keys. The pin already carries all three labels in five locales:
  `src.matrix.mobile-copy.mobilePhoneCopy.signInWithApple`,
  `src.matrix.mobile-device-copy.mobileDeviceCopy.signInActionsBrowserSignInLabel` and
  `src.matrix.sign-in-copy.copies.continueWithEmail`. `welcomeActionsSignInLabel` stays on `S6StatusScreen`.
- **Artwork.** `Assets.xcassets/ProviderMarks/provider.google.imageset/google.svg` uses the same paths and colours
  as the desktop's `components/brand/google-mark.tsx`. It is recorded in `ProviderMarks-NOTICE.txt`, `THIRD-PARTY.json`
  `bundledArtwork` and `DESIGN-PROVENANCE.md`. The licences index title was regenerated. `project.pbxproj` is unchanged.
- **Tests.** `ios/Tests/SignInEntryTests.swift` (5 tests). UI tests (`LaunchUITests` expired screen,
  `S6SystemUITests` U1/U2, AX5, U3/U4 busy, U18) now check the three IDs and labels, the Apple → Google → email
  order, the VoiceOver order, a height of at least 50 pt, equal Apple and Google widths, that `live-sign-in` is absent,
  and that busy frames equal the idle frames. The scripted `welcome.busy` is the Apple way in.

## Verification (local)

- `swift test --package-path ios`: exit 0, 2,670 tests, 0 failures (AtumDesignTests 1,478 including the 5 new tests,
  AtumChat 1,115, Drive 48, Telemetry 16, VoiceNote 13).
- `xcrun swiftc -parse` (default and `-swift-version 6`) on every changed Swift file: OK. `git diff --check`: OK.
- `python3 scripts/design_lint.py`: OK, 0 new findings. `tests.test_design_lint`, `test_scroll_edge_seam`,
  `test_copy_keys_in_pin` and `test_ios_project_sources` (30 tests): OK. `import-design-exports --verify`: OK.
- `python3 -m unittest discover -s tests`: 1 failure and 29 errors, identical on a clean `main` worktree (SDK
  source packs and the icon export are not in this checkout). Nothing new.

## Caveats and next steps

- **No app-target build or UI-test run** (no local `xcodebuild` by instruction). SwiftUI type-checking of
  `S6AuthViews.swift` and `AppRoot.swift` happens only in the hosted app build or lane check. Run `ui-tests.yml`
  (S6SystemUITests, ExpiredSessionUITests) on the PR head.
- `Image(systemName: "apple.logo")` is the app's first SF Symbol by name, a deliberate STYLE §8 exception. HIG wants
  Apple's own logo on a custom Sign in with Apple button, and Phosphor has no mark drawn by Apple.
- The Google "G" is trademark artwork used under Google's sign-in branding guidelines, not an open-source licence.
- The pin's Japanese labels differ in spacing ("Apple で続ける" / "Googleで続ける"). That is export copy and should be fixed upstream if needed.
- **Before App Store submission (blueprint §4.3):** confirm that production Apple admission (`signup_mode.py RUNTIME
  --current`) admits App Review's Apple ID, or switch to `public`. A SIWA button that refuses reviewers fails 4.8 review.
- The direct hop (Apple → Face ID sheet, Google → account page, email → email-only form) needs slice 1 live on MAS.
  Device proof: SE, 15 and 16 Pro Max × light/dark × L/XXXL/AX3.

## Review round 1 fixes (cross-family, Gemini 4 Neon)

- **P1 — button trait:** `signInButton(_:)` no longer wraps the Button in `.accessibilityElement(children: .ignore)`,
  which removed `.isButton` (VoiceOver, and `S6SystemUITests.assertThreeWaysIn` queries `app.buttons`). The
  `.accessibilityLabel` sits on the Button itself, so it still replaces the spoken label idle and busy and keeps
  the native `.isButton` / not-enabled traits. The in-button `AtomWait` is `.accessibilityHidden(true)`.
- **P1 — busy peer contrast:** `.compositingGroup()` before `.opacity(0.65)` dims each disabled peer as one layer. Before,
  0.6 blended the text through its fill to 3.0–4.3:1. Reviewer figures after: 5.07–7.15:1 light, 6.99–9.02:1 dark.
- **P2:** `WelcomeSignInButtonStyle` adds an `.s2` vertical inset, so a two-line AX3–AX5 label clears the capsule.
  The mark is capped at 32 pt. On compact height the usage-data row's top gap is `.s3`, matching the consent and legal lines.
- Verification: `swiftc -parse` (default and `-swift-version 6`) OK, `design_lint.py` OK (0 new), `pre-push-public` PASS.
  Still no app-target build or UI-test run locally. `ui-tests.yml` on the PR head remains the proof.

## Review round 2 fix (Gemini 4 Neon)

- **P1 — button height:** the 50 pt `minHeight` frame moved from the label's `ZStack` into `WelcomeSignInButtonStyle`, after the
  `.s2` vertical inset, so idle and busy buttons are 50 pt again (not 66 pt) and only two-line AX3–AX5 labels grow; fits SE's 647 pt.
