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
  This is the only production chat token lookup. A borrowed pack supplies
  the ground while the identity continues to supply its own tokens.
  Text bubbles and rich text use the resolved bubble styling. Composer
  chips use the resolved composer colours and corner. The send button
  still uses the separate accent and typing dots keep Kit colours. Phone
  fonts remain resolved only, as documented in W4-AH2.
- `LookPack.Chat`'s `Encodable` (the cached Look projection in
  `LookAssets.swift`) preserves valid `tokens_dark` on restore. It uses
  `encodeIfPresent` so missing, null and malformed inputs leave the key
  out of cached JSON. Equality after decoding alone cannot distinguish
  an omitted key from an explicit null.

## Review verification

- With the original encoder, `testCachedChatOmitsUnavailableDarkTokens`
  failed three assertions on an explicit JSON null. After the fix,
  `cd ios && swift test --filter Look -Xswiftc -gnone -Xcc -g0` passed
  77 tests (71 Design, 4 Chat, 2 Drive), including all 14 LookPackTests.

## Initial verification before review

- `swift test --filter 'LookPackTests|LookPresentationTests|LookPanelAppearanceTests|LookAssetTests|RoomLookTests' -Xswiftc -gnone -Xcc -g0`
  — 54 tests, 0 failures (13 `LookPackTests`, 5 new: decode + round-trip,
  legacy/null, malformed degradation, light vs dark resolution, dark fallback).
- `swift build --target AtumNativeAPI -Xswiftc -strict-concurrency=complete`
  — clean; no diagnostics in the changed files. (`-swift-version 6` stops on
  the pre-existing `MASHTTP.swift:79` sending diagnostic, untouched here.)
- No file overlap with open PRs #198, #203, #205.
