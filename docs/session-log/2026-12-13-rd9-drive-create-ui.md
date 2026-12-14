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

## Sol R1 fixes (5 × P1, 2 × P2)

Builder: Claude Opus. State: **built, not live.** Platform's `atum.drive-write/1` engine is absent
today, so the capability read answers `403 route_not_allowed` and `+` stays hidden in production
until Platform turns rollout on for the account (that is the contract's intended fail-closed state).

| Finding | Fix |
|---|---|
| P1 #1 cross-account import / Cancel all | `DriveFeatureModel.writeSessionGeneration` (bumped with the internal generation on account change and `withdraw`) and `DriveWriteSession` (model identity + generation + parent). `+` and the Uploads sheet capture it; `createFolder`, `createDocument`, both `enqueueUpload`s and every queue mutator (`retryUpload`, `retryAllFailedUploads`, `cancelUpload`, `cancelAllUploads`, `clearCompletedUploads`) take `expectedGeneration` and refuse a stale one **before** staging, creating or changing the queue. `DriveCreateFlow.invalidate()` (generation change) cancels the photo import task, the scan task and the camera-permission task and closes every `+` presentation and the Uploads sheet; `withdrawWrites()` / `withdrawUploads()` do the same when `canWrite` or the upload grant goes. |
| P1 #2 server grants | `DriveWriteGrant` / `DriveWriteCapability` (AtumNativeAPI). `DriveWriting.readWriteCapability()` defaults to `.disabled`; `DriveClient` reads `GET /atum/drive-write/v1/capability` (bearer, one 401 refresh, no redirects) and enables only on `200` + schema 1 + contract `atum.drive-write/1` + profile `atum.mobile-drive/2` + rollout `on` + personal eligible space; unknown grant kinds are dropped. The model reads it when the session goes active, when the New sheet opens, and after any `403` refusal (fail closed first). `canWrite` needs a grant; each New-menu row shows only for its grant; every create/enqueue re-checks the grant (`denied(.notAllowed)` otherwise) and the upload pump needs the `upload` grant. |
| P1 #3 Sign in again | `DriveFeatureModel.reauthenticate(renewing:)`: runs the app's renewal (`LiveAppModel.renewDriveAccountGrant()` → `reauthenticateDomain()` when the account grant needs it; a new domain client means `driveAccess` builds a new `DriveClient`), reconnects, and only if the generation is unchanged moves `.failed(.unauthenticated)` rows back to `.queued` (staged file and resume handle kept) and pumps. Wired into the upload row, Drive's status line and its sign-in state via `DriveScreen(reauthenticate:)`. |
| P1 #4 offline auto-resume | A successful listing or an active session for the same account requeues `.failed(.offline)` rows (resume handle and sent bytes kept) and pumps. `DriveFeatureModel.networkRecovered()` is called from the app's existing network-regain signals (`onSyncRecovered`, `onForegroundReturn`; no `NWPathMonitor`, per `SessionLifecyclePolicy`). Another account's rows never cross (they live in that account's store). |
| P1 #5 scanner memory | The scanner hands VisionKit's scan over (`DriveScannedPages`, a tightly scoped `@unchecked Sendable` box). `DriveScanPDF.write` (`@concurrent`, off the main actor) writes one page at a time into a temp PDF with a `CGContext` PDF consumer, each page JPEG-encoded and drawn inside its own autorelease pool, `Task.isCancelled` checked before every page. It runs in the flow's cancellable scan task; the temp file is deleted on cancel, failure, and after `enqueueUpload(fileURL:)` stages its copy. |
| P2 storage-full heading | A failed upload row's heading is the pinned "Drive is full" for `.storageFull` (`DriveCopy.uploadFailureHeading`). |
| P2 offline create | A create that fails offline says the pinned Drive network line (`matrixDriveCopy.problem.network`), not the generic create failure. |

### Verification (MacBook Air, no Xcode build)

- `swift test --package-path ios --filter "DriveCreateAndUploadTests|DriveUploadSummaryTests|DriveFeatureModelTests"`:
  **71 tests, 0 failures** (6 new: capability fail-closed matrix incl. `403 route_not_allowed`,
  `rollout: "off"`, company space, missing profile, partial grants, redirect; model grant gating and
  mid-session withdrawal; stale-session fence; offline auto-resume; no cross-account offline requeue;
  sign-in requeue same-account only). `ios/.build` removed afterwards.
- Swift 6 `-emit-module` (region-isolation diagnostics on), `arm64-apple-ios26.0-simulator`:
  AtumNativeAPI and AtumDrive with no diagnostics in any Drive file (pre-existing, unrelated:
  `MASHTTP.swift:79` region error, PhoneApprovalKeys/NativeAPI/AppPanelPages warnings,
  `DriveArrangement.swift:193` deprecation); every `ios/App/Drive/*.swift` with the real
  `LiveDesign.swift`, DesignSystem files and the real header glass/chrome/glyph code, plus stubs for
  `Router`, `PhoneRootHeader`, `AtomWait`, `ZoomableMediaImage`, `PeopleNameWords`: **0 errors, 0 warnings**.
  `LiveAppModel.swift` / `AppRoot.swift` edits (a few lines) are parse-checked only.
- `swiftc -parse` on every touched Swift file; `plutil -lint`; project-sources, Info.plist
  localization, app-review hygiene, scroll-edge seam, copy-keys-in-pin, design-lint and Phosphor
  suites OK; `design_lint.py` OK; public guard and `git diff --check` clean.

### Still not verified

- No simulator or device run (camera scan of 10+ pages for memory, Sign in again end to end,
  airplane-mode resume). The live capability route needs Platform's W1 engine to answer `200`.

## W1a operation recovery and cancellation review

Reviewed `0fb84d39..32de6893` and fixed the upload queue in one local change.
The journal now records a possible server operation before dispatch. After a lost
POST response, Retry checks the original key. An absent operation or an explicit
server repost instruction permits POST with that same key.

Cancel and Cancel All share one task per row. The journal keeps cancellation
intent across restarts and failed requests. The existing queue timer schedules
GET status checks even when the upload grant is off. These checks cannot send
file bytes or recreate the operation. A sealed unknown remains available for
manual status checks. A committed result requires a matching parent, size and
SHA-1 before cleanup and folder refresh. Session changes invalidate old tasks.

Six regression tests cover the request sequence, restart with grants withdrawn,
missing staged bytes, lost POST responses, cancellation before acceptance and
concurrent cancellation. All 45 create-and-upload tests passed locally with
strict concurrency enabled. The final checks use the full Drive SwiftPM
filter, app Swift parsing, design lint, public guard and whitespace checks.
Device and live-service verification remain outside this local review.
