# Stage A4-S2I: iOS One-View Container Reuse + P0 Device Telemetry

Branch `feat/a4-s2i-ios-view-reuse-telemetry`, base `main` (`bf958951`).
Master spec: Stage A4 adjudicated spec §1 items 1–3, §2 T1/T2/T10, §3 Slice A4-S2.

## Scope

### Pillar 1: one visible container, reused across page switches (signed launch kept)

- `ios/Sources/AtumChat/AppContentBrowserLoad.swift` (pure, unit-tested):
  - `AppContentContainerAuthority` `{accountKey, accountGeneration, appID, bindingKey}` and
    `AppContentContainerIdentity` (authority + exact allowed `https` origin).
  - `AppContentContainerState`: keeps **container identity** (`containerGeneration`, bumped only
    on a brand-new mount) separate from **navigation intent** (`AppContentLoadState.generation` =
    `intentID`) and **document** (`documentID`, bumped per main-frame commit). `canReuse` only for
    a mounted signed container with matching authority, a live view, no hold, no dismissal, and a
    loading/ready (or reuse-minting) phase. `admit(authority:origin:)` re-checks the freshly
    minted launch against the container at mint completion (`reuse` / `coldCreate(teardown:)` /
    `hold`).
  - `AppContentContinuation` + `accepts(_:load:)`: the full
    `{account, containerGeneration, intentID, documentID}` guard.
  - `AppContentHistoryFloor`: a route switch raises the floor above every history item the
    container held; a committed item whose URL is the intent's one-time launch URL joins the
    floor. Back/Forward chrome, edge-swipe enablement and `.backForward` actions (including page
    `history.go(-n)`) never cross it; an ambiguous target fails closed; a breach after commit
    tears the container down and starts a fresh launch.
  - `AppContentTeardownReason` → closed telemetry outcome.
- `ios/App/Chat/Views/SafariView.swift`:
  - `AppContentWebViewKey` is now `{presentationID, containerGeneration}`; a `⋯` page switch in a
    healthy container stops the old route's loads, raises the history floor, bumps `intentID`,
    resets per-intent chrome/progress/POST latch, **always mints a fresh signed launch** (T1), and
    loads it into the existing `WKWebView` via `updateUIView` → `Coordinator.syncIntent` (no
    teardown/recreate; the previous document's paint stays, inert, until the new route commits).
  - Every `WKNavigation` is tagged with its intent (and document once committed); delegate
    callbacks, `decidePolicyFor` action/response, `atum-launch-error`, KVO chrome, commit,
    finish, failure and termination are ignored when stale. Before an intent's first commit only
    the launch load and its redirects may navigate the main frame. LinkPolicy enforcement still
    runs on whatever document the live container shows (fail-closed, even mid-switch).
  - Mandatory teardown (synchronous hide, stop, delegates/KVO/scripts detached, non-persistent
    store cleared, references dropped — **zero parked views**) on close/swipe dismissal, swipe
    dismissal with a pending or minted-but-unloaded launch (A4-S1I guard preserved), live
    authority change (`.onChange(of: launch.authority())` → `authorityChanged`), app/origin/binding
    change at mint (`admit`), LinkPolicy hold (`enterHold`, A4-S0 explicit fresh entry kept),
    `webViewWebContentProcessDidTerminate`, and terminal launch/load errors. The next open is a
    `coldCreate` with a new `containerGeneration`.
  - Static (unsigned) entries — chat links, terms, the `BotAPIRichViews.swift` parameter-free
    fallback — mount containers with no authority, so they are never reused and never share a
    `WKWebView` or data store with a signed launch (`BotAPIRichViews.swift` untouched).
- `AppPanelActions.authority` (`AppPanelPages.swift`), wired by `LiveAppModel.appPanelActions`
  from the account installation UUID, `appAccountGeneration`, catalog `app_id` and
  `app_version_id|link.state`, passed through `ChatPanelHost` into `AppContentLaunch.authority`.
  Opaque keys compared in memory only; never logged.

### Pillar 2: privacy-safe P0 device telemetry

- `ios/Sources/AtumChat/AppContentBrowserTelemetry.swift` (desktop `app-view/telemetry.ts` parity):
  closed `rung` (`cold_create`, `reuse_navigate`, `reload_in_place`), `event` (`open_complete`,
  `open_failed`, `crash`, `teardown`) and `outcome` enums; bounded metrics `mintMs`,
  `loadToCommitMs`, `loadToFinishMs`, `totalMs`, `idleMs`, `residentMemoryKb` (negatives dropped,
  overflow clamped to 2^31-1); `logLine`
  `[Atum] app browser event=… rung=… outcome=… [metrics…]`.
- `AppContentBrowserTelemetryTracker` (pure timing state machine: each intent completes once;
  superseded/torn-down intents report `open_failed`; a reuse demoted to cold keeps its intent).
- `AppContentBrowserTelemetrySink`: injectable clock, fail-safe memory sampler (Darwin
  `TASK_VM_INFO.phys_footprint` KiB — the host process; WebKit content is out of process),
  `os.Logger` (`com.atum.mobile` / `app-browser`, `.public` only on the closed-code line), and an
  `onTelemetry` callback. The log seam takes a record, never a string.

## Key decisions

- **Intent ID reuses `AppContentLoadState.generation`** instead of a second counter, so every
  existing A4-S1I stale-event guard keeps working unchanged.
- **Policy enforcement is never "ignored as stale":** a policy violation from the previous
  document during a reuse mint still holds and destroys the container; only chrome/state updates
  are intent-scoped.
- **Swipe dismissal keeps a fully loaded idle page** until dismissal completes (a cancelled swipe
  springs back with content); it tears down only when a launch is pending.
- **Telemetry memory is the app's footprint**, not the WebContent process RSS (not readable on
  iOS); documented on the record.

## Verification

| Check | Result | Notes |
| --- | --- | --- |
| `swift test -j 2` (in `ios/`) | PASS | 2,942 tests, 0 failures (`AtumChatTests` 1262, `AtumDesignTests` 1592, `AtumDriveTests` 51, `AtumVoiceNoteTests` 21, `AtumTelemetryTests` 16) |
| Focused `--filter "AppContentBrowser\|AppContentContainer\|LinkPolicy"` | PASS | 64 tests incl. new `AppContentContainerReuseTests` (13) and `AppContentBrowserTelemetryTests` (15) |
| Swift 6 iOS typecheck of the `SafariView.swift` session + coordinator | PASS | `swiftc -typecheck -swift-version 6 -target arm64-apple-ios26.0-simulator` against an `AtumChat` module, zero errors/warnings (negative control confirmed) |
| `swiftc -parse -swift-version 6` on all modified Swift files | PASS | |
| `python3 scripts/design_lint.py` | PASS | OK |
| `python3 -m unittest tests.test_design_lint tests.test_copy_keys_in_pin tests.test_scroll_edge_seam tests.test_ios_project_sources` | PASS | 31 tests; zero new copy keys |
| `python3 -m unittest discover -s scripts/tests` | PASS | |
| `bash scripts/pre-push-public main HEAD`, `git diff --check` | PASS | |
| `xcodebuild` / `AtumMobileTests` / `UITests` | NOT RUN LOCALLY | Policy: no `xcodebuild` on the MacBook Air; hosted CI builds the app target |

## Residual limitations / follow-ups

- No parked view (T10): whether one parked view or authority-verified warm reauth is warranted
  is decided from the new telemetry; any parking must suspend media and end capture first.
- The live authority watch is reactive through observed `LiveAppModel` state (`stage`,
  `appsRead`); the authoritative checks are the mint-completion `admit` and `launchAppPage`'s own
  account-generation guard.
- URL-only gating still cannot stop URL-less in-page commerce (A4-S0 residual unchanged).
