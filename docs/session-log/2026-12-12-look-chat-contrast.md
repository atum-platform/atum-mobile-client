# Look-pack chat: title, controls and links read on the ground

- **Branch:** `fix/ios-app-chat-contrast`, from `main` `e76b9c7a`.
- **Built by:** Claude Opus 5.5 (implementation sub-agent). Local commit only:
  no push, no PR, no CI.
- **Scope:** contrast only. App-agnostic: no app ID, slug or name. Panel
  launches and panel page eligibility are not touched.

## Report

Owner, iPhone in Dark Mode, an app chat on its app's light look ground: the
chat title in the navigation bar and a link in the app's white bubble were
near-white on light. The bar's trailing "…" glyph was invisible too.

## Root cause

The app root (`AppRoot.withRootEnvironment`) sets `.foregroundStyle` and
`.tint` to concrete colours of the window's appearance (`design.color("ink",
scheme:)`), near-white in Dark Mode. On a ground:

1. `ChatLookScope` re-scoped the column's `colorScheme` to the ground's tone
   but not those concrete values, so anything that inherited them kept the
   window's ink.
2. SwiftUI draws `Text` links in the tint, not the foreground style. The
   bubble text set its own foreground (`messageText`) but no tint, so links
   kept the window's ink. In an unthemed chat the same gap left a link in my
   own rich message (sent from desktop) in `ink` on the `bubble-own` fill,
   which is `ink`.
3. The navigation bar is outside the column, and its items (title capsule,
   search, "…", menus) inherited the window's ink. Decision 4 of
   `docs/ports/w4-ah2-look-packs-ui.md` kept them on "Atum's scheme on their
   own glass", but Liquid Glass over a light ground renders light, so a
   near-white title and glyphs vanished.
4. The v1.1 Bot API keyboard in a pack bubble tinted itself with the row's
   appearance, not the bubble fill's (the rich keyboard already read the
   bubble's own).

## Change

- `LookGroundInk` (`ios/Sources/AtumNativeAPI/LookPresentation.swift`): the
  ink for words and controls straight on a look ground. It is the app's
  declared `chat.tokens.colors.foreground` when that reads at 4.5:1 on both
  the shown ground's base and its ramp's `worst` region. Otherwise it is the
  ground's derived `ink` (STYLE §3a), measured the same way, else the plain
  ink for the ground's tone. So an alternate chosen background is measured,
  not assumed. `ResolvedConversationLook.foreground` carries the declared
  value.
- `ChatLookScope` also sets the column's foreground and tint to that ink.
- `ChatLookBar` (new, applied just outside `.toolbar` in `ChatScreen`) sets the
  bar's `toolbarColorScheme`, `colorScheme`, foreground and tint from the
  ground. It is applied before the chat's panel and sheets are attached, so
  those keep the window's appearance.
- Both modifiers are unbranched. Off a look they re-apply the root's own ink,
  so choosing or clearing a background never rebuilds the transcript, and
  unthemed chats draw as before.
- `MessageBubbleRow`: the message text tints its links with its own ink (a
  pack's declared bubble text, else the Kit's), and links stay underlined
  (`NativeRichText.linked`). The incoming media caption draws its text and
  links in the row's ink. The v1.1 keyboard uses the bubble's own appearance.

## Verification

- `swift test --filter "LookPresentationTests|LookChipColorsTests|LookPackTests"`:
  33 tests, 0 failures. There are 4 new `LookChipColorsTests` cases:
  - a declared light foreground is kept on the dark ground it reads on;
  - the same foreground is refused on a light ground for the ramp's ink;
  - a chosen gallery ground with a mismatched ramp falls back to the tone's
    ink at 4.5:1 or better;
  - a chat with no ground keeps Atum's ink (nil).
- `python3 scripts/design_lint.py`: OK.
- App target: **not compiled locally.** A cold simulator build was started
  and stopped during package checkout, when free disk dropped from 8 GB to
  4.5 GB. Its scratch data was deleted. The new modifier shapes
  (`toolbarColorScheme` with an optional scheme, the unbranched
  foreground/tint, the keyboard's optional scheme parameter) were typechecked
  against the iOS 26 simulator SDK in a stubbed snippet. The real App target
  compile is left to hosted CI or the coordinator's build.

## Gaps / follow-up

- Not checked on a device or in screenshots. Liquid Glass's own adaptation
  over busy art is the system's job. The ink is measured against the ground,
  not the glass.
- Room notices keep the Kit's quiet ink in the ground's tone. Only their links
  changed (they inherit the column's tint). Moving notice text to the ramp's
  muted ink is a separate design call.
- Selected bubble or panel states beyond the chat (the side panel's own pages)
  are unchanged. The panel already follows its ground (`AppPanelLookScope`).
