# Drive in Google Drive's iPhone layout (iOS)

`REQ-MOBILE-DRIVE-GDRIVE-01` (`UI-DRIVE-GDRIVE`), branch `feat/v104-ui-drive-gdrive` from `2ec2e082`.

The owner's request, verbatim: "I don't like how Drive looks either - I think we should just do pretty much exactly like what Google Drive does in terms of layout, while staying consistent with our overall design language and theme". The reference was a Google Drive iPhone screenshot: the search pill, the "My Drive | Computers" underline tabs, the "Name ↑ … grid" bar, and borderless rows with an icon, the name, "Modified 25 Apr" and a "•••".

## Before and after

| Part of the screen | Before | After (Google Drive layout, Atum ink) |
| --- | --- | --- |
| Header | `PhoneRootHeader` search with a "…" that held View, Sort, Group By and Settings | The same full-width search pill (`PhoneRootHeader`, unchanged). The "…" now holds only Refresh (while connected) and Settings › Drive. |
| Places | Segmented control, Recents first and default | Underline tab strip: **Atum Drive** (All files) first and default, then **Recents**. The chosen tab is ink with a 3 pt ink capsule under it, the other is soft. One `line` hairline runs under the strip. |
| Arrangement | Inside the "…" menu | A sort bar over the files. The sort's name ("Name", "Modified", "Size") opens a menu with the three columns (checked) and Group By. A round arrow on `fill-selected` flips the order at once. The trailing grid or list glyph switches Icons and List in one tap. |
| Default view | Icons | **List** (`DriveLayout.fallback`). A stored choice still wins. |
| List rows | 44 pt rows. Folders had a disclosure chevron and no menu. Files had a size and date caption | Borderless 64 pt rows with no separators, on the ground. Each row has a kind glyph (filled folder; PDF, doc, sheet, slides, image, audio, film, zip and code glyphs, all in `soft`), the name on one line (middle-truncated), and one line "Modified 25 Apr · 2.4 MB" (folders: "Modified 25 Apr"). Every row ends in a 44 pt "•••". |
| Icons | Adaptive 88 × 76 plates | Two columns. Folders come first as quiet `cell` pills (glyph, name, "•••"). Files are cards: the glyph large on a `fill-quiet` plate, then a name row with a small glyph and "•••". There is a 0.5 pt `frame` hairline and the `sm` radius. |
| Folder | Breadcrumbs as small caption buttons | A path strip under the native bar: Drive › … › **this folder** in ink. Steps above it are soft taps back up. The sort bar sits under the strip. |

## Honest actions only

`DriveClient` and `DriveFeatureModel` only read the Drive (`personalDrive`, `rootPage`, `children`, `download`). The model's actions are open (Quick Look or the gallery), share or export, keep offline and refresh. So:

- **No "+" or scan button.** The screenshot's floating "+" and scan buttons are not drawn, because the reader cannot upload, create a folder or scan.
- **Files.** The "•••" and the long-press menu offer Open, Share and Keep offline / Remove offline.
- **Folders.** They offer Open only. The reader downloads files, never folders.
- **No thumbnails.** Grid cards show the kind glyph, not a faked thumbnail. The listing carries no thumbnails, and fetching each file to draw one would download whole files.
- **Recents** is the root listing sorted newest first, as before. It is not a cross-Drive recents feed. Search still says it covers only this folder (`searchFolderOnly`).

## Decisions

- **Tabs and the sort bar scroll with the content.** Only the search pill is pinned (`safeAreaBar`), so HDR2's soft top edge and its "no opaque band" rule are unchanged. A pinned strip would need a background, which is the ledge the owner reported.
- **Atum's ink, not Google blue.** The design language is monochrome ink. The active tab, its underline and the direction button use `ink` and `fill-selected`. There are no rainbow file colours.
- **Picking the current sort column keeps its order.** Only the round arrow flips it. A new column starts where Finder starts it (`DriveSort.next`).
- **Settings › Drive.** `AccountSettingsDetail` (not in this lane) still defaults its `@AppStorage` to Icons. So the first time Drive appears with no stored view, it stores the List fallback under the shared key, and both screens agree. Follow-up for the Account lane: default it to `DriveLayout.fallback.rawValue`.
- **Glyphs without an alias.** `ph.squares-four`, `ph.list`, `ph.file-doc` and `ph.file-code` are curated Phosphor assets on disk with no design-bundle alias yet. They are named once in `DriveAsset`. Follow-up for the DesignSystem lane: alias them in `PhosphorSymbols`.
- **Copy.** No new strings. "Open" reuses `desktop.atum.workspace.filesOpen`, which exists in all five locales. "Modified" is `matrixDriveCopy.modified`, joined to the date as a label and value by the pure `DriveRowDetail.line`.

## Files

- `ios/App/Drive/DriveScreen.swift`: the directory view, rows, folder pills, file cards, tabs, sort bar and header menu.
- `ios/App/Drive/DriveCopy.swift`: adds `open`.
- `ios/Sources/AtumDrive/DriveArrangement.swift`: adds `DriveLayout.fallback` (List) and `toggled`.
- `ios/Sources/AtumDrive/DriveBrowsing.swift`: adds `DriveRowDetail`; the `DriveDestination` doc now says All files is the default.
- `ios/Tests/AtumDrive/DriveArrangementTests.swift` and `DriveBrowsingTests.swift`: the List fallback, the toggle and the row line.
- `ios/UITests/DriveRevampUITests.swift`: the sort-bar helpers, List as default, the Icons switch remembered, the direction flip, and a new `testScopeTabsOpenOnAllFilesAndSwitchToRecents`. Captures are renamed (`-1-list-all-files`, `-2-sort-menu`).

## Follow-ups (outside this lane's ownership)

1. `docs/ports/drive-revamp.md` still says "Icons is the default" and "'…' › View". Update it to this layout.
2. `AccountSettingsDetail.swift:88`: default to `DriveLayout.fallback.rawValue`.
3. `PhosphorSymbols`: alias the four Drive glyphs above.

## Verification

- **Syntax:** `xcrun swiftc -parse` passed for every changed Swift file, in default and Swift 6 modes.
- **Type check (local, no xcodebuild):** `ios/App/Drive/*.swift` was type-checked against the iOS 26 simulator SDK, with SPM-built `AtumDrive`, `AtumNativeAPI`, `AtumChat` and `AtumDesign` and the real `ios/App/DesignSystem`. Small stubs stood in for `Router` and the `RootTabs` header types. It was clean in Swift 5 and Swift 6 modes. `DriveRevampUITests.swift` was type-checked against XCTest with a stub `AtumUITestCase`.
- **Unit tests:** `swift test --package-path ios --filter Drive` passed: AtumDriveTests ran 51 tests with 0 failures.
- **Lint and repo tests:** `design_lint.py`, `tests.test_scroll_edge_seam`, `tests.test_design_lint` and `tests.test_ios_project_sources` passed. There are no new files under `ios/App`, so `project.pbxproj` is unchanged.
- **Not run here:** `xcodebuild`, AppTests and the Simulator UI tests (including `testFolderAndGalleryKeepTheSoftTopEdge` and the new tab test) were not run locally. Hosted CI verifies them.
