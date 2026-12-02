# R17 PET1 chat companion: roam, interact, hide

The owner's r16 report (30 Nov 2026): the iPhone companion "doesn't roam like on
desktop", "can't interact with it", "can't even hide it off". This lane ports the
behaviour desktop renders: the companion walks and loafs across the chat column,
takes a tap and a long press, and hides and shows from the account's pet setting.
It builds on W4-AK1/AK2 (`docs/ports/w4-ak1-pets-place-engine.md`,
`docs/ports/w4-ak2-pets-place-ui.md`).

**PET2** (branch `feat/r17-pet-sprites`, on PET1's `wip/r17-pet-companion` `133505d7`) replaces the still with
desktop's sprite sheets and moves every engine number to the design export (wave 4s). See "PET2: sprites" below.

**PET-SEAT** (1 Dec 2026, branch `fix/pet-seat-on-composer`) supersedes three PET1/PET2 rules: her feet stand on the
composer's measured glass edge, the phone draws her at its own small whole-pixel size instead of desktop's window size,
and a hold picks her up to carry her (no more context menu). See "PET-SEAT" below. Rows that it changes are marked.

Desktop source: `~/projects/atum-desktop` on `main` (`56007e11`), read only.
Paths below are under `apps/desktop/`.

## Rules

| Rule | Desktop | Phone | Match |
| --- | --- | --- | --- |
| One engine decides each beat: rest (62 %), stroll, a gesture (18 %), a routine (10 %); exponential dwell 1.5–13 s, mean 4.2 s; strolls lean 85 % toward the roomier side and cover at least 45 % of the line or 110 pt. | `shared/pet-engine/decide.ts:301-599`, `behaviour.ts:44-175,197-265`, `profile.ts:7-19` | `ios/Sources/AtumChat/PetStageEngine.swift` (`decide`, `dwellMs`, `strollTarget`, `gesture`, `routine`), numbers from `PetStageTuning` (`pet-engine.json`) | Same order of rolls. PET2: the numbers are read from the export, per locomotion profile, not copied. Ledge hops and the `lookout` routine are not reachable on one line (see Deviations). |
| Walk pace is 0.8 body widths per sprite loop (1.1 s) and linear, for a `walk` pet; other locomotions keep their profile speed. | `shared/pet-engine/lane.ts:201`, `motion.ts:27-48`, `src/matrix/pet/stage.tsx:187-189` | `PetStageModel.profile`, `PetStageEngine.speed`, `PetStageEngine.position`, `Motion.travel` (`ios/App/DesignSystem/Motion.swift`) | Same, from `roam.stridePerLoop` and the sheet's `loopMs`. The body glides with one linear animation per walk while the sheet steps its running row. |
| Work owns the pose and consumes commands: working → run, waiting → waiting + "your turn", failed → failed. | `decide.ts:445-455`, `src/matrix/pet/presentation.ts:31-57` | `PetStageEngine.decide`, `AgentPetStage(working:)` from `ChatScreen.swift` | Partial: the phone has no per-room turn activity in the chat, so it uses the assistant's typing line as **working**. Waiting and failed are in the engine but have no phone signal yet. |
| Asleep after 3 minutes without the person; any interaction wakes her, never restarts her. | `behaviour.ts:290`, `decide.ts:466`, `stage.tsx:298,440,453-465` | `PetStageEngine.sleepAfterMs`, `AgentPetStageDriver.active()`, `activity` from rows and draft in `ChatScreen.swift` | Same threshold. Interaction is a new row, a draft change or touching her. Desktop counts any pointer or key press in the chat. |
| Reduce Motion means a still pet: no walking, commands dropped. A menu or picker being open also holds her still. | `agent-pet.tsx:33,130`, `stage.tsx:334,412`, `decide.ts:383-385` | `AgentPetLane` passes `still: reduceMotion \|\| actionsPresented`; `chatReducesMotion` (Reduce Motion or the UI-test flag) | Same. She arrives with a fade instead of a rise. |
| Hidden or covered window: she freezes where she is and hides if that spot is gone. | `stage.tsx:197-200,325-349`, `decide.ts:383` | `away: covered \|\| scenePhase != .active` | Same. "Covered" is the chat's existing `covered` (sheets, the in-app page, the message menu). |
| Default landing is 18 % of the free width from the leading edge; she returns to where she last rested; a narrower stage settles a standing pet onto the line. | `src/matrix/pet/rest.ts:12-48,75-115`, `stage.tsx:209-224,366-396,651-657` | `PetStageModel.defaultLanding`, `.beat` (settle), `AgentPetStageDriver.rests` | Same landing and settling. The phone keeps the rest as a share of the line for the app's run (see Deviations). |
| Click runs the pet's primary action. Right-click opens the action menu. The paw popover has the same actions. | `stage.tsx:547-599,695-702`, `agent-pet.tsx:127`, `menu.tsx:23-49`, `popover.tsx:125-128` | `AgentPetLane.petButton`: a tap opens the **Actions** popover, a long press opens the same actions as a context menu | The same actions are offered. Tap is a phone deviation, described below. |
| Actions: Chat with {name}, Wave, Sit, Lounge, Change companion, Size, Pop out, Hide/Show, Pet Store, Settings. | `src/matrix/pet/actions.ts:112-174` | Wave, Sit, Lounge, Change companion, Hide | Wave → `wave`, Sit → `waiting` and Lounge → `lounging`, held for 1.8 s (`decide.ts:280-296`, `actions.ts:83-92`). Change companion opens the Store's Pets shelf. Hide is described in the next row. The other actions are gaps. |
| Hide/Show writes the account's pet binding with `enabled` flipped. It is a revision-fenced `PUT /agents/{id}/pet` with `{expected_revision, pet}` and is never replayed. A 409 is a conflict. Any other failure is reconciled by one fresh read. The unsaved stand-in becomes an explicit bundled pick. | `actions.ts:102-155`, `selection.ts:184-238`, `electron/matrix/agent-definition.ts:702-746` | `AgentPetWrite`, `NativeDomainClient.writeAgentPet`, `AgentPetReader.setShown`/`visibility`/`writeFailure` | Same route, body, acknowledgement check, conflict and reconcile rules. The setting is synced through the account, so every device reads the same value. Desktop's device-local display file (`electron/matrix/pet-overlay-preferences.ts`) holds only reply previews and the pop-out position, not visibility. |
| Show again: the popover's **Show companion** checkbox. | `popover.tsx:177-187` | The assistant card's **Show companion** switch (`assistant.card.pet.visible`), under the Pet row or alone when there is no Store | The control and label are desktop's. The place differs, as described below. |
| Hidden never renders. The stage draws only a resolved sprite. | `agent-pet.tsx:112-133` | `AgentPetReader.shownCompanion` is nil while loading, off, none or unavailable, and as soon as a Hide starts. The lane stays transparent until its first beat has placed her. | Same, including the first frame. |
| Size: desktop's chat-stage cell (`stageSize(…, 'window')`) from the binding's `scale`, the pet's `size` and `sizeClass`. | `shared/pet-engine/profile.ts:58-95`, `lane.ts:72-94` | `PetSprite.stageSize`, `AgentPetArt.Art.layout` | Same numbers (Gigi 89 × 96, Cookie 83 × 90, Bailey 197 × 214, Mochi 85 × 92 at scale 1). The account's `scale` is read, not written. A still (no sheet) keeps AK2's `AgentPetStage.height`. |
| She stays off the first-run greeting, company channels and conversations, and notes-to-self. | `src/matrix/app.tsx:6122` | `ChatScreen.swift` guard (unchanged) | Same. |
| A mounted stage observes the shared reader. | `selection.ts` | `observeAgentPet` on the stage, the card's Pet row and the card's list | Same. The card now observes even without a Pet row. |

## Where she walks (phone geometry)

Desktop's stage covers the whole chat. Her floor is its bottom edge, in front of the
composer, and the composer's top edge is a perch (`src/matrix/pet/surface-model.ts:83-154`,
`dom-world.ts:117-192`, `stage.tsx:68-72`). On a phone, a pet walking in front of the
composer would cover the text field and Send. The phone therefore has one walk line on
top of the composer, which is desktop's composer perch. The line runs the full width of
the chat column, inset 16 pt (`ChatLayout.sideMargin`).

The lane is part of the composer's bottom bar (`safeAreaBar`). The transcript keeps its
newest message above her, and she never covers composer controls. Only her body takes
touches. Touches on the rest of the lane pass through to the transcript.

## Interaction

- **Tap**: opens desktop's Actions popover (`popover.tsx:125`), anchored on her and drawn two to a row (`menu.tsx:39`). While it is open she holds still.
- **Long press**: the same actions in a context menu, matching desktop's right-click.
- **VoiceOver**: one button, "Pet" with her name as its value (`chat.pet`). It opens the same popover.
- **Wave / Sit / Lounge**: a one-time command batch to the engine (`types.ts:102`).
- **Change companion**: opens the Store's Pets shelf. This is the phone's picker; the card's Pet row already opens the same shelf.
- **Hide**: she leaves at once. The account binding is saved with `enabled: false`. If saving fails, she comes back and VoiceOver announces desktop's `conflict` or `unavailable` line. The card shows that line under **Show companion**.

## Art seam

`AgentPetArt.Art.kind` is `.sheet(PetSprite, AgentPetSheet)` for a bundled pet with a wave 4s sheet, and `.still`
(the Store preview, as PET1 drew it) only when a sheet is missing or fails its checks. The engine resolves every pose
against the art's rows through desktop's alias and fallback chain, now read from `pet-engine.json`.

## PET2: sprites (wave 4s)

| Rule | Desktop | Phone | Match |
| --- | --- | --- | --- |
| The sheet is `pets/<slug>/spritesheet.webp`, 8 × 14 cells of 192 × 208, lossless WebP. It is checked against `pet-sprites.json`'s SHA-256 and sheet size before it is drawn. | `electron/matrix/pet-assets.ts:31`, `pet-sprite-canvas.tsx:178` | `AgentPetArt.sheet` (ImageIO, decoded once per slug), `AgentPetSheet.cell` | Same bytes. Cells share the decoded sheet's pixels. |
| A pose draws its row (`stateRows` order) at the state's real frame count (`framesByState`). A walk draws its own direction's row at `framesByRow` (8), facing its way. | `pet-sprite-canvas.tsx:76-106,219-251`, `stage.tsx:676-709` | `PetSprite.paint` | Same, including `roamWalkRow`'s mirror fallback for a sheet without `running-left`/`-right`. |
| One loop per row: a frame steps every `loopMs / frames` (1100 ms), at least 16 ms. The chat stage passes no tempo, so tempo is 1. | `pet-sprite-canvas.tsx:263`, `stage.tsx:704-710` | `PetSprite.stepMs`, `AgentPetSheetBody` (`TimelineView(.periodic)`) | Same. `pet-engine.json`'s `tempo` is not read because the chat stage never applies it. |
| The cell holds a still frame when nothing moves: still, away, hidden, resting idle, or a pose with no wake (asleep), unless work runs. | `stage.tsx:272-276` | `PetSprite.paused`, `AgentPetStageDriver.paused` | Same. A paused cell holds frame 0. Desktop keeps the frame it was on when the same row pauses; on one line that only happens on Reduce Motion, which draws idle anyway. |
| Standing, she faces where she last walked: the row is mirrored when she faces right (sheets face left). | `stage.tsx:283,703` | `PetSprite.paint(mirror:)` | Same. Right-to-left layouts flip the on-screen direction before the row is picked. |
| Her feet are on the floor: the cell's top is the floor minus `footY × height / 208`. | `stage.tsx:130,193` | `AgentPetArt.Art.Layout.belowFeet`, `.offset(y:)` in `AgentPetLane` | Same anchor (195 of 208 for all four pets). The phone's floor is the walk line on the composer's top edge. |
| Only her painted body takes a press: the current pose's opaque `bounds` box, mirrored with her. | `hit-box.ts:4-17` | `PetSprite.hitBox`, `.contentShape` on the button's label | Same box. The transparent rest of the cell passes touches through. |
| Nearest-neighbour drawing. | `pet-sprite-canvas.tsx:299` | `.interpolation(.none)` | Same. |

**Lane height.** The lane keeps room for her tallest standing silhouette above the line (`PetSprite.standingHeight`,
the bounds of every row except `jumping` and `look-*`): 60 pt for Gigi, 48 pt for Cookie, 62 pt for Mochi and 126 pt for Bailey at scale 1 (PET1's still lane was 44 pt). The cell's
transparent top and a jump draw above the lane, over the transcript, as desktop draws over the chat column's foot.
Desktop reserves only a 32 px row (`agent-pet.tsx:116`). Check Bailey's height on a device.

**One source.** `PetStageEngine.Profile` has no built-in numbers any more. `PetStageTuning.decode` reads
`pet-engine.json` (profiles per locomotion, stroll, roam, stage, `sleepAfterMs`, aliases, fallbacks, scale
defaults), and `PetSpriteCatalog.decode` reads `pet-sprites.json`. Both are pure (`AtumChat`). The App loads the
pinned bytes through `AtumDesign.data(for:)`. If either file fails to decode, no companion draws.

## Deviations

- **One line, no perches or leaps.** The phone stage has no second surface, so `decide` never offers a hop, and the `lookout` routine (which needs one) is filtered out, as desktop does when `canHop` is false (`behaviour.ts:262`). She is not drawn in front of the composer, for the reason in "Where she walks".
- **Tap opens actions, not Chat.** Desktop's click opens the pet's glass chat (`agent-pet.tsx:127`, `glass-chat.tsx`). That is a separate paid protocol (`shared/pet-chat/atum-pet-chat.ts`, `atum.pet-chat/1`) with no phone route. When it ships, the tap becomes Chat and the popover moves to the menu's Change companion action.
- **No drag.** Desktop lets the person carry her and drop her (`stage.tsx:478-599`). This is deferred because a phone drag on her body competes with the long press and with transcript scrolling.
- **Rest memory is per run.** Desktop keeps the spot per agent in window storage (`rest.ts:12-48`). The phone keeps it in memory for the app's run, as a share of the line so it survives rotation. Nothing is written to disk or cleared at sign-out.
- **Roaming is always on, and there is no Roam switch.** Desktop's chat stage reads the account's portable `app.pet_roaming` (`electron/matrix/pet-roaming.ts:8-28`, `GET {resource}/preferences/pet-roaming`) and docks her when it is off (`stage.tsx:351`). Desktop's Settings switch writes it through the Electron account-preferences bridge (`src/app/atum/account-preferences-sync.tsx:281`, `agentSync.patchPreferences`). PET2 checked the phone: `NativeDomainClient` has no preferences read or write and no allowlisted path for one, so the switch is not built (no new platform or client route in this lane). `PetStageModel(roaming: false)` and `Profile.docked` are ready, and the exported words (`desktop.settings.appearance.pet.{roamTitle,roamDesc,on,off}`) are pinned.
- **Show companion lives on the card.** Desktop's checkbox is in the in-chat popover, which can only be reached from the pet, so a hidden pet cannot be brought back from the chat. The phone has no in-chat picker, and the card is where its pet settings are.
- **Work signal.** The phone uses the typing line as `working` because there is no per-room turn activity in the chat store yet.

## Gaps (not built)

- Chat with {name} (pet chat route), Size (a size slider writing the same binding's `scale`), Pop out (desktop-only window), Settings (desktop's check-in settings), Pet Store as a separate item (it would open the same shelf as Change companion).
- Waiting and failed work signals, and the "your turn" and "failed" bubbles (`overlay-copy.ts`).
- `app.pet_roaming` read and write route, and the Roam switch next to **Show companion** (see Deviations).
- Size slider (writing the binding's `scale`); the phone reads `scale` only.
- Drag and `carried`: the sheet has the `carried` row, but the phone has no drag (see Deviations).
- Personal (hatched) pets: still no owner-authenticated bytes route, so they draw nothing.

## Copy

Every visible string is a pinned key. **No placeholder keys are needed.**

- PET2 adds no visible string. The Roam words (`desktop.settings.appearance.pet.{roamTitle,roamDesc,on,off}`) are pinned by the wave 4s repin but unused until the route exists. `vi` shows them in English (desktop has no `vi` table).
- Actions use `src.matrix.pet-copy.petCopy.{actions,wave,sit,lounge,change,hide,visible,conflict,unavailable}`. They are listed in `AgentPetCopyKey`, are in `copy-contract.json`, and are translated in every locale.
- The button's spoken label is the card's pinned **Pet** key (unchanged).

**Keys the export should carry next** (for the gaps, not used now):

- `petCopy.chatWith`, `petCopy.size`, `petCopy.settings`, `petCopy.store`. These are already pinned.
- `petOverlayCopy.yourTurn`. This is pinned only in the desktop source (`src/matrix/pet/overlay-copy.ts:18`), not in the phone export.

## Tests and verification

- `swift test --filter 'PetStageModelTests|AgentPetVisibilityTests|AgentPetProjectionTests|AgentPetNameTests|NativeDomainClientTests.testAgentPet'`:
  - `ios/Tests/AtumChat/PetStageModelTests.swift` (12): landing, restore, Reduce Motion, away, stroll pace and direction, mid-walk command, pose mapping and fallbacks, work and sleep, settling, docked, routines without a ledge, dwell.
  - `ios/Tests/AgentPetVisibilityTests.swift` (9): Hide and Show at the read revision, persisted through the account (another reader, and re-entry, stays hidden from its first value), optimistic hide while in flight, stand-in pick, conflict, lost reply reconciled, failure not landed, nothing to save without a route, ref or read, and the write body and acknowledgement.
  - `NativeDomainClientTests.testAgentPetWriteUsesTheRevisionFencedPutAndRefusesAMismatchedAcknowledgement`.
- PET2, `ios/Tests/AtumChat/PetSpriteTests.swift` (7): the four sheets' geometry, desktop's stage sizes at scale 1 and with the binding scale, walk rows (8 frames, never mirrored), standing rows at the state's frame count and mirrored facing right, the hit box, the paused rule, a refused bad catalog. `PetStageModelTests` gains the exported tuning (desktop's numbers) and the walker pace (Gigi 64.7 pt/s) and docked rhythm.
- AppTests `AgentPlacePetPresentationTests.testCompanionActionsReadThePinnedPetCopyAndTheSheetDrawsTheirPoses` and `testBundledSheetsDrawOnlyWhenTheirPinnedDigestMatches` (PET2: every bundled pet decodes its digest-checked sheet, its cells are 192 × 208, its size and foot anchor are desktop's).
- UI test `AgentPlacePetUITests.testCompanionHidesFromHerActionsAndShowsAgainFromTheCard` (Vietnamese): tap → Actions with desktop's words → Hide removes her → card **Show companion** off → on → she is back.

  Hosted, for the coordinator:
  - `app_tests="AgentPlacePetPresentationTests LiveAssistantProjectionsTests"`
  - `swift_filter="PetStageModelTests|PetSpriteTests|AgentPetVisibilityTests|AgentPetProjectionTests|AgentPetNameTests|NativeDomainClientTests|AtumCopyTests"`
  - PET2 adds `PhoneModelPickerCopyTests` to `app_tests` and the UI method `ChatInfoUITests.testAssistantComposerThinkingLevelSavesTheCurrentModelWithTheChosenLevel` (both changed by the 4q copy).
  - UI class `AgentPlacePetUITests`
- Local results are in the session log entry below.

## Session log

### 30 Nov 2026 · r17 PET1 (branch `feat/r17-pet-companion`, from `main` `abd0b9c9`)

- Built the engine, stage model, account write, reader visibility, stage view, actions and card switch described above.
- No local Xcode build: swap was under 1.5 GB free the whole session. The Debug type-check and AppTests/UI run belong to the hosted lane check. Changed app files passed `swiftc -parse`.
- The 4s export was not committed, so there is no repin.
- Local checks (exit codes):
  - `swift test --filter 'PetStageModelTests|AgentPetVisibilityTests|AgentPetProjectionTests|AgentPetNameTests|NativeDomainClientTests|NativeDisplaySnapshotsTests|AssistantCardPolicyTests'` under the build lock exited 0 (181 tests).
  - `scripts/design_lint.py` exited 0.
  - `unittest tests.test_copy_keys_in_pin tests.test_design_lint tests.test_ios_project_sources` exited 0 (24 tests).
  - `git diff --check` exited 0.
  - The other Python modules fail the same way on `main` `abd0b9c9`, because their private scripts and SDK inputs are not in the public repo. Those modules are `test_app_icon`, `test_info_plist_localization`, `test_longpoll_device_authority`, `test_native_{auth,deletion,push,turn}_projection`, `test_owner_time_zone_contract`, `test_phone_sdk_{founder_source,selection,app_study}`, `test_sdk_{candidate_dispatch,handoff_host,longpoll_apple}`, `test_extract_ui_screenshots` and `scripts/test_public_guard`.
- Next step for the coordinator: push to `wip/r17-pet-companion`, then dispatch `lane-check.yml` with the inputs above, and then the UI class `AgentPlacePetUITests`. On a device, check the walk pace and the cues against desktop.

### 30 Nov 2026 · r17 PET2 (branch `feat/r17-pet-sprites`, from `origin/wip/r17-pet-companion` `133505d7`)

- **Provisional repin** to desktop `feat/mobile-export-wave4s-pets` `6b3f800b` (manifest
  `cb8816fe51ec670cd50c1ef5b1c3c6bf4f4faa092b079f10b9fedeaa022a82c8`, catalog 4391, 50 members), read from the local
  worktree with `scripts/import-design-exports 6b3f800b… --source /Volumes/AtumTestFlight/wt/desktop-wave4s`.
  The branch may not be on desktop's origin yet. **Re-pin to merged desktop main at assembly** and update
  `tests/test_copy_keys_in_pin.py`'s revision and manifest.
- Client main was pinned at `a0e27fd7` (wave 4p, catalog 4360), so this repin also brings waves 4q and 4r:
  - 4q (desktop #195): the thinking levels are desktop's provider labels, English in every locale (Off, Minimal, Low,
    Medium, High, Extra High, Max), and `COPY.shelfCostlyDetail` changed. Fixed `AtumCopyTests.testModelPickerEffortLabelsUseDesktopCopyInAllLocales`,
    `PhoneModelPickerCopyTests.testEveryThinkingLevelIsNamedByThePin` and
    `ChatInfoUITests.testAssistantComposerThinkingLevelSavesTheCurrentModelWithTheChosenLevel` (Vietnamese, now taps
    "High" and expects "Medium" selected).
  - 4r: 27 `src.matrix.voice-note.copy.copies.*` keys (unused on the phone) and a new `mobilePhoneCopy.microphoneUsage`
    ("…and to record voice notes"). `scripts/generate-info-plist-localization.py` re-projected
    `ios/App/InfoPlist.xcstrings`, and the base `vi` text in `ios/project.yml` and `ios/App/Info.plist` follows it.
    **Gap for the owner:** the phone records no voice notes, but the permission line now mentions them, because the
    phone projects desktop's string exactly.
  - 4s: the four sheets, `pet-sprites.json`, `pet-engine.json`, and the four Roam words.
- Built the sheet renderer, the exported tuning and the size and anchor rules described in "PET2: sprites".
- Roam switch: not built. There is no phone route for `app.pet_roaming` (see Deviations).
- No local Xcode build or AppTests/UI run: swap stayed under 1.5 GB free (580–860 MB) all session. Those belong to the
  hosted lane check. Changed App files passed `swiftc -parse` only, so `AgentPetStage.swift` is **not type-checked**.
- `swift test` under the build lock **did not run**. Another lane held `.heavy-build.lock` throughout, waiting for
  swap, and this lane's queued run was stopped by its own 10-minute limit before it got the lock. Stand-in, outside
  the lock (light, `AtumChat` only):
  - `swiftc -typecheck` of `ios/Sources/AtumChat/*.swift` exited 0.
  - `AtumChat` as a static library, plus `PetStageModelTests.swift` and `PetSpriteTests.swift` as an XCTest bundle
    (`swiftc`, then `xcrun xctest`), exited 0: 21 tests, 0 failures.
- Local checks (exit codes):
  - `scripts/import-design-exports --verify` exited 0.
  - `scripts/design_lint.py` exited 0.
  - `unittest tests.test_copy_keys_in_pin tests.test_design_lint tests.test_ios_project_sources tests.test_import_design_exports`
    exited 0 (32 tests).
  - `tests.test_info_plist_localization`: the exact-projection test passes. `test_dictation_permission_strings_are_projected_once_exported`
    fails on `NSFaceIDUsageDescription`, the same way it fails on `main`.
  - `git diff --check` exited 0.
- Next step for the coordinator: re-pin to merged desktop main, then run the hosted lane check with the inputs above.
  On a device, check the walk cycle and the facing, the feet on the composer's top edge, Bailey's 126 pt lane, and taps
  passing through the transparent cell.

## PET-SEAT: on the composer, smaller, carried (1 Dec 2026)

Owner report on TestFlight r17 (source `cf8f9489`), 1 Dec 17:45 ICT: "pet not rendering correctly in
terms of position within the chat screen. Last time at least it was standing correctly on top of the composer". The
screenshot shows her feet and lower body sunk behind the composer's glass. Follow-up the same day: "pet on mobile should
be a lot smaller as well. Also should be able to pick it up by press hold and drag just like on desktop".

### Root cause

PET2 (`66aca7f2`, 30 Nov, "r17 PET2 the chat companion plays desktop's sprite sheets") made the lane shorter than her
cell (lane = standing height, cell = desktop's window size) but kept PET1's placement in `AgentPetLane`
(`ios/App/Chat/Views/AgentPetStage.swift:481-483` at r17 `cf8f9489`): `.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)`
inside the lane's `GeometryReader`, then `.offset(y: belowFeet)`. A flexible frame whose child is taller than the
proposal takes the child's height, and a `GeometryReader` places it at its top. The cell therefore hung from the
lane's **top**, and her feet sat `cell − lane` below the composer's top: 36.5 pt for Gigi (96 − 59.5), about 30 pt
into the glass. PET1's still had `lane = cell` and `belowFeet = 0`, so it stood correctly. That was the build the owner
remembered. The r18 composer changes (MP1 chip row, VN1–3, TOUCH1, LOOK-EDGE/HDR1) did not cause it: the lane sits
in the same `VStack(spacing: 0)` directly above the composer, and the pill only grows downward from its top. PET2's
own UI test noted "the sprite cell includes transparent padding below her feet" where she overlapped the field.

### Fix

| Rule | Desktop | Phone |
| --- | --- | --- |
| Her feet are on the composer's glass: the top of the pill, or of the voice-note ledge in its place. | The composer's top edge is her perch (`surface-model.ts:83-154`, `stage.tsx:130`) | `ChatComposer` measures its glass's top in its own named space each layout pass (`onGeometryChange`, `surfaceInset`). `ChatScreen` hands the drop to `AgentPetStage(floorDrop:)`. `AgentPetLane` places the cell from the lane's top with `PetSeat.cellTop(laneHeight:floorDrop:footY:)` in a fixed lane-sized frame, aligned to the device pixel. |
| Size (supersedes PET2's Size row): the phone's own whole-pixel cell. | The default chat pet is a 96 px cell (`roam.defaultHeightPx`) in a 620 px lane (`agent-pet.tsx:117`, `max-w-[700px] px-10`), 15.5 % of the lane. | `PetPhoneSize.cell`: the same share of a 361 pt phone lane (≈ 56 pt) × `scale^0.4`, clamped to 32–72 pt, then the nearest whole step of device pixels per sheet pixel (1/8 … 1/2, 1, 2, 3). That gives **69⅓ × 64 pt on 3x** (one sheet pixel per device pixel) and **52 × 48 pt on 2x** (two sheet pixels per device pixel), still `.interpolation(.none)`. Before this, the cells were 96–214 pt at scale 1. The standing lane is now 43 pt for Gigi, 37 pt for Cookie, 46 pt for Mochi and 41 pt for Bailey on 3x. |
| Pick up: a hold on her painted body picks her up (a light tick), and she takes the `carried` row. | `pointerDown` on `[data-pet-hit-box]`, `carried` pose (`stage.tsx:481-521`) | `PetCarry` with `LongPressGesture(0.3 s, 10 pt)` sequenced before a global `DragGesture`. `AgentPetStageDriver.pickUp()` stops the beat and returns her current position (mid-walk too). `.sensoryFeedback(.impact(weight: .light))`. |
| Carry: she follows the finger within the stage. | Clamped to the stage box (`stage.tsx:523-545`), facing the way she moves | x is clamped to the walk line (the chat column less its 16 pt margins). The lift runs from 0 up to `PetCarry.maxLift`, which keeps her cell below the status bar and the title bar (key window's safe top + 52 pt). She is never lifted below the floor. Right-to-left layouts flip the finger's x. |
| Release within 4 pt of the pick-up is a click. | `clicked` < 4 px runs the click (`stage.tsx:553,598`) | `PetCarry.Drop.click`: she stays where she was and her Actions popover opens. |
| Release elsewhere: she settles onto the nearest floor, idle, and roams again a second later. | `settlePet`, `wakeAt: now + 1000` (`stage.tsx:568-596`, `rest.ts:75`) | `PetStageModel.land(at:now:world:facingRight:)`, then `AgentPetStageDriver.drop`. The floor is her only surface on the phone. She falls back over 0.12–0.35 s (`PetCarry.fallSeconds`), at once with Reduce Motion. Desktop puts her down instantly; the phone shows the fall so the drop reads as one on a touch screen. Her rest spot is remembered as before. |

### Gesture decisions

- **Tap** opens the Actions popover, as in PET1 (desktop's click opens pet chat, which the phone does not have).
- **Hold** picks her up. A hold released in place is desktop's click and opens the same popover, so Wave, Sit, Lounge,
  Change companion and **Hide** stay reachable by tap or hold. The **long-press context menu is removed** because it
  would compete with the pick-up. Desktop's right-click menu has the same actions as the popover.
- The pick-up gesture is `LongPressGesture.sequenced(before: DragGesture).exclusively(before: TapGesture)`. A finger
  that moves more than 10 pt before 0.3 s fails the hold and the tap, so a swipe that starts on her is not hers
  (TOUCH1: no hold, no capture). Her body is in the composer's bottom bar, not in the transcript's scroll view. A swipe
  there never scrolled the transcript before PET-SEAT either, and the pick-up adds no new capture.
- VoiceOver: still one button, `chat.pet`, "Pet" with her name. Activate opens the Actions popover. There is no carry
  for VoiceOver because her place has no meaning to a listener.
- Being covered (`away`), leaving the foreground, or the stage disappearing ends a carry. She lands where she is, and
  no menu opens.

### Tests

- `ios/Tests/AtumChat/PetSeatTests.swift` (7):
  - The regression against a measured composer frame (top 700, glass 706): feet at 706, where r17's placement sank them ≥ 10 pt.
  - Floor drop and lift rules.
  - Whole-pixel cell sizes on 2x and 3x for scales 0.1–3.
  - The carry state machine: click under 4 pt, follow and clamp, facing, never below the floor, lift limit.
  - `PetStageModel.land`: lands on the line, idle, wakes in 1 s, out of sight without room.
- `AgentPlacePetPresentationTests.testBundledSheetsDrawOnlyWhenTheirPinnedDigestMatches`: phone sizes (69⅓ × 64 on 3x, 52 on 2x) and the foot anchor.
- `AgentPlacePetUITests.testCompanionStandsOnTheGlassAndAHoldCarriesHerBackOntoIt` (scripted Gigi):
  - Her feet (cell minY + 195/208 of its height) are within 2 pt of `composer.pill`'s minY.
  - Her cell is ≤ 72 pt.
  - A hold in place opens her actions.
  - A hold and drag moves her more than 60 pt and lands her feet back on the glass, with no actions opening.
- `testCompanionKeepsTheNewestMessageAndSendReachableAboveTheKeyboard` now measures her tallest standing row (Cookie: 85/208 of the cell), not the cell's transparent top margin, which rises above the lane once her feet are on the glass.

### Deviations and gaps updated

- "No drag" (Deviations) and "Drag and `carried`" (Gaps) are done.
- PET1's "Long press: the same actions in a context menu" is replaced by the hold to pick up (see "Gesture decisions").
- PET2's Size row is replaced by `PetPhoneSize`. Desktop's window size is still computed (`PetSprite.stageSize`) and tested.

### Session log

#### 1 Dec 2026 · PET-SEAT (branch `fix/pet-seat-on-composer`, from `origin/main` `7fb0dab3`)

- Opus UI lane for the coordinator. Built the seat, size and carry described above.
- Desktop reference: `~/projects/atum-desktop` (read only), `apps/desktop/src/matrix/pet/stage.tsx:100-133,473-602`,
  `rest.ts:75-115`, `agent-pet.tsx:112-133`.
- No local Xcode build, SwiftPM run, AppTests run or UI run (swap). These belong to the hosted lane check.
- Local checks:
  - `swiftc -parse` exited 0 on every changed Swift file.
  - `swiftc -typecheck` of the five pet sources in `AtumChat` exited 0.
  - `AtumChat`'s pet sources as a static library, with `PetSeatTests.swift`, `PetSpriteTests.swift` and `PetStageModelTests.swift` built as an XCTest bundle (`swiftc`, then `xcrun xctest`): 28 tests, 0 failures.
  - The App files (`AgentPetStage.swift`, `Composer.swift`, `ChatScreen.swift`) are **parsed only, not type-checked**.
- Hosted, for the coordinator:
  - `app_tests="AgentPlacePetPresentationTests"`
  - `swift_filter="PetSeatTests|PetSpriteTests|PetStageModelTests"`
  - UI class `AgentPlacePetUITests`, plus `ComposerAndMenuUITests`, because the composer gained a measured coordinate space.
- On a device, check:
  - Her feet on the pill's top edge, with and without the typing line, with a multi-line draft, with the keyboard up, and while recording a voice note.
  - Her size on a 3x and on a 2x phone.
  - A hold → carry → drop, and a hold in place → Actions.
  - A swipe starting on her does nothing.
