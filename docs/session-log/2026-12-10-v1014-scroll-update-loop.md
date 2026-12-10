# v1.0.14 watchdog kills: transcript scroll-position write-back loop

Branch `fix/v1014-scroll-update-loop`, base `main` (`db419f1a`, the build that crashed: the v1.0.14
build of 2026-12-10 12:46). P0 crash fix plus a diagnostic breadcrumb. No copy change, no version bump, no
`project.pbxproj` change (the new types live in the `AtumChat` package).

## Evidence

Three watchdog kills on the owner's iPhone 16 Pro, all on v1.0.14:

- 22:05: `0x8BADF00D`, "Failed to terminate gracefully after 5.0s" (process-exit). About 41 min of
  uptime. App CPU 6.0 s over about 35 s.
  - Main thread: `ScrollViewCommitMutation.commit` → `GraphHost.flushTransactions` →
    `AG::Subgraph::update`.
- 22:23: the same `ScrollViewCommitMutation.commit` → `flushTransactions` →
  `ObservationGraphMutation.apply` → `propagate_dirty` path.
- 22:26: a foreground "scene-update watchdog transgression: exhausted real (wall clock) time
  allowance of 10.00 seconds". The coordinator symbolicated it with the archive dSYM, UUID
  910C37B2-…, which matches. Main thread, top to bottom:

```
AttributeGraph  AG::Graph::UpdateStack::update / Subgraph::update
SwiftUICore     GraphHost.flushTransactions
SwiftUICore     GraphHost.asyncTransaction(...mayDeferUpdate:)
SwiftUICore     closure #2 in ObservationCenter.invalidate(_:with:onChangeIn:)
Observation     ObservationRegistrar.withMutation(of:keyPath:)
AtumMobile      TranscriptViewportState.position.setter
AtumMobile      key path setter for TranscriptViewportState.position
libswiftCore    NonmutatingWritebackBuffer.deinit
SwiftUICore     ObjectLocation.set / LocationBox.set(_:transaction:)
SwiftUICore     ScrollToScrollStateRequest.update()
SwiftUICore     ScrollStateEnqueueRequests.enqueueRequests(_:transaction:)
SwiftUICore     UpdateGroup.Action.callAsFunction ...
```

The owner's repro: in a Bot API app chat with streaming replies, the crash happens "every time i
send a message while im still reading through previous reply (so chat box not all the way scrolled
down yet)".

## Root cause

v1.0.11 (`25ca32eb`, the 120 Hz work) moved the transcript's `ScrollPosition` out of SwiftUI-owned
`@State`. It went into the `@Observable` `TranscriptViewportState`, bound with
`.scrollPosition($viewport.position)` through `@Bindable`. The goal was that the rows' relay and
the static settle/hold helpers could reach it weakly.

SwiftUI writes a bound `ScrollPosition` back each time it processes a scroll request
(`ScrollToScrollStateRequest.update` → binding setter). With the position stored as an observed
property, the following cycle repeats inside one `flushTransactions`:

1. The write-back calls `ObservationRegistrar.withMutation`.
2. `ObservationCenter.invalidate` invalidates the view that read the binding.
3. That view updates and hands SwiftUI the binding again.
4. SwiftUI queues another scroll-to request and writes it back again.

The main thread never leaves the run-loop observer, so the watchdog kills the app (10 s in the
foreground, 5 s on termination).

Why sending while scrolled up triggers it (inference from the code path; the stack confirms the
cycle itself):

- The local echo arrives as `appended(localEcho: true)`. `FollowPolicy` re-attaches
  (`FollowPolicy.swift:146-149`).
- The transcript issues `scrollTo(edge: .bottom)` (`apply`). It is never skipped while an own
  message is still `.sending` (`skipsPinnedBottom`).
- In the same passes:
  - the size-change anchor flips from `.top` to `.bottom`;
  - the own row is added;
  - the composer shrinks;
  - the bot's typing row and streaming reply grow the last row on every token, and each token
    issues another bottom command.
- With layout in flux the edge request does not finish in one pass, so SwiftUI keeps processing
  and writing it back. Each write-back re-invalidated the reader.

When the chat is already pinned to the bottom, the request finishes at once and the write-back
does not come round again. That is why ordinary sends were fine.

## Fix

- `ios/Sources/AtumChat/ScrollCommandSlot.swift` (new): a generic `@MainActor @Observable` holder,
  following `ObservedMemo`'s pattern.
  - `position` is `@ObservationIgnored`. The framework's write-backs, and any reads, re-render
    nothing.
  - `commands` is the only observed property. It changes only in `command(_:)`, the app's own
    scroll requests.
- `TranscriptViewportState.position` became `let scroll = ScrollCommandSlot(ScrollPosition(edge:
  .bottom))`. All ten `viewport.position.scrollTo(…)` call sites now read
  `viewport.scroll.command { $0.scrollTo(…) }`, unchanged otherwise: same targets, same
  `withAnimation` wrappers.
- `.scrollPosition($viewport.position)` became `.modifier(TranscriptScrollPosition(slot:))`.
  - Its body reads `slot.commands` and binds
    `Binding(get: { slot.position }, set: { slot.position = $0 })`.
  - SwiftUI therefore gets the position once per transcript command, in that command's
    transaction (animated commands still animate).
  - Its write-backs go into the unobserved storage and cannot close the cycle.
- Behaviour is otherwise unchanged:
  - `FollowPolicy`, the anchors and the hold/settle logic are untouched;
  - nothing reads the written-back position in a body;
  - the follow logic uses scroll geometry, not the binding.

Alternative considered: restoring `@State` for the position. Rejected because the static helpers
and the rows' relay need to reach the position without capturing the view (the leak `25ca32eb`
avoided). An equality guard on the setter would not be enough on its own: the write-backs can
alternate between values (a pending request against a resolved one).

## Breadcrumb (diagnostic, kept)

- `ios/Sources/AtumChat/ScrollLoopMeter.swift` (new, pure): counts geometry callbacks, content
  changes, row moves and automatic scroll commands in one-second windows. It reports a window
  above either threshold:
  - 240 geometry callbacks a second, twice the frame rate at 120 Hz;
  - 60 automatic scroll commands a second.

  A report also carries a streak of consecutive windows over the threshold.
- `TranscriptView` feeds it from `geometryChanged`, `rowMoved`, the deferred bottom, `holdAnchor`,
  `retryPendingHold` and `apply`. A report logs at most one line a second, Release included,
  through `Logger(subsystem: "app.atum.mobile", category: "transcript-loop")`.
  - The line holds counts, enum states and rounded geometry only: no row IDs, no text, no room.
  - Cost when quiet: one comparison per callback.
- Read it with `log show --predicate 'subsystem == "app.atum.mobile" AND category ==
  "transcript-loop"'` on a sysdiagnose. Or stream it live in Console.app while reproducing. If a
  scroll loop of our own is left (follow/hold commands rather than SwiftUI's write-back), it shows
  as `scrolls=` near 60 or more per second.

## Other candidates reviewed (no change)

- **Lazy carousel inside the eager transcript** (`BotAPIRichViews.swift:174-186`): a horizontal
  `LazyHStack(alignment: .top)` of cards of uneven height. Its height follows the cards it has
  realised, which re-runs the transcript's hold passes. This is the same ingredient as the old
  G-scroll lazy flip-flop (`TranscriptView.swift:161-165`), but here it is bounded. Watch the
  breadcrumb's `contentChanges`. The fallback fix is an eager `HStack` or fixed card heights.
- **Bottom-bar inset churn** (`ChatScreen.swift:220-250`: jump pill, notices, chips strip,
  composer motion). The arrow pill's hysteresis keeps itself stable, and composer growth leaves
  layout through a `Task` (`Composer.swift:132`).
- **Background work**: `TimelineView(.animation)` in `TypingRow.swift:235` and `AtomMark.swift:39`,
  the hairline's `repeatForever` (`SafariView.swift:1098`), and the 30–60 s periodic timelines.
  None of them changes layout or scroll state.
- Other `onGeometryChange` writers don't affect layout: `RootTabs.swift:797`,
  `VoiceNoteViews.swift:110` and `MediaViewer.swift:35`.

## Telemetry facts (no account changes made)

- Release builds start Sentry only with a DSN (`LiveReporting.swift:227-260`). `ATUM_SENTRY_DSN` is
  empty in `ios/App/AtumTelemetry.xcconfig`, so App Store builds report nothing. Sentry is also
  gated on crash-report consent.
- Watchdog kills are SIGKILL and cannot be caught in-process. A hang can only be captured while it
  is happening. What that would take:
  - a build-time DSN;
  - `enableAppHangTracking = true` (or the V2 app-hang tracking);
  - a scrubber change. `ScrubbableCrashEvent` keeps only shipped-code frames, and these stacks are
    almost all SwiftUI/AttributeGraph.
- A free alternative with no account: MetricKit (`MXMetricManager`). It delivers:
  - `MXHangDiagnostic`, main-thread call trees for hangs from about 250 ms;
  - `MXCrashDiagnostic`, which includes watchdog terminations.

  The app does not subscribe to MetricKit today.

## Verification

| Check | Result |
| --- | --- |
| `xcrun swiftc -parse -swift-version 6` on `TranscriptView.swift` and the four new files | OK |
| `xcrun -sdk iphoneos swiftc -typecheck -target arm64-apple-ios26.0 -swift-version 6` on `ScrollCommandSlot.swift` + a replica of `TranscriptScrollPosition` and the `scroll.command` call shapes (plain, `withAnimation`, `id:`, from an `onScrollGeometryChange` action) | OK |
| `swift test --filter 'ScrollCommandSlotTests\|ScrollLoopMeterTests\|ObservedMemoTests\|FollowPolicyTests'` | 46 tests, 0 failures |
| `python3 scripts/design_lint.py` | OK (pre-existing "fewer raw values than baseline" note) |
| `python3 -m unittest tests.test_app_review_hygiene` | 17 tests OK |
| `bash scripts/pre-push-public origin/main HEAD` | PASS (1 new commit; identifiers, secrets via gitleaks, metadata) |
| Full Xcode app build / device run | not run here (no app build on this machine). `TranscriptView.swift` is parse-checked, and its new API shapes are typechecked through the replica |

## Next

- Build on the Mac mini and reproduce on a device. In an app-bot chat, scroll up mid-reply and
  send while the bot streams. Repeat about 10 times, and also with a slow network so the own row
  stays `.sending`. Expect no freeze and no `transcript-loop` lines.
- Run the existing transcript UI tests (G-scroll and blip suites) on the build to confirm follow,
  hold, the pill and search placement are unchanged.
- Decide on hang telemetry: MetricKit (no account) or a Sentry DSN plus app-hang tracking.

Coordinator follow-up after Sol R1 APPROVE: the loop log line now formats geometry with a failable conversion (prints "nan" for a non-finite sample instead of trapping in Int(_:)).
