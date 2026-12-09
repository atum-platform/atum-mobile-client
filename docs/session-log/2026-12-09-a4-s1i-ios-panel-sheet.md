# Stage A4-S1I: iOS native in-app browser sheet, first paint, `default_page` and recovery

Branch `feat/a4-s1i-ios-panel-sheet`, stacked on `feat/a4-s0-ios-link-policy-spa`
(`9c9ee9a5`). Master spec: Stage A4 adjudicated spec (2026-12-08), §1 items 1–3,
T1/T8/T11, §3 slice A4-S1I.

## Scope

- `ios/Sources/AtumChat/AppContentBrowserLoad.swift` (new, pure Swift):
  - `AppContentLaunchError`: the `atum-launch-error` landing header mapped onto
    desktop's vocabulary (`controller.ts` `landingError`: `unlinked`/`not_linked`,
    `temporarily_unavailable`/`app_credential_invalid`/`launch_not_configured`,
    anything else = launch refused).
  - `AppContentLoadFailure.classify(domain:code:)`: our own cancellations
    (`NSURLErrorCancelled`, WebKit 102 policy interruption) are not failures;
    offline codes vs other load failures; renderer termination; mint failure.
  - `AppContentLoadState`: minting → loading → failed, keyed by `generation` so
    events from a discarded web view or an abandoned mint never change the live
    state; first-commit reveal flag; progress; the landing header is read once,
    on the first main-frame response of each launch.
  - `AppContentRecovery`: Reload is `WKWebView.reload()` only on a replay-safe live
    document (not the launch URL, no query, no launch/auth path segment via
    `AppContentBrowserPolicy.isDirectReturnSafe`, no `#atum_start_param=`); otherwise
    a fresh signed launch, a replay-safe static reopen, or nothing. Retry is a fresh
    signed launch, else a replay-safe static reopen, else Close.
- `ios/Sources/AtumNativeAPI/AppPanelPages.swift`: `AppPanelPagesPolicy.defaultPage`
  (T11: only when the panel shows its pages for the current manifest, the default is
  one of them, the phone can open it now, and never a commerce route via
  `LinkPolicy.holdsAppRoute`) and `AppPanelDefaultPageGate` (once per panel open; a
  user-opened page or a non-home panel ends it; closing never re-opens).
- `ios/App/Chat/Views/SafariView.swift` (`AppContentBrowser`):
  - New launch-mode init (`AppContentLaunch`): the sheet is shown at once and mints
    the signed launch itself; static-URL init unchanged for existing callers.
  - Ground = the look's page base (`lookPanelPage`) else Atum ground; `WKWebView`
    opaque with the ground colour and hidden until the first main-frame commit.
  - 2 pt progress hairline: indeterminate while minting / before WebKit progress,
    then `estimatedProgress` KVO; still under Reduce Motion; motion token only.
  - Bar: Close (`app-content.close`, Escape) + conditional Back (`app-content.back`,
    live `canGoBack`); live KVO title (declared page name while loading, blank on
    failure/hold); `⋯` `Menu` (`app-content.more`) with the other declared pages
    (each a fresh signed launch), Forward (live `canGoForward`), Reload (above rule).
  - `allowsBackForwardNavigationGestures = true`.
  - `decidePolicyFor navigationResponse`: A4-S0 Layer 2 policy first, then the
    landing header → cancel, discard the web view, native notice.
  - `didFailProvisionalNavigation` / `didFail` / `webViewWebContentProcessDidTerminate`
    → discard the web view, native notice ("Couldn't open this page.", cloud-off
    glyph when offline) with one Retry (or Close when nothing is replay-safe).
  - Every delegate/KVO/script callback checks its coordinator's generation; a stale
    web view is cancelled and torn down without touching the live policy (new
    launches restart A4-S0 session IDs, so this guard is required).
  - A4-S0 invariants preserved: exact HTTPS origin pinning, 3-layer enforcement,
    opaque `linkHeld` hold with no blind `goBack()`, no reload of offending URLs and
    no timeout reveal. The hold's explicit return is a fresh signed launch in launch
    mode, else A4-S0's fresh known-allowed static entry.
- `ios/App/Chat/Views/ChatPanelHost.swift`: app pages open in the sheet
  (`atumSheet(item:)`, `.presentationDetents([.large])`, native dismissal kept per T8)
  instead of pushing `AppPanelPageView`; default page offered through an environment
  action and gated once per panel open.
- `ios/App/Chat/Views/AppPanelPages.swift`: removed the spinner-then-full-screen-cover
  `AppPanelPageView` detour; `AppPanelActions.defaultPage`; the section offers the
  default page after its fresh manifest read.
- `ios/App/LiveAppModel.swift`: supplies `defaultPage` from the current catalog entry
  and manifest.
- `ios/UITests/AppSidePanelUITests.swift`: the failed-page test now returns with the
  sheet's `app-content.close` (the sheet keeps `info.app.page.failed/.retry/.opening`).
- `docs/ports/app-side-panel-pages.md`: page bar / page content rows updated.

## Decisions

- **Zero new copy keys.** Reused pinned keys only: Close
  (`shared.matrix-app-onboarding-copy.matrixAppOnboardingCopy.close`), Back
  (`desktop.atum.browser.back`; the hold keeps A4-S0's `desktop.common.back`),
  Forward/Reload (`desktop.atum.browser.*`), More (`desktop.atum.chat.more`), Retry,
  Loading, Failed (`panelCopy.failed`), `linkHeld` verbatim.
- **Offline copy:** `desktop.atum.offline.banner` reads "Offline — showing saved
  content", which would be false here (nothing saved is shown), and
  `panelCopy.offline` is not pinned. Offline uses `panelCopy.failed` with the
  cloud-off glyph. A dedicated offline string needs Neon copy + a pin update.
- **Live title vs the 29 Nov "no screen titles on the phone" rule:** the adjudicated
  A4 spec (8 Dec) asks for the live KVO title in the sheet; followed the spec, and
  the title is blank on failure/hold. Flag for owner/UX if the older rule should win.
- **Landing header correlation:** WebKit only exposes the final main-frame response
  (not intermediate redirects), so the header is honoured on the first main-frame
  response of each launch (desktop correlates exactly to the launch URL). A header on
  a 302 itself is invisible to WebKit; the consumer then shows its own page.
- **Default page timing:** offered after the panel's fresh manifest read, never
  during the panel sheet's own presentation (avoids a dropped nested presentation).
- **Scope held:** only the panel path moved to the new sheet. The composer route
  (`LiveAppModel.openAppRoute`), chat links and onboarding terms still present the
  same `AppContentBrowser` via `atumFullScreenCover` after their own mint; they gain
  the new chrome/recovery, and moving them to the immediate-present sheet is a
  follow-up.
- No drag restriction (T8), no warm reuse (T1/T10), no bridge effects (§1 item 5).

## Verification

| Check | Result | Notes |
| --- | --- | --- |
| `swift test --package-path ios -j 2 --filter 'AppContentBrowser\|LinkPolicy\|IAPPosition\|AppPanel\|AppBot'` | PASS | Incl. new `AppContentBrowserLoadTests` (13) and `AppPanelPagesTests` (7, 2 new); A4-S0 `AppContentBrowserPolicyTests` (12), `LinkPolicyTests` (6), `IAPPositionTests` (6) green |
| `swift test --package-path ios -j 2` (full) | PASS | 2,909 tests, 0 failures (`AtumChatTests` 1229, `AtumDesignTests` 1592, `AtumDriveTests` 51, `AtumVoiceNoteTests` 21, `AtumTelemetryTests` 16) |
| Standalone `swiftc -typecheck -swift-version 6 -target arm64-apple-ios26.0-simulator` of the full new `AppContentBrowser` section + all `AtumChat` sources, with thin stubs for app design types; plus the `@Entry` default-page action / gated `.sheet(item:)` wiring pattern | PASS | Strict Swift 6 concurrency, iOS 26 SDK |
| `swiftc -parse -swift-version 6` on every touched Swift file | PASS | |
| `python3 scripts/design_lint.py` | PASS | 0 new raw values (AppPanelPages.swift padding went 2 → 1) |
| `python3 -m unittest tests.test_design_lint tests.test_copy_keys_in_pin tests.test_scroll_edge_seam tests.test_ios_project_sources` | PASS | 31 tests |
| `plutil -lint ios/AtumMobile.xcodeproj/project.pbxproj`, `git diff --check` | PASS | |
| `bash scripts/pre-push-public feat/a4-s0-ios-link-policy-spa HEAD` | PASS | 1 new commit: paths/modes, ancestry, identifiers, secrets (gitleaks: no leaks), metadata |
| `xcodebuild` / AppTests / UITests | NOT RUN | Policy: no `xcodebuild` on the MacBook Air; Mac mini / hosted CI must build the app target and run `AppSidePanelUITests` |

## Residual limitations / follow-ups

- App-target code (`SafariView.swift`, `ChatPanelHost.swift`, `AppPanelPages.swift`,
  `LiveAppModel.swift`) is compiler-verified only through the stubbed harness above;
  a real `xcodebuild` of `AtumMobile` is required before merge.
- Device check for the nested sheet over the panel's medium detent and for the
  default-page auto-open on a real manifest that declares `default_page`.
- URL-only gating still cannot stop URL-less in-page commerce (A4-S0 residual).
- Composer route / chat link / terms presenters: move to immediate-present sheet.
- Offline-specific copy (Neon) and an "Open in browser" safe export remain deferred.
