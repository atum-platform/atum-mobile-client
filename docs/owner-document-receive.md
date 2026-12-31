# Encrypted owner document receive path

An assistant room receives encrypted owner documents as standard Matrix `m.file`
events (`file` encrypted attachment v2, `body` carrying the filename, and
`info.mimetype` / `info.size`) alongside standard `m.text` owner replies.

## Native receive and open invariants

- `ItemMapper` maps `MessageType.file` into `.file(name:)` and `ChatMedia`
  carrying the exact opaque encrypted `MediaSource` JSON handle, filename,
  MIME type, and declared byte size. Plaintext events injected into an encrypted
  or unknown-encryption room stay suppressed by `MobilePlaintextEventPolicy`.
- `MediaKind` falls back from `application/octet-stream` to the filename
  extension (`.txt` -> `.document`), and `SharedCollectionsPolicy` admits
  encrypted `m.file` events only when `file.url` is a valid `mxc://` URI.
- `ConversationLocalMediaDraft` matches only local echoes (`isLocalEcho`), so a
  pending outgoing upload never replaces a remote assistant `m.file` row even
  when filenames and sizes collide.
- `LiveMatrixSession.mediaFile` decrypts the exact `MediaSource` through the
  pinned Matrix Rust SDK (`Client.getMediaFile`) and retains `MediaFileHandle`
  inside `LiveMediaFile` for the lifetime of Quick Look presentation.
- `MediaFileOpenGate` and `ChatMediaPresenter` fence asynchronous Quick Look
  opens to the single latest request so a slower earlier download cannot replace
  a newer file, a local preview, a photo viewer, or a dismissed cover.
  Chat sheets can leave file rows mounted. When a sheet covers the chat or
  the chat disappears, the screen cancels the pending open without releasing
  an already presented document. A fresh tap gets a new request.

## Verification boundaries

- Pure Swift core rules (`AtumChatTests/OwnerDocumentReceiveTests.swift`) run
  with preinstalled Swift tooling without Xcode or simulator builds.
- `AppTests` (`S4S5StateTests`, `ChatActionsSDKTests`) exercise the app
  presenter, local-draft isolation, and pinned Matrix Rust SDK v2 encrypted
  attachment decryption against a loopback homeserver in macOS Xcode test lanes.
  The SDK fixture initially withholds one file while its sibling is available,
  then serves the requested ciphertext on retry and checks the exact plaintext.
- Live Megolm room decryption, end-to-end homeserver sync, and `QLPreviewController`
  rendering on iOS require real Apple-device (or simulator) runtime validation.
