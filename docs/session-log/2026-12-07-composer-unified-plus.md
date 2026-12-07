# Unified `+` "more functions" button in every chat composer

`REQ-COMPOSER-UNIFIED-PLUS-01`. The owner noticed that Skinexa's composer had no `+`. They want a "more functions" button as standard in every chat composer (people, groups, agents and apps), at least for attachments, even when each chat type or app puts different functions in the menu.

## Audit (base `d418ce2c`)

- **`ComposerRules.showsAddButton`.** It hid the `+` in an `.appBot` room unless the app placed composer routes or had provider direct intake. Its only caller is `ChatComposer.showsAddButton` (`ios/App/Chat/Views/Composer.swift`).
- **`ComposerRules.addMenuOffersFiles`.** It returned `kind != .appBot`. It had two consumers:
  - **The menu.** `AttachMenuContent`'s `offersFiles` decided whether Photos and Files were drawn.
  - **Drop and paste.** `MediaAttachmentIntakePolicy.attachmentsClosed` (`MediaPolicy.swift`) gates drop and paste intake. Both `ChatComposer` and `ChatScreen.acceptsDroppedMedia` read it.
- **Send path.** `ConversationStore.send()` → `mediaComposer.takeReadyAttachments()` has no room-kind guard, and neither does `ChatMediaComposerState`. Staged media in an app chat sends like any other chat's.
- **Not changed, on purpose.** These `.appBot` rules are separate policies and are not part of the attach path:
  - **Voice notes.** `ConversationStore.allowsVoiceNoteComposer` excludes app chats. The mic is still offered for dictation.
  - **Other rules.** Forwarding targets (`RoomForwarding`), AI provider consent, report rules and the message menu all stay as they are.

## What changed

- **`showsAddButton(isEditing:)`.** It now returns `!isEditing` for every chat kind. The `kind` and `hasAppComposerActions` parameters are gone because nothing reads them.
- **`addMenuOffersFiles(kind:)`.** It now returns `true` for every kind. App chats get Photos and Files in the `+` menu, plus drop and paste intake. Closed-files reasons, read-only rooms and the search-bar composer still close attachments.
- **The `+` menu (`AttachMenuContent`, no structural change).**
  - **App with actions (Moon).** The app's actions section comes first, then the native `Section` divider, then Photos and Files.
  - **App without actions (Skinexa).** Photos and Files only. No empty section and no divider.
- **VoiceOver name of the `+`.** It is "App actions" when the app placed actions. Otherwise it is "Add photos or files" (`uiAddFiles`). Both strings are already exported in en, vi, ja, zh and zh-Hant, so no new copy was added. The identifiers `media.add`, `chat.attach.photos`, `chat.attach.files` and `chat.attach.app.<id>` are unchanged.
- **Docs.** `docs/implementation/2026-12-01-app-chat-plus-menu.md` gains a "Uniform `+` in every chat" section.

## Tests

- **`ComposerRulesTests`.**
  - `testEveryChatKindHasAPlusUnlessEditing` replaces the old app-bot negative.
  - `testEveryChatKindsPlusMenuOffersPhotosAndFiles` covers all kinds.
  - `testAnAppChatWithoutComposerActionsKeepsThePlusAndTakesMedia` covers the Skinexa case: the `+` shows, files are offered, and drop and paste are accepted.
- **`MediaPolicyTests.testDropAndPasteAttachmentsCloseByThePlusButtonsRoomRules`.** It now loops over `RoomKind.allCases`, so app chats are open unless a room rule closes them.
- **`ComposerAndMenuUITests`.**
  - **Moon case, existing test.** `testAppChatPlusMenuListsTheManifestActionsInOrder` now expects Photos and Files below the app's actions.
  - **Skinexa case, new test.** `testAppChatWithoutActionsStillHasAPlusWithPhotosAndFiles` uses `.botMoonNotice` without `-AtumScriptedAppPanel`, which gives an app with no composer actions. It expects the `+`, Photos above Files, and no `chat.attach.app.*` items.

## Follow-ups

- **Desktop.** The owner also wants desktop's paperclip replaced with the same "more functions" `+`. That needs a separate change in the desktop repo.
- **No app build here.** `xcodebuild` and the UITests bundle were not run locally (MacBook Air policy). The UI test changes were checked only with `swiftc -parse`.

## Verification

- **Swift tests:** `swift test --package-path ios` ran 2,763 tests with 0 failures: AtumDesign 1,519, AtumChat 1,164, Drive 51, Telemetry 16 and VoiceNote 13.
- **Syntax:** `xcrun swiftc -parse` and `xcrun swiftc -swift-version 6 -parse` passed for all 7 changed Swift files.
- **Lint:** `python3 scripts/design_lint.py` was OK against its baseline, with no new findings. `git diff --check` was clean.
- **Other:** `bash scripts/pre-push-public d418ce2c HEAD` passed. `project.pbxproj` is untouched.
