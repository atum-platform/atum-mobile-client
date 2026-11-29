# iPhone look pack UI (W4-AH2)

Owner question, 29 Nov: desktop shows a "look pack" for integrated apps like
Moon; does the phone? W4-AH1 ([w4-ah1-look-packs.md](w4-ah1-look-packs.md))
built the engine. This lane draws it, matching desktop as rendered: the
background picker, the transcript ground and bubbles, and the app side panel
ground.

Desktop reference: atum-desktop `main` at
[a0e27fd7](https://github.com/atum-platform/atum-desktop/tree/a0e27fd70c15ab741295288bc5b1e89d71e872bd)
(#196). It includes PR #188 (`336f68db`, look pack chat bubbles). Paths below
are under `apps/desktop/src/matrix/`.

Branch `feat/w4-ah2-look-packs-ui` starts from `origin/fix/w4-ah1-look-packs-r4`
(engine head `aeb09f0e`). It is committed locally only.

## Surfaces

| Surface | Desktop as rendered | Phone |
| --- | --- | --- |
| Entry point | "Background" (Palette glyph) in the chat's "…" menu for every chat type (`conversation-menu.tsx:465-470`, wired in `app.tsx:6440-6487`). The "…" is labelled `conversationOptions` (`conversation-menu.tsx:380`). | A "Background" row in the chat's panel, which opens from the "…" or the title ([ChatLookViews.swift:429](../../ios/App/Chat/Views/ChatLookViews.swift#L429)). The row sits after Pin, Mute, Low priority and Rename in person and group chats ([ChatInfoSheet.swift:652](../../ios/App/Chat/Views/ChatInfoSheet.swift#L652)). App and Team Space chats get it as its own group after the tiles (`:576`), and the assistant card puts it before Delete (`:871`). The "…" VoiceOver label is now `conversationOptions` ([ChatScreen.swift:274](../../ios/App/Chat/Views/ChatScreen.swift#L274)). |
| Picker | A sheet with the "Background" title, an info button whose tooltip is `backgroundPrivate`, and a close X (`common.close`). It shows a Default grid, then "Atum" and "From apps" sections in 3-column grids. Tiles are 4:3 ground previews with two sample bubbles, a check badge when chosen, and a truncated name. A refused save shows a failure `NoticeBand` with `backgroundSaveFailed` (`look/look-picker.tsx:42-64`, `124-175`, `221-256`, `289-326`). | `ChatLookPickerPage` is pushed inside the panel ([ChatLookViews.swift:452](../../ios/App/Chat/Views/ChatLookViews.swift#L452)). The bar carries the title, Back and an X labelled `desktop.common.close` that closes the panel. The private note is a line under the bar. The sections follow desktop's order. Tiles are in `LookPickerTileButton` (`:575`) and draw the same preview, bubbles and badge. VoiceOver reads each tile as a button named after the choice with the Selected trait. A refused save shows `AtumNotice(.danger)` and is announced. |
| Choice and preview | `apply` shows the choice at once, sends `chatLook`, and on a refusal shows the previous choice again with the failure band (`look-picker.tsx:177-195`). The chat keeps the preview until the room's account data equals it or the room changes (`app.tsx:7372`, `7864-7871`). | `LookSelectionSession` ([LookPresentation.swift:66](../../ios/Sources/AtumNativeAPI/LookPresentation.swift#L66)) sits behind `ChatLookModel`/`ChatLookContext` ([ChatLookViews.swift:34](../../ios/App/Chat/Views/ChatLookViews.swift#L34), `:60`). `ChatLookSync` (`:266`) lets the sync echo clear the preview. A new account or room starts without one. |
| Transcript ground | The chat content card gets the base and up to two layers. The layer's fit, position, repeat and opacity come from `groundStyle` (`look/resolve-look.ts:36-49`, `70-97`; `look/look.css:5-47`). The title band stays Atum's frame. | `ChatLookBackdrop` and `LookGroundView` ([ChatLookViews.swift:187](../../ios/App/Chat/Views/ChatLookViews.swift#L187), `:107`) draw the base right away. The layers come from `materializeLookGround`, sized to the view in points × display scale and loaded in a `.task` keyed by ground and pixel size, so it cancels and reloads when either changes. Placement follows CSS `background-*` rules ([LookPresentation.swift:116](../../ios/Sources/AtumNativeAPI/LookPresentation.swift#L116)). The navigation bar keeps Atum's ground. |
| Chat column tone | On a ground the column takes `ak-dark`/`ak-light` from the ground's tone (`app.tsx:9347-9361`). The title band keeps the window theme (`app.tsx:9459`). | `ChatLookScope` ([ChatLookViews.swift:285](../../ios/App/Chat/Views/ChatLookViews.swift#L285)) sets the column's `colorScheme` to the ground tone. It covers the transcript, the empty-chat overlay and the bottom bar (composer, notices), but not the navigation bar ([ChatScreen.swift:130](../../ios/App/Chat/Views/ChatScreen.swift#L130), `:164`, `:211`). |
| Bubbles | Identity tokens apply the declared owner and app fills, `bubble_foreground`, a 1px `border`, and the radius with logical tail corners. A ground with no tokens keeps opaque Kit `bubble-own` and `sunk` (`look/look.css:75-107`, `resolve-look.ts:99-143`, PR #188). | `ChatBubbleLook` ([ChatLookViews.swift:208](../../ios/App/Chat/Views/ChatLookViews.swift#L208)) is read by `MessageBubbleRow.textBubble` and `bubbleStyle` ([MessageBubbleRow.swift:254](../../ios/App/Chat/Views/MessageBubbleRow.swift#L254), `:322`). A pack bubble uses the declared fill, text, border and corners, with Kit radius names and `xs` tails. `.opaque` uses Kit `bubbleOwn`/`onBubbleOwn` and `sunk`/`ink` in the ground's tone. With no look the phone's own bubbles are unchanged. |
| Send accent | `--look-accent` fills the composer's send button (`look/look.css:121-128`). | `chatSendAccent` fills the send circle ([Composer.swift:300](../../ios/App/Chat/Views/Composer.swift#L300)). |
| App side panel | The panel takes the ground's tone theme and the derived ink, with the art behind it. Page capsules are white 12% on a dark ground and solid white with shadow-1 on a light one. An open page's host is the page base in its own tone, and the primary takes the accent (`app-bots/panel-look.ts:15-48`; `app-bots/panel.css:189-283`). | `AppPanelLookScope` ([ChatLookViews.swift:386](../../ios/App/Chat/Views/ChatLookViews.swift#L386)) applies the ground's tone and a `presentationBackground` ground to the whole app panel ([ChatPanelHost.swift:87](../../ios/App/Chat/Views/ChatPanelHost.swift#L87)). `LookPanelButtonStyle` (`:303`) gives the capsules the same material and the accented primary ([AppPanelPages.swift:158](../../ios/App/Chat/Views/AppPanelPages.swift#L158), `:216`). `AppPanelPageHost` (`:412`) puts the page base under an app page (`AppPanelPages.swift:268`). |
| Accessibility | `prefers-contrast: more` halves layer opacity. `prefers-reduced-transparency` hides the art. Grid keyboard navigation (`look/look.css:210-245`, `look-picker.tsx:197-219`). | Increase Contrast halves the art and Reduce Transparency keeps only the base (`LookLayerGeometry.opacity`). Reduce Motion turns the art's arrival into the short fade of the `Motion` tokens. At accessibility sizes the grid uses 2 columns and names wrap to 3 lines. Tiles are named buttons with the Selected trait, section titles are headers, and decorative grounds are hidden. |

Copy comes only from the pinned export keys
`src.matrix.chat-copy.copies.{conversationOptions,background,backgroundDefault,backgroundAtum,backgroundApps,backgroundPrivate,backgroundSaveFailed}`
and `desktop.common.close`. They are added to `ChatCopyKey`
([ChatCopyKey.swift](../../ios/Sources/AtumChat/ChatCopyKey.swift)), so
`ChatCopyContractTests` resolves each in every pinned locale.

## Decisions and deviations

1. **Placement.** The picker is pushed inside the chat's panel. It is not a
   separate sheet, because the "…" already opens the panel on iPhone and a
   second sheet over it is not phone-native. At the panel's medium height the
   chat stays visible above, so the preview reads on the transcript itself.
   Pushing the picker keeps the panel's height, following the existing "a push
   never lowers the panel" rule (`ChatPanelPolicy`). The assistant panel opens
   tall, so the person drags it down to see the chat.
2. **Private note.** Desktop puts it in an info-button tooltip. The phone has
   no hover, so the same words show as a line under the bar.
3. **Close.** The X closes the whole panel, labelled `desktop.common.close`.
   Back returns to the chat's info.
4. **Title band.** The ground fills the chat below the navigation bar and
   ignores the bottom and side safe areas. The bar stays Atum's frame, as
   desktop's title band does.
5. **Secondary text on a ground** (dates, sender lines, delivery words, notices) uses Kit's ramp in the
   ground's tone (`colorScheme`), not the pack's derived ink ramp. Desktop
   assigns the derived ramp to `--atum-ink*`. The phone's `ChatTheme` has no
   per-ramp override, and reusing it inside bubbles would put ground ink inside
   bubbles. Desktop's PR #188 fixed that exact white-on-white bug by
   re-scoping. Kit's ink in the ground's tone reads on these grounds. The
   derived ramp is in `ResolvedLookGround.ink` if a later pass wants it.
   **Follow-up candidate.**
6. **Inside a pack bubble** the `colorScheme` follows the fill's luminance, so
   quotes, Show more and Bot API buttons use the ramp that reads on the fill.
   Desktop re-scopes the ramp to `--look-bubble-ink` the same way. A pack
   bubble draws its declared 1 pt border instead of the Kit lift. Its declared
   corners replace the phone's run-grouping corners.
7. **Scope of bubble styling.** Desktop styles `.matrix-chat-bubble`, the text
   bubble. The phone styles text bubbles, with or without a quote. Image,
   file and placeholder rows keep Kit materials.
8. **Fonts.** Desktop's renderer at a0e27fd7 applies no pack font. `look.css`
   and `resolve-look.ts` set no font property, and only a font manifest
   exists. To match as rendered the phone does not apply `bodyFont` or
   `interfaceFont` either; Literata and Be Vietnam Pro stay unrendered.
9. **Moon raster.** The Moon ground draws its WebP `full` raster through the
   W4-AH1 materializer. SVG-only layers use the base, as the engine decided.
10. **Company conversation chats** (Team Space DMs) keep their own "…" menu
    (Add people, Hide). They have no panel to push the picker into, so
    Background is not offered there yet. Desktop offers it
    (`ConversationMenu` in `app.tsx:6449-6454`). **Deferred.** It
    needs either the panel or a separate sheet host for those chats.
11. **Engine additions** (additive only): public initializers for
    `MaterializedLookGround` (Debug fixtures and tests draw their own layers)
    and `LookPickerChoice`, and `ChatPanelPolicy.Page.background`.

## Tests

- Package (`swift test`): `LookPresentationTests` (11 tests in
  [ios/Tests/LookPresentationTests.swift](../../ios/Tests/LookPresentationTests.swift))
  cover tile order and IDs, selection rules, preview and echo, refused save,
  pending echo, cover/contain/tile placement, contrast and transparency, hex
  colours and luminance, and the Debug materialized ground. Also updated:
  `ChatPanelPolicyTests` (the new page keeps the height) and
  `ChatCopyContractTests` (the new keys in every locale, through
  `ChatCopyKey.allCases`).
- App unit (`AtumMobileTests`): `ChatLookStateTests`
  ([ios/AppTests/ChatLookStateTests.swift](../../ios/AppTests/ChatLookStateTests.swift))
  covers the fixture packs through the real reader, `ChatBubbleLook` mapping,
  Kit radii and tail corners, choose → save once → preview → echo, refused
  save → previous choice and band, room change, and colour helpers.
- UI (`AtumMobileUITests`): `ChatLookUITests`
  ([ios/UITests/ChatLookUITests.swift](../../ios/UITests/ChatLookUITests.swift)),
  with the `-AtumScriptedLook <moon|fails|atum>` fixture
  ([ScriptedLook.swift](../../ios/App/Debug/ScriptedLook.swift)). Moon (the
  frozen platform fixture plus a declared panel ground) and an Atum gallery
  pack, "Dusk", decode through the real `LookPack` reader and
  `LookResolver`. Layers are drawn on the device. Saves go to `look.txt` and
  ground draws are logged as `ground <chat|panel> <base> <tone> layers=<n>`.
  - `testMoonChatGroundAndPickerSaveInLight`: Moon's ground, the label on
    "…", the picker's sections, order, names and selection, a save sent once,
    the chat moving to Dusk, Close. Screenshots `ah2-moon-chat-light-vi`,
    `ah2-picker-light-vi`, `ah2-picker-dusk-chosen-light-vi`,
    `ah2-moon-bubbles-dusk-ground-light-vi`.
  - `testRefusedSaveShowsTheFailureAndKeepsTheChoice`: the band, the previous
    choice, the band cleared after leaving. `ah2-picker-save-failed-light-vi`.
  - `testAtumBackgroundAndPickerInDarkAtAccessibilityXL`: Dusk's dark ground
    in a person chat with opaque Kit bubbles, the 2-column picker, named
    tiles. `ah2-atum-chat-dark-axxl-vi`, `ah2-picker-dark-axxl-vi`,
    `ah2-picker-dark-axxl-apps-vi`.
  - `testAtumBackgroundInLight`: `ah2-atum-chat-light-vi`.
  - `testAppPanelStandsOnTheAppPanelGround`: Moon's panel ground under the
    declared pages. `ah2-app-panel-ground-light-vi`.

## Verification in this lane

Following the lane rules, no `xcodebuild` or full `swift test` ran locally.

- `AtumChat` and `AtumNativeAPI` compiled with `swiftc` for macOS and for the
  iOS 26 simulator target (`-enable-testing`). Exit 0.
- A hand-built XCTest bundle ran `LookPresentationTests`, `LookPackTests`,
  `ChatPanelPolicyTests` and their file-mates (`xcrun xctest`). 26 tests, 0
  failures.
- An iOS 26 simulator type-check in Swift 6 mode passed for
  `ChatLookViews.swift`, `ScriptedLook.swift` and `ChatLookStateTests.swift`
  (with the design-system sources and stubs for `LiveAppModel`, `UITestProbe`
  and `PeopleNameWords`), and for `ChatLookUITests.swift` with the UI-test base
  classes. Exit 0.
- `swiftc -frontend -parse` passed for every changed Swift file. The changed
  views (`MessageBubbleRow`, `ChatScreen`, `ChatInfoSheet`, `ChatPanelHost`,
  `AppPanelPages`, `Composer`, `AssistantCard`, `AppRoot`,
  `ScriptedChatHost`) were parsed only. Their full type-check needs the app's
  MatrixRustSDK, Textual and Sentry modules, so it happens on the hosted lane.
- `project.pbxproj` adds the four new app-side files by hand. `plutil -lint`
  passes. Target membership was compared with a scratch `xcodegen generate`
  of the same tree: identical for every target.
- `python3 scripts/design_lint.py`: exit 0.
- The copy keys and their five-locale values were read from the vendored
  `Localizable.xcstrings`, and none takes arguments in `copy-contract.json`.

## Hosted lane-check inputs

```sh
gh workflow run lane-check.yml --ref main \
  -f ref=wip/w4-ah2-look-packs-ui \
  -f app_tests="ChatLookStateTests AppSidePanelStateTests" \
  -f swift_filter="LookPresentationTests|LookPackTests|RoomLookTests|ChatPanelPolicyTests|ChatCopyContractTests"
```

The lane check builds the UI tests but does not run them. Run them with
`ui-tests.yml` `only: "ChatLookUITests AppSidePanelUITests ChatPanelUITests"`.
`AppSidePanelUITests` and `ChatPanelUITests` cover the panels this lane
restyles, and their scenarios pass no look flag, so they must stay unchanged.

## Not verified here

- That the app target compiles. The hosted lane build is the gate.
- Rendering on a physical iPhone against a live desktop. That covers the
  sync echo from a desktop edit, Moon's real WebP art, contrast of declared
  bubbles on the live art in light, dark and Increase Contrast, and
  VoiceOver order in the picker.
- The UI tests themselves, which will run on a hosted runner, and their
  screenshots.

## Lane check fix (29 Nov, coordinator)

Hosted lane check 46265481272 failed to compile: `textBubble(speech:)` still took a `String` after P7 moved row speech to `RowSpeech`. The parameter now takes `RowSpeech`. Main (`2f25e94b`, chat parity #119) merged in afterwards.

## Merge of main `2f25e94b` (29 Nov)

Main brought chat parity #119, P7 bubble-corner times #116, the tab bar #124
and the hosted lane check #122. Six files conflicted. In each, main's
behaviour wins and the look styling goes back on top of it:

- `MessageBubbleRow.swift`: main's text bubble structure stays as it is:
  `withMeta` corner time, `CornerRoomText` room, `QuoteView(onOwnBubble:)`
  and `RowSpeech`. `textBubble` keeps applying `bubbleStyle` (fill, shape,
  border, inner scheme) around it. `messageText` now takes both `room:`
  and `ink:`. Main drew a pack bubble's corner time and quote with
  `on-bubble-own` on my side, and that colour is not made for a pack fill.
  So `BubbleStyle` gets `onOwnFill`, which is true only when the fill really
  is `bubble-own` (no look, or the opaque look on my side), and `metaInk`.
  On my pack bubble, `BubbleMeta` takes the pack's text at desktop's 0.66
  own-bubble opacity (`.composer-human-message .matrix-bubble-meta` is
  `currentColor` at 0.66), through a new optional `BubbleMeta.ink`. On a
  person's pack bubble it keeps `ink-3`, re-scoped by the pack's inner
  scheme. Bubbles with no look, or with the opaque look, draw exactly as on
  main.
- `ChatInfoSheet.swift`: `ChatInfoActions` keeps main's `groupThreads` and
  `roomPins` and this lane's `look`. The `ChatNotificationActions` type
  comes from main unchanged.
- `ChatPanelPolicy.swift`: `Page` keeps both new cases, `.pinnedMessages`
  (S5) and `.background` (W4-AH2). `ChatPanelHost` already switched on
  both after the auto-merge.
- `AppRoot.swift`: `openThreads` uses main's company-or-group-threads
  closure, and `lookActions:` is still passed.
- `Package.swift`: the test target copies both fixtures,
  `plan-readiness` (main) and `look-pack-v1` (W4-AH2).
- `project.pbxproj`: main regenerated the file with new object IDs, so the
  HEAD side of each hunk would have put back stale duplicates of files
  that main already lists (AppPanelPages, AgentDeskPage, ScriptedAppPanel
  and others). The resolution starts from main's file and adds back only
  the lane's four app-side files (`ChatLookViews`, `ScriptedLook`,
  `ChatLookStateTests`, `ChatLookUITests`): a build file, a file reference,
  a group child and a Sources phase entry for each, with their existing
  `A4A2C0DE10F…` IDs. Main itself had an exact duplicate of
  `TranscriptKeyboardAndFoldUITests` (the same two IDs on four lines). The
  second copies were dropped, so all 800 object IDs are unique.
  `xcodegen generate` was tried and rejected: it drops entries that main
  added by hand (for example `ChatGPTTrainingUITests` and
  `PhoneModelPickerSettledReadsUITests`), and it renames the LICENSE group
  after the worktree folder.

Checks: `swiftc -parse` on each conflicted or edited Swift file,
`plutil -lint`, `scripts/design_lint.py`,
`tests.test_copy_keys_in_pin`, `tests.test_design_lint`,
`tests.test_ios_project_sources` (23 tests) and
`swift build --package-path ios -j 2` all exited 0, and so did
`scripts/public_guard.py --base origin/main --head HEAD`. The app target
was not compiled locally; the hosted lane is the gate.

Lane-check inputs after the merge:

```sh
-f app_tests="ChatLookStateTests AppSidePanelStateTests S6PresentationTests GroupTranscriptSDKTests"
-f swift_filter="LookPresentationTests|LookPackTests|LookAssetTests|RoomLookTests|ChatPanelPolicyTests|ChatCopyContractTests|BubbleGroupingTests|GroupTranscriptTests|WorkPlanReadinessTests"
```

- Lane check 46274812061 (merge head `7f21653f`): `ChatScreen.swift:128` could not find `LookAppearance`; the file now imports `AtumNativeAPI` (coordinator, 29 Nov).
