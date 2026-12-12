# Account avatar: Change photo works with an existing photo, and crop before upload

- **Request (relayed by the coordinator, 2026-12-12):** on the Account
  profile header, "Change photo" did nothing once a photo was set. Fix it, and
  let people frame the photo (pan and zoom, circular preview, explicit
  Cancel / Use photo) before anything is uploaded.
- **Branch:** `t3/account-avatar-crop-fix`, from `main` `e76b9c7a`.
- **Built by:** Claude Opus 5.5 (implementation sub-agent). Local commit only:
  no push, no PR, no CI, no `xcodebuild`, no simulator, no real account.
- **Out of scope:** the public handle (Platform is investigating), the
  assistant card and new-assistant photo pickers, #185 and the redesign.

## Root cause

With a photo set, the avatar is a `Menu` whose "Change photo" item was a
`PhotosPicker` view. The picker's presentation belonged to the menu content,
which SwiftUI tears down as the menu closes, so the item did nothing. With no
photo, the avatar itself was a `PhotosPicker`, which is why only the first
photo could be set.

## Change

- `AccountProfileHeader` presents the library once, from the header itself,
  with `.photosPicker(isPresented:selection:matching:)`. The menu's Change
  photo and the bare avatar are plain buttons that call
  `AccountProfileEditor.choosePhoto()`. Remove photo is unchanged. New
  identifiers: `account.profile.photo.change`, `account.profile.photo.remove`.
- A picked photo is read off the main actor by `AccountPhotoCrop.open`:
  ImageIO decodes it straight to at most 2,048 px on its long side (twice the
  1,024 px upload, so zoom stays sharp) with EXIF orientation baked in, the
  same options `DecodedAvatar.decode` uses. A 48 MP photo never sits in
  memory at full size. While it opens, the header says "Opening photo…"
  (new `PhotoStatus.opening`) and the photo control is disabled.
- `AccountPhotoCropScreen` (full-screen cover through `atumFullScreenCover`)
  shows the photo on black under a clear circle with the outside dimmed:
  drag to move, pinch to zoom about the fingers, double tap to toggle 1x/2x,
  and a native `Slider` for zoom (hidden when the photo is too small to zoom).
  Zoom stops when the circle would span fewer than 128 photo pixels (at most
  4x). The circle never leaves the photo. The framing is kept in photo pixels
  (`AvatarCropGeometry`), so rotating the phone does not move it. VoiceOver:
  the area is "Photo position" with a three-finger scroll to move it, the
  slider is "Zoom", and the escape gesture cancels. A full-screen cover has
  no swipe-to-dismiss, so the only ways out are Cancel and Use photo.
- Cancel drops the photo and writes nothing. Use photo calls
  `AccountProfileEditor.confirmCrop(_:)`, which encodes exactly the framed
  square through `AssistantAvatarPhoto.prepare(_:crop:)` (same JPEG, 2 MiB
  bound and metadata stripping as before) and then the existing
  `savePhoto` → `AccountActions.saveProfilePhoto` → SDK `setOwnAvatar`, with
  the account fences in `LiveAppModel.saveProfilePhoto` untouched.
- `AssistantAvatarPhoto.prepare(Data)` now delegates to the new
  `prepare(UIImage, crop: nil)`; with no crop the output is identical to
  before (centred square, same sizes), so the assistant pickers are unchanged.
- Same-photo reselection still works: the picker selection is cleared after
  every pick.
- Words: all existing localized strings (`src.matrix.assistant-card.photo-crop-copy.*`
  `title`, `cancel`, `use`, `zoom`, `position`, `loading`, the desktop's own crop
  dialog copy; en/vi/ja/zh/zh-Hant). No new copy.
- No new files in `ios/App` or `ios/AppTests`, so `project.pbxproj` is untouched.

## Reuse check

There is no public system crop UI for a photo-library pick
(`UIImagePickerController.allowsEditing` is square, low resolution and tied
to the legacy picker). The decode reuses `DecodedAvatar`'s ImageIO options;
encoding reuses `AssistantAvatarPhoto.prepare`; presentation reuses
`atumFullScreenCover`, `withMotion` and kit spacing tokens. The only new code
is the crop geometry (pure, tested) and the screen that draws it.

## Tests

`ios/AppTests/AccountProfileEditorTests.swift` (target `AtumMobileTests`):

- `testChangePhotoWithAnExistingAvatarOpensTheLibraryFromTheHeader` (the
  regression: state plus a source guard that no `PhotosPicker(` view is in
  the header and both entries go through `editor.choosePhoto()`)
- `testNothingOpensWhileAPhotoIsReadFramedOrWritten`
- `testCancellingTheCropWritesNothingAndTheSamePhotoCanBeChosenAgain`
- `testUsePhotoWritesExactlyTheFramedSquare` (pixel check of the uploaded JPEG)
- `testAFramingThatCannotBeEncodedSaysSoAndWritesNothing`
- `testAPickedPhotoIsReadUprightBoundedAndUnreadableIsNil` (EXIF orientation 6)
- `testTheCropCircleNeverLeavesThePhoto`
- `testAPinchKeepsThePhotoUnderTheFingers`
- updated `testAPhotoThatCannotBeReadIsNotCalledTheWrongFormat` (a pick now
  starts in `.opening`)

Existing `S2StateTests.testAssistantAvatarPhotoIsSquareMetadataFreeAndProviderBounded`
covers the unchanged no-crop path.

## Verification (local, no build)

- `swiftc -parse` on the four changed Swift files: OK.
- Swift 6 typecheck against the iOS 26 simulator SDK of the editor, crop
  screen, `AssistantAvatarPhoto` and the full test file, in a scratch harness
  with small stubs for app types: no errors or warnings.
- The geometry and ImageIO decode assertions above run as a macOS script: all
  pass (centred start, pan clamp, zoom cap/floor, pinch anchor, EXIF upright,
  2,048/512 bound, no upscale, unreadable → nil, async open).
- `python3 scripts/design_lint.py`: OK. `python3 -m unittest`
  `tests.test_scroll_edge_seam`, `test_copy_keys_in_pin`, `test_design_lint`,
  `test_ios_project_sources`, `test_app_review_hygiene`, `test_phosphor_symbols`: OK.
- Not run here: the `AtumMobileTests` target itself and on-device checks
  (coordinator's build host). Device check to do: Account → photo with an
  existing avatar → Change photo opens the library → crop → Use photo uploads;
  Cancel leaves the old photo; pick the same photo twice.
