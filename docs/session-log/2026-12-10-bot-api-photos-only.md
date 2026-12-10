# Bot API app chats take photos only

`REQ-BOT-API-PHOTOS-ONLY-01`, approved by the owner via `[Moon Streamlining]`. Branch
`feat/bot-api-photos-only`, base `c7dc3eb6`. No `project.pbxproj` or `project.yml` change, and no
new Swift files.

## Problem

Since `REQ-COMPOSER-UNIFIED-PLUS-01`, every app chat's `+` offered Photos and Files, and drop and
paste staged any media. The cloud Bot API host (`bot-api-host.ts:219-227`) forwards only `m.image`,
as `kind: 'photo'`. It silently drops `m.file`, `m.video` and `m.audio` without starting a turn, so
a PDF sent to Moon got no reply. Legacy-turn apps read only text.

## Design

There is one pure source of truth in `AtumChat` (`ios/Sources/AtumChat/MediaPolicy.swift`):

- `MediaAttachmentIntakeScope`: `.all`, `.photosOnly` or `.none`, with `admitsPhotos`,
  `admitsFiles` and `admits(_ classification:)`. In `.photosOnly` a bare `public.file-url` is
  admitted only so it can be resolved; the loader refuses it unless the file on disk is a photo.
- `ChatAttachmentCapability.resolve(kind:isConversation:appTransport:)` returns a scope plus a
  `ChatAttachmentReason`:
  - company conversation: `.none` with `.conversation`;
  - `.botAPI` app: `.photosOnly` with `.appReadsTextAndPhotos`;
  - `.legacyTurn` app, or an `.appBot` room with no resolved app: `.none` with `.appReadsTextOnly`
    (fail closed);
  - every other chat: `.all`.
- `attachmentsClosed(kind:scope:isReadOnly:isComposerHidden:)` replaces the `hasClosedReason`
  flag. A photos-only room stays open, and the scope narrows what it stages.
- `hasAttachableItem(_:scope:)` and `pasteMediaTypeIdentifiers(for:)` follow the scope.
- `MediaAttachmentRefusal.photosOnly`, with `pendingCopyKey` set to `.readsTextAndPhotos`.
- `AppChatMediaPendingCopy` (in `MediaDropPendingCopy.swift`) holds the Neon-locked strings for
  all 5 locales, verbatim.

In the app layer:

- `ChatScreen.attachmentCapability` maps `appBot?.transportMode` to the capability and injects it
  as `\.chatAttachmentCapability`, replacing `\.chatAttachmentsClosedReason`. The drop target uses
  the same value. Only the environment line and the drop helpers changed; the app-page sheet area
  was not touched.
- `AttachMenuContent` takes the `scope` and the reason text. Photos is disabled when
  `!admitsPhotos`, Files when `!admitsFiles`, and both when the tray is full. The reason heads the
  section, and both rows are always drawn.
- The paste bridge and handler carry the scope. The media paste configuration is rebuilt when the
  scope changes, for example when an app resolves after the chat opened.
- `ChatMediaComposerState.importItemProviders(_:acceptsMedia:scope:)` refuses typed non-photos
  before any load, showing the `.photosOnly` refusal and still claiming the paste. It passes
  `admitsFiles` to the loader, where `copyContents` throws `AttachmentPreparationFailure.notAPhoto`
  before the size check or disk copy. After the load, a guard refuses any non-photo result, which
  covers the fallback data paths.
- The composer's refusal line draws `pendingCopyKey` text when it is set.

## Audits

- **Voice notes:** already closed in every `.appBot` chat, because
  `LiveAppModel.voiceNoteDestination` returns `nil` for `.appBot` (`LiveAppModel.swift:4443`). No
  `m.audio` reaches an app from the composer, and nothing changed here.
- **Photo picker:** `.photosPicker(matching: .images)` already admits only images. It stays enabled
  in photos-only rooms.
- **Send path:** staging is the only way into the tray. Scope is fixed per room, except that an
  unresolved app goes from `.none` to its resolved scope, which can only open it. A non-photo
  therefore cannot be staged in a photos-only room. A `botAPI → legacyTurn` catalog flip
  mid-session could leave photos already staged; this is deferred as P2.

## Deferred (P2)

- The drop overlay's hint line still reads "Photos and files are added to your message." in a
  photos-only chat. It needs a photos-only hint key from the copy owner.
- The Share sheet's target filter (`LiveAppModel.allowsShareTarget`) was not audited for app-bot
  rooms. `LiveAppModel` belongs to another branch in this window.
- On a transport flip mid-session, already-staged items are not re-checked.

## Verification

See the commit message and the implementation report. Results: `swift test --package-path ios`,
`design_lint`, `test_app_review_hygiene`, `public_guard`, `git diff --check`, and
`swiftc -parse -swift-version 6` on every modified Swift file. The app target, `AppTests` (2 new
`S4S5StateTests`) and `UITests` (2 updated `ComposerAndMenuUITests`) need `xcodebuild`. They were
not run on the MacBook Air because of the two-Mac policy and must run on the Mac mini or in CI.
