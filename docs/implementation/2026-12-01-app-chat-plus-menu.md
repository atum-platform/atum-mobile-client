# App chat `+` menu (desktop parity)

Owner report, 1 Dec: an app chat on the iPhone (Moon) had no `+` in the
composer, while desktop and Moon's web show one with the app's actions.

## Cause

The phone showed at most one app action, and only when every one of these
held: setup complete, a current manifest, a launchable route with the
`composer` placement and a session, a hard-coded `moon`/`readings` allow-list
(`AppOnboardingPolicy.allowsComposerRoute`), and a local onboarding label.
Every other app never had a `+`; Moon lost it whenever one gate missed,
including after a single failed manifest read (nothing read it again until the
catalog was republished).

## What changed

- `AppComposerActionsPolicy` (`ios/Sources/AtumNativeAPI/AppComposerActions.swift`)
  is desktop's `useAppBotComposerActions` plus `app-workspace.ts` `menu().actions`:
  every manifest route placed in the composer, in manifest order, with the
  manifest's label and icon, any session. It drops the chat's own
  `open_route_id`, the purchase route, and everything
  `AppOnboardingPolicy.allowsLaunch` refuses (App Store 3.1.1; the commerce
  list itself is unchanged). Readiness is desktop's: app available, bot active
  with a device, account linked or a Bot API room. Consent is not a gate.
- The Moon-only `allowsComposerRoute` is gone.
- `AppBotPresentation.composerActions` (a list) replaces `composerAction`;
  labels follow the app language like the panel pages (`vi`, else `en`).
- `+` in an app chat: VoiceOver name is desktop's "App actions"
  (`shared.matrix-app-chat-copy.matrixAppChatCopy.actions`, already exported,
  so no copy export is needed); identifier unchanged (`media.add`).
  The attach sheet lists the actions four to a row with their manifest glyph
  (drawn through `AppPanelGlyph`, globe fallback); the group keeps
  `chat.attach.app` and each action is `chat.attach.app.<route id>`. App chats
  still get no Photos/Files. (Superseded 6 Dec: see "Unified native `+` menu"
  below.)
- A tap: setup still pending → the existing setup flow (`beginSetup`, else the
  continue sheet's setup body); otherwise the signed route launch
  (`openAppRoute`), else the continue sheet's route body. A route without a
  session (desktop opens it as a plain page of the app's site) takes that
  continue path: the phone does not decode the app's web origin or paths.
- While an app chat is open and the app is ready without a current manifest,
  `LiveAppModel.loadAppComposerActions` reads it and retries a failed read at
  3, 10 and 30 s (desktop `MENU_RETRY_MS`). A held manifest is not read again.
- Debug fixture: `-AtumScriptedAppPanel` now places Readings and Match (and a
  Top up the phone hides) in the composer, and the scripted Moon chat shows
  the `+` with those actions under that flag only.

## Unified native `+` menu (6 Dec 2026, REQ-2026-12-06-02)

The custom attach half sheet is gone. `+` is now one native SwiftUI `Menu`
for every chat kind (`ChatComposer.addButton`, content in
`AttachMenuContent`, which keeps the file path `ios/App/Chat/Media/AttachSheet.swift`
so `project.pbxproj` is untouched):

- Section A, when the app has composer actions: the provider direct-intake
  row first (`chat.attach.app.native.setup`, `ph.list-checks`), then every
  manifest composer route in manifest order, labelled in the app language
  (`AppBotComposerAction.localizedLabel(locale: design.locale)`) with its
  manifest glyph (`AppPanelGlyph`, all 288 curated Phosphor names plus the
  legacy aliases). Identifiers stay `chat.attach.app.<route id>`; the old
  group element `chat.attach.app` no longer exists (a menu has no group).
- Section B, when the chat takes files: Photos (`chat.attach.photos`) and
  Files (`chat.attach.files`), disabled when the tray is full or attachments
  are closed; a closed chat's reason heads the section. Tapping one sets the
  composer's `photoPickerPresented` / `fileImporterPresented` directly: the
  menu dismisses before the action runs, so the old 350 ms delay is gone.
- Removed: the compact inline `PhotosPicker` strip (`chat.attach.recent`),
  the sheet's custom detents, `attachSheetPresented`, and
  `chat.attachments.closed` (the reason is now the section header).
- `.menuOrder(.fixed)` keeps the declared order; the label keeps the `+`
  glyph, circle frame and 44 pt target, so the controls row is unchanged.
- No app is special-cased: every row comes from the manifest.

UI tests: `KitBoardCaptureUITests.testAttachMenu` (Photos above Files, no
app rows, screenshot `kit-attach-menu`) and
`ComposerUITests.testAppChatPlusMenuListsTheManifestActionsInOrder`
(`-AtumScriptedAppPanel pages`: Readings before Match, Vietnamese label, no
Top up, no Photos/Files; superseded 7 Dec, see below).

## Uniform `+` in every chat (7 Dec 2026, REQ-COMPOSER-UNIFIED-PLUS-01)

The `+` is the standard "more functions" button in every composer. People,
groups, assistants and app bots all have it, whether or not the app places
any composer routes. Only editing a message hides it. App chats now take
files too:

- `ComposerRules.showsAddButton(isEditing:)` drops the `kind` and
  `hasAppComposerActions` parameters. Its only caller was `ChatComposer`.
- `ComposerRules.addMenuOffersFiles(kind:)` is `true` for every kind, so
  Section B (Photos, Files) is drawn in app chats below the app's actions.
  Drop and paste intake (`MediaAttachmentIntakePolicy.attachmentsClosed`)
  opens in app chats by the same rule. Closed-files reasons (company DMs),
  read-only rooms and the search-bar composer still close attachments.
- An app chat without composer actions (e.g. Skinexa) shows Section B only:
  no empty section and no divider. An app chat with actions (e.g. Moon)
  shows Section A, then a native divider, then Section B.
- VoiceOver name of the `+`: "App actions" when the app placed actions,
  otherwise "Add photos or files" (`uiAddFiles`). Both strings are already
  exported in all five locales. The identifiers are unchanged.
- Out of scope: voice notes in app chats
  (`ConversationStore.allowsVoiceNoteComposer`), forwarding targets and AI
  consent are separate policies and stay as they are.
- The owner also asked for the same `+` on desktop, where the composer
  still uses a paperclip. That needs a separate change in the desktop repo.

## Photos only in Bot API app chats (10 Dec, REQ-BOT-API-PHOTOS-ONLY-01)

Supersedes "App chats now take files too" above. The cloud Bot API host
forwards only `m.image` (as `kind: 'photo'`) and drops `m.file`, `m.video` and
`m.audio` without starting a turn, so an app chat must not offer what its app
cannot read. One pure capability decides it for the `+`, drop and paste:

- `ChatAttachmentCapability.resolve(kind:isConversation:appTransport:)`
  (`ios/Sources/AtumChat/MediaPolicy.swift`) from the room kind, the company
  conversation flag and `AppBotPresentation.transportMode`. No app slug is named.
  - Company DM / group DM: scope `.none`, reason `ConversationCopy.attachments` (unchanged).
  - Bot API app (`.botAPI`, e.g. Moon): scope `.photosOnly`. Photos stays enabled,
    Files is greyed out (still drawn) under "This app can only read text and photos."
  - Legacy-turn app, or an `.appBot` room whose app has not resolved yet (fail
    closed): scope `.none`. Photos and Files are greyed out under "This app can
    only read text messages."
  - People, groups, assistants: scope `.all`, as before.
- Drop: `hasAttachableItem(_:scope:)` lights the target in a photos-only chat for
  photos and bare file URLs only, never for a typed PDF, movie, audio, archive, SVG
  or generic data item.
- Paste: `pasteMediaTypeIdentifiers(for:)` advertises only `public.image` and
  `public.file-url` in a photos-only chat, and no media types in a closed one.
- Staging (`ChatMediaComposerState.importItemProviders(_:acceptsMedia:scope:)`):
  a typed non-photo is refused before any load. A bare file URL is resolved, and
  the loader throws `notAPhoto` before the size check or disk copy when the file is
  not a photo. Either way nothing is staged, and the refusal line shows the room's
  reason (`MediaAttachmentRefusal.photosOnly`).
- Words: `AppChatMediaPendingCopy` (`MediaDropPendingCopy.swift`), Neon-locked in
  en, vi, ja, zh and zh-Hant. The pinned export is asked first
  (`src.matrix.mobile-copy.mobileChatCopy.appMedia.*`); nothing is hand-edited
  into `ios/Vendor/AtumDesign`.
- Voice notes were already closed in every `.appBot` chat
  (`LiveAppModel.voiceNoteDestination` returns nil for `.appBot`), so `m.audio`
  never reaches a Bot API app from the composer.

## Live Moon behaviour expected

On a linked Moon chat the `+` appears once the manifest is held (prefetched
with the catalog, or read when the chat opens, retried on failure). It lists
Moon's composer routes except `chat` and `top-up`/commerce; Readings opens
its signed page in the in-app browser. Before consent, the same `+` leads into
Moon's setup.

## Known gaps

- Session-less composer routes hand off to "continue on computer" rather than
  opening the app's site page.
- `AppOnboardingCopy.readings` is no longer read by the composer; it is left
  in place because the onboarding copy check still pins it.

## Verification

- SwiftPM (`swift test -j 2`, scratch on the external build volume):
  `AppComposerActionsTests` (9 new), `AppPanelPagesTests`,
  `AppOnboardingTests`, `ChatCopyContractTests` — 31 tests, 0 failures;
  `ComposerRulesTests` — 13 tests, 0 failures.
- `scripts/design_lint.py`: OK (the sheet's new gaps use Kit space tokens).
- Not run here (swap above 6 GB, so no xcodebuild or simulator): the app
  target build, the two app-target tests added to
  `ios/AppTests/AppSidePanelStateTests.swift`, and any UI test or live device
  check. They need the hosted lane check and a device pass on a linked Moon
  chat.
