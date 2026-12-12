# 2026-12-12: picker parity and one microphone (iOS)

- **Branch:** `feat/ios-picker-parity-mic`, from `main` at `e76b9c7a`. Committed locally only: no push, PR or CI.
- **Owner request** (2026-12-12, relayed by Platform MASTER):
  - T3 picker parity in Chats and Work.
  - One composer microphone for voice notes.

  The audit, with file:line for upstream and iOS and the Platform metadata list, is [2026-12-12-picker-parity-audit.md](2026-12-12-picker-parity-audit.md).
- **Upstream:** T3 Code (MIT) at `ed478ae0`, `apps/mobile-nitro` and `apps/mobile`. Credited in `ios/App/Resources/ThirdPartyNotices/T3Code-ModelPicker-NOTICE.txt` and `THIRD-PARTY.json`.

## What changed

### Picker (Chats and Work share one sheet: the assistant chat's composer chip)

- **Short name beside the mark.** The chip draws T3's short name ("Opus 5.5" for "Claude Opus 5.5").
  - The code: `PhoneModelPickerCatalog.chipName`, `shortName`, `nativeFamilies`, and `ModelShortName`, a Swift port of T3's `modelShortName`.
  - The chip's accessibility label, the UI-test label and the row names keep the full name.
  - A face drawn without its mark (a remembered name, or a warning glyph in the mark's place) keeps the full name.
- **Staged reasoning.** Atum options use the focused offer, including its Proton note. The current Work read only lists the assistant-wide effort vocabulary. A staged Work pick omits effort until the model and the resolved Mac can prove support. Starring the first favourite in a manually expanded provider keeps the section visible.
- **Legacy fold, gated.** `PhoneModelPickerCatalog.sections` implements nitro's "Show more" fold:
  - Older models go last.
  - The chosen model and starred models always show.
  - A search and Favorites only stay flat.
  - Nothing is cut by count.

  `Entry.isLegacy` is false for every row until a contract carries the flag, so nothing folds today. Legacy is never inferred from position or name. The toggle row reuses the fold's pending "Show more" / "Show less" words.
- **Favourites visible on open.** A non-primary provider section that holds a starred model now starts open, as does one holding the applied model. Nitro opens on its Favorites rail.
- **Scripted host.** `-AtumScriptedPickerReads work-efforts` makes the scripted Work read advertise low, medium and high. A scripted Work write logs ` effort <level>` when it carries one. The DEBUG chip probe also logs `chip.name <visible name>`.

### One microphone

- **Retired:** the in-app dictation control and its engine.
  - Deleted: `ios/App/Chat/Dictation/` (`ComposerDictation`, `ComposerDictationCopy`, `SpeechDictationEngine`) and `ios/AppTests/ComposerDictationTests.swift`.
  - Removed: `ComposerRules.showsMicButton`, `AccessibilityID.composerDictationRefusal`, and `VoiceNotePresentation.showsStart(dictationActive:)`.
  - `AccessibilityID.composerMic` stays only so UI tests can assert the retired mic is gone.
  - The pending key `mobileDeviceCopy.dictationListening` is removed from `tests/test_copy_keys_in_pin.py`.
- **The one mic** is the existing `VoiceNoteStartButton`, with record, review and send. It shows only where voice-note admission finds a transport:
  - people chats
  - a cloud-answered assistant
- **No mic** in a Work (Mac) answered assistant, an app bot, a company room or a thread. No button that cannot send is drawn.
- **Unchanged:** OS keyboard dictation (the system's key) and Action Button capture. No capture, held-recording or auth file changed.

## Decisions

- **Assistant-level writes only** (coordinator steer, Astra P1-5).
  - No thread-scoped model write was added.
  - No "this chat only" wording was added.
  - Host and access rows are untouched and read-only.
  - The existing `work_selection_set` and the cloud writes carry every save.
- **No changes to existing sessions.** Opening, previewing, staging and choosing a staged level write nothing (unit and UI tests). Only Save writes.
- **Copy.** No new user-facing words. "Show more" / "Show less" reuse the message fold's pending words, which exist in all five locales. The "Legacy" badge is not drawn until Neon authors a key. The keys owed are listed in the audit.
- **Platform.** SQL 0597's 16 caps, strict old bootstrap and effort v2 are untouched. No new wire field, header or decode. `isLegacy`, `shortName`, per-model Work levels and catalog completeness are proposals only.
- **Not touched:**
  - PR #185 and the capture, held-recording and auth code
  - the RD-1 header files (`HomeScreen.swift` header rows, `DriveScreen.swift`)
  - `HomeShellUITests.swift`, `ScriptedCaptureHost.swift` and `VoiceCaptureOverlayUITests.swift`

  New UI tests are in new files.
- **Info.plist.** The microphone prompt still mentions dictation, and `NSSpeechRecognitionUsageDescription` is now unused. Both need a desktop-export copy change, so both are left as they are and listed for Neon. `tests/test_info_plist_localization.py` still requires the speech key.
- **Second picker left alone.** `PhoneModelDestinationsPicker` (the card's pushed picker) shows no applied-model Options. It is unchanged so it does not show Options only for staged Work rows.

## Tests

- **New unit tests:**
  - `ios/Tests/PhoneModelPickerParityTests.swift` (11 tests): short names (upstream's own table plus Atum cases), the chip name, legacy grouping (fold, chosen and starred always shown, search and Favorites flat, no top-N cut), a provider opening for a favourite, preview-without-write (`levelChoice`) and the single Save write (`commit`).
  - The Work selection regression verifies the exact model-only request despite advertised global efforts.
- **New UI tests** (compiled by syntax only; see below):
  - `ios/UITests/PhoneModelPickerParityUITests.swift`: the chip's short name, previewing writing nothing and ✕ discarding, and Save omitting unverified Work effort.
  - `ios/UITests/SingleMicrophoneUITests.swift`: exactly one mic, which records a voice note; no mic without a transport; no dictation mic with a draft.
- **Updated:**
  - `ComposerAndMenuUITests`: the controls-row order uses the one mic, and the retired mic is asserted gone.
  - `R16L7ParityUITests`: the one-row check uses `+`.
  - `VoiceNotePresentationTests` and `ComposerAndMenuTests` (`ComposerRulesTests`).

## Verification

| Check | Result |
| --- | --- |
| `swift build --target AtumNativeAPI` | Build complete |
| `swift build --build-tests` (whole package) | Build complete |
| `swift test --skip-build` (every SPM test target) | exit 0, 0 failures (AtumDesignTests 1429 tests, plus AtumChat, VoiceNote, Drive, RichText and Telemetry bundles) |
| `swift test --filter 'PhoneModelPicker\|PhoneWorkSelection\|PhoneWorkPickerFace\|ModelPickerPreferences'` after the last change | 139 tests, 0 failures |
| `swiftc -parse` on every changed App, AppTests and UITests file | OK (syntax only) |
| `python3 -m unittest tests.test_ios_project_sources tests.test_copy_keys_in_pin tests.test_info_plist_localization tests.test_design_lint` | 31 tests OK |
| `python3 scripts/design_lint.py` | exit 0 |
| `xcodegen generate` | Project regenerated. Only this change's hunks were kept; the worktree-folder LICENSE group drift was dropped. |
| `python3 scripts/public_guard.py --base origin/main --head HEAD` | PASS, exit 0 (on `1bdf59ad`) |
| `xcodebuild` / simulator / UI tests | **Not run**: the brief forbids it (disk, about 5 GiB free) |

**App files not compiled** (type-checked by nobody yet; hosted CI or the Mac mini must build them):

- `ios/App/Chat/Views/Composer.swift`, `PhoneModelPicker.swift`, `PhoneModelPickerList.swift` and `ScriptedChatHost.swift`
- `ios/App/Chat/VoiceNotes/VoiceNotePlayback.swift` (comment only)
- `ios/AppTests/ChatViewsOptimizationTests.swift` (comment only)
- `ios/UITests/ComposerAndMenuUITests.swift`, `R16L7ParityUITests.swift`, `PhoneModelPickerParityUITests.swift` and `SingleMicrophoneUITests.swift`

## Follow-ups

- **Platform metadata** (proposed only; list in the audit):
  - `isLegacy` per model
  - an optional `shortName`
  - per-model Work `efforts` and `defaultEffort`
  - levels for ChatGPT plan, OpenCode Go and own-key models
  - catalog completeness or a cursor
- **Neon copy** (list in the audit): a "Legacy" badge key, optional picker-owned "Show more" / "Show less" keys, and the microphone purpose string reworded for voice notes only. After that, remove `NSSpeechRecognitionUsageDescription` and update `tests/test_info_plist_localization.py`.
- **Search ranking.** Nitro ranks results (`rankModelPickerSearch`, short-name and favourite weighting); iOS keeps T3 mobile's substring match. Not requested; tracked here.
- **Build and run.** An `xcodebuild build-for-testing` plus the four UI test classes above on the Mac mini or hosted CI before merge.
- Review correction: the assistant-level list cannot prove effort support on a pinned Mac. Staged Work selections omit effort and carry their exact plan/model. The Proton note follows the staged Atum row and a first favourite keeps an expanded provider visible. All 138 focused package tests passed. Native recheck required for this revision.

## Native eligibility evidence

The clean simulator build at cf78d49f compiled. Eight of nine tests passed including all three single microphone and three R16L7 tests. The failed Work save case recorded Sonnet and Opus marked Unavailable after loading, despite a successful element lookup and a tap at (175, 585). No Save was reached. The run also logged an event loop idle timeout. The reason eligibility degraded remains unconfirmed.

Both Sonnet tests now require an enabled, hittable row before the single tap and stop before Save unless the selection is confirmed. A failure records a screenshot and bounded hierarchy for the specific stage. No changes to product eligibility, timeout budgets or fixture grants. Swift parse and diff checks passed. Rerun the two staging tests on the simulator.

The native composer check reported both target edges at x=346. The 36 pt circles have an 8 pt visual gap, with both hit regions extending 4 pt into that gap. Assert at least 44 pt width and no overlap, allowing the shared boundary. The people/group case passed. Parse checked, agent case needs native rerun.

## Recording permission cleanup

No Speech framework use remains in App or Sources. Removed the unused speech
recognition declaration from the app plist, XcodeGen and localized projection.
The generator requires the existing microphone export and ignores the old
speech key even if Desktop continues to supply it. The pinned export and
current microphone wording remain unchanged. A memory-only dry run preserved
all five approved replacement strings exactly. Import the reviewed export
when available and align the base Vietnamese value before release.

38 localization, project, copy and review hygiene tests passed. Plist lint
and diff checks passed. The preceding 515e74ed native preview rerun passed
without writing the staged choice. This permission-only change has not been
built into an iOS app.
