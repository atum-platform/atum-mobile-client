# Picker parity and one microphone: audit (2026-12-12)

Owner request (2026-12-12, relayed by Platform MASTER):

- **Parity:** T3 picker parity on mobile in Chats and Work, the same as Desktop.
- **One microphone:** a single composer microphone for voice notes. Retire the separate dictation control. Keep OS keyboard dictation, Action Button capture, and audio review/send.

Branch `feat/ios-picker-parity-mic`, from `main` at `e76b9c7a`. The implementation and verification are in [2026-12-12-picker-parity-mic.md](2026-12-12-picker-parity-mic.md).

## Sources compared

- **Upstream:** T3 Code (MIT, Copyright (c) 2026 T3 Tools Inc.) at `ed478ae0aec490af4c534626da8bae829f3bc966`. It was read with `git show` from the local `atum-work` checkout and never checked out. The licence is MIT, so its logic may be adapted with credit. No AGPL code is involved.
  - `apps/mobile-nitro/src/features/modelPicker/ModelPicker.tsx` (cited as **nitro**)
  - `apps/mobile-nitro/src/features/modelPicker/modelOptions.ts` (**nitro options**)
  - `apps/mobile/src/components/ComposerModelControl.tsx`, `apps/mobile/src/lib/modelOptions.ts`, `apps/mobile/src/features/threads/ThreadSettingsSheet.tsx` and `thread-settings-sheet-state.ts` (**mobile**)
  - `packages/client-runtime/src/providerClients.ts` and `packages/provider-core/src/modelShortName.ts` (**runtime**)
- **iOS:** the picker files, the composer, voice notes and the Work selection on `main`.
  - **Chats** is the composer chip in an assistant chat.
  - **Work** is the assistant's Mac plan models, listed in the same sheet and written through `work_selection_set`.
  - There is no separate Work composer or Work picker on iOS `main`. The agent screen (`ios/App/Chat/AgentScreen/*`) has no composer and no model control.

## Behaviour table

Status values: **closed** (iOS now matches upstream), **gated** (needs Platform metadata and has a safe fallback), **n/a** (does not apply on iOS), **kept** (already matched before this pass).

| # | Behaviour | Upstream (file:line) | iOS before → after (file:line) | Status |
| --- | --- | --- | --- | --- |
| 1 | The short name beside the provider icon ("Sonnet 5.5", not "Claude Sonnet 5.5") | mobile `ComposerModelControl.tsx:54, 87` (`shortName ?? label`). runtime `providerClients.ts:85-92` (`resolveModelShortName`: the provider's `shortName`, else `modelShortName` with the driver's `modelFamilies`, `:50-74`). runtime `modelShortName.ts:1-71`. nitro `:188, 882` (the Options' current-model label) | **Before:** the chip drew the full `shown.name` (`Composer.swift`, chip `Text`). **After:** `PhoneModelPickerCatalog.chipName` (`PhoneModelPickerCatalog.swift:393`), `shortName` (`:384`), `nativeFamilies` (`:368`) and `ModelShortName` (`:406`, the Swift port of `modelShortName`). Drawn at `Composer.swift:836, 858`. The chip's accessibility label keeps the full name, as mobile's `accessibilityLabel` does (`ComposerModelControl.tsx:57-64`). | **closed** for the derived short name. The provider's own `shortName` override is **gated** (see the metadata list). |
| 2 | Reasoning options follow the focused (staged) model, even when its provider differs from the applied model's | nitro `:669-677` (`picked`, `pending`, `selection`, `current`), `:727` (`descriptors = optionDescriptors(current, selection)`), `:796-808` (`setOption`: a staged model's option stays with the pick). mobile `ThreadSettingsSheet.tsx:538-541` (`displayedDescriptors`) | **Before:** only a staged **Atum** model showed Options. A staged Work, ChatGPT plan, OpenCode Go or own-key model showed none (`docs/ports/r17-t3-model-picker.md`, deviation 7). **After:** a staged Work model shows the Work read's levels (`PhoneModelPickerProjection.stagedWorkThinking`, `PhoneModelPickerProjection.swift:798`; `PhoneModelPickerList.displayedThinking`, `PhoneModelPickerList.swift:645`; wired at `PhoneModelPicker.swift:363`). A staged Atum model keeps its offer levels (`:433`, `stagedThinking`). | **closed** for Atum ↔ Work in both directions. **gated** for staged ChatGPT plan, OpenCode Go and own-key models: no contract carries their levels. |
| 3 | Preview before commit: a preview writes nothing and changes no route until the user selects or confirms | nitro `:116-124` (`pendingAtom`), `:753-762` (`selectModel` only stages), `:763-771` (`confirm` is the one write), `:1107` (each opening starts with no pick). mobile `ThreadSettingsSheet.tsx:589-598` | **Kept:** a tap only stages (`PhoneModelPickerList.press`, `:578`); the check saves (`confirm`, `:605`); ✕ discards. **Made explicit and tested:** `PhoneModelPickerCatalog.levelChoice` (`PhoneModelPickerCatalog.swift:320`) stages a level on a staged model and never writes it. `commit` (`:338`) is the one write Save makes. A Work commit carries a level only if the staged Options listed it. | **closed** (kept, now pinned by unit and UI tests) |
| 4a | `isLegacy` models go behind "Show more"; current and favourite models stay visible | nitro `:113` (`expandedLegacyAtom`), `:368-383` (Legacy badge), `:401-420` (`LegacyToggleView`), `:705-716` (the fold). nitro options `:24, 149`. mobile `thread-settings-sheet-state.ts:71` | **Before:** no legacy concept (`PhoneModelPickerCatalog.visible` said "no legacy flag"). **After:** the fold rule is in `PhoneModelPickerCatalog.sections` (`:244`). Older models go last, behind "Show more" / "Show less". The chosen model (staged, else applied) and starred models always show. A search and Favorites only stay flat. The toggle row is `PhoneModelPickerList.legacyToggleRow` (`:401`). `Entry.isLegacy` (`:73`) is always false today. | **gated**: no contract carries `isLegacy`. The fallback is that every model is current, so nothing folds. Legacy is never inferred from position or name (Platform, 2026-12-12). |
| 4b | Current and favourite models are visible when the sheet opens | nitro `:689-698` (the sheet opens on the Favorites rail, else the current provider's) | **Before:** a non-primary provider section (for example an own key) started folded even when it held a starred model. **After:** a section that holds the applied model **or a favourite** starts open (`sections`, the `defaultExpanded` rule). | **closed** |
| 4c | Search covers the full list | nitro `:699-727` (while searching, every provider's models are in scope, ranked by `rankModelPickerSearch`) | **Kept:** a search flattens and opens every provider (`sections`, `isNarrowed`) and matches the label, subtitle, slug and provider (`matches`, `:159`). Folded legacy models are searched too. | **closed** for coverage. Ranking (nitro's `rankModelPickerSearch`, with short-name and favourite weighting) is a follow-up; iOS keeps T3 mobile's substring match with favourites first. |
| 4d | No arbitrary top-N cut | nitro `:713-716` (only legacy folding hides models) | **Kept:** the r17 port removed the "Show all models" short list. Nothing is cut by count; non-primary providers fold whole, with their model count, as in T3 mobile. | **closed** |
| 5 | Only supported controls (no Fast Mode, runtime mode or Ultrathink without data) | nitro `:727-737` (descriptors come from capabilities) | **Kept:** Options shows Reasoning only. | **kept** |
| 6 | One composer microphone for voice notes; the dictation control is retired | (owner request. Desktop `MatrixVoiceStart` beside Send) | **Before:** two mics: the dictation `micButton` (every chat except edit) and `VoiceNoteStartButton`. **After:** the dictation control and its engine are deleted (`App/Chat/Dictation/*`, the `ComposerDictation` tests). The one mic is `VoiceNoteStartButton` (`Composer.swift:298`), with the record → review → send ledge. | **closed** |
| 7 | No fake audio button where there is no voice-note transport (Work) | (owner request) | Voice-note admission (`LiveAppModel.voiceNoteDestination`, `LiveAppModel.swift:4465-4487`) admits an assistant only while it answers from the cloud (`agent.answering == .cloud`, `:4481`). A Work (Mac) answered assistant, an app bot, a company room or a thread has no transport, so `available` is false and no mic is drawn (`VoiceNotePresentation.showsStart`, `VoiceNotePresentation.swift:144`). | **closed** |
| 8 | OS keyboard dictation and Action Button capture keep working | — | The keyboard's dictation key belongs to the system, and the app never drew or blocked it. Action Button capture (`App/Capture/*`) is untouched; it only reads `MicrophoneLease.shared`. | **kept** |

## How staged reasoning works in Work

- **Applied Work model.** `workThinking` (`PhoneModelPickerProjection.swift:779`) offers the levels the Work selection read advertises (`WorkModelSelectionSnapshot.efforts`, `WorkModelSelection.swift:59`). A level change writes at once through `changeEffort`: the same `work_selection_set` with an `effort`.
- **Staged Work model (new).** `stagedWorkThinking` (`:798`) offers the same advertised levels, with the same rules:
  - The read must be ready.
  - Never Antigravity, because the pinned Work ACP adapter applies its model only.
  - The model must be one this account may pick (`eligibility.allows`).
  - It starts with no level checked. The read carries no per-model default, so Save writes no level unless one is chosen.
- **Writes.** Choosing a level only stages it. Save is the one write: `WorkModelSelection(plan:model:effort:)` through the existing assistant-level `work_selection_set` (`WorkModelSelectionWriteRequest`, `WorkModelSelection.swift:92`, keyed by `agentPrincipal`, with no thread ID). The save re-checks that the level is advertised (`PhoneModelPickerWorkSelection.performSave`).
- **No thread-scoped write.** No "this chat only" wording was added, and host and access rows stay read-only (coordinator steer, Astra P1-5).
- **Limit.** The advertised levels are per assistant read, not per model. Per-model Work levels are in the Platform list below.

## Provider metadata iOS lacks (for Platform)

Platform (2026-12-12) confirms the following must stay as they are until frozen fixtures land: SQL 0597's 16 caps, strict old bootstrap, effort v2, and no new wire fields or `Atum-Work-Model-Catalog: 1` header. Everything below is therefore **proposed only**. iOS decodes none of it and infers none of it.

1. **`isLegacy` per model.** This is the same flag upstream reads from `model.isLegacy` (nitro options `:149`). It is needed on:
   - Atum line-up rows (model-choice offer and destination catalogs)
   - ChatGPT plan, OpenCode Go and own-key catalog rows
   - Work plan eligibility models (`work_plan_eligibility_read` → `plans[].models[]`)

   The iOS hook is `PhoneModelPickerCatalog.Entry.isLegacy`.
2. **`shortName` per model** (optional). Upstream lets the provider override the derived short name (`providerClients.ts:89`). This is needed on the same catalogs as 1. iOS derives it today (`ModelShortName`), so this is an override only.
3. **Per-model reasoning levels and default level for Work models.** Today `efforts` is one assistant-level list on the Work selection read. It is the same for every model and has no default. Proposed: `efforts` and `defaultEffort` on each `plans[].models[]` row, as the Atum offer already carries for line-up models (`efforts`, `selectionEffort`).
4. **Reasoning levels for ChatGPT plan, OpenCode Go and own-key models.** Their catalog rows carry no levels, so a staged subscription model shows no Options (gated). Proposed: `efforts` and `defaultEffort` per row, plus the write contract that accepts them (the destination write accepts low, medium and high today).
5. **Catalog completeness or cursor.** Platform's proposal: a way to know a provider's list is complete, so "Show more" can never hide a model that exists only on a later page.

## Copy keys

- **"Show more" / "Show less" (the legacy fold toggle):** reuses the message fold's words (`MessageFoldPendingCopy.showMore` / `showLess`). These are pending, phone-authored and present in all five locales, with the same wording, so no new copy was invented. A picker-owned key is still owed to the desktop export.
- **Missing in all five locales, for Gemini Neon** (out of quota until Dec 13 04:51 ICT). The phone does not draw these and ships no provisional English:
  - `src.matrix.model-picker-copy.COPY.legacyBadge`: T3's "Legacy" badge on an older model (nitro `:380`). Not drawn until it exists.
  - `src.matrix.model-picker-copy.COPY.showMoreModels` / `showLessModels`: optional. These would be picker-owned replacements for the reused fold words.
  - `src.matrix.mobile-copy.mobilePhoneCopy.microphoneUsage` (the reword): the microphone permission prompt still names dictation ("…turn your speech into text…") as well as voice notes. With dictation retired it should name voice notes only. The `NSSpeechRecognitionUsageDescription` string is now unused; removing it is a follow-up for the same pass (`tests/test_info_plist_localization.py` still requires it).
- No other new user-facing words: the short name is data, and the staged Work Options reuse "Options", "Reasoning" and T3's level words.
