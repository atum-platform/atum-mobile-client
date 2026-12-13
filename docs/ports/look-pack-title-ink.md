# Look-pack panel: app name ink (fix/look-pack-title-ink)

Date: 2026-12-01. Base: `origin/main` `7fb0dab3` (r18).

## Report

Owner, TestFlight r17 (source `cf8f9489`), with the phone in
Dark Mode: in the Moon app's panel on the Moon look pack (cream ground), the
app name "Moon" next to its seal was near-white on cream. The subtitle, page
buttons, Pin/All tiles, Background and "Your assistant can read" were legible.

## Root cause

`ios/App/Chat/Views/ChatInfoSheet.swift` `ChatInfoHome.header`: the name
`Text(verbatim: info.title)` had no foreground style. `AppPanelLookScope`
(`ChatLookViews.swift`) sets the panel's SwiftUI `colorScheme` to the ground's
tone, so every row that draws `atum.color(.ink, scheme:)` turns dark on a light
ground. The uncoloured name lives in a `List` (UIKit-backed) cell and falls back
to the window's primary, which in Dark Mode is near-white.

Not a recent change: the name has been uncoloured since the first public
snapshot (`1761cc86`). It became visible when W4-AH2 (`192454e6`, merged into
r15 via `b44d8afd`) began painting the app panel on the app's declared ground.
It shows only in Dark Mode with a light-toned pack (or the reverse).

Desktop parity: `apps/desktop/src/matrix/app-bots/panel.tsx` puts the whole
panel in `ak-light`/`ak-dark` by ground tone, so the name takes the ground's ink.

## Fix

`ChatInfoHome.titleInk(_:scheme:)` (the scheme's `.ink`), applied to the
header name. Every other text on the app panel's root already draws an explicit
look-aware colour (seal, subtitle, page buttons, tiles, notices, Background,
assistant access, Delete).

## Test

`ios/AppTests/ChatLookStateTests.swift`
`testPanelHeaderNameDrawsTheGroundTonesInkInEitherWindowScheme`: for both
window schemes and both ground tones, the name resolves to the ground tone's
ink (dark on a light ground, light on a dark one), and the header source keeps
the explicit style. App-target test: runs in hosted CI (no local Xcode build).

## Follow-up (resolved)

`AppPanelPageView` and `AppPanelPageHost` were subsequently removed; integrated
app pages now open in `AppContentBrowser`
([SafariView.swift](../../ios/App/Chat/Views/SafariView.swift)), which applies
`toolbarColorScheme(page?.tone.colorScheme, for: .navigationBar)` and explicit
title ink resolved from `ResolvedAppPageSurfaces` (`spec/look-pack/v1.3`).
