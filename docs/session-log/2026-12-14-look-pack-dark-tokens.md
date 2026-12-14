# 2026-12-14 — Look pack `chat.tokens_dark` (iOS)

Branch `feat/look-pack-dark-tokens-ios` off `origin/main` `cbd26b97`.

## What changed

Platform is adding an optional, backwards-compatible sibling
`chat.tokens_dark?: LookPackChatTokens | null` to `atum.look-pack/1`
(same `colors` / `radii` / `fonts` / `composer` shape as `chat.tokens`).
The phone now honours it:

- `LookPack.Chat.tokensDark` decodes `tokens_dark` with the existing
  `lossyNullable` degradation: absent, `null` or malformed yields `nil`
  without dropping `background` or `tokens`.
- `LookPack.Chat.tokens(for:)` returns `tokensDark ?? tokens` in `.dark`
  and always `tokens` in `.light`.
- `LookResolver.conversation(...)` resolves its tokens through
  `identity?.chat?.tokens(for: appearance)`, so bubbles (owner and app),
  `interfaceFont`, `bodyFont`, `composer` and `composerRadius` switch to
  `tokens_dark` in dark mode and fall back to `tokens` when it is absent.
  This was the only production `chat.tokens` consumer
  (`rg "chat\??\.tokens" ios/`); chips, rich text and the composer read the
  resolved look, so they follow automatically.
- `LookPack.Chat`'s `Encodable` (the cached Look projection in
  `LookAssets.swift`) now writes `tokens_dark`, so a cached pack restores with
  its dark tokens instead of silently losing them.

## Verification

- `swift test --filter 'LookPackTests|LookPresentationTests|LookPanelAppearanceTests|LookAssetTests|RoomLookTests' -Xswiftc -gnone -Xcc -g0`
  — 54 tests, 0 failures (13 `LookPackTests`, 5 new: decode + round-trip,
  legacy/null, malformed degradation, light vs dark resolution, dark fallback).
- `swift build --target AtumNativeAPI -Xswiftc -strict-concurrency=complete`
  — clean; no diagnostics in the changed files. (`-swift-version 6` stops on
  the pre-existing `MASHTTP.swift:79` sending diagnostic, untouched here.)
- No file overlap with open PRs #198, #203, #205.
