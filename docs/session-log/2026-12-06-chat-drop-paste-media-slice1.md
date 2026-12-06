# Chat drop and paste media for iOS · Slice 1

REQ-2026-12-06-04 (`CHAT-DROP-PASTE-MEDIA-IOS`) has a non-UI intake implementation. Slice 2 owns gesture, drop and paste wiring in the composer and chat screen.

## Slice 2 API

Compute eligibility at the point of each paste or drop, then pass the result to the main-actor composer state.

```swift
let acceptsMedia = MediaAttachmentIntakePolicy.canAcceptDroppedOrPastedMedia(
    attachmentsClosed: attachmentsClosed,
    isEditing: isEditing,
    aiConsentBlocked: aiConsentBlocked,
    isCovered: isCovered,
    isVoiceNoteLedgeShown: isVoiceNoteLedgeShown
)
let claimed = store.mediaComposer.importItemProviders(providers, acceptsMedia: acceptsMedia)
```

Include read-only rooms in `attachmentsClosed`. `importItemProviders` returns synchronously. When it returns `false`, forward the paste to the normal text input. It returns `false` when the gate is closed or the payload has no attachable items. It returns `true` for an attachable batch even if the tray is full. The state reserves available slots immediately in provider order, prepares those items sequentially, and reports overflow through the existing tray refusal.

The loader follows `ShareItemLoader` by decoding URL provider data as `NSURL` and retaining provider files inside the callback. An explicit file URL uses the actual regular file's type. Photos go through `finishPhoto` and the existing orientation, metadata stripping, scaling and thumbnail pipeline. Files go through `finishFile` and the common filename, MIME, size and staging path for either a URL or `Data`. The URL paths check byte counts before reading or copying. UIKit and Foundation materialize clipboard data or images in their fallback callbacks, where intake applies the byte limit as soon as it has encoded bytes.

## Verification

- SwiftPM tests and the complete strict-concurrency test build.
- Swift 6 simulator parsing at iOS 18, plus compilation of both app files against the real `AtumChat` module at the app's iOS 26 deployment target with strict concurrency and warnings treated as errors.
- A macOS probe exercised the file-preparation method bodies from this slice for empty and invalid URLs, directories, file and data size limits, bytes, MIME type and filename. This host has the simulator SDK and no installed simulator runtime for interactive paste or drop testing.
- Design lint, the iOS project source audit, project plist lint, public outbound preflight and protected-file diff.
