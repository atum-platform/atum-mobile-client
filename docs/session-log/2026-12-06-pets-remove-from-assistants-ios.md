# REQ-PETS-TO-WORK-01 (Mobile M1): Remove Pets from iPhone Assistants

Per the 2026-12-06 owner ruling (Desktop-only Pets in Work for now; no minimal read-only Work screen on iPhone until T3 Code Mobile is grafted into Atum Mobile), this slice removes all per-assistant Pet surfaces, projections, and `/agents/{id}/pet*` API calls from iPhone assistants while keeping the pure Swift `AtumChat` pet engine, sprite/seat helpers, bundled art, and Store Pets shelf intact.

## Summary of Changes

- **Assistant Chat & Composer (`ios/App/Chat/Views/`)**
  - Deleted `AgentPetStage.swift` and removed its 4 lines from `ios/AtumMobile.xcodeproj/project.pbxproj`.
  - Removed the `AgentPetStage` mount and `composerSurfaceInset` state from `ChatScreen.swift`.
  - Removed the `surfaceInset` / `PetSeat.floorDrop` geometry hook from `Composer.swift` (confined to the pet-seat region near line 125 to avoid conflicts with PR `#155` and `SUBSCRIPTION-RELAY-10X-IOS`).
  - Removed `.environment(\.assistantCompanions, ...)` from `AppRoot.swift` and `ScriptedChatHost.swift`, and removed `-AtumScriptedAgentPet` fixtures from `ScriptedAssistantProjections.swift`.
- **Assistant Card (`ios/App/Chat/Views/AssistantCard.swift`, `ios/Sources/AtumChat/AssistantCardPolicy.swift`)**
  - Removed the `.pet` row from `AssistantCardRow`, `hasPet` from `AssistantCardCapabilities`, and `showsPet` from `AssistantCardLayout`.
  - Removed `petRow`, `petVisibleRow` ("Show companion"), `petVisibilityShown`, `.observeAgentPet(...)`, and `AssistantCardCopyKey.{pet,petChoose}` from `AssistantCard.swift`.
- **Per-Assistant Pet API & Projections (`ios/Sources/AtumNativeAPI/`, `ios/App/`)**
  - Deleted `AgentPet.swift` and `AgentPetProjection.swift`.
  - Removed `agentPet(assistantID:)`, `writeAgentPet(...)`, `agentPetCatalog(assistantID:)`, and `"pet"` / `"pets"` from `NativeDomainClient.swift` URL allowlists (`agentURL`, `isAgentPath`).
  - Removed `assistantPet(roomID:)`, `cachedAssistantPet(roomID:)`, and `refreshVisiblePets()` from `LiveAppModel.swift` and `LiveAssistantProjections.swift`.
  - Removed `NativeDisplayPet` cache accessors from `NativeDisplaySnapshots.swift` and added cleanup of any legacy on-disk `pet/` cache folder during `reconcileAssistants`.
- **Kept Unchanged**
  - Pure Swift `AtumChat` pet engine & sprites (`PetStageEngine`, `PetStageModel`, `PetSprite`, `PetSeat`, `PetStageTuning`) + their tests (`PetStageModelTests`, `PetSpriteTests`, `PetSeatTests`) + bundled assets (`ios/Vendor/AtumDesign/{pet-engine.json,pet-sprites.json,pets/**}`).
  - Store Pets shelf, art catalog, and commerce flows.
- **Tests**
  - Deleted obsolete per-assistant pet unit tests (`AgentPetNameTests`, `AgentPetProjectionTests`, `AgentPetVisibilityTests`).
  - Narrowed `AgentPlacePetPresentationTests`, `AgentPlacePetUITests`, `LiveAssistantProjectionsTests`, `NativeDomainClientTests`, `NativeDisplaySnapshotsTests`, `AssistantCardPolicyTests`, `AssistantCardPendingCopyTests`, and `AssistantRoutineStateTests`.
  - Added tests verifying zero pet rows on assistant cards, zero pet surfaces in assistant chat/card UI, zero `/agents/{id}/pet*` calls from assistant projections, legacy `pet/` display-cache purge on reconcile, and clean plain-text rendering of legacy messages carrying `io.atum.pet_intent` / `io.atum.pet` metadata.

## Local Verification

- `swift test --package-path ios`: 2,672 tests executed, 0 failures (`AtumChatTests`: 1,130; `AtumDesignTests`: 1,465; `AtumDriveTests`: 48; `AtumTelemetryTests`: 16; `AtumVoiceNoteTests`: 13), including `PetStageModelTests` (14), `PetSpriteTests` (7), and `PetSeatTests` (7).
- `swiftc -parse` (default and `-swift-version 6`): all 14 modified Swift files under `ios/App/`, `ios/AppTests/`, and `ios/UITests/` passed.
- `python3 scripts/design_lint.py`: OK (0 new findings; 551 baseline findings in 43 files).
- `python3 tests/test_ios_project_sources.py` (8/8 OK) and `plutil -lint ios/AtumMobile.xcodeproj/project.pbxproj` (OK).
- `python3 tests/test_copy_keys_in_pin.py` (8/8 OK).
- `bash scripts/pre-push-public 5316f882 HEAD`: PASS (run after commit).
