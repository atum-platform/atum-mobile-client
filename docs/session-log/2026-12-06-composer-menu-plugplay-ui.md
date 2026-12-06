# Composer `+` menu, panel close contrast, page capsule AX (Slice 2 UI)

December 6, 2026. `REQ-2026-12-06-02` and `REQ-2026-12-06-03`, Slice 2 (UI/UX)
on branch `feat/composer-menu-plugplay-ios`, one commit on top of Slice 1
`709560d2` (curated Phosphor bundle, `AppPanelGlyph` aliases, locale-reactive
`AppBotComposerAction`).

## What changed

- **Composer `+` is a native `Menu` for every chat kind.** `ChatComposer.addButton`
  wraps the existing `+` label (glyph, circle, 44 pt target) in a SwiftUI
  `Menu` with `.menuOrder(.fixed)` and `.menuIndicator(.hidden)`.
  `AttachMenuContent` (in `ios/App/Chat/Media/AttachSheet.swift`; file path
  kept so `project.pbxproj` is untouched) draws the app's manifest actions
  first (direct-intake row, then routes in manifest order with app-language
  labels and `AppPanelGlyph` glyphs) and, for chats that take files, Photos and
  Files, disabled when full or closed, with the closed reason as the section
  header. The custom half sheet, its inline compact `PhotosPicker`, custom
  detents, `attachSheetPresented` and the 350 ms present delay are gone; the
  items set the composer's existing `.photosPicker` / `.fileImporter` flags
  directly. No app is special-cased. Details:
  `docs/implementation/2026-12-01-app-chat-plus-menu.md`.
- **Panel close `×` and bar contrast on app grounds.** `ChatPanelCloseButton`
  draws the × and its tint in the Kit `ink` of the panel's scheme (the
  ground's tone under `AppPanelLookScope`). `AppPanelLookScope` also sets the
  bar's scheme and tint from the ground. New `AppPanelBarScope` sets
  `.toolbarColorScheme` and `.tint` per page (the toolbar scheme is a
  preference the stack reads from its pages): the panel home and native
  pushed pages take the ground's tone, an app page takes its declared page
  base's tone (`lookPanelPage`, falling back to the ground), and the look
  picker is left alone. `ChatLookPickerPage` restores the window's scheme and
  ink explicitly.
- **Page capsules at accessibility sizes.** `LookPanelButtonStyle` lets a page
  capsule wrap to two lines (the primary stays one). `AppPanelPagesSection`
  sizes the glyph column with `@ScaledMetric` (20 pt, capped at 32), caps the
  symbol's own type size at xxxLarge, and at accessibility sizes drops the
  trailing balance spacer and leads the name beside the glyph. The name's own
  `.lineLimit(2)` also applies under the Kit secondary style (no look).
- **Design lint baseline** updated with `--update`: the `AttachSheet.swift`
  entry is gone (0 raw values); `MediaViewer.swift` spacing 3→2 and
  `Composer.swift` padding 14→13 were already lower at `709560d2` and are
  locked in with it.

## Verification

- Default and `-swift-version 6` `xcrun swiftc -parse` on all eight modified
  Swift files: clean.
- `python3 scripts/design_lint.py`: OK, 0 new findings.
- `python3 tests/test_ios_project_sources.py` (8 tests) and
  `python3 scripts/generate-phosphor-symbols.py --check`: PASS.
- `bash scripts/pre-push-public 7f46cc7d HEAD` on the committed candidate:
  PASS.
- Not run (per the brief: no `xcodebuild`): the app-target type check, the
  two new or updated UI tests, and a device check of the menu, the × on light
  and dark app grounds, and the AX5 capsules. They need the hosted lane and a
  device pass.

## Known risks / follow-ups

- `.toolbarColorScheme` is set both on the stack (scope) and per page; the
  per-page value is what the stack reads. If a hosted capture shows the bar
  ignoring it on iOS 26 Liquid Glass, the `.tint` and the × ink still carry
  the contrast fix.
- Menu items are system-drawn: the manifest glyphs render as template
  symbols in the menu's own colour, not the app ground's.
