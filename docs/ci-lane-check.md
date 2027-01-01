# Hosted lane check

`.github/workflows/lane-check.yml` is the check a worker branch gets before it
joins a pull request. It replaces the Debug build and focused tests that lanes
used to run on the build Mac under the shared build lock. That local work
competed for one spinning external drive and slowed every lane behind it.
`atum-mobile-client` is public, so standard GitHub-hosted runners cost nothing
here.

## How a lane uses it

1. The worker commits locally. Workers never push.
2. The coordinator pushes the worker's commit to a `wip/<lane>` branch with no
   pull request. No other workflow runs on such a push: `public-client.yml`
   runs on pull requests and on `main`; `ui-tests.yml` and `public-guard.yml`
   run only on pull requests.
3. The coordinator dispatches the check from a ref that contains the workflow
   inputs it needs, naming the branch to test:

   ```sh
   gh workflow run lane-check.yml --ref main \
     -f ref=wip/<lane> \
     -f app_tests="MatrixSecurityTests LocalSignOutTests" \
     -f swift_filter="CompanySearchServiceTests|LocalSignOutTests"
   ```

   - `app_tests`: space-separated `AtumMobileTests` classes, `all`, or empty
     to skip.
   - `swift_filter`: a `swift test --filter` regex, `all`, or empty to skip.
   - `extension_tests` accepts space-separated `Scheme:Target[/Class]`
     selectors and runs each one independently. The widget smoke test uses
     `AtumWidgets:AtumWidgetsTests`.
   - `python_tests` accepts a unittest filename pattern under `scripts/tests`, such
     as `test_generate_*.py`. The workflow also runs all three widget and
     capture generators with `--check`.

   The Debug build-for-testing always runs. The run summary records the exact
   commit it checked. Each requested Xcode test run must report at least one
   executed test, excluding skips. The summary records test counts by selector.
4. On a green run for that commit, the coordinator merges or pushes the lane
   into its pull request. The full PR checks then run once.
5. The coordinator deletes the `wip/<lane>` branch once it has been folded in.

The dispatch ref selects the workflow file. The `ref` input selects the code
under test. For a worker branch introducing new inputs, point the dispatch ref
at that branch until those inputs are present on `main`.

```sh
gh workflow run lane-check.yml --ref wip/widgets-foundation \
  -f ref=wip/widgets-foundation \
  -f extension_tests=AtumWidgets:AtumWidgetsTests \
  -f python_tests='test_generate_*.py' -f app_tests=all
```

Regenerate `ios/AtumMobile.xcodeproj` from `ios/project.yml` with XcodeGen
2.46.0 (`cd ios && xcodegen generate`).

## Pull request coverage

The public client job runs portable checks on Linux. The OpenStep strings
test needs Apple's `plutil`, so the macOS app job runs it before building
`AtumMobileStateTests`. That shared scheme hosts `AtumMobileTests` in the
app. The RC3 test runs separately with its loopback fixture. UI shards use
the `AtumMobile` scheme's single archived Products directory.

The portable copy check reads each source and fixture once and checks all
134 retired namespaces for dotted references and quoted names.

Run both horizontal swipe cases in `MessageMenuUITests`. With animations
disabled, the chat slid back into place after an edge drag in run
`53189540338`. The edge test now uses normal system transitions. At the
height of a visible message, one fast swipe from 2% to 95% of the screen
width must close the chat without starting a reply. A swipe inside the
message must start a reply and leave the chat open.

For lifecycle changes, include `ChatActionsSDKTests` and the notification
extension tests. Check that a foreground trip resets only transient retry
delays, a cancelled push cannot pause its successor, and queue cleanup
finishes before a new SDK client starts. Package tests cover wire timestamp
precision, deferred voice cleanup and backup exclusion after cache removal.
Device memory pressure and actual simulator test counts require runtime
checks.

Keep `AgentDeskBellUITests` in the iPhone UI shard. Each of the four
English and Vietnamese light and dark cases runs the desk, export recovery
and both notification states. Giving each case its own XCTest keeps all
sixteen launches while applying the per-test time limit to each case.

In the English light case on 87b53c03 the quiet account face dimmed on
the tap, but the test never found Settings. Keep the single tap and the
eight-second wait. On failure, compare the first four recorded ring
changes with the screen recording and accessibility hierarchy. A true
value means the face registered as open. A following false means it
closed. An empty list is inconclusive, including when the probe file
was unavailable. The test still requires the Settings screen itself.

The two-device app-start test gives both devices the same initial empty
room lookup. They still submit independent rooms and compete for the
canonical room. This makes the real arbitration and losing-room cleanup
assertions run even when one task finishes before the other is scheduled.
Run `swift test --package-path ios -j 2 --filter AppStartTests` for this
path. A focused Swift 6.4.4 build of the three dependencies and this
test file passed all 42 app-start tests. Twenty more runs of the
competing-device case passed with ten rounds each.

The RC3 Swift and Rust rotation test prints up to 120 local events on
early exit. The test server records elapsed milliseconds, iteration,
connection number and fixed event names. Look for the last accepted
connection, TLS state, first byte, request class and send completion.
Keep payloads, credentials, URLs and headers out of the trace. The
original timeout, failure and assertions remain in force.

Run the RC3 step in the public client workflow for the complete check.
An isolated Swift 6 check of the same server on macOS served three
groups of twelve concurrent loopback version requests. The trace held
120 events and excluded the test header value, endpoint and path.
That exercise used HTTP. It cannot explain the earlier iPhone TLS timeout.

In the iPhone About test the recording showed a stationary, fully visible
row. The test took another ten seconds checking the same row and the
panel stayed open after the touch. The cause of the missed touch is
unknown. Stop searching as soon as the row is hittable and reuse it for
one 0.1 second press. The destination still has to appear within three
seconds on the first attempt. Check the recording and both screenshots
in the hosted UI shard for
`AppSidePanelUITests/testAppManageAboutShowsDeclaredRowsWithTheirHosts`.
The scripted test still checks row order, declared hosts, omission of the
held support link and the in-app browser.

Swift 6 type checking against the iOS Simulator XCTest framework passed
for the test class and both test support files with the launch arguments,
scenario arguments and accessibility identifiers they use. Run the whole
UI shard to check the gesture. The local Python checks passed all 111
repository tests and 27 public boundary tests with
`python3 -B -m unittest discover -s tests` and
`python3 -B -m unittest scripts/test_public_guard.py`.

A name enables Create in the new assistant sheet. Show the Cloud terms
below the name helper, before the optional fields. In the failed Vietnamese
recording a row below the keyboard could report itself hittable, and all
six return gestures moved the sheet while leaving its content in place.
Remove the special drag path. The UI test now enters a unique name and
checks the order and bounds of the field, terms and Create between the
navigation bar and keyboard. It still checks the disabled name, retry
and original setup. Inspect `new-assistant-terms-at-create-vi` in the
hosted run of
`HomeShellUITests/testNewAssistantShowsCloudDisclosureAndKeepsTheSameSetupRunning`.
Check the shelf and large text separately.

`swiftc -parse` passed on the sheet and both changed test files.
With the iOS Simulator XCTest framework, Swift 6 type checking passed
for HomeShellUITests, AtumUITestCase, SettingsUITestSupport and
TranscriptUITestSupport using the app launch arguments and the scenario
and identifier declarations they reference. The project file passed
`plutil -lint`, the design lint baseline held, and both Python commands
above passed again (111 and 27 tests). Hosted UI execution is separate.

### Reaching optional fields with the keyboard visible

On `7e1cd78a` the [Vietnamese assistant test](https://github.com/atum-platform/atum-mobile-client/actions/runs/53103921621)
entered a name and verified the handle, then failed to find the job field.
In the result bundle, use `xcrun xcresulttool export attachments` for
`AssistantsWave3UITests/testNewAssistantHasDesktopsFieldsAndTheHandleFollowsTheName()`.
Compare the screen recording at 24 and 96 seconds with the touch coordinates
in the synthesized events. All 24 swipes started on the keyboard at (195, 522)
and ended at (195, 322). The form stayed still.

Drag inside the form, clear of the text fields. For photo, description and
job require the whole control to be visible and hittable between Back and
Create. Keep the keyboard open, check Create's label and never submit.
Inspect `as3-new-assistant` in the next hosted run. The revised test and
its three support files passed focused Swift 6 type checking against the
iOS Simulator XCTest framework.

## What stays on the build Mac

- TestFlight archive and upload. These need the signing certificate and the
  App Store Connect key, which stay off GitHub.
- The `LOCAL_ONLY` UI classes and tests listed in `ui-tests.yml`, because they
  need the private simulator content-size runner (see `docs/ci-ui-tests.md`).
- A local reproduction, when a hosted failure needs one to diagnose.

## Limits

- Hosted macOS concurrency is shared with the pull-request checks. With several
  PRs in flight, a lane check can queue behind their shards.
- Lane checks and UI shards retain their `.xcresult` bundles for 3 days.
