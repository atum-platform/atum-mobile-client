# R17 PET1 chat companion: roam, interact, hide

The owner's r16 report (30 Nov 2026): the iPhone companion "doesn't roam like on
desktop", "can't interact with it", "can't even hide it off". This lane ports the
behaviour desktop renders: the companion walks and loafs across the chat column,
takes a tap and a long press, and hides and shows from the account's pet setting.
It builds on W4-AK1/AK2 (`docs/ports/w4-ak1-pets-place-engine.md`,
`docs/ports/w4-ak2-pets-place-ui.md`).

Desktop source: `~/projects/atum-desktop` on `main` (`56007e11`), read only.
Paths below are under `apps/desktop/`.

## Rules

| Rule | Desktop | Phone | Match |
| --- | --- | --- | --- |
| One engine decides each beat: rest (62 %), stroll, a gesture (18 %), a routine (10 %); exponential dwell 1.5–13 s, mean 4.2 s; strolls lean 85 % toward the roomier side and cover at least 45 % of the line or 110 pt. | `shared/pet-engine/decide.ts:301-599`, `behaviour.ts:44-175,197-265`, `profile.ts:7-19` | `ios/Sources/AtumChat/PetStageEngine.swift` (`decide`, `dwellMs`, `strollTarget`, `gesture`, `routine`) | Same constants and order of rolls. Ledge hops and the `lookout` routine are not reachable on one line (see Deviations). |
| Walk pace is 0.8 body widths per sprite loop (1.1 s) and linear. | `shared/pet-engine/lane.ts:201`, `motion.ts:27-48`, `src/matrix/pet/stage.tsx:187` | `PetStageEngine.speed`, `PetStageEngine.position`, `Motion.travel` (`ios/App/DesignSystem/Motion.swift`) | Same. The phone glides with one linear animation per walk instead of a frame loop. |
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
| Size by `scale ** 0.4`. | `shared/pet-engine/profile.ts:86` | `AgentPetStage.height` (unchanged from AK2) | Same. |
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

`AgentPetArt.Art` has a `kind` (`.still` today) and declares the desktop sprite rows it
can draw (`stateRows`). The engine resolves every pose against those rows through
desktop's alias and fallback chain (`behaviour.ts:296-322`). `AgentPetBody` draws the
pose.

The still is the pinned, digest-checked Store preview. It glides when walking and has
three small cues: a wave (a tilt), a jump (a 460 ms hop, `decide.ts:27`) and lounging
or sleep (a settle). Every other pose draws as the still.

When the wave 4s export brings `assets/pets/<slug>/spritesheet.webp` and `pet.json`,
add a `.sheet` kind with the sheet's rows and a frame renderer in `AgentPetBody`.
`PetStageEngine`, `PetStageModel`, the driver, the menu and Hide do not change.

## Deviations

- **One line, no perches or leaps.** The phone stage has no second surface, so `decide` never offers a hop, and the `lookout` routine (which needs one) is filtered out, as desktop does when `canHop` is false (`behaviour.ts:262`). She is not drawn in front of the composer, for the reason in "Where she walks".
- **Tap opens actions, not Chat.** Desktop's click opens the pet's glass chat (`agent-pet.tsx:127`, `glass-chat.tsx`). That is a separate paid protocol (`shared/pet-chat/atum-pet-chat.ts`, `atum.pet-chat/1`) with no phone route. When it ships, the tap becomes Chat and the popover moves to the menu's Change companion action.
- **No drag.** Desktop lets the person carry her and drop her (`stage.tsx:478-599`). This is deferred because a phone drag on her body competes with the long press and with transcript scrolling.
- **Rest memory is per run.** Desktop keeps the spot per agent in window storage (`rest.ts:12-48`). The phone keeps it in memory for the app's run, as a share of the line so it survives rotation. Nothing is written to disk or cleared at sign-out.
- **Roaming is always on.** Desktop reads the account's `petRoaming` preference (`electron/matrix/pet-roaming.ts:8-28`, `GET {resource}/preferences/pet-roaming`) and docks her when it is off (`stage.tsx:351`). The phone has no allowlisted route for it. `PetStageModel(roaming: false)` and `Profile.docked` are in place for when it lands.
- **Show companion lives on the card.** Desktop's checkbox is in the in-chat popover, which can only be reached from the pet, so a hidden pet cannot be brought back from the chat. The phone has no in-chat picker, and the card is where its pet settings are.
- **Work signal.** The phone uses the typing line as `working` because there is no per-room turn activity in the chat store yet.

## Gaps (not built)

- Chat with {name} (pet chat route), Size (a size slider writing the same binding's `scale`), Pop out (desktop-only window), Settings (desktop's check-in settings), Pet Store as a separate item (it would open the same shelf as Change companion).
- Waiting and failed work signals, and the "your turn" and "failed" bubbles (`overlay-copy.ts`).
- Sprite sheets, rows, foot anchor and size class from the wave 4s export (W4-C18; desktop branch `feat/mobile-export-wave4s-pets` had no commit beyond 4r on 30 Nov, so no repin).
- `petRoaming` read route.

## Copy

Every visible string is a pinned key. **No placeholder keys are needed.**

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
- AppTests `AgentPlacePetPresentationTests.testCompanionActionsReadThePinnedPetCopyAndTheStillDrawsTheirPoses`.
- UI test `AgentPlacePetUITests.testCompanionHidesFromHerActionsAndShowsAgainFromTheCard` (Vietnamese): tap → Actions with desktop's words → Hide removes her → card **Show companion** off → on → she is back.

  Hosted, for the coordinator:
  - `app_tests="AgentPlacePetPresentationTests LiveAssistantProjectionsTests"`
  - `swift_filter="PetStageModelTests|AgentPetVisibilityTests|AgentPetProjectionTests|AgentPetNameTests|NativeDomainClientTests"`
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
