# iOS extensive logging: hangs, watchdog kills and breadcrumbs in Sentry

Owner request (2026-12-10): "Yes - i thought we already did sentry. We want extensive logging so
we know where problems are." Branch `feat/mobile-extensive-logging`, base `origin/main`
(`db419f1a`). No version bump, no new user-facing strings.

## Why

v1.0.14 froze and was killed by the iOS watchdog several times (main thread stuck in a SwiftUI
scroll update loop in the chat transcript). We only found out from `.ips` files pulled off the
owner's phone: release builds had no Sentry DSN, and even with one, hang tracking and every
breadcrumb were switched off. Release builds now carry `ATUM_SENTRY_DSN` (Info.plist
`AtumSentryDSN`) and dSYMs are uploaded by the release lane; this change makes the app report
the hang, its main-thread stack, and what the person was doing just before.

## What is reported (Sentry project `anka-ventures-vietnam/atum-mobile-ios`)

| Signal | Source | When it arrives |
| --- | --- | --- |
| Crashes (signals, Mach exceptions, Swift traps) | SentryCrash (unchanged) | Next launch |
| App hangs ≥ 2 s, with **every thread's stack** | SDK hang tracker V2 (iOS default in 9.x) | When the hang ends |
| Fatal hangs (the watchdog killed the app mid-hang) | Same tracker: the hang is stored to disk at detection and sent as `Fatal App Hang Fully Blocked` | Next launch |
| Watchdog / out-of-memory terminations | `enableWatchdogTerminationTracking` | Next launch |
| Breadcrumbs (the last 100 allow-listed steps) | `AtumTelemetry/DiagnosticBreadcrumbs.swift` | Attached to each of the above |
| Tags: `app.version`, `app.build`, `device.family`, `device.model`, `os.version`, `locale`, `screen` | `DiagnosticTags` | On every event |

Everything goes through the existing consent switch (Settings › Account › "Share crash reports",
default ON). Turning it off revokes that run's gate, which also fails every request to Sentry at
its start, closes Sentry and moves it to a new cache generation. The old one is deleted at the
next launch, and Sentry does not restart in that process (Round 3 below). MetricKit and
release-health sessions are off (Round 2).

## Sentry options (sentry-cocoa **9.31.0**, pinned in `ios/project.yml`)

Checked against the SDK source at that tag (`Sources/Swift/Options.swift`,
`Integrations/AppHangTracking`, `Integrations/WatchdogTerminations`, `Core/MetricKit`,
`Integrations/Breadcrumbs`).

| Option | Value | Why |
| --- | --- | --- |
| `sendDefaultPii` | `false` | Unchanged. No IP, no user. |
| `sampleRate` | `1` | Every error, crash and hang. |
| `tracesSampleRate` | unset | No performance tracing (owner has not asked for it). |
| `enableAppHangTracking` | `true` | V2 tracker on iOS; distinguishes fully- and non-fully-blocking hangs; fatal hangs are persisted and sent next launch. 9.31 marks this tracker deprecated for v10 in favour of MetricKit. |
| `appHangTimeoutInterval` | `2` | Matches the brief; also the threshold the watchdog tracker uses. |
| `enableWatchdogTerminationTracking` | `true` | Needs the crash handler (on). |
| `enableMetricKit` | `false` (Round 2) | Deferred: a diagnostic recorded during an opt-out could arrive after an opt-in. |
| `enableAutoSessionTracking` | `false` (Round 2) | Release-health sessions carry the SDK's persistent installation ID. |
| `urlSession` | `DiagnosticEgress.makeSession()` (Round 3) | `DiagnosticEgressProtocol` fails every request to the DSN host once the run's gate is revoked, including `close()`'s flush. |
| `cacheDirectoryPath` | `Caches/AtumDiagnostics/sentry-v2-g<N>` (Round 3) | App-owned; a new generation on every opt-out, and others are deleted before the next start. |
| `shutdownTimeInterval` | `0` (Round 2) | `close()` does not block the main thread on a flush the revoked gate fails. |
| `attachStacktrace` | `true` | Hang events take stacks from the thread inspector regardless; this adds the current thread's stack to any captured message. Frames are scrubbed to file names. |
| `enableAutoBreadcrumbTracking` | `true` | App lifecycle (`app.lifecycle`), memory warnings (`device.event` `LOW_MEMORY`) and connectivity. UI/touch breadcrumbs need swizzling, which stays off, and the allow-list drops any other automatic crumb (battery, orientation, time-zone, keyboard). |
| `maxBreadcrumbs` | `100` | Cap. |
| `enableNetworkBreadcrumbs`, `enableCaptureFailedRequests`, `enableUserInteractionTracing`, `enableSwizzling` | `false` | No URLs, no view names, no swizzling. |
| `beforeBreadcrumb` | gate + `DiagnosticBreadcrumbPolicy.sanitize` | Allow-list (below). |
| `beforeSend` | gate + `CrashEventScrubber.scrub` | Scrubber (below). |

The frames tracker the V2 hang tracker needs starts on its own when hang or watchdog tracking is
on, even with tracing off (`SentryFramesTrackingIntegration`, `#if !SDK_V10` branch).

## Privacy rules

- **Breadcrumbs** are typed in code (`DiagnosticBreadcrumb`) and re-checked twice: in
  `beforeBreadcrumb` and again in `beforeSend`. An app crumb's message must be a closed token
  (`[a-z0-9_.:-]{1,48}`); free text drops the whole crumb. Data keys are allow-listed per
  category, values must be tokens, at most 6 keys. IDs (`!`, `@`, `$`), URLs, e-mails, spaces and
  non-ASCII never match. SDK crumbs: only `app.lifecycle` (state), `device.event` (`LOW_MEMORY`)
  and `device.connectivity` (coarse type) survive.
- **Throttle** (`DiagnosticThrottle`): identical crumbs within 1 s are dropped and each category
  gets at most 25 crumbs per 10 s, so a runaway follow/scroll loop shows its first steps without
  flushing the rest of the trail.
- **Tags** are allow-listed by key (`DiagnosticTags.allowedKeys`) with short ASCII values; the
  locale is language + region only.
- **Scrubber** (unchanged rules plus): message, user, request, extras and transaction are removed;
  frames keep only file names; thread names are removed. Exception values become the exception
  type, except for SDK-written diagnostics (`AppHang`, `watchdog_termination`, `mx_*`,
  `MXCrashDiagnostic`) whose value passes a strict ASCII sentence check (durations and counters,
  e.g. "App hanging between 2.1 and 2.3 seconds.").
- Breadcrumbs reach the scope from a utility serial queue, so recording never waits on the SDK's
  scope lock on the main thread and a stuck main thread still gets its last crumbs in.

### Privacy manifest decision

`ios/App/PrivacyInfo.xcprivacy` already declares CrashData and OtherDiagnosticData (not linked,
not tracking). New: the breadcrumbs include coarse **interaction kinds** (screen kind, send
tapped, transcript follow changes). To declare conservatively, the existing ProductInteraction
entry gains the **App Functionality** purpose (it stays Linked = Yes because of PostHog). No new
data type. `docs/ports/release-blockers.md` rows updated.

**Owner follow-up:** App Store Connect › App Privacy should list Product Interaction with the
App Functionality purpose as well as Analytics, to match the manifest, before the next
submission.

## Breadcrumb categories

| Category | Messages | Data keys | Recorded from |
| --- | --- | --- | --- |
| `nav` | `screen` | `to`: `launch`, `sign_in`, `home`, `chat:person`, `chat:agent`, `chat:app_bot`, `chat:group`, `chat:company`, `chat:unknown`, `settings`, `store`, `drive`, `team_space`, `panel`, `app_page`, `sheet` | `DiagnosticScreenReader` (leaf view in `AppRoot`), panel/app-page sheets in `ChatPanelHost`/`ChatScreen` |
| `chat` | `send_tapped`, `follow_changed`, `scroll_to_bottom`, `reply_started`, `reply_ended`, `send`, `send_queue.<event>` | `following`, `media`, `reason` (`follow`/`jump`/`send`), `animated`, `outcome`, `code` | `LiveConversationStore` (send, `publishFollow`, `publishScrollRequest`, `agentWorking`), `LiveFlowLog.send/sendQueue` |
| `scene` | `phase` | `to`: `active`/`inactive`/`background` | `LiveScenePhaseRelay.deliver` |
| `sync` | `state` | `to`: `idle`/`running`/`terminated`/`error`/`offline` | `SessionLifecycle.syncStateChanged` |
| `net` | `request_failed` | `phase` (MAS phase), `code` (closed class from `LiveAuthDiagnostics.code`) | `LiveAuthDiagnostics.transport` |
| `session` | stage token (`keep_alive`, `continuity`, sign-in phases, `creation.assistant`, ...) | `outcome`, `code` | `LiveAuthDiagnostics.record/recordSuccess`, `LiveFlowLog.session/creation` |
| `push` | `permission`, `apns_register`, `pusher` | `outcome`, `code` | `LiveFlowLog.push` |
| `recovery` | recovery stage token | `outcome`, `code` | `LiveFlowLog.recovery` |
| SDK | — | `app.lifecycle` `state`, `device.event` `action=LOW_MEMORY`, `device.connectivity` | Sentry automatic breadcrumbs |

The `send_tapped` crumb carries the transcript follow state the store last recorded (cleared when
the base screen changes). `LiveFlowLog` room fingerprints are not sent.

## Reading it in Sentry

- Issues › filter `mechanism:AppHang` (or search "App Hang") for hangs; `Fatal App Hang Fully
  Blocked` is the watchdog-kill case. `mechanism:watchdog_termination` for watchdog/OOM kills
  (MetricKit is off since Round 2).
- Open the event: the exception stack is the main thread at detection (`snapshot: true`), all
  other threads are listed. Symbolication needs the build's dSYMs (release lane uploads them).
- Breadcrumbs panel: read upward from the hang: `nav screen to=chat:agent`, `chat send_tapped
  following=true`, a burst of `chat scroll_to_bottom` / `follow_changed` is the follow-loop
  signature.
- Tags: filter by `screen:chat:agent`, `app.build`, `device.model`, `os.version`.

## Calls requested from other file owners

- **`ios/App/Chat/Views/TranscriptView.swift` (loop-fix owner)**: nothing. Follow-state changes
  and scroll-to-bottom requests (with their real reason since Round 2) are recorded from
  `LiveConversationStore`, which owns `FollowPolicy`. The optional one-liner offered in Round 1 is
  withdrawn and its helper removed.

- No hooks were needed in the chip, rich-text, route or app-page-browser files: app pages are
  recorded at their two sheet call sites (`ChatPanelHost.atumSheet(item: $appSheet)`,
  `ChatScreen.atumSheet(item: $appBotPresenter.pageRequest)`), not inside `SafariView.swift`.

## Files

- `ios/Sources/AtumTelemetry/DiagnosticBreadcrumbs.swift` (new): categories, typed crumbs,
  allow-list/sanitiser, throttle, screen tracker, tags, consent gate, trail.
- `ios/Sources/AtumTelemetry/CrashEventScrubber.swift`: breadcrumbs and tags kept through their
  allow-lists; SDK diagnostic exception values kept when safe.
- `ios/App/Telemetry/LiveReporting.swift`: options above, `beforeBreadcrumb`, tags, trail sink.
- `ios/App/Telemetry/AtumDiagnostics.swift` (new): one-line app API + `DiagnosticScreenReader`.
- Hooks: `AtumMobileApp.swift`, `Chat/SDK/SessionLifecycle.swift`, `LiveAuthDiagnostics.swift`,
  `Chat/Stores/ConversationStore.swift`, `AppRoot.swift`, `Chat/Views/ChatPanelHost.swift`,
  `Chat/Views/ChatScreen.swift`.
- `ios/AtumMobile.xcodeproj/project.pbxproj`: the one new app file (4 lines, hand-applied from an
  `xcodegen generate` run to avoid unrelated ID churn).
- `ios/App/PrivacyInfo.xcprivacy`, `docs/ports/release-blockers.md`: privacy decision above.
- `ios/Tests/AtumTelemetry/DiagnosticBreadcrumbTests.swift` (new).

## Verification

See the commit's verification table. The app target was not compiled here (no Xcode build on
this machine); app-side files were parse-checked only, so the first Xcode/CI build is the type
check for `LiveReporting.swift` and the hooks.

## Known risks and follow-ups

- Hang tracker V2 is deprecated for sentry-cocoa v10; on that upgrade re-check fatal-hang
  reporting and revisit MetricKit (deferred, Round 2).
- Breadcrumb volume is bounded by the throttle; if the Sentry quota is tight, lower
  `perCategoryLimit` before turning categories off.

## Round 2 (2026-12-10): privacy P1 fixes

The independent review held Round 1 with four P1s, each checked against sentry-cocoa 9.31.0.
The coordinator removed the DSN from the v1.0.15 build until this round lands, because the
scrubber and session gaps also exist on `main`.

1. **Opt-out could still upload queued reports.** `SentryClient.close` flushes cached envelopes
   through the transport. Round 2's fix is **superseded by Round 3** (the task-cancel approach
   below raced and could crash). Kept here for the record:
   - `options.urlSession` is an app-owned `DiagnosticUploadSession`
     (`ios/Sources/AtumTelemetry/DiagnosticUploads.swift`). `close()` cancels every in-flight
     task, and its delegate cancels any task the SDK creates afterwards
     (`urlSession(_:didCreateTask:)`, iOS 16+) and any delayed request. It is deliberately never
     invalidated: creating a task on an invalidated session raises, and the transport may still
     ask. One small session object leaks per opt-out; that is accepted.
   - `options.cacheDirectoryPath` is `Caches/AtumDiagnostics/sentry-v2`
     (`DiagnosticCacheStore`). In 9.31.0 everything the SDK stores lives under this path:
     `io.sentry/<dsn-hash>/` (envelopes, `session.*`, `app.hang.event.json`, app state and
     watchdog breadcrumb files), `SentryCrash/<bundle>/` (crash reports) and `INSTALLATION`.
     Opt-out runs `SentrySDK.close()` and then deletes it, along with the SDK's old default paths.
     A launch with consent off deletes it again, catching anything a shutdown left behind.
   - The gate is one-way (`DiagnosticReportingGate.revoke()`), and every consented run creates a
     new gate and a new upload session. The breadcrumb queue's blocks re-check their own run's
     gate, so a crumb or tag still queued at opt-out never reaches a Sentry started by a later
     opt-in.
   - `shutdownTimeInterval = 0`, so the opt-out toggle does not block the main thread.
2. **MetricKit** is off (`enableMetricKit = false`). Deferred until a diagnostic's time range can
   be checked against consented periods. The native hang tracker and watchdog-termination
   tracking stay on.
3. **Context and exception type.**
   - `ScrubbableCrashEvent.contexts` and `DiagnosticContextPolicy` keep only
     `os.{name,version,build}`,
     `device.{family,model,model_id,arch,simulator,memory_size,free_memory,usable_memory,app_memory,thermal_state,low_memory,processor_count,connection_type}`
     and `app.{app_version,app_build,build_type,in_foreground}`, with short ASCII strings only.
   - Everything else is dropped: `device_app_hash`, `app_id`, `app_name`, bundle ID, start time,
     locale, screen size, kernel version, jailbreak flag, culture, runtime, and any context copied
     from an `NSException.userInfo`.
   - Exception `type` is normalised by `CrashEventScrubber.exceptionType`: known
     NSException/SDK names, plus `EXC_*` and `SIG*` by shape. Anything else becomes `Exception`.
   - The value follows the type, except for the SDK's safe hang/watchdog sentences.
   - Mechanism types that are not plain tokens become `generic`. The adapter also clears
     `mechanism.desc`, `helpLink`, `exception.module`, `event.error` and `serverName`, and scrubs
     the top-level `event.stacktrace` frames.
4. **Release-health sessions** are off (`enableAutoSessionTracking = false`). The first start under
   this policy deletes the SDK's default-path store (`Caches/io.sentry`, `SentryCrash`,
   `INSTALLATION`), and with it any previously cached sessions, before `SentrySDK.start`. The
   versioned directory means older stored state is never read under the new policy.

P2s done:
- Scroll-to-bottom breadcrumbs carry their real reason: `follow`, `jump` (pill), `open` or `send`.
  The store notes it on `.jumpTapped`, `.opened` and `send()`; a hint expires after 2 s.
- `send_tapped` uses the current store's `follow.isFollowing`.
- Fresh cache namespace: see item 1.

### Privacy manifest (Round 2)

`NSPrivacyCollectedDataTypePerformanceData` is added (not linked, no tracking, App Functionality).
App-hang reports are hang-rate data, and the Sentry SDK's own `PrivacyInfo.xcprivacy` at 9.31.0
declares Crash Data, Performance Data and Other Diagnostic Data. There is no performance tracing
or profiling. `tests/test_ios_project_sources.py` and `docs/ports/release-blockers.md` are updated.

### App Store Connect › App Privacy changes needed (owner)

1. **Crash Data**: collected, not linked to the user, not used for tracking, purpose App
   Functionality. No change if already listed.
2. **Performance Data**: add it. Not linked, no tracking, App Functionality.
3. **Other Diagnostic Data**: not linked, no tracking, App Functionality and Analytics. No change
   if already listed.
4. **Product Interaction**: add the **App Functionality** purpose next to Analytics. It stays
   linked because of PostHog.

Sentry project: server-side IP scrubbing was enabled by the coordinator (it was off).

### Round 2 tests

- `ios/Tests/AtumTelemetry/DiagnosticReportingRound2Tests.swift`:
  - context allow-list and unsafe strings;
  - exception-type normalisation and mechanism tokens;
  - upload session: an open session lets a loopback request try, a closed one cancels a new
    task, and each run gets its own session;
  - cache store: prepare deletes legacy and older-policy stores, keeps the current store across
    launches and leaves unrelated caches alone; purge deletes every Sentry store.
- `DiagnosticBreadcrumbTests`: the gate is one-way and a new run's gate does not reopen the old
  one.

### Not done

- The app target is still not compiled on this machine. The first Xcode/CI build type-checks
  `LiveReporting.swift`.
- MetricKit remains off (item 2).
- No on-device check of an opt-out with a queued envelope. The behaviour is covered by the
  upload-session and cache-store unit tests, not by a device run.

## Round 3 (2026-12-10): race-free opt-out

The review confirmed Round 2's MetricKit, context and session fixes. It held opt-out because the
task-cancel approach had three problems:

- (a) The async `getAllTasks` cancel could run after Sentry resumed a task during `close()`.
- (b) Cancelling in `didCreateTask` could finish a request before Sentry enqueued its operation,
  and `addOperation` on a finished operation raises (`SentryQueueableRequestManager.m` ~48-60).
- (c) Async SDK work left after shutdown could recreate the deleted cache folder, and a crash
  report already loaded in memory could reach a new hub after an opt-in in the same process.

The coordinator's design, as built (`ios/Sources/AtumTelemetry/DiagnosticUploads.swift`, wired in
`ios/App/Telemetry/LiveReporting.swift`):

1. **Egress is gated when a request starts.**
   - `DiagnosticEgress.makeSession()` is the session handed to Sentry: ephemeral, with
     `DiagnosticEgressProtocol` first in `protocolClasses`.
   - The protocol handles only requests to the DSN host (`canInit`). In `startLoading` it fails
     the request immediately with `URLError(.notConnectedToInternet)` if the run's gate is
     revoked. Otherwise it forwards the request through an inner ephemeral session that does not
     include the protocol, and relays the response, data and error on the loading thread's run
     loop.
   - Sentry's operation is enqueued and completes normally, just with an error, so nothing is
     cancelled and there is no enqueue race. The task-cancel code and its tests are removed.
   - A request that started before the opt-out finishes. It was consented when it started.
   - Body note: inside a URLProtocol the body arrives as `httpBodyStream`. The protocol reads it
     to EOF into `httpBody`. Assigning `httpBodyStream = nil` afterwards would clear the body,
     because Foundation keeps both in one slot; the pass-through test caught this.
2. **No restart in the same process.** `DiagnosticRunPolicy` lets a process start Sentry at most
   once and never after an opt-out. A later opt-in persists the switch and starts Sentry at the
   next launch. Nothing an old run left in memory can reach a new hub.
3. **Cache generation.**
   - Every revocation stores a new generation in `UserDefaults`
     (`com.atum.mobile.reporting.sentry-cache-generation`). Sentry runs in
     `Caches/AtumDiagnostics/sentry-v2-g<N>`.
   - Opt-out deletes nothing, so nothing races the SDK's shutdown. A late callback that
     recreates the old folder is harmless: it is never read again.
   - A consented launch calls `DiagnosticCacheStore.prepare`. Synchronously, before
     `SentrySDK.start`, it deletes every other folder under `AtumDiagnostics` (older
     generations and Round 2's `sentry-v2`), plus the SDK's `Caches/io.sentry`, `SentryCrash`,
     `KSCrash`, `INSTALLATION` and `async.log`. No Sentry runs in the process at that point.
   - A launch with crash reports off deletes all of it (`purgeAll`).
4. `shutdownTimeInterval = 0`, and `SentrySDK.close()` still runs on opt-out, **after** the gate is
   revoked.
5. P2s:
   - The exception-type filter uses SentryCrash's exact Mach-exception names (`SentryCrashMach.c`)
     and signal names (`SentryCrashSignalInfo.c`) instead of shape matching, plus
     `Unknown Exception`.
   - Cache containment, corrected: besides `cacheDirectoryPath`, Sentry writes
     `Caches/async.log`, which is now purged. It also stages each envelope as `<UUID>.tmp` in the
     temporary directory and moves it into the envelope folder immediately. Those staged files
     are not purged (they share the app's temp folder); a leftover can only come from a write
     interrupted mid-copy.

How each finding is closed:

- **(a)** There is no async cancel. A request resumed during `close()` reaches
  `DiagnosticEgressProtocol.startLoading`, sees the revoked gate and fails before any byte leaves.
  The gate is revoked before `close()` runs.
- **(b)** Nothing cancels a task, so Sentry's operation always runs and completes with an error.
- **(c)** Opt-out deletes nothing and Sentry never restarts in that process. A recreated old folder
  is never read, and it is deleted at the next consented launch, before start.

### Round 3 tests (`ios/Tests/AtumTelemetry/DiagnosticReportingPrivacyTests.swift`, renamed from the Round 2 file)

- Egress protocol, using a stub "network" behind the inner session:
  - an open gate passes a POST with its body intact;
  - a revoked gate fails later requests with `notConnectedToInternet`, and nothing reaches the
    stub;
  - only the DSN host is handled (case-insensitive), so other hosts are ignored;
  - the session puts the protocol first and has no cookie store.
- Run policy:
  - opt-out then opt-in in the same process does not restart, and the next launch does;
  - a launch with consent off purges, and a first opt-in after it starts.
- Cache store:
  - each revocation bumps the generation;
  - startup deletes every non-current generation (including `sentry-v2`), the SDK's default
    store and `async.log`, and leaves unrelated caches alone;
  - the current generation survives consented launches;
  - `purgeAll` removes everything.
- Exception names that look like Mach exceptions or signals but are not SentryCrash names
  (`EXC_MADE_UP`, `SIGUSR1`) become `Exception`.
- Removed: the Round 2 cancel-at-creation upload-session tests.

### Not done (Round 3)

- The app target is still not compiled on this machine. The first Xcode/CI build type-checks
  `LiveReporting.swift`.
- The protocol-class approach is verified with `swift test` on macOS: a session from a custom
  ephemeral configuration, with the protocol first in `protocolClasses`, is used for POSTs. It is
  not yet verified on an iOS 26 device. Check in the first device build that a hang report
  reaches Sentry with crash reports on, and that nothing is sent after the switch is turned off.

## Round 3 review follow-up (coordinator, 2026-12-10)

Sol R3 verified opt-out (a), (b) and (c) FIXED. Its one P1: the egress protocol could deliver a client callback after `stopLoading()` (inner-task cancellation or an already-queued completion). Fix: a lock-protected `stopped` flag set in `stopLoading()` and checked on the loading thread before every client callback. Deferred P2s: drop the `EXC_ARM_*` and `SIGKILL` entries that are not in the SentryCrash name tables; qualify startup ordering as "before crash-report store access" (the pre-main profiler probe is unused here).

## Ships in 1.0.16 (2026-12-11)

Assembled as `release/v1016` on `main@c37fd98a` (v1.0.15, PR #180) together with the rich-text renderer (`docs/session-log/2026-12-10-rich-text-matrix-html.md`); `MARKETING_VERSION` 1.0.16. The release lane re-enables `ATUM_SENTRY_DSN` and `--upload-dsyms` for this build.
