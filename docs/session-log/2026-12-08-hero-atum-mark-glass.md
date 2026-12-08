# Bottom-bar hero: Atum Eclipse mark in a Liquid Glass medallion

`REQ-HERO-ATUM-MARK-GLASS-01`. Branch `feat/hero-atum-mark-glass`, base `origin/main` `286e36f5`
(v1.0.8).

Owner feedback on the live v1.0.8 build: "the hero button - kind of ugly? Shouldn't we design
like a real Atum-mark-based, liquid glass friendly button?" v1.0.8 drew a 16 pt Phosphor
microphone on a flat, opaque 32 pt ink disc (black in Light, white in Dark). The disc was generic,
heavy, and looked like a sticker on the translucent iOS 26 tab bar.

## What changed

- `ios/App/DesignSystem/ProviderMark.swift`: new `AtumBrandTile` extension.
  - `heroMedallion(side:dark:solid:)` draws the image (a `UIGraphicsImageRenderer` at screen
    scale, `.alwaysOriginal`).
  - `drawHeroMedallion(in:…)` is the plain Core Graphics drawing.
  - `heroBodyRadius`, `heroMarkScale` (0.86) and `markIvory` (`#EFEEEA`, the mark's own ivory)
    support it.
  - The mark is the real `AtumEclipseMark` asset, drawn unchanged (not redrawn, per the owner's
    2026-10-31 note: "a redrawn crescent read as a moon").
- `ios/App/Shell/RootTabs.swift`: `voiceHeroIcon()` now returns the medallion at
  `icon.xl` × 1.5 = 36 pt and reads `accessibilityReduceTransparency` and `colorSchemeContrast`.
  The microphone disc is gone. Nothing else in the hero changed: tab slot, ordering, UIKit
  refusal, `VoiceHeroTap`, accessibility label (`CaptureCopy.title`) and id
  (`phone.tab.voiceCapture`).
- `ios/AppTests/AccountSettingsStateTests.swift`: new test
  `testVoiceHeroMedallionIsTheOriginalRenderedEclipseInEveryCut`. It covers size, original
  rendering, and the mark staying inside the body in all four cuts.

## Design

| Cut | Look |
| --- | --- |
| Light | Obsidian brand tile (`#141311`) with radial depth lit from the top left, the ivory eclipse, a faint specular dome over the upper half, a lit top hairline rim, and a soft contact shadow. A dark jewel on the bright glass. |
| Dark | The same core, slightly smaller, inside a soft ivory corona (the mark's own halo motif) with a brighter rim, so it glows on dark glass instead of sinking into it. |
| Reduce Transparency / Increased Contrast | Flat opaque tile with the mark; no glow, sheen or shadow. Dark adds a solid 1 pt ivory ring so the edge holds on the opaque dark bar. |

There is no microphone glyph. The mark is the hero, and VoiceOver still announces "Voice capture"
/ "Ghi âm nhanh".

## Decision: native tab slot (Option 1), not a floating glass orb (Option 2)

A `.glassEffect(.regular.interactive())` orb overlaid on the bar would have to be pixel-locked to
the slot across devices and Dynamic Type. It would also need its own hide/show synced with the
push and the interactive swipe-back on iOS 26.2 (`TabBarVisibilityFallback`) and on 27.0. That
duplicates what UIKit already does for the native slot, and
`testVoiceHeroCentresFourTabsAndCapturesWithoutSelecting` depends on that behaviour
(`!hero.exists || !hero.isHittable` on push). The native slot keeps the system's Liquid Glass
capsule, press lens, Large Content Viewer, hiding and the selection refusal at no cost. The
medallion supplies the glass feel inside the slot.

## Verification

- `swiftc -parse -swift-version 6` on the three changed Swift files.
- Standalone `xcrun --sdk iphonesimulator swiftc -typecheck` of the medallion extension (iOS 26
  simulator target).
- The Core Graphics drawing was rendered on macOS with the real `eclipse.svg` in all four cuts on
  Light and Dark backgrounds for visual review. The preview script is outside the repo.
- `python3 scripts/design_lint.py`, the scroll-edge / copy-pin / project-source unittests,
  `scripts/tests`, and `bash scripts/pre-push-public main HEAD`.
  `xcodebuild` and the UI tests were not run on the MacBook Air (policy).

## Open device checks

- V-4 (revised): the 36 pt medallion on a physical iPhone in Light and Dark, with Reduce
  Transparency and Increased Contrast. Check that it isn't clipped by the glass item pill and that
  the press lens looks right. If it clips, set `side` to `icon.xl + icon.sm / 2` (32 pt) in
  `voiceHeroIcon()`.
- CI UI tests: `HomeShellUITests` hero tests (no behaviour change expected).
