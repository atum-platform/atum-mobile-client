# Choose a Mac on the phone (feat/mac-choice-iphone, 2 Dec)

Owner, 3 Dec (Asia/Ho_Chi_Minh): "go with your judgement on all", for the Mac
choice for the relay, including choosing a Mac from the phone. Design and
mockup: `_research/mac-choice-1203/DESIGN.md` §1.3 (iPhone), §3 (contract),
§4 I (this slice). Contract: atum-platform PR #992, `atum.work-route/1.5`
(selection `deviceServiceId` behind `x-atum-work-selection-device: 1`, ranked
`machines` on the plan eligibility read) and `atum.agent-turns/1.7`
`io.atum.served`.

## What the phone does

| Piece | Where | Rule |
| --- | --- | --- |
| Selection carries the Mac | `Sources/AtumNativeAPI/WorkModelSelection.swift` (`WorkMacChoice`, `StoredWorkSelection`, `WorkModelSelectionWriteRequest.Body`, `WorkModelSelectionWriteReply.answers`) | Read: `deviceServiceId` absent is Automatic; a non-UUID or `null` is malformed and refused. Write: no `mac` omits the key (the server keeps the stored Mac, so a model or effort pick never moves the assistant); `.automatic` sends JSON `null`; `.mac` sends the id. A reply must carry the model the write named and, when the write named a Mac (or Automatic), exactly that. |
| Header | `NativeDomainClient` `phoneDeviceServicesResponse` + header allow-list in `perform` | `x-atum-work-selection-device: 1` on `work_selection_read`, `work_plan_eligibility_read` and every `work_selection_set` (POST `/device-services` only, the effort header's twin). A Shell that predates 1.5 ignores it. |
| Ranked Macs | `WorkPlanEligibility.swift` `Plan.machines` | Optional, at most 16, unique. Nil from an older Shell. |
| "Runs on" section | `PhoneModelPickerRunsOn.swift` (`workRunsOn`), `PhoneModelPickerWorkSelection.chooseMac`, `PhoneModelPickerList.runsOnSection` | Shown only for the saved Work plan when its ranked list has two or more Macs. Automatic first (checked by default, "Now: {first awake ranked Mac}"), then each Mac in platform order; an asleep Mac says "Asleep" and stays selectable. A tap writes at once through the same fenced, queued Work write (as the saved model's reasoning level does). The Mac facts (`work_subscription_read`) are read only when the section can show. |
| Served marker | `Sources/AtumChat/ServedMarker.swift`, `ItemMapper` (`ChatItem.served`), `LiveConversationStore.latestServed` | Mirrors protocol `readAgentServed`: exact closed shape, version 1, lowercase UUID; anything else is absent. Read from the room's assistant only (personal rooms, transient agent senders, the original content of an edited event). |
| Place icon | `AgentPlaceProjection.resolve(…, ranked:, served:)`, `LiveAssistantProjections.recordServed`, `ChatScreen` `.onChange(of: store.latestServed)` | Named Mac: that Mac, dimmed asleep; a cloud receipt reads `.cloudInstead` ("cloud · {Mac} is asleep"), never another Mac. Automatic: the newest receipt's Mac (labelled Automatic when two or more Macs serve), a cloud receipt is the cloud, else the first awake Mac in the ranked order, else the earlier rules ("your Macs" without a ranking, never a guess). Long-press on the chat title shows the place words. |

## Strings (pending, the way earlier phone copy was)

Not in the pinned export (`atum-design.lock` a43bea60…). Each is read behind
`design.copy.contains` with the phone's table in every shipped locale (en, vi,
ja, zh, zh-Hant), and listed in `tests/test_copy_keys_in_pin.py` `PENDING`.
The desktop lane (D) should export these exact keys; then re-pin and remove them
from `PENDING` and the tables.

| Key | en |
| --- | --- |
| `src.matrix.model-picker-copy.COPY.runsOn` | Runs on |
| `src.matrix.model-picker-copy.COPY.runsOnAutomatic` | Automatic |
| `src.matrix.model-picker-copy.COPY.runsOnNow` | Now: %1$@ |
| `src.matrix.model-picker-copy.COPY.runsOnAsleep` | Asleep |
| `src.matrix.model-picker-copy.COPY.runsOnFallback` | If the Mac you choose is asleep, the agent answers from the cloud and tells you. |
| `src.matrix.agent-place-copy.COPY.macAutomatic` | Working on %1$@ · Automatic |
| `src.matrix.agent-place-copy.COPY.cloudMacAsleep` | Working in the cloud · %1$@ is asleep |

The place words follow the pinned `agent-place-copy` sentence style ("Working
on %1$@") rather than the design's terse tooltip ("Mac mini · Automatic"), so
the two new states read like the four pinned ones.

## Decisions (no-stall, recorded)

- **Every write sends the device header.** Without it the Shell strips the
  stored Mac from the reply, and the sheet would show Automatic after a model
  pick that kept a named Mac.
- **"Now:" is the prediction**, the first awake Mac in the ranked order: it
  says what Automatic picks for the next turn, which is what the caption means,
  and needs no transcript in the sheet.
- **The ranked order is read for the icon only when it matters**: Automatic
  with two or more awake Macs (one extra eligibility read per place load).
- **Receipts reach the roster from the open chat.** The chat's newest marker
  updates the shared place for the title, roster row and card at once. A
  roster row for a chat not opened this session shows the prediction; reading
  every assistant room's timeline for the roster would cost a timeline per room
  (the roster already reads cached timelines only for redactions and fallback
  notices). Follow-up if the owner wants receipts without opening the chat.
- **The reader is `readAgentServed`, not the per-message schemas.** A fallback
  notice that wrongly says `mac` is still read as that Mac; the producer is
  the agent (lane A), and the client reader in the protocol is generic.
- **A stored Mac not in the ranked list reads Automatic** (the server clears
  such a choice in the same transaction; this only covers a stale read).
- `WorkPlanMachine` gains a public init so the scripted host can describe Macs.

## Scripted and UI coverage

`-AtumScriptedMacs two|one` (with `-AtumScriptedWork claude:claude-opus-5-5`):
the saved plan ranks Mac mini (awake) then MacBook Pro (asleep), or the mini
only. `PhoneModelPickerWorkUITests.testRunsOnShowsWithTwoMacsAndRoundTripsTheChoice`
and `testRunsOnIsHiddenWithOneMac` keep screenshots (`runs-on-*-light|dark`).

## Verification (local, 2 Dec)

No Xcode build or simulator here (disk 6 GiB free, swap 4.2 GB).

- `swiftc -emit-module -enable-testing` of `AtumChat` and `AtumNativeAPI`, and
  `swiftc -parse` of every changed App, AppTests and UITests file: clean.
- The two modules built as dylibs plus an ad-hoc XCTest bundle, run with
  `xcrun xctest`: `WorkMacChoiceTests` (10), `AgentPlaceMacChoiceTests` (6),
  `ServedMarkerTests` (3) and the existing `PhoneWorkSelectionTests`,
  `PhoneModelPickerPlanReadReasonTests`, `PhoneWorkPickerFaceTests`,
  `PhoneModelPickerCleanupTests`: 81 tests, 0 failures. This run caught the
  header allow-list in `perform` refusing the new header; fixed.
- Python: `import-design-exports --verify`, `test_import_design_exports`,
  `test_copy_keys_in_pin`, `design_lint.py`, `test_design_lint`,
  `generate-native-push-fixtures --check`, `test_native_push_projection`,
  `verify-native-purchase-contract`, `test_native_purchase_contract`,
  `test_ios_project_sources`, `plutil -lint`: all pass.

Hosted lane check:

- `swift_filter`: `WorkMacChoiceTests|AgentPlaceMacChoiceTests|ServedMarkerTests|AgentPlaceProjectionTests|PhoneWorkSelectionTests|PhoneModelPickerPlanReadReasonTests|PhoneWorkPickerFaceTests|PhoneModelPickerCleanupTests|SubscriptionFallbackTests|ProjectionTests`
- `app_tests`: `AgentPlacePetPresentationTests PhoneModelPickerCopyTests RelayHonestCopyTests`
- UI (`ui-tests.yml`, `only`): `PhoneModelPickerWorkUITests`, light and dark

## Depends on

Platform PR #992 deployed (migration 0592 applied before the Shell). Before
that, the Shell ignores the header and sends no `machines`, so the section
stays hidden and the icon keeps today's rules: the slice is safe to ship first.
The served marker needs lane A (agent) to publish it; until then no receipt
arrives and the icon predicts.

## Hosted CI fix: ambiguous `launch` in the picker UI tests (2026-12-02)

"App target and AppTests" failed to compile `PhoneModelPickerWorkUITests.swift`
(`:31`, `:68`, `:91`: `ambiguous use of 'launch'`). The test class derives from
`AtumUITestCase`, which has `launch(_ scenario: ScriptedScenario? = nil)`; the
slice's private `launch(macs: String? = nil)` gave `launch()` two equally good
candidates. The private helper is now `launchPicker(macs:)`, so every call is
unambiguous and the base helper is left alone. Every UI shard on this PR failed
as a consequence of the build failure, not on its own.
Verified here with `swiftc -parse` only (no Xcode on this Mac); hosted CI builds it.

## Hosted CI fix: missing `AtumDesign` import in AppTests, round 2 (2026-12-02)

After the round 1 rename, "App target and AppTests" still failed to build
(`ios/AppTests/AgentPlacePetPresentationTests.swift:46:23: error: cannot find
'AtumCopy' in scope`). `AtumCopy` lives in the `AtumDesign` module
(`ios/Sources/AtumDesign/AtumCopy.swift`) and the Mac-choice test added by this PR
used it without importing it. The file now has `import AtumDesign`. It was the only
`error:` in the run; the four UI shards failed from the same build failure.
Verified with `swiftc -parse` only (no Xcode on this Mac); hosted CI builds it.

## Hosted CI fix: place projection test expects the ranked read, round 3 (2026-12-02)

With the build fixed, "App target and AppTests" (run 46856069460) failed one of 694:
`LiveAssistantProjectionsTests.testPlaceCombinesOwnerWorkSelectionAndMacsAndSharesTheLoadedValue`,
`LiveAssistantProjectionsTests.swift:48: XCTAssertEqual failed: (["owner",
"work_selection_read", "work_subscription_read", "work_plan_eligibility_read"]) is not
equal to (["owner", "work_selection_read", "work_subscription_read"])`.
The test was stale, not the projection: the fixture has two awake Macs on the saved
`codex` plan and no pinned Mac, which is exactly the Automatic case that reads the
ranked order once per place load (this document, "The ranked order is read for the icon
only when it matters"). The expected request list now includes
`work_plan_eligibility_read`; the stub still answers 404 (an older Shell), so the place
assertion is unchanged. Verified with `swiftc -parse` only (no Xcode on this Mac).

UI shard 3 of the same run (46856069870) failed one of 65:
`HomeShellUITests.swift:1187: error: ... testHomeSearchChannelsMessagesFilesAppearances :
XCTAssertTrue failed - the messages tab did not select`. The Home search tabs are not part of
this PR; in the log the tap on `home.search.tab.messages` itself took about 12 s on the loaded
hosted simulator, after which the 5 s `isSelected` wait expired. `showSearchTab` now waits up to
20 s (it returns as soon as the tab is selected). Verified with `swiftc -parse` only.

## R19 merge preparation

Merged public `main` at `184f30ed`.

Keep R19's Work row availability and accessibility cues and let Runs on use the same per-plan Mac facts. Keep the Mac write on the existing fenced queue. The selectable-plan read still powers Work row cues with one Mac; Runs on still requires two ranked Macs. Preserve both scripted Mac modes and their UI tests with one launch helper, both picker copy sets and their format args, and apply whitespace-only fallback-notice handling in R19's shared `RowPreview.LatestEvent` instead of restoring its former app-local type.

The public workflow's Python checks, offline export and copy inventory verification, design lint, and project plist lint passed locally. Full discovery includes tests for private SDK tooling and legacy pins that already fail on public main. App and UI builds still need the hosted macOS lane.

## Team Space and Board integration

Merged the prepared Board head `a9ed686c`, which incorporates Team Space wave 1. The copy inventory keeps all three features' pending registrations and guarded table readers. Chat combines group-DM conversion and served-marker place updates with R19's presentation and dispatch behavior.

The isolated Swift compile caught the obsolete single-plan facts loader that Git had kept alongside the shared loader. Removed it so the picker has one loader and one facts representation.
