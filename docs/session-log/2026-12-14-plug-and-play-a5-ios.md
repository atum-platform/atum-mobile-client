# 2026-12-14 — Plug-and-Play Wave A, Slice A5 (iOS)

Plan: Plug-and-Play Platform Architecture Revision 3a (SHIP), §3 A5 (`I-a1`–`I-a7`, `I-c1`).
Copy: Gemini 4 Neon's 5-locale lock. Branch `feat/plug-and-play-a5-ios` from `main@f79695eb`.
Committed locally only; not pushed.

What changed and why: see [`docs/plug-and-play-a5-ios-1214.md`](../plug-and-play-a5-ios-1214.md)
(LegacyContainedOnboarding, cold-start hide-only exits with `BotIdentityCache`, Featured without
`pinnedSlugs`, the two new notice codes, and the locked notice copy as a pending table).

Untouched by design: `firstPartySlugs` and the Terms export (`I-a2`); every file changed by #198
(`AppManage*`, `ChatInfoSheet`, `public-urls.json`) and #203 (`ComposerSendHandoff`,
`Composer.swift`, `ConversationStore.swift`, `PhoneModelPickerProjection.swift`,
`AssistantTurnStop.swift`, `Delivery.swift`); `ios/Vendor/AtumDesign`.

## Verification (MacBook Air)

The Air had 0.1–1.2 GiB free during this run (other lanes writing). A single
`swift build --build-tests` compiled every module and test target, then failed at the final link
with `ld: write() failed, errno=28 (No space left on device)`. The package was then built and run
one test bundle at a time (`swift build --target <T> -Xswiftc -gnone -Xcc -g0`, then
`xcrun xctest .build/out/Products/Debug/<T>.xctest`), which covers the same six test targets
`swift test` runs:

| Bundle | Result |
| --- | --- |
| `AtumChatTests` | Executed 1597 tests, with 0 failures |
| `AtumDesignTests` | Executed 1924 tests, with 0 failures |
| `AtumDriveTests` | Executed 102 tests, with 0 failures |
| `AtumRichTextTests` | Executed 35 tests, with 0 failures |
| `AtumVoiceNoteTests` | Executed 25 tests, with 0 failures |
| `AtumTelemetryTests` | Executed 50 tests, with 0 failures |

These include: all eight `BotRoomColdStartTests` scenarios, plus bootstrap freeze, cache bound,
re-evaluation at execution, unloaded membership, and the `app-` person fallback. Also
`LegacyContainedOnboardingTests`, which freezes the table at two entries; the
`StoreFeaturedSelectionTests` ranking and production catalog cases; `AppBotNoticePendingCopyTests`,
covering five locales, placeholders, single-pass interpolation and NFC; and
`AppBotNoticeCopyExportTests`. Finally `AppBotPolicyTests.testUnknownNoticeCodeRendersAsOrdinaryText`.

Other checks:

- `swiftc -parse` on every touched `ios/App/**` and `ios/AppTests/**` file: all `PARSE_OK`.
- Swift 6, `-strict-concurrency=complete`, whole-module typecheck of `AtumChat` and
  `AtumNativeAPI`: rc 0, no diagnostics in the touched files.
- An isolated Swift 6 snippet with `LiveAppModel.exitRoom`'s exact pattern (`@MainActor
  @Observable` model, `MobileRoomExitSession` conformance, coordinator closures): rc 0.
- `python3 scripts/design_lint.py`: `design lint: OK (531 baseline findings in 41 files)`.
- `bash scripts/pre-push-public origin/main HEAD` and `git diff --check`: see the commit report.

Not run here: `AtumMobileTests` (incl. updated `StoreCommercePresentationTests`) and
`AppSidePanelUITests` need `xcodebuild`, which the plan runs on the Mac mini.

## Next

Re-pin the design export after Desktop A4's lock re-export, then retire `AppBotNoticePendingCopy`
(see the doc's follow-up list). Single-pass cross-family review-and-fix of this branch.
