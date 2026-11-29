# W4-AK2 chat pet and agent place UI

The UI half of two desktop #190 parity rows: **Agent place beside the name**
and **Pets render regardless of local executor enrollment**. It builds on the
W4-AK1 engine (`docs/ports/w4-ak1-pets-place-engine.md`).

## Reused seams

| Phone source | Reuse |
| --- | --- |
| `ios/App/LiveAppModel.swift:2198,2203` | `assistantPlace(roomID:)` and `loadAssistantPlace(roomID:refresh:)`. These are the one shared place read per agent. |
| `ios/App/LiveAppModel.swift:2192,4572` | `assistantPet(roomID:)` returns the shared `AgentPetReader`. The model already refreshes it when the app comes to the foreground. |
| `ios/Sources/AtumNativeAPI/AgentPetProjection.swift:79,97,113` | `AgentPetReader.value?.companion` and `refresh()`. This lane does not change the retry, visit and retirement logic. |
| `ios/Sources/AtumNativeAPI/AgentPlaceProjection.swift:4,30,38` | `MachineKind`, `labelKey` (the pinned `agent-place-copy.COPY.*` keys) and `isDimmed`. |
| `ios/Vendor/AtumDesign/glyphs.json:59,129,161` | The exported `Cloud`, `Laptop` (`laptopcomputer`) and `Monitor` aliases. |
| `ios/Vendor/AtumKitIcons/phosphor-map.json`, `scripts/generate-phosphor-symbols.py` | The phone draws exported aliases as Phosphor symbols (STYLE §8). The generator adds `Cloud` → `cloud` and `Monitor` → `monitor` from the pinned Kit file (atum-app `050ede8e`, sha256 `d68ac608…` unchanged). |
| `ios/Vendor/AtumDesign/store-art.json:15` and `ios/Sources/AtumDesign/AtumStoreArtCatalog.swift:38` | The pinned export's verified bundled pet stills (`pet/<slug>`), the same assets and digest check the Store uses (`LiveAppModel.swift:87`). |
| `ios/App/DesignSystem/AtumAvatar.swift:217` | `AtumAvatarArt.decode(data:pixelSide:)` for a bounded decode. |
| `ios/App/Chat/Views/ChatRowView.swift:135,140` and `ChatScreen.swift:313` | `chatMotion` and `chatMotionTransition`, which honor Reduce Motion and the UI-test flag. |
| `ios/App/Chat/Views/AssistantCard.swift:1409` | The pinned card **Pet** key, used as the companion's spoken label. |
| `ios/App/Chat/Views/ScriptedChatHost.swift`, `ios/App/Debug/ScriptedHomeHost.swift` | Scripted hosts. These run the real views with scripted data. |

| Desktop source (`apps/desktop/src/matrix/`, main `fbbc385d`) | Rule |
| --- | --- |
| `agent-place-icon.tsx:47,71` | Every surface reads one projection per agent. The surface drawing the icon starts the read. |
| `agent-place-icon.tsx:78` | `CloudIcon` for the cloud and `MachineIcon` by machine kind, with the generic desktop for several Macs. Muted ink, and an offline Mac at 40 % opacity. |
| `agent-place-icon.tsx:89,104` | Nothing renders while the place is unknown. The label is the tooltip text and is also read by the screen reader. |
| `agent-place-icon.tsx:127`, `roster-conversations.tsx:1200`, `app.tsx:9757`, `assistant-card/assistant-card.tsx:404,467` | The icon goes right after the name in the roster row, the chat title and the card. |
| `agent-home-control.tsx:895,970` | The title shows the plain icon unless a Mac home needs the move popover. The phone has no title popover, so it always shows the plain icon. |
| `agent-place-copy.ts:17–78` | The labels are `cloud`, `mac(name)`, `macOff(name)`, `aMac` for an unnamed Mac, `macs` and `macsOff`. |
| `pet/agent-pet.tsx:112,122` | Only a resolved sprite is drawn. A failed or empty read takes no room. |
| `app.tsx:6122` | No companion on the first-run greeting, in company channels and conversations, or in notes-to-self. |
| `pet/rest.ts:110` | The default landing is 18 % of the free width from the leading edge, standing on the floor (the composer). |
| `pet/stage.tsx:681`, `shared/pet-engine/profile.ts:86` | The stage is hidden from accessibility. Size scales by `scale ** 0.4`. Reduce Motion means a still pet. |
| `pet/selection.ts:26,115` | The reader owns the retry delays (W4-AK1). |

## What was built

- **`AssistantPlaces`** and **`AssistantCompanions`** (`ios/App/Chat/Views/AgentPlaceGlyph.swift`, `AgentPetStage.swift`). These environment seams are set once on the signed-in root (`AppRoot.swift:643`) from the model. Scripted hosts can replace them. With no fixture, the defaults draw nothing.
- **`AgentPlaceGlyph`**. It draws the Phosphor `cloud` symbol for the cloud, `Laptop` for a MacBook and `Monitor` for any other Mac or for several Macs. The glyph uses muted ink at footnote size, and an offline Mac or all-offline Macs draw at 40 % opacity. **`AgentPlaceCopy.label`** resolves the pinned keys, passing `aMac` for a Mac with no name. `agentPlaceRead(roomID:)` starts or joins the shared read where the icon is drawn.
- **Chat title** (`ChatScreen.swift:641,664`). The icon follows an assistant's name and seal. The label is added to the title's accessibility value after the subtitle.
- **Home row** (`HomeScreen.swift:2513,2550,2596,2677`). The icon follows the name in both the compact and the accessibility layout. The label follows the name in the row's single spoken label.
- **Card** (`AssistantCard.swift:479–505`). The icon sits right after the name. The name field is limited to the measured width of the name so the icon stays beside it. Without a place, the field keeps its full width. On the card the icon is its own accessibility element, `assistant.card.place`.
- **Chat companion** (`AgentPetStage`, `ChatScreen.swift:199`). The resolved bundled companion stands above the composer in an assistant chat. It does not show in company channels, company conversations or the first-run greeting, or while the search bar or the read-only banner replaces the composer. Its height is 44 pt × `scale^0.4`, clamped to 32–56 pt. It is placed 18 % in from the leading edge, so right-to-left layouts mirror it. It does not intercept touches. When it appears it rises into place, and under Reduce Motion it only fades. To VoiceOver it is one image, `chat.pet`, with label **Pet** (pinned card key) and the companion's name as value. Loading, none, off, unavailable and personal companions draw nothing and take no height.

## Deviations

- **Static stills, not sprites.** The pinned export (`atum-design.lock` `a0e27fd7`, `store-art.json`) carries only the four bundled preview stills. It has no sprite sheets, frame rows or `pet.json` stage metadata. The phone therefore draws the verified still standing on the composer. It does not walk, perch or play gestures. The stage logic matches desktop's `still` mode, and the only motion is the arrival transition.
- **No roaming.** The phone reserves the companion's full height above the composer, so it never covers the newest message. Desktop reserves 32 px and lets the pet walk over the column.
- **No pet menu, popover or glass chat.** Desktop's click, right-click menu, size slider, hatch panel and pop-out window have no phone surface in this lane. The companion is display-only, and the card's Pet row still opens the Store.
- **Personal (hatched) companions draw nothing.** The engine projects their content digest and size, but the phone has no authenticated route for the bytes. They resolve to a name on the card and to no art in the chat.
- **Machine glyphs.** The Kit pin has no Phosphor laptop, Mac mini or Mac Studio. The exported `Laptop` alias maps to Phosphor `desktop` in the existing `phosphor-map.json`. Every other kind and the plural case use `Monitor`, which is desktop's own fallback `desktop` kind. Desktop's custom mini and studio drawings are not reproduced.
- **Title is never a popover trigger.** The phone moves the assistant from the card's **Lives on** sheet, so the title always shows the plain icon (desktop `agent-home-control.tsx:970` fallback).

## Copy and exports

- **No new copy keys and no PENDING keys.** All six `src.matrix.agent-place-copy.COPY.*` keys are pinned and translated in every locale (`copy-contract.json:4496`). The companion's label reuses `src.matrix.assistant-card.copy.assistantCardCopies.pet`. Companion names (`Gigi`, `Cookie`, …) are display data from the asset, as desktop treats them. The retired moniker is never rendered, and `AgentPlacePetPresentationTests` asserts that no place label contains it.
- **Missing export (record for the desktop export wave):** the bundled pet sprite sheets and their stage metadata (desktop `apps/desktop/assets/pets/<slug>/` sprite and `pet.json`: frame size, state rows, foot anchor, size class). A phone repin that adds them can replace the still in `AgentPetArt` without changing the stage contract.
- **Missing route (record for the platform):** an owner-authenticated read for a personal pet's content bytes, keyed by `content_sha256` and `byte_size`. The engine already checks both values.

## Tests and verification

- AppTests `AgentPlacePetPresentationTests` covers:
  - every place label against the pinned keys, including `aMac`, all distinct and moniker-free;
  - glyph and dim rules, and that each glyph's Phosphor asset is installed;
  - every bundled still installs and verifies, while unknown and personal assets do not;
  - stage height bounds;
  - companion presence through the real `AgentPetReader` for gigi, off, none, personal and a failed read.
- UI tests `AgentPlacePetUITests` run in Vietnamese, using `-AtumScriptedAgentPlace <cloud|mac|mac-unnamed|mac-off|macs|macs-off|pending>` and `-AtumScriptedAgentPet <gigi|cookie|personal|none|off|unavailable>`. They cover:
  - each place state in the chat title, and nothing while the read is pending;
  - the card icon beside the name;
  - the Home assistant row's label;
  - the companion above the composer only when it resolves.

  Without either flag, every scripted host keeps the empty defaults, so existing captures are unchanged.
- Local checks run without an Xcode app build:
  - `swiftc -parse` passed on all 13 edited and new Swift files.
  - The new seams and scripted fixtures type-checked under Swift 6 against the built package modules.
  - `plutil -lint` passed on the pbxproj.
  - `generate-phosphor-symbols.py --check` reports 123 symbols.
  - The unittest set `tests.test_copy_keys_in_pin tests.test_design_lint tests.test_ios_project_sources` passed.
  - `scripts/design_lint.py` passed.
  - `scripts/public_guard.py --base origin/main --head HEAD` passed.
- The coordinator's hosted lane check owns the full app type-check and test run:
  - `app_tests="AgentPlacePetPresentationTests LiveAssistantProjectionsTests KitGlyphTests"`
  - `swift_filter="AgentPetProjectionTests|AgentPlaceProjectionTests|AgentPetNameTests"`
  - The UI class `AgentPlacePetUITests` runs in the PR's UI shards.

## Review r1 fixes

- Place loads use the owner Work selection read directly. A confirmed Cloud
  write supplies the cleared Work selection at the acknowledged revision. A
  committed move refreshes the owner home and gives a Mac home priority over
  Work, as on desktop. Each place task includes the room and its account,
  client and agent binding. Foreground refresh includes every previously
  requested agent in the roster, including a failed first read. The live
  projection tests cover Cloud readback against an older Work revision, a
  committed move to a Mac, recovery after a first failure and transport routes.
- The stage and the card's Pet row observe the same reader while mounted. The
  first observer refreshes, and the last observer leaving cancels the active
  read and the retry or visit timer. Returning to a surface starts a fresh
  read and resets the retry cadence. The card name follows the current
  companion, so recovery restores the name and expiry restores Choose. Package
  tests cover shared visibility, retry cancellation, re-entry and visit expiry.
- The pending-place UI fixture publishes Cloud only after the test releases
  it. The placement test requires the composer, and a keyboard-up iPhone
  case uses the largest standard text size, verifies the newest message stays
  above the companion and sends a draft with the visible Send button.
- Local verification passed with `swift test --filter 'AgentPet|AgentPlace'`
  (19 tests), Debug parsing of the changed Swift files, and the copy-key,
  design-lint and iOS project-source Python tests (24 tests). Hosted app and
  UI execution goes through the coordinator with the inputs above.

- 30 Nov 2026 (coordinator): hosted lane check 46284133026 failed to compile: `@Observable` on the private `ScriptedAssistantProjections.PlaceFixture` (the macro's generated extension can't see a `private` type). Made the debug-only fixture internal; no behaviour change.

### 30 Nov 2026 · r16 hosted failure follow-up

Run 46290797817 passed the keyboard geometry and Send checks, then timed out
reading the draft from `row.latest`. The fixture can add an assistant reply
three seconds after sending, during the runner's accessibility reads. The
test now waits for the outgoing bubble containing the draft in the
transcript. It still checks that the current newest message, companion and
Send are arranged correctly before the tap.
