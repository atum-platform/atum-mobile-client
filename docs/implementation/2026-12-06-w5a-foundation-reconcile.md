# Wave 5a iOS foundation reconciliation

The 1.0.2 train foundation combines W1 (`ef00693b`), F0 with its plural fix (`277ea3d6`), and C1 (`50f1f4be`) on public client main `2031821f`. Their common base was r17 (`cf8f9489`). The capture and widget Swift source paths had no overlapping changes on main.

- The XcodeGen spec adds the widget extension, its test target and scheme, shared intents, capture background modes, both URL schemes, and the widget export profile mapping. It keeps the SDK revision and lockfile, combined OAuth settings, Release exclusions, existing privacy manifests, and marketing version 1.0.0. XcodeGen 2.46.0 regenerated the project from the merged spec. All 448 baseline build phase entries and all settings for the seven existing targets are retained. Each of the nine targets is iPhone-only, and each of the four shipping bundles contains its own privacy manifest.
- W1 stores a matching commit ID in each snapshot file. A torn joined read keeps the counts and drops identity. The store accepts counts from the earlier format without a commit ID and republishes the pair on the next write. Activation survives restoration and expires 30 seconds after session readiness with a 120-second cap from arrival.
- C1 shares the intent source, stop trigger, and Live Activity attributes from F0. The 600-second capture finalizes through the existing voice-note engine. The composer retains its 120-second ceiling. The capture queue accepts v1 manifests, writes v2 with the start device ID, removes media after intake, and retains metadata through seven days after a terminal receipt.
- Hosted UI planning preserves the baseline four-shard plan and validates requested class and method selectors. The workflow reports executed counts and fails an empty shard. Lane checks retain SDK fetch retries. The F0 generators accept the exact pre-Wave-5a export pins for r17 and the reconciliation base. New pins must provide the exported copy, including its plural substitutions.

## Verification

| Command or check | Result |
| --- | --- |
| `swift test --package-path ios` | 2,698 executed, 2,698 passed, 0 failed. Target counts were 1,499 AtumDesignTests, 1,115 AtumChatTests, 48 AtumDriveTests, 20 AtumVoiceNoteTests and 16 AtumTelemetryTests. |
| Focused suites within the full SwiftPM run | WidgetSnapshotTests 7, WidgetRouteTests 5, WidgetStoreRaceTests 8, WidgetActivationTests 6, VoiceNoteStreamingTests 6, VoiceNotePlaybackCeilingTests 1, NativeAPITests 11, and the AtumDesignTests class 3. All passed. |
| `xcrun swiftc -parse` and `xcrun swiftc -parse -swift-version 6` | Each parsed 27 changed Swift files across the app, extensions, shared sources, AppTests, SwiftPM sources and SwiftPM tests. |
| `/opt/homebrew/bin/xcodegen generate --spec ios/project.yml --project ios` and `plutil -lint ios/AtumMobile.xcodeproj/project.pbxproj` | Regeneration was repeatable. Project and all four privacy plists passed lint. |
| `python3 scripts/generate-widget-assets.py --check`, `python3 scripts/generate-widget-localization.py --check`, `python3 scripts/generate-voice-localization.py --check` | All passed. The capture localization generator is named `generate-voice-localization.py` in F0. |
| `python3 -m unittest discover -s scripts -p 'test_*.py'` | 27 passed, including 13 generator tests. |
| `python3 -m unittest discover -s tests -p 'test_ios_project_sources.py'` | 8 passed. |
| `python3 -m unittest discover -s tests -p 'test_*.py'` | 98 tests reported with 1 failure, 29 errors and 7 skips. The same cases fail or error on main. They involve the installed app icon differing from its export and inputs absent from the public tree. The standalone checks for the native catalog and native auth, deletion, API and turn fixture generators also report the same missing inputs on main. |
| UI workflow snippets against actual selectors and simulated result bundles | 8 planner cases and 3 reporting cases passed. Default shards matched main. |
| `python3 scripts/design_lint.py` | 0 new findings versus main. |
| `git diff --check` and `bash scripts/pre-push-public 2031821f HEAD` | Both passed. The public guard scanned one reconciliation commit. |

Hosted Xcode execution still needs to prove the app, extension and their XCTest bundles build and run for iOS. The Action button, locked recording, notification handling and Live Activity dismissal also need device checks during assembly.

## Handoffs

- **W3** takes a write ticket at authoritative observation, before debounce and face rendering.
- **C2** uses `CaptureQueue.Item.startDeviceId`, persists the intake transition only after acknowledgement, and calls `removeAfterReceipt` once the terminal receipt is posted. Retry cleanup via queue recovery.
- **C3** uses the controller state and shared stop triggers. Its scripted host selection hands off to I1.
- **F1** replaces the placeholders, uses `readSnapshot(includeIdentity:)` with counts only on accessory families, and keeps the F0 catalog generators until K0 is imported.
- **I1** registers the capture controller and widget navigation dependencies, forwards session readiness to the activation store, binds on consumption, and runs queue recovery and orphan ActivityKit cleanup at startup. The delivery background identifier and both URL schemes are already declared in the app plist.
