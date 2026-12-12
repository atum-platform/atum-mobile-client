# r17 MP1: the model picker is T3 Code's

The owner asked on 30 Nov 2026, on r16, for T3 Code's picker, not desktop parity:

> "thinking level on model picker: still "quick balanced thorough", seems made up. I think the model picker you just do EXACTLY like T3 code does it - graft the code from t3 code mobile if you have to"
>
> "Not just the thinking level but everything."

This instruction overrides desktop parity for the model picker only. Everything you can see or touch in the picker now follows T3 Code: the chip, the sheet, how providers are grouped and ordered, the rows, search, the filter, the options, selecting and closing, and the empty and unavailable states. Two things stay Atum's. The data source is unchanged: `PhoneModelPickerProjection` still reads the decoded model-choice contracts. The save path is unchanged too: the fenced writes, conflict retry, last-known model on the first frame, the retired moniker never shown, and the ChatGPT duplicate and `-900k` de-duplication (`pickerCatalog`).

Source: T3 Code (MIT, Copyright (c) 2026 T3 Tools Inc.), `github.com/pingdotgg/t3code` at `bede1303c571f486c3bb3e095d9631ca7053c574` (29 Nov 2026). It was cloned read-only to `/Volumes/AtumTestFlight/src/t3code`. The notice is in `ios/App/Resources/ThirdPartyNotices/T3Code-ModelPicker-NOTICE.txt`. It is listed in `scripts/generate-ios-licences.py` (and so in the in-app Licences screen), `THIRD-PARTY.json` `portedSource` and `ios/App/Resources/NOTICE`. No T3 file is copied verbatim. Its rules are re-expressed in Swift.

## Where it lives

| Phone file | What it holds |
| --- | --- |
| `ios/Sources/AtumNativeAPI/PhoneModelPickerCatalog.swift` | T3's pure catalog rules: the effort words, grouping, search, favorites, collapsing, filters, empty states, staging and the chip summary |
| `ios/Sources/AtumNativeAPI/PhoneModelPickerProjection.swift` | Two small additions over the existing contracts: `stagedThinking` (a staged model's own levels) and `chipEffort` (the level the chip summarises) |
| `ios/App/Chat/Views/PhoneModelPickerList.swift` | T3's sheet drawn in SwiftUI: provider headers, model rows, the Options card and choice page, the confirm check, and the search and filter bar |
| `ios/App/Chat/Views/PhoneModelPicker.swift` | The container. A staged row's Save passes its staged level into the existing `choose`, and ✕ moves to the leading edge |
| `ios/App/Chat/Views/Composer.swift` | T3's closed chip, and the sheet presented full height |
| `ios/App/Chat/Views/PhoneModelPickerCopy.swift` | T3's English effort words, plus the new chrome keys in the pending table |

The old `PhoneModelPickerSections.swift` is deleted. It held the "Defaults & favorites" section, the Subscriptions group, the disclosure memory and the 29 Nov short list. Its tests went with it. T3's provider sections replace all of them.

## Rule map (T3 file:line → phone)

Every path is under `apps/mobile/src/` unless it says otherwise.

### Reasoning levels

| T3 rule | Phone |
| --- | --- |
| `apps/server/src/provider/CodexProvider.ts:175-184` `REASONING_EFFORT_LABELS`: None, Minimal, Low, Medium, High, Extra High, Max | `PhoneModelPickerCatalog.effortLabel`. Every `ManagedModelEffort` has its T3 word, and nothing is invented. "Quick / Balanced / Thorough" (`COPY.efforts.*`) is no longer drawn. |
| `apps/server/src/provider/model-manifest.json:192-215` (Claude: the same Low…Max words, `"label": "Reasoning"`) and `CodexProvider.ts:294-297` (`label: "Reasoning"`) | `PhoneModelPickerCatalog.reasoningLabel`. The Options row and the choice page title read "Reasoning". |
| The labels are provider data that T3 shows as sent, so they are English in every locale | The phone does the same: English in every locale, by design. The chrome words around them are translated (see below). |
| `packages/client-runtime/src/modelTraits.ts:64-70` `selectableProviderOptionChoices`: the descriptor's options in catalog order | The choice page lists `Thinking.levels` in the offer's order (already quickest first). |
| `packages/shared/src/model.ts:290-345`: the current value is the explicit choice, else `currentValue`, else the option marked default | The current level is the saved level, else the offer's default (`thinking`). A staged model starts at `selectionEffort`, the level a pick of it always wrote. |

### Catalog: grouping, order, search, favorites

| T3 rule | Phone |
| --- | --- |
| `lib/modelOptions.ts:39-63` `ModelOption` (key, label, subtitle, provider, isDefault, isUnavailable) | `PhoneModelPickerCatalog.Entry`, built from an Atum `Row` or a Work row |
| `lib/modelOptions.ts:515-548` `groupByProvider`: one group per provider in first-seen order, models in catalog order | `groupByProvider`. The provider is the row's `connectionID`, so Atum, ChatGPT plan, OpenCode Go, each Work plan and each own-key provider gets its own section. |
| `features/threads/thread-settings-sheet-state.ts:20-36` `modelMatchesCatalogQuery`: a trimmed, lower-cased substring of the label, subtitle, slug or provider label | `matches`. One phrase, not separate words, and no diacritic folding, as in T3. |
| `thread-settings-sheet-state.ts:8-18` `favoritesFirst` and `:38-66` `visibleCatalogModels` | `favoritesFirst` and `visible`. Starred models come first inside their own provider and are never moved to a top section. |
| `thread-settings-sheet-state.ts:4-6` `modelFavoriteKey` = `provider:model`, with a star on every row (`ThreadSettingsRows.shared.tsx:138-162`) | `Entry.favoriteKey`: `connectionID:model`. An Atum or own-key row keeps the favorite ID it was always starred by, so existing stars survive. |
| `features/threads/ThreadSettingsSheet.tsx:904-906` provider filter, `:1358-1365` "All providers" + each provider | `Filter.provider` and the Provider submenu |
| `ThreadSettingsSheet.tsx:898-970` `buildThreadSettingsCatalogItems`: a group with no visible models is not drawn; a narrowed list (search, favorites only or a provider) is flat, open and not collapsible | `sections` |
| `ThreadSettingsSheet.tsx:130-134` `PRIMARY_PROVIDER_DRIVERS` (claudeAgent, codex, antigravity) start open; others start open only when they hold the applied model (`:929-940`) | `isPrimary`: Atum's own line-up, ChatGPT plan (Codex), Claude plan and Antigravity |
| `thread-settings-sheet-state.ts:96-105` `providerSectionIsCollapsed` and `ThreadSettingsSheet.tsx:619-627` `toggleProvider` | `isCollapsed` and `toggling` |
| `ThreadSettingsSheet.tsx:1156-1169` empty words: "No favorite models", "No matching models", "No available models" | `empty(filter:query:)` → `favoritesEmpty`, `noMatches` or `noModels` |

### Rows and headers

| T3 rule | Phone (`PhoneModelPickerList`) |
| --- | --- |
| `ThreadSettingsSheet.tsx:150-225` `ProviderHeader`: a 15 pt icon, the label in muted medium small text; when collapsible, a spacer, the model count while folded, and a 12 pt chevron down or up | `providerHeader` |
| `features/threads/ThreadSettingsRows.shared.tsx:37-165` `ModelRowContent`: a 44 pt row on a grouped card, the label in one line (base, medium), a Default badge (`:75-81`), "Unavailable" (`:94-98`), the subtitle (`:100-107`), then a 44 pt star button | `modelRow`, `nameLine` and `starButton` |
| `features/threads/ThreadSettingsRows.tsx:9-29`: a trailing 16 pt semibold checkmark on the model shown as chosen | the trailing check |
| `ThreadSettingsRows.shared.tsx:55-64`: a row is disabled when it is unavailable, and the radio state is the displayed model | `Entry.isDisabled`, with `isSelected` on the displayed row. VoiceOver also reads "Current" on the saved row. |

### Selecting, the sheet and closing

| T3 rule | Phone |
| --- | --- |
| `ThreadSettingsSheet.tsx:629-642` `pressModel` and `thread-settings-sheet-state.ts:68-83` `pendingModelAfterPress`: a tap stages the model, a tap on the applied one clears the staged one, and each press gives a selection haptic | `press`, `pendingAfterPress` and `.sensoryFeedback(.selection)` |
| `ThreadSettingsSheet.tsx:520-524` `isDisplayed`: the check is on the staged model, else on the applied one | `isDisplayed` |
| `ThreadSettingsSheet.tsx:1417-1422` confirm: "Save" while a model is staged, else "Done" | `confirmButton`: a prominent glass check whose accessibility label is "Save" or "Done" |
| `components/ui/AppBar.tsx:261-317`: the confirm is a prominent checkmark at the trailing edge, and a spinner while it is loading | `ToolbarItem(.confirmationAction)` and the `ProgressView` while committing |
| `AppBar.tsx:219-226`: close (✕) at the leading edge | `PhoneConversationModelPicker` toolbar `.topBarLeading` |
| `ThreadSettingsSheet.tsx:563-579` `commitPendingModel` and `thread-settings-sheet-state.ts:85-94` `canCommitPendingModel` | `confirm` and `canCommit` |
| `Stack.tsx:228-233` `THREAD_SETTINGS_ROUTE` detent "full" | `.presentationDetents([.large])` in `Composer.swift` |
| `ThreadSettingsSheet.tsx:1199-1203` pull to refresh | `.refreshable`, which runs the picker's existing full reload |
| `ThreadSettingsSheet.tsx:1349-1356` search ("inline", `compactToolbar`); `AppBar.tsx:110-113, 176-195` iPhone mail-style search toolbar with the filter button | The bar at the foot: a filter button and a search field |
| `ThreadSettingsSheet.tsx:1374-1409` "Model filters" menu: Favorites only and a Provider submenu; the icon fills while a filter is on | `filterMenu`, using the `funnel` / `funnelFilled` glyphs |

### Options

| T3 rule | Phone |
| --- | --- |
| `ThreadSettingsSheet.tsx:972-1069` `ThreadSettingsOptionsItem`: an "Options" heading, then a grouped card with one `DisclosureRow` per select option (`:227-258`: label, current value, chevron) | `optionsSection` with one row: "Reasoning" · the current level |
| `ThreadSettingsSheet.tsx:526-531`: while a model is staged, Options shows the staged model's options | `displayedThinking`, which uses `stagedThinking` for a staged Atum model |
| `ThreadSettingsSheet.tsx:581-617` `applyOptionChange`: on the applied model it writes at once (`onUpdateOptionSelections`); on a staged model it stays with the staged model until Save | `reasoningChoices`: `selectEffort` for the saved model, `stagedEffort` for a staged one. Save passes the staged level to `choose(_:effort:)`. |
| `ThreadSettingsSheet.tsx:1211-1313` and `ThreadSettingsRows.shared.tsx:167-191` choice page: `ChoiceRow`s (label, optional description, check); a tap applies the choice and goes back | `PhoneModelReasoningChoices` |

### The closed chip

| T3 rule | Phone (`ComposerModelChoiceButton`) |
| --- | --- |
| `components/ComposerModelControl.tsx:13-121`: the provider icon, the short model name, then the trait summary muted | The mark, the name in ink weight 500, then the level in muted caption text |
| `components/ComposerToolbar.tsx:27-138` `ComposerInlineControl`: 44 pt tall, 8 pt gap and padding, a 12 pt corner, and a chevron down | The same metrics, with the `chevronDown` glyph |
| `packages/client-runtime/src/modelTraits.ts:110-196` `buildTraitsTriggerDisplay`: the reasoning label is the summary | `chipSummary(chipEffort(...))` |

## What was grafted and what was adapted

The rules in `PhoneModelPickerCatalog` were grafted function by function. Each keeps T3's name in its doc comment, and its tests (`ios/Tests/PhoneModelPickerCatalogTests.swift`) pin T3's behaviour. The SwiftUI view is adapted: T3 renders with React Native, Tailwind and a legend list, so the layout was rebuilt from T3's classes using Atum's tokens. Spacing uses `kit.space`. Colours use Atum's ink, muted, soft and cell roles. Glyphs are Atum's.

## Deviations and why

1. **Title.** The sheet keeps Atum's localized "Model for this conversation" instead of T3's "Thread settings". Atum's sheet holds only the model, not a thread's settings.
2. **No Runtime row and no "Catalog › Manage hidden models" toggle.** Atum has no runtime-mode or hidden-model contract, so the phone does not invent one.
3. **No Fast Mode, Service Tier, Ultrathink or Ultracode.** Atum's model-choice contracts carry only a reasoning level. The rest of T3's descriptors (`ThreadSettingsSheet.tsx:1026-1039` `SwitchRow`) have no Atum data to show. When a contract adds one, it becomes another row in the Options card.
4. **No Legacy badge and no "Show legacy models" item.** No phone-visible contract carries a legacy flag.
5. **Favorites stay on the phone,** in `ModelPickerPreferencesStore` per account and destination, not in T3's server settings. This is part of Atum's data path. Existing stars still work.
6. **Save waits for the write.** T3's commit is local and instant. Atum's is a fenced network write, and closing the sheet retires every pending pick. So the check spins until the write lands, then the sheet closes. A failed or conflicting write keeps the sheet open with the existing "Your choice was not saved" note, and the model stays staged.
7. **A staged ChatGPT, OpenCode Go or Work model shows no Options.** Atum knows the levels only for its own models (the 1.1 offer). A subscription pick writes the catalog's own level, as before. When the destination write is used (a subscription is saved), a staged Atum model's Reasoning page offers only low, medium and high, which is all that contract accepts (`PhoneModelPickerProjection.stagedThinking(_:model:destinationWrite:)`), so no level is shown that Save would drop.
8. **The subtitle slot** shows Atum's catalog line (the line-up tagline, or why a subscription model cannot run now). In T3 this slot holds the sub-provider.
9. **The search and filter bar is Atum's glass bar at the foot.** It is placed where T3's iPhone mail-style toolbar puts search and filter, but it is not the native toolbar. The filter glyph is Atum's `funnel` / `funnelFilled`, which stands in for T3's `line.3.horizontal.decrease` and its filled form.
10. **Colours.** Atum has no accent colour, so the starred star and the check use ink. Before r17 a starred star was the desktop's amber.
11. **Words.** T3 translates its chrome words, and so does the phone. The new keys are `options`, `provider`, `allProviders`, `unavailable` and `modelCount.one` / `modelCount.other` (a provider header's "{count} models" for VoiceOver). The check's Save and Done reuse the pinned `desktop.common.save` and `desktop.common.done`. They are pending in `PhoneModelPickerPendingCopy` for all five locales and listed in `tests/test_copy_keys_in_pin.py` `PENDING` until the desktop export carries them. Existing keys are reused where they say the same thing (search placeholder, clear search, favorites only, Default, the empty states). The reasoning words and "Reasoning" stay English everywhere, as T3 shows them.
12. **"Thinking longer uses more Protons."** Atum's cost note now sits in T3's choice-row description slot, on High, Extra High and Max. Atum's per-level help lines (`COPY.effortHelp.*`) are gone, because T3's levels have none.
13. **Surfaces T3 does not have, kept so nothing reachable is lost:**
    - the destination and provider read lines, with Try again
    - Work hand-off sections for plans a Mac reports
    - plan Connect rows
    - "Switch back to Atum's AI" for a Mac
    - the "This conversation only" footnote
    - the ChatGPT training-off card

    Each now uses T3's header and row styles.
14. **The ChatGPT training card replaces the list while it asks.** It stands in for the list's Save: once Confirm's write lands, the sheet closes (the card's pushed page goes back to the card), as a Save from the list does. A refused write brings the list back with the "not saved" note.
15. **The chip's summary is its accessibility value,** not part of its label. VoiceOver reads it in the same place, and the chip keeps its model-name label, which the first-frame and moniker rules rely on. At accessibility text sizes the chip draws the name only (with layout priority) and leaves the level to VoiceOver's value, so the name is never squeezed out.
16. **The assistant card's picker is a pushed page,** so it has no leading ✕. Its check reads Done or Save, and a landed Save goes back to the card.
17. **Removed Atum picker features:** the "Defaults & favorites" section, the Subscriptions group and the 29 Nov short list ("Show all models"). T3 has none of them. Its folded non-primary providers do the short list's job.
18. **Rows at accessibility text sizes** keep the phone's stacked layout: the Default and Unavailable badges go under the name, and the name and subtitle wrap. Normal sizes keep T3's one line.
19. **Provider headers for VoiceOver.** A foldable header reads "{provider}, {count} models" (T3's label) and exposes expanded or collapsed through a disclosure `accessibilityRepresentation`, since SwiftUI has no expanded trait of its own. The star reads "Add to favorites: {provider}, {model}", as T3's does.

## Verification (30 Nov 2026)

- `swift test --filter 'PhoneModelPicker|AtumCopyTests'`: 94 tests, 0 failures, exit 0. This includes `PhoneModelPickerCatalogTests`, the cleanup and dedupe tests, and the projection additions.
- `python3 scripts/design_lint.py`: exit 0 (the picker file now has no raw values).
- `python3 -m unittest tests.test_ios_project_sources tests.test_copy_keys_in_pin tests.test_design_lint`: 24 tests, OK. The full `discover` run shows the same 37 failures and errors on clean `origin/main`, from probe scripts and contracts missing in this checkout, so none are new.
- `python3 scripts/public_guard.py --base origin/main --head HEAD`: PASS, exit 0.
- `xcodebuild build-for-testing -scheme AtumMobile -destination "generic/platform=iOS Simulator" ARCHS=arm64` (DerivedData on `/Volumes/AtumTestFlight`, under the shared build lock, started at 1.59 GB free swap): TEST BUILD SUCCEEDED, exit 0. The first attempt without `ARCHS=arm64` failed only at linking the vendored Matrix Rust SDK for x86_64. That failure has nothing to do with this change.
- Not run here: the simulator, the UI tests and screenshots. The Mac's swap was marginal, and UI runs belong to the coordinator. The updated UI tests compile. `PhoneModelPickerCatalogUITests` (renamed from `PhoneModelPickerShortlistUITests`), `PhoneModelPickerWorkUITests`, `ChatInfoUITests`, `ChatGPTTrainingUITests` and `ComposerAndMenuUITests` now stage a row, then Save. A new `ChatInfoUITests.testAssistantComposerSavesAStagedModelAtItsStagedReasoningLevel` covers the staged reasoning level. The two card-picker tests in `ChatInfoUITests` assume the card's Model row names "GPT-6.1 Terra" after Save; confirm that on the hosted run.

## Fix round r1 (UI review, 30 Nov 2026)

The Opus UI review held the first cut. Fixed: the reasoning-row UI tests now accept the level word followed by the cost note (P1-1); rows stack at accessibility sizes (P2-2); staged levels are filtered to what the destination write saves (P2-3); Save and Done use the pinned common words (P3-4); the star and provider-header VoiceOver words (P3-5, P3-6); the training card's landed write closes the sheet (P3-7); the chip at accessibility sizes (P3-8); and the design-lint baseline is locked (P3-9: the picker file has no raw values).

**Deferred (P3-10):** `confirm()` still waits a fixed 400 ms for the container to begin a save before it gives the check back. A pick the container refuses starts no save, so the timer is the only signal. A container callback that answers "started" or "refused" would replace it. That is follow-up work, not part of this round.

Verification for this round: `python3 scripts/design_lint.py` and `python3 scripts/public_guard.py --base origin/main --head HEAD` (exit codes in the session handoff), `python3 -m unittest tests.test_copy_keys_in_pin tests.test_design_lint`, and a `swiftc -typecheck` of `AtumChat` + `AtumNativeAPI` with the projection change. `swift test` and `xcodebuild` did not run: the Mac had under 1.5 GB of free swap. Hosted CI covers the App target, the AppTests and the UI tests.

## Follow-up

- The 400 ms save-start check (P3-10 above).
- Export the new chrome keys from the desktop (`export:mobile`), then drop them from `PENDING`.
- If the owner wants T3's native iOS search toolbar, replace the glass bar with `.searchable` and a bottom-bar placement.
- If a contract later carries a speed tier, legacy flag or hidden models, add T3's matching row, badge or toggle.

## Picker parity pass (2026-12-12)

The owner asked for T3 picker parity in Chats and Work on 2026-12-12. This pass ports four behaviours from T3 Code's nitro picker at `ed478ae0`. The full audit is `docs/session-log/2026-12-12-picker-parity-audit.md`.

- **The chip's short name.** `PhoneModelPickerCatalog.chipName` and `ModelShortName` port `resolveModelShortName` and `modelShortName`. The full name stays the accessibility label.
- **Deviation 7 narrowed.** A staged Work model now shows the Work read's levels (`stagedWorkThinking`), and Save writes the staged level through `work_selection_set`. Staged ChatGPT plan, OpenCode Go and own-key models still show no Options until a contract carries their levels.
- **Deviation 4 replaced.** Nitro's "Show more" fold for older models is in `sections`. It is gated: no contract carries `isLegacy`, so nothing folds yet, and the "Legacy" badge waits for a copy key.
- **Favourites on open.** A provider that holds a favourite opens on open, so starred models are on screen.
