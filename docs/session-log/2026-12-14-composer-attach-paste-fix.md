# 2026-12-14 — Composer attach & paste fix (REQ-COMPOSER-ATTACH-PASTE-FIX-01)

Owner report on live `v1.0.20` (iOS 26): "mobile - can't paste photos/ files
into the composer? plus icon menu --> photos & files do nothing?" (P0).

Branch `feat/ios-composer-attach-paste-fix`, from `main@5222526a`. Committed
locally only.

## Root causes

### Bug 1: the `+` menu's Photos and Files did nothing

- `ChatComposer` lives inside `ChatScreen`'s `.safeAreaBar(edge: .bottom)`,
  inside a `GlassEffectContainer` (`ChatScreen.swift`, the `.safeAreaBar` block).
- `.photosPicker(isPresented:)` and `.fileImporter(isPresented:)` were attached
  one after the other on the composer's own `VStack` (`Composer.swift`, the
  former lines 156–171). They presented from a view hosted in the safe-area bar.
  The flag was raised synchronously from the `Menu` item's action, while the menu
  was still closing.
- On iOS 26 hardware that presentation was silently dropped. The flags flipped
  (the chat counted as covered), but no `PHPickerViewController` or
  `UIDocumentPickerViewController` appeared. The UI tests only assert the menu's
  rows and their enabled state, never the picker, so CI stayed green.

### Bug 2: photos and files could not be pasted into the composer

- `ComposerField` was SwiftUI's `TextField(axis: .vertical)`.
  `ComposerMediaPasteProbe` walked up to 8 superviews looking for an editable
  `UITextView` that overlapped it. It then set that view's `pasteDelegate` and
  `pasteConfiguration` (`ChatMediaPresentation.swift`, the former
  `ComposerMediaPasteBridge` / `ComposerMediaPasteProbe`).
- On iOS 26 the field reports itself as a text field. The UI tests query it as
  `app.textFields[...]`, so the walk is not guaranteed to find a `UITextView`.
  When the walk fails, the probe says "the field simply pastes text as before".
- Even when the walk succeeds, the probe cannot override
  `canPerformAction(paste:)` on a view it doesn't own. For a plain-text view,
  UIKit offers Paste only for text. A pasteboard holding only a screenshot, a
  photo copied in Photos, or an item copied in Files got no working Paste.
- The intake side was fine. `MediaAttachmentIntakePolicy.classify` and
  `ChatMediaComposerState.importItemProviders` already stage `public.png`,
  `public.jpeg` and `public.heic`, `public.file-url`, `com.adobe.pdf`, audio,
  archives and `public.data`. They use `loadFileRepresentation`, then a
  file-URL fallback, then data, then `UIImage`. The paste never reached them.

## Fix

- **Pickers move to the screen.** The new `ChatMediaPickers` modifier in
  `ChatMediaPresentation.swift` is applied once on `ChatScreen`, next to its other
  presentations. It hosts `.photosPicker` and `.fileImporter`, each on its own
  invisible `.background` anchor. They are kept apart from each other and from
  the screen's sheets and covers, and they are outside `.safeAreaBar`.
  `ChatMediaPresenter.openPicker(_:for:)` defers presentation to the main queue
  after the menu action returns. The composer drops the
  keyboard first, and gets it back through
  `ChatMediaPresenter.composerFocusRequest` once items are staged.
  `ChatComposer(` has a single caller, `ChatScreen`. That covers every composer
  host: people, assistant, group, company channel, app and Bot API chats, and
  threads. The `+` still greys out choices by `attachmentCapability.scope`.
- **The field owns its `UITextView`.** `ComposerField` now wraps
  `ComposerTextEditor`, a `UIViewRepresentable`, around `ComposerTextView`, a
  `UITextView` subclass. No views are walked.
  - `canPerformAction(paste:)` returns true when the pasteboard's type metadata
    carries a photo or a file. It reads only `types(forItemSet:)` and
    `hasImages`, never the contents, so opening the edit menu never raises the
    paste banner.
  - `paste(_:)` and Command-V, plus `paste(itemProviders:)` and `canPaste`, hand
    those items to `importItemProviders`. Text, links and web clips still go to
    `super`.
  - The existing `ComposerMediaPasteHandler` (`UITextPasteDelegate` and
    `pasteConfiguration`) still serves drops onto the field itself.
  - The decision is the pure function `MediaAttachmentIntakePolicy.pasteRoute`
    in AtumChat. It returns `.media` for any photo or file while the gate is
    open. A photos-only chat therefore shows its honest "photos only" refusal for
    a pasted document instead of doing nothing.
- **Behaviour the field keeps:**
  - It grows from 1 to `ComposerRules.maximumLines` (6) lines through
    `sizeThatFits`, then scrolls inside.
  - Return inserts a newline.
  - The prompt is drawn over an empty field.
  - It keeps the identifier `composer.field`, and its VoiceOver label is the
    prompt.
  - Its font follows the environment's Dynamic Type size, so the old
    `.id(dynamicTypeSize)` reset is gone.
  - `focused` syncs both ways with the first responder. Reply, Edit, a starter
    chip and the widget all still raise the keyboard.
  - The field preserves in-progress composition on redraw. Explicit draft
    changes such as Send and a mention pick supersede marked text.
  - `scrollsToTop` is off, so a status-bar tap still scrolls the transcript.
- Two UI tests queried the field as `app.textFields[composer.field]`. They now
  query `app.textViews[...]` (`TranscriptKeyboardAndFoldUITests`,
  `ComposerAndMenuUITests.ask`).

## Adopt-and-reuse inventory

| Need | Native / existing solution used | Custom code |
| --- | --- | --- |
| Photo picker | SwiftUI `.photosPicker(isPresented:)` (PhotosUI, `PHPickerViewController`) | Moved only |
| File picker | SwiftUI `.fileImporter` (`UIDocumentPickerViewController`) | Moved only |
| Paste availability | `UIResponder.canPerformAction(_:withSender:)` and `UIPasteboard.types(forItemSet:)` / `hasImages` (metadata only) | One override |
| Paste handling | `UIResponderStandardEditActions.paste(_:)`, `UIPasteConfigurationSupporting.paste(itemProviders:)` / `canPaste` | Overrides that call the existing `importItemProviders` |
| Drop onto the field | UIKit `UITextPasteDelegate` and `pasteConfiguration` (the existing `ComposerMediaPasteHandler`) | Reused |
| Classification and staging | Existing `MediaAttachmentIntakePolicy.classify`, `MediaAttachmentIntakeScope.admits`, `ChatMediaComposerState.importItemProviders` | `pasteRoute`, a 15-line pure function |
| Growing multi-line field | `UIViewRepresentable.sizeThatFits(_:uiView:context:)` (iOS 16+), `UITextView.sizeThatFits` | Height clamp |

Removed: `ComposerMediaPasteBridge` and `ComposerMediaPasteProbe`, the
superview walker.

## Verification (MacBook Air, no `xcodebuild`)

| Check | Result |
| --- | --- |
| `swift test --package-path ios --filter 'Media\|Composer\|S4S5\|Attachment'`, wrapped in a `trap` that deletes `ios/.build` | PASS. AtumChatTests ran 59 tests with 0 failures, including the 3 new `MediaPolicyTests.testPasteRoute*`. The AtumDesignTests selection also passed. `ios/.build` was removed afterwards |
| Swift 6 `-parse` of `Composer.swift`, `ChatScreen.swift`, `ChatMediaPresentation.swift` and `AttachSheet.swift` | PASS |
| `xcrun swiftc -typecheck -swift-version 6 -target arm64-apple-ios26.0-simulator`, against an emitted `AtumChat` module: the real `ChatMediaPresentation.swift` (`ChatMediaPickers`, `ComposerTextView`, handler), the real `ComposerField` / `ComposerTextEditor` lifted from `Composer.swift`, and call sites that mirror `ChatScreen` / `ChatComposer`, with app-only types stubbed | PASS, no warnings in the changed code |
| `python3 scripts/design_lint.py` | OK. No new raw values; `Composer.swift` padding stays at 12, under its baseline of 13 |
| `python3 -m unittest tests/test_ios_project_sources.py tests/test_info_plist_localization.py` | PASS (16 tests) |
| `python3 scripts/public_guard.py --base origin/main --head HEAD` | PASS (exit 0, no leaks) |
| `project.pbxproj` | Untouched. No new Swift files |
| Full app build, AppTests, UI tests | **Not run locally** (MacBook Air policy). The hosted app build and UI shards must cover `ComposerAndMenuUITests`, `TranscriptKeyboardAndFoldUITests`, `TeamSpaceDailyUITests` (`@` pick) and `VoiceNoteUITests` |

## Known gaps and follow-ups

- Acceptance needs a real iOS 26 phone. Check that Photos and Files each open
  their picker, both with the keyboard up and with it down. Check that pasting a
  screenshot, a photo copied in Photos, and a PDF copied in Files each stages it
  in the tray. Check that pasting text still inserts text.
- When a pasteboard mixes separate text items and media items, only the media
  is staged; the text items are not inserted. A single item that carries both
  text and an image counts as a photo, as it did before. This is a P2.
- No UI test yet drives a picker or a media paste end to end. The simulator
  cannot exercise the device-only presentation drop.

## Single-pass review and fix

- Two independent deferred flags allowed a queued open after dismissal, or
  both pickers to claim presentation. The menu now resigns the first responder
  synchronously. Both native anchors use one request scoped to the media draft.
  An old dismissal cannot cancel a new picker. Room, account and capability
  changes invalidate requests that no longer apply. SwiftUI can dismiss the
  picker before returning its result, so lowering the binding retains the
  request identity until replacement or teardown.
- A delayed photo load could clear the next selection, reclaim focus or add
  later photos after a discard. Clear selection and reserve the full ordered
  batch before loading, then resolve only those slots. The existing preparer
  and provider intake still own encoding, size limits and file restrictions.
- The field tracks the last draft shared with the store. A redraw during
  composition preserves marked text, while Send or a mention pick replaces it
  so the next key cannot restore the previous draft.
- The first local run passed 1,501 AtumChat tests, design lint, 16 Python
  checks and the public guard. Swift 6 parsed the changed files. A focused
  iOS 26.0 simulator typecheck used the installed 27.2 SDK, real AtumChat,
  AtumDesign, picker, editor, provider loader and preparer with app shell
  stand-ins. It included the new S4S5StateTests for cancellation, repeated
  picker opens, batch reservation, marked text and photos-only provider paste.
  Those UIKit tests still need execution on the app test host. Phone
  acceptance and release remain outstanding.
