# R17 iPhone integration

## 2026-12-01

- Base commit `22a70c6c` includes the r16 integration and the auth
  sign-out recovery changes.
- Merged `feat/r17-voice-note-copy` at `c4011128`. VN1 engine
  (`714f0cf3`) and VN2 UI (`78ed0716`) are ancestors of this commit.
  Kept both the auth fixture and voice-note build and file references in
  the Xcode project.
- Merged `feat/r17-t3-model-picker` at `271620c7`. Kept the voice audio
  and T3 Code notices in the app bundle. The shared chat UI test exercises
  the T3 Reasoning page. The picker copy test asserts the exact T3 words,
  including `None`. Package copy tests cover the desktop export's `Off`
  and the level labels the two surfaces share.
- Updated the hosted UI quarantine selector to the renamed Reasoning
  test so the existing exclusion remains in force.
- Repinned to desktop PR #204's merge commit. The export files and manifest
  compared byte-for-byte with VN3. See [the repin record](r17-copy-repin-wave4q.md).

## Initial checkpoint verification

- `python3 -m unittest tests.test_copy_keys_in_pin tests.test_import_design_exports tests.test_info_plist_localization tests.test_design_lint tests.test_ios_project_sources`
  passed 36 tests, exit 0. Discovery runs for `test_native_catalog.py` and
  `test_native_push_projection.py` passed another six tests, exit 0.
- `python3 scripts/import-design-exports --verify`,
  `python3 scripts/design_lint.py`, and `plutil -lint` on the Xcode
  project and app property list each exited 0. `swiftc -frontend -parse
  -enable-bare-slash-regex` parsed 58 changed Swift files, exit 0.
- `xcrun xcstringstool compile ios/App/InfoPlist.xcstrings` exited 0.
  The compiled microphone permission string matched the export in all
  five locales.
- The quarantine selector resolves to the renamed XCTest method.
- `swift package --package-path ios dump-package` exited 0 and included
  the `AtumVoiceNote` product and its test target.
- `python3 scripts/public_guard.py --base origin/main --head HEAD` passed
  on the two-merge checkpoint, exit 0. Re-run it on the repin commit.
- `lockf -k -t 300 /Volumes/AtumTestFlight/.heavy-build.lock` exited 75
  while another lane held the lock. The queued arm64 Debug
  `xcodebuild build-for-testing` and focused `test-without-building`
  never started. The command used the AtumMobile scheme, iPhone 17e
  simulator, two jobs, and external `r17-integration/dd` and
  `r17-integration/spm` paths. Local UI verification is pending for both
  features, including the quarantined current-model Reasoning test.

The coordinator can run the [hosted lane check](../ci-lane-check.md) on
the assembled revision with `PhoneModelPickerCopyTests VoiceNoteMatrixTests
ComposerDictationTests` and Swift filter `PhoneModelPicker|VoiceNote|AtumCopyTests`.
The hosted UI shards cover the eligible picker and voice-note tests.
LOOK-EDGE, APPS-CS and PET were separate inputs at this checkpoint. PET depended
on desktop wave 4s.

## 2026-12-01 assembly

- Started from `origin/feat/r17-integration` at `e8a34d05`. Merged client
  `origin/main` at `ee1778c8` (PR #127, AUTH-A3b) without textual conflicts.
  The project includes both the voice-note product and `MatrixSDKExchangeStore.swift`,
  with the SDK pin and sign-in recovery from `main`.
- Imported the desktop PR #213 merge at `a43bea60`. See the
  [wave 4s and ASR-C1 repin record](r17-copy-repin-wave4s.md).
- Merged APPS-CS (`feat/drop-coming-soon-apps`, `271e210c`) without textual
  conflicts. Home and Store filter unavailable catalog placeholders with
  `roster_state: coming_soon`, while bot shortcut preferences remain readable.
- Merged LOOK-EDGE (`fix/chat-look-under-header`, `0f6847cb`) without textual
  conflicts. Chat Look renders under the glass header and the transcript uses
  the system soft effect on both vertical scroll edges.
- Merged PET1/PET2 (`feat/r17-pet-sprites`, `66aca7f2`). The companion uses the
  exported stage tuning and sprite sheets, and Hide/Show uses the account's pet
  binding. Resolved six file conflicts. Kept the final desktop lock, manifest
  and pin assertion over PET2's provisional repin (`2c8bc3e6`). Re-ran the
  importer against `a43bea60` to preserve the exact vendor tree, including
  ASR-C1. Kept the integration versions of `PhoneModelPickerCopyTests`,
  `AtumCopyTests` and `ChatInfoUITests`, which cover the current T3 Reasoning
  page and the shared wave 4q copy. The provisional UI assertion targeted the
  previous segmented control. The existing account and sign-in screens retain
  their branch-provided copy wiring.

### Assembly verification

| Command | Exit | Result |
| --- | --- | --- |
| `python3 -m unittest tests.test_copy_keys_in_pin tests.test_import_design_exports tests.test_info_plist_localization tests.test_design_lint tests.test_ios_project_sources` | 0 | 36 tests passed. |
| `python3 -m unittest discover -s tests -p 'test_native_catalog.py'` | 0 | 4 tests passed. |
| `python3 -m unittest discover -s tests -p 'test_native_push_projection.py'` | 0 | 2 tests passed. |
| `python3 scripts/import-design-exports --verify` | 0 | Local pin and resource digests passed. All 51 vendor files, including the manifest, also matched desktop `a43bea60` byte for byte. |
| `python3 scripts/design_lint.py` | 0 | 561 baseline findings across 43 files. |
| `plutil -lint ios/AtumMobile.xcodeproj/project.pbxproj ios/App/Info.plist` | 0 | Both property lists passed. |
| `swiftc -frontend -parse -enable-bare-slash-regex` and the same invocation with `-D DEBUG` | 0 | 119 changed Swift files, combining the diffs against `origin/main` and `e8a34d05`. |
| `git diff --check origin/main...HEAD` | 0 | No whitespace errors. |
| `python3 scripts/public_guard.py --base origin/main --head HEAD` | 0 | Standalone outbound guard passed on assembly merge `66e86b26`. |

The local SwiftPM attempt resolved the dependencies and started compiling.
It reached the 150-second limit before the selected tests could run (timeout
exit 124). It used one job, external scratch space, and no simulator:

```sh
swift test --package-path ios --scratch-path /Volumes/AtumTestFlight/r17-assembly/spm -j 1 \
  --filter 'PhoneModelPicker|VoiceNote|AtumCopyTests|Pet(StageModel|Sprite)Tests|AgentPet(Visibility|Projection|Name)Tests|NativeDomainClientTests|S2PolicyTests|AppStartTests|MobileFounderTests|RosterProjection|ChatListSnapshot|Look|OIDC|MatrixSDKBindingTests|MASHTTPTests'
```

### Hosted lane check

Use these inputs with [lane-check.yml](../ci-lane-check.md) on the assembled
head. The AppTests cover the picker, audio and dictation, roster and Store,
chat looks, pets and the AUTH-A3b merge. The package filter covers their
corresponding policy, rendering data, copy, audio and custody tests.

```sh
app_tests='PhoneModelPickerCopyTests VoiceNoteMatrixTests ComposerDictationTests SpeechDictationEngineTests ChatActionsSDKTests S2StateTests StoreCommercePresentationTests AppSidePanelStateTests AccountSettingsStateTests ChatLookStateTests AgentPlacePetPresentationTests LiveAssistantProjectionsTests MatrixSecurityTests'
swift_filter='PhoneModelPicker|VoiceNote|AtumCopyTests|Pet(StageModel|Sprite)Tests|AgentPet(Visibility|Projection|Name)Tests|NativeDomainClientTests|S2PolicyTests|AppStartTests|MobileFounderTests|ChatListSnapshot|LookPresentationTests|LookPackTests|LookAssetTests|RoomLookTests|ChatPanelPolicyTests|ChatCopyContractTests|OIDC|MatrixSDKBindingTests|MASHTTPTests|LocalSignOutTests'
```

The lightweight local assembly leaves app compilation and simulator UI
verification to the hosted lane and UI shards. Relevant UI classes include
`VoiceNoteUITests`, `R16L7ParityUITests`, `ChatInfoUITests`,
`PhoneModelPickerCatalogUITests`, `PhoneModelPickerWorkUITests`,
`StoreCommerceUITests`, `ChatLookUITests` and `AgentPlacePetUITests`.
`ChatInfoUITests/testAssistantComposerReasoningLevelSavesTheCurrentModelWithTheChosenLevel`
remains in the hosted quarantine. The selector resolves to the current test.

## 2026-12-01 coordinator merge of AUTH-1B

- Merged client `origin/main` at `bb8b676a` (PR #128, AUTH-1B, pilot flag
  off) into the assembly without conflicts. `import-design-exports --verify`,
  `tests.test_copy_keys_in_pin`, `tests.test_ios_project_sources` and
  `public_guard.py --base origin/main --head HEAD` each exited 0.
- Local Xcode build and UI tests were not run (swap and disk below the
  local-build bar). The r17 client PR's hosted checks are the build, app-test
  and UI-test evidence.

## 2026-12-01 room send-queue initialization

- Hosted run [46524137829](https://github.com/atum-platform/atum-mobile-client/actions/runs/46524137829)
  died in the voice-note fixture's cold `Room.enableSendQueue(false)`. The
  `60db161a` Swift binding maps the crash at line 11909 to that setter. Both
  room queue accessors can lazily spawn a monitored Tokio task, so calling
  either first from Swift can abort the process.
- The fixture now awaits timeline creation with the production configuration. The SDK's
  [timeline builder](https://github.com/matrix-org/matrix-rust-sdk/blob/97a1589b70bd122c1d66e0d68ea008d8554076a5/crates/matrix-sdk-ui/src/timeline/builder.rs#L226-L228)
  initializes the per-room queue and the client retains it. The fixture checks
  both queue transitions and still verifies the encrypted upload, direct send,
  wire metadata, readback and decryption with the queue disabled during send.
- Resend and share delivery already await timeline construction before touching
  the queue for that same room. Client upload-progress configuration writes an
  atomic flag, and the client queue status subscription spawns via the SDK
  runtime handle. The app changes document the timeline prerequisite.
- Swift parsing with and without `DEBUG`, `git diff --check` and the six
  `tests.test_ios_project_sources` tests exited 0. The branch's hosted
  `App target and AppTests` check supplies simulator verification.
- Hosted AppTests on `74fa1fa1` no longer panicked. The configured
  production timeline asked the fixture homeserver for an endpoint it doesn't
  serve (`M_NOT_FOUND`, "Fixture endpoint unavailable"). The test now builds
  the plain `room.timeline()`, as the passing queue test does against the same
  fixture. That registers the room's send queue in the same way.
- `3e8115a3` still failed with `M_NOT_FOUND`, so the timeline configuration
  wasn't the cause. The fixture now serves `/context/` for the read-back
  event, which newer SDK pins may use. Its 404 message names the method and
  path, so any further missing route is identified directly.
- The named 404 on `3a781020` was `GET /_matrix/client/v1/media/config`: the
  newer SDK reads the upload limit before uploading. The fixture now serves
  `m.upload.size` (50 MiB).

## 2026-12-01 hosted UI shard 2 follow-up

- Updated Gigi’s test to verify the chat-column bounds and composer access despite transparent sprite padding, revealed picker rows between both bars and cleared staging via the saved ChatGPT row, and scrolled to the PDF before verifying that Back cancels its scripted download. The UI tests type-checked against the iPhone Simulator SDK; the focused simulator run was deferred to hosted CI with 1.38 GiB of swap free and no booted phone.

## 2026-12-01 hosted UI shards 0 and 1 follow-up

- Shard 0 reached Save in both assistant-card tests. The scripted offer write left the cloud destination on Luna, so the card read back stale data. The debug fixture now updates the destination projection alongside the offer. The tests check T3's staged selection, Save, the single write, and the selected model on reopening.
- Shard 1 stalled just after Record. Changing branches of the SwiftUI `Group` removed the phase reader, whose disappearance reset the phase and switched the branch again. Attaching the reader to the persistent composer stack preserves the controls, meter cadence, and layout. A focused SwiftUI reproduction hit eight removals before its safety limit with the original placement and zero with the fix. The tests now accept a valid recording clock past zero, including when a hosted query misses the first second. [SwiftUI Group](https://developer.apple.com/documentation/swiftui/group)
- Both updated UI test files type-checked against the iPhone Simulator SDK with an `AtumChat` module from current sources. The changed app sources parsed, all six `tests.test_ios_project_sources` tests passed, and `git diff --check` passed. Simulator execution remains with hosted CI because the local machine had about 1.3 GiB of swap free and no booted simulator.
- Hosted shards 0 and 2 on `c8f139c1` failed to compile: the fixture read `ManagedModelDestinationSource.rawValue`, which is `fileprivate` in AtumNativeAPI. The debug fixture now spells the wire value itself (`scriptedSource`), and the API stays unchanged. The file parsed locally, and hosted CI does the full compile.
- Hosted shard 1 on `8ec636ac` got past Record. It then failed `testRecordStopReviewThenDiscardInDesktopOrder` because it expected a square Send frame. The review Send is a 36 pt round circle in a 44 pt-wide hit target (`VoiceNoteViews.inkCircle`), so its accessibility frame is 44 × 36 by design. The test now checks the 44 pt target and that the height doesn't exceed the width. The UI is unchanged. The same run's `PhoneApprovalsUITests.testApprovalStatesAppearances` failure ("devices page did not open") is the known hosted-runner timing flake seen on #95 and #111. This PR doesn't touch that screen.

## 2026-12-01 REL-B1 hide placeholders for public accounts

- Branch `feat/rel-b1-hide-placeholders`, on `origin/feat/r17-integration`.
  Accounts without beta features no longer see the Team Space tab, page or
  Settings section. Discover drops unowned hires and skills and the empty
  Assistants "Coming soon" shelf. The New assistant sheet has no Ready to hire
  shelf, and the assistant card has no "Find more skills". Routes into
  company rooms land on Chats.
- Connections loses its never-live Apps and Google "Not available yet" rows
  for every account. Beta accounts are otherwise unchanged.
- Left visible: the model picker's "Sonnet 5.5 · Coming soon" (not beta-gated;
  needs an owner call), the Memory disclosure's "Not available yet" (with B2),
  and the beta-revoked-mid-flow states.
- Verification: the Debug compile was skipped (637 MB swap free).
  `TeamSpaceBetaGateTests` passed 5/5 as a standalone bundle. UI tests
  type-checked against the simulator SDK. Design lint and the copy-key, design
  and project-source unit tests passed. `public_guard.py` exited 0. Inventory, details and the lane-check
  command are in `docs/plans/rel-b1-hide-placeholders.md`.
