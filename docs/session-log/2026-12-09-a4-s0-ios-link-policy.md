# Stage A4-S0: Standalone iOS `LinkPolicy` & SPA Policy Integrity Repair

Branch `feat/a4-s0-ios-link-policy-spa`, base `main` (`c6919607`).

## Scope

Repairs the P1 iOS in-app browser policy and SPA gap before any Stage A4 chrome or container work:

- `ios/Sources/AtumChat/LinkPolicy.swift`:
  - Added exact HTTPS origin matching (`LinkPolicy.HTTPSOrigin`, `httpsOrigin(of:)`, `matchesExactHTTPSOrigin(_:allowedOrigin:)`): requires `scheme == "https"`, normalized lowercase host (no trailing dot, IPv6 brackets stripped, no subdomain creep), explicit/default `443` port equality, and no userinfo.
  - Added URL fragment classification (`LinkPolicy.FragmentClassification`, `classifyFragment(of:host:)`, `classifyFragment(_:host:)`): separates `#atum_start_param=<valid-token>` (`.startParam`), ordinary in-page anchors like `#top` / `#section-2` (`.anchor`), non-commerce hash routes like `#/readings` (`.hashRoute`), and commerce hash routes / registered purchase hash routes like `#/checkout`, `#/buy`, `#/top-up`, `#top-up`, `#pricing`, `#billing`, `#payment`, `#subscribe`, `#!/upgrade`, percent-encoded or chained fragments (`#%2Fcheckout`, `#top#/checkout`, `#atum_start_param=ok#/checkout`) (`.commerceHashRoute`).
  - Separated top-level vs subframe policy in `LinkPolicy.appContentDecision(for:isMainFrame:allowedOrigin:)`:
    - Top-level (`isMainFrame: true`) requires an exact approved `https` origin, rejects `http`, `about`, `blob`, `data`, `javascript`, and custom schemes, fails closed on `nil` `allowedOrigin`, and blocks payment hosts, commerce segments, and registered purchase route paths across both URL path (including dot-segment resolution) and URL fragment.
    - Subframes (`isMainFrame: false`) stay scoped to non-main frames (`about:blank` / `about:srcdoc`, same-origin `blob:`, `data:`, and non-purchase/non-commerce `https`), still failing closed when `allowedOrigin == nil`.
  - Preserved backwards-compatible `LinkPolicy.appContentDecision(for:)` (strict top-level HTTPS entry check), `LinkPolicy.appOrigins` (preserving `AppOnboarding.swift` registered purchase paths), and `isAppCommerceLink` (now also catching commerce hash routes on known app origins).
- `ios/Sources/AtumChat/AppContentBrowserPolicy.swift`:
  - Pure-Swift session and enforcement state machine for `AppContentBrowser` covering Layer 1 (`evaluateNavigationAction`), Layer 1b (`evaluateNewWindow`), Layer 2 (`evaluateNavigationResponse`), Layer 3 (`evaluateObservedDocumentURL`), Layer 3b (`evaluateCooperativePreflight`), and explicit fresh-session recovery (`returnToInitialEntry()`).
  - Houses the optional cooperative main-frame-only `.atDocumentStart` History/hash observer script (`cooperativeNavigationObserverScript`) with no privileged `window.atum` globals.
- `ios/App/Chat/Views/SafariView.swift`:
  - Wired `AppContentBrowser` to `AppContentBrowserPolicy` across all three authoritative layers (`decidePolicyFor navigationAction` + `createWebViewWith`, `decidePolicyFor navigationResponse` before commit, and `WKWebView.url` KVO on the active document) plus the additive cooperative page-world `.atDocumentStart` script with a weak-proxy `WKScriptMessageHandler`.
  - On any top-level violation: immediately hides the `WKWebView`, stops loading, disables user interaction and accessibility, detaches delegates/KVO/script handlers, clears the non-persistent store, discards the compromised `WKWebView`, logs `LiveFlowLog.session(.appContent, outcome: "navigation_blocked")` (no URL/PII), and presents an opaque native hold covering the sheet.
  - Reuses pinned copy keys verbatim with no new keys and no anti-steering text: `src.matrix.mobile-copy.mobileChatCopy.linkHeld`, `shared.matrix-app-onboarding-copy.matrixAppOnboardingCopy.close`, and `desktop.common.back` (neutral explicit return when the initial entry itself is allowed; omitted when initial entry is disallowed). No blind `goBack()`, no reload of offending URLs, no timeout auto-reveal.
  - `BotAPIRichViews.swift` unsigned, parameter-free fallback isolation and `AppOnboarding.swift` purchase-path registration are preserved untouched.
- `ios/Tests/AtumChat/IAPPositionTests.swift` and `ios/Tests/AtumChat/AppContentBrowserPolicyTests.swift`:
  - Updated top-level vs subframe expectations and added comprehensive tests covering exact HTTPS origin matching, port/subdomain/userinfo checks, fragment classification (`#atum_start_param=`, plain anchors, hash routes, commerce hash routes, smuggled fragments, registered purchase paths), subframe isolation, server redirect response blocking, SPA `pushState`/`replaceState`/`location.hash` KVO & cooperative preflight enforcement, stale-session isolation, and disallowed initial entry handling.

## Key decisions

- **Copy key for neutral return action:** `src.matrix.app-bots.panel-copy.panelCopy.back` is not in the pinned `copy-contract.json`; reused the pinned neutral `desktop.common.back` key already used across app views (`ListingHireView.swift`, `StoreCommercePresentation.swift`) so `test_copy_keys_in_pin` stays green with zero new copy keys.
- **Fail-closed optional `allowedOrigin`:** `appContentDecision(for:isMainFrame:allowedOrigin:)` fails closed whenever `allowedOrigin == nil` so an invalid initial URL can never weaken origin pinning; the 1-arg `appContentDecision(for:)` derives the entry URL's own `HTTPSOrigin` and checks top-level rules.
- **Cooperative JS observer is strictly additive:** native `WKNavigationDelegate` + `WKWebView.url` KVO remain authoritative; script messages are restricted to main-frame notifications and can only trigger early native re-validation, never grant permission.

## Verification

| Check | Result | Notes |
| --- | --- | --- |
| `swift test --package-path ios -j 2` | PASS | 2,893 tests across all 5 SwiftPM test targets (`AtumChatTests` 1215, `AtumDesignTests` 1590, `AtumDriveTests` 51, `AtumVoiceNoteTests` 21, `AtumTelemetryTests` 16), 0 failures |
| Focused `swift test --filter 'AppContentBrowserPolicyTests\|LinkPolicyTests\|IAPPositionTests\|AppCommerceLinkTests\|BotAPIRichMessageTests'` | PASS | 54 tests, 0 failures (re-run after final test edit) |
| `swiftc -parse -swift-version 6` on all modified/added Swift files | PASS | Clean Swift 6 parse |
| Standalone `swiftc -swift-version 6 -typecheck` of `WKNavigationDelegate` + `WKUIDelegate` + `WKScriptMessageHandler` + `WKWebView.url` KVO pattern | PASS | Clean under Swift 6 strict concurrency |
| `python3 scripts/design_lint.py` | PASS | 0 new raw values in `SafariView.swift` |
| `python3 -m unittest tests.test_design_lint tests.test_copy_keys_in_pin tests.test_scroll_edge_seam tests.test_ios_project_sources` | PASS | 31 tests, 0 failures |
| `python3 -m unittest discover -s scripts/tests -v` | PASS | 13 tests, 0 failures |
| `python3 scripts/import-design-exports --verify` & fixture/contract checks (`generate-native-push-fixtures.py --check`, `verify-native-purchase-contract.py`, `verify-native-auth-fixtures.py`, `test_import_design_exports`, `test_native_purchase_contract`, `test_public_guard`) | PASS | All checks green |
| `plutil -lint ios/AtumMobile.xcodeproj/project.pbxproj` & `git diff --check` | PASS | Clean |
| `xcodebuild` / `AtumMobileTests` / `UITests` | NOT RUN LOCALLY | Per policy, `xcodebuild` is not run on MacBook Air; hosted CI / Mac mini compiles and tests the `AtumMobile` app target |

## Residual limitations

- **No zero-frame claim:** URL-only gating (even across delegate, response, KVO, and History observer layers) cannot prevent URL-less in-page commerce (for example an inline checkout modal that never mutates `location`). Reviewed non-commerce app surfaces remain required.
- **One-time signed launch return:** Returning from an opaque hold mounts a fresh non-persistent `WKWebView` at the initial entry URL when that URL passed policy. If the initial entry was a one-time signed launch code that has already been redeemed, the app's launch endpoint may reject reuse until Stage A4-S1I wires a fresh signed launch mint callback; Close always remains available.
- **Local Xcode build not run:** `xcodebuild` and simulator UI/AppTests were not run on this MacBook Air (policy); hosted CI / Mac mini builds and tests the `AtumMobile` app target.
