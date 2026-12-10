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
| MetricKit hang, CPU-exception, disk-write and crash diagnostics, with call-stack trees | `enableMetricKit` | When iOS delivers them (usually within a day) |
| Breadcrumbs (the last 100 allow-listed steps) | `AtumTelemetry/DiagnosticBreadcrumbs.swift` | Attached to each of the above |
| Tags: `app.version`, `app.build`, `device.family`, `device.model`, `os.version`, `locale`, `screen` | `DiagnosticTags` | On every event |

Everything goes through the existing consent switch (Settings › Account › "Share crash reports",
default ON). Turning it off closes Sentry, uninstalls the breadcrumb sink, and the
`DiagnosticReportingGate` drops any queued event or breadcrumb.

## Sentry options (sentry-cocoa **9.31.0**, pinned in `ios/project.yml`)

Checked against the SDK source at that tag (`Sources/Swift/Options.swift`,
`Integrations/AppHangTracking`, `Integrations/WatchdogTerminations`, `Core/MetricKit`,
`Integrations/Breadcrumbs`).

| Option | Value | Why |
| --- | --- | --- |
| `sendDefaultPii` | `false` | Unchanged. No IP, no user. |
| `sampleRate` | `1` | Every error, crash and hang. |
| `tracesSampleRate` | unset | No performance tracing (owner has not asked for it). |
| `enableAppHangTracking` | `true` | V2 tracker on iOS; distinguishes fully- and non-fully-blocking hangs; fatal hangs are persisted and sent next launch. 9.31 marks this tracker deprecated for v10 in favour of MetricKit, so both are on. |
| `appHangTimeoutInterval` | `2` | Matches the brief; also the threshold the watchdog tracker uses. |
| `enableWatchdogTerminationTracking` | `true` | Needs the crash handler (on). |
| `enableMetricKit` | `true` | System hang/CPU diagnostics with stacks (iOS 15+; app targets 26). |
| `enableMetricKitRawPayload` | `false` | The raw payload is an attachment we do not scrub. |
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
  Blocked` is the watchdog-kill case. `mechanism:watchdog_termination` for watchdog/OOM kills,
  `mechanism:mx_hang_diagnostic` for MetricKit hangs.
- Open the event: the exception stack is the main thread at detection (`snapshot: true`), all
  other threads are listed. Symbolication needs the build's dSYMs (release lane uploads them).
- Breadcrumbs panel: read upward from the hang: `nav screen to=chat:agent`, `chat send_tapped
  following=true`, a burst of `chat scroll_to_bottom` / `follow_changed` is the follow-loop
  signature.
- Tags: filter by `screen:chat:agent`, `app.build`, `device.model`, `os.version`.

## Calls requested from other file owners

- **`ios/App/Chat/Views/TranscriptView.swift` (loop-fix owner)**: follow-state changes and
  automatic scroll-to-bottom requests are already recorded from `LiveConversationStore`, which owns
  `FollowPolicy`. One optional line marks the scrolls the view actually performs for the person;
  add it next to `ChatBlipProbe.record("scroll-applied …")` in `apply(_:)` (outside the `#if DEBUG`):

  ```swift
  if animated || forced { AtumDiagnostics.transcriptJumpedToBottom(jump: animated, animated: animated) }
  ```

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

- Hang tracker V2 is deprecated for sentry-cocoa v10; on that upgrade keep MetricKit and
  re-check fatal-hang reporting.
- MetricKit events from an earlier run carry no breadcrumbs (SDK 9.31.0 behaviour).
- Breadcrumb volume is bounded by the throttle; if the Sentry quota is tight, lower
  `perCategoryLimit` before turning categories off.
