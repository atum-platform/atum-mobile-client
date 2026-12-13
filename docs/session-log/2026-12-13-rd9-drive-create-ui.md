# 2026-12-13 · RD-9 Drive `+` creation, upload queue and document scanner UI

Branch `feat/ios-redesign-rd9-drive-ui`, stacked on `feat/ios-redesign-rd9-drive-core` at `0a0deb93`
(Sol R4 approved). Plan: `docs/plans/2026-12-12-ios-redesign-plan.md` (commit `73e5fa30`) §RD-9.
Copy: Neon lock `copy-ios-redesign-rd9-drive-20261213` (43 new keys, 14 reused pinned keys).
Builder: Claude Opus (UI/UX). State: **built, not live.** Needs a device or simulator build and Sol review.

## What was added

| File | What |
|---|---|
| `ios/App/Drive/DriveCreateSheet.swift` | `DriveCreateFlow` (the `+` flow's presentation state, owned once by `DriveScreen`); `DriveNewButton` (`drive.newButton`, label "New"); `DriveCreatePresentations` (New sheet, file importer, photo picker, scanner cover, camera-off alert, Uploads sheet, could-not-queue alert); `DriveNewSheet` (six rows, medium detent); `DriveNamePrompt` (prefilled free name, stem selected, Create / Creating…, inline plain-language errors); `DrivePickedFile` (photo/video as a file, never in memory); `DriveUploadContentType` (MIME from the file's own type). |
| `ios/App/Drive/DriveDocumentScanner.swift` | VisionKit `VNDocumentCameraViewController` wrapper (`isSupported` gate, `#if canImport(VisionKit)`); pages rendered to one PDF with PDFKit (`PDFPage(image:options:)`, JPEG 0.8) on a detached task; reports `scanned(Data)`, `failed` or `cancelled` exactly once. |
| `ios/App/Drive/DriveUploadQueueViews.swift` | `DriveUploadBanner` (glass, bottom safe-area inset in every folder; uploading N / N failed / Uploaded; determinate bar and "1.2 MB of 4.8 MB"; zero rows = nothing drawn); `DriveUploadQueueSheet` (rows with queued / live progress / uploaded / plain-language failure, Retry or Sign in again, Cancel upload, swipe to cancel; Retry all and Cancel all in the bottom bar; Clear on the Uploaded section). |
| `ios/App/Drive/DriveCopy.swift` | `create(_:_:)` over `DriveCreatePendingCopy` (pinned export first, positional words for parameterised keys), the reused pinned words, `bytes`, `byteProgress`, `writeFailure(_:isUpload:)` via `DriveCreatePendingCopy.key(for:isUpload:)`. |
| `ios/App/Drive/DriveScreen.swift` | Owns `DriveCreateFlow`; `+` last in the root header (after the "…", where RD-1's sliders will sit) and in a folder's trailing bar group, only when `model.canWrite`; `setCurrentFolder` synced on appear and on `.task(id: parentID)`; the upload banner; the empty root says "Tap + …" when writable. |
| `ios/Sources/AtumDrive/DriveUploadSummary.swift` | Pure `DriveUploadSummary` (counts, active bytes, headline, fractions) and `DriveUploadNaming` (scan and photo fallback names). |
| `ios/Tests/AtumDrive/DriveUploadSummaryTests.swift` | 6 tests for the above. |
| `ios/App/Info.plist`, `ios/project.yml`, `ios/App/InfoPlist.xcstrings`, `scripts/generate-info-plist-localization.py`, `tests/test_info_plist_localization.py` | `NSCameraUsageDescription`: base (vi) text in the plist and project.yml as the copy lock specifies; five locales projected from the export key or the locked pending table; a test keeps the Python table equal to the Swift table byte for byte. |
| `ios/AtumMobile.xcodeproj/project.pbxproj` | The three new app files registered (file refs, build files, Drive group, app Sources phase). |

## Decisions

- Every `+` action passes the folder captured when `+` was tapped (`DriveCreateDestination`) explicitly
  to `createFolder` / `createDocument` / `enqueueUpload`, so a picker that returns later cannot land
  in another folder; `setCurrentFolder` is still kept in sync for the model's defaults.
- The name prompt is pushed inside the New sheet (no sheet-over-sheet); the pickers and the scanner
  open only after the New sheet has dismissed (`handOff` → `onDismiss`).
- Create runs with `deduplicateOnCollision: false` so a taken name is reported ("An item with this
  name already exists here"); uploads and scans dedupe (`Photo 2.jpg`).
- Camera: `.notDetermined` asks once; denied or restricted shows the locked camera-off alert with
  Open Settings. Scan is listed only where `VNDocumentCameraViewController.isSupported` (never on the
  simulator).
- Photo fallback name is the camera roll's neutral `IMG_yyyyMMdd_HHmmss.<ext>` rather than an
  untranslated "Photo"; the scan is named "<scannedDocument> yyyy-MM-dd.pdf".
- "Clear" for completed uploads reuses pinned `desktop.common.clear`; the locked lock has no
  "Clear completed" key. Copy follow-up for Neon: a Drive-scoped `clearCompletedUploads` key
  (vi "Xóa" can read as delete; the section header "Đã tải lên" gives it context meanwhile).
- `NSCameraUsageDescription` base text is vi (as the copy lock and every other permission key here),
  not English; English comes from `InfoPlist.xcstrings`.

## Verification (MacBook Air, no Xcode build)

- `swiftc -parse`: all Drive app files, the new AtumDrive file and test: clean.
- `swiftc -typecheck -swift-version 6`, `arm64-apple-ios26.0-simulator` (SDK 27.2): AtumChat,
  AtumNativeAPI, AtumDesign modules emitted from source; AtumDrive (with the new file) in Swift 6 mode;
  then every `ios/App/Drive/*.swift` file with the real `LiveDesign.swift` and DesignSystem files
  and small stubs for `Router`, `PhoneRootHeader`, `AtomWait`, `ZoomableMediaImage`,
  `PeopleNameWords`, `phoneScreenName`: **0 errors, 0 warnings** (an injected type error is caught).
- Scratch macOS XCTest bundle (`swiftc`, Swift 6 test file) of `DriveUploadSummaryTests`: **6 tests, 0 failures.**
- `python3 -m unittest tests/test_ios_project_sources.py tests/test_scroll_edge_seam.py
  tests/test_app_review_hygiene.py tests/test_info_plist_localization.py tests/test_copy_keys_in_pin.py
  tests/test_design_lint.py tests/test_phosphor_symbols.py`: OK.
- `python3 scripts/design_lint.py`: no new drift. `plutil -lint ios/App/Info.plist`: OK.

## Not verified here (for the coordinator and Sol)

- No simulator or device run. On a device: the New sheet, each name prompt, the file importer, the
  photo picker (check the received file names), the scanner and the camera-off alert, and the banner
  and Uploads sheet during a real upload, at AX5 and in VoiceOver.
- `swift test --package-path ios --filter DriveUploadSummaryTests` and the app unit/UI shards.
