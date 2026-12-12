# CAPTURE-OPENROUTER-PROVIDER

December 12, 2026. P1 under `REQ-CAPTURE-DELIVERY-01`. The branch is
`fix/ios-capture-openrouter-provider`, based on `87560549`. It is a local commit only, with no
push, PR, CI or release. The design and behavior are in
`docs/implementation/2026-12-12-capture-openrouter-provider.md`.

## What changed

- `VoiceNoteProvider` gains `openrouter`. Unfamiliar providers still decode to nil, which is
  `.unavailable`. Grants stay per assistant and per provider.
- `LiveDesign.displayName` uses the export's provider key first and falls back to
  "OpenRouter" (`pendingDisplayName`) until the next reviewed pin. The Vendor pin is unchanged.
- Capture transcription consent is a two-step disclosure: check, then confirm that exact
  provider ("Transcribe with OpenRouter?", OK / Not now). It applies in setup and on held rows,
  and the overlay never grants.
- The readiness cache records the provider of each mark and drops it on `.required` or
  `.unavailable`.
- "Try now" runs past the retry deadline only (`ignoreBackoff`). All other gates stay. It
  reports a failed attempt.
- A recorded hold clears the stale journal deadline.

## Decisions

- In-place overlay setup does not grant. When a provider needs confirming, it opens Voice
  capture settings, where the provider is named.
- `retryNow` throws when the last pass recorded a retryable failure. A hold reached by Try now
  is not counted, because it shows on its own row. If another automatic wake coalesces after
  the Try now pass, the last-pass failures can reflect that later pass. This is accepted as an
  edge case.
- Cache marks written before this change (no provider) still count as set up offline, so
  locked cold-launch capture keeps working. They are re-checked online once, read only.
- The new delivery regression tests are in the existing `ios/AppTests/CaptureDeliveryTests.swift`
  so that `project.pbxproj` is untouched. The new SPM test file needs no project entry.

## Verification

- `git diff --check`: clean.
- `xcrun swiftc -parse -swift-version 6`: all modified and new Swift files OK.
- `swift test --package-path ios`: 1,655 AtumDesignTests ran with 1 failure. Every other target
  had 0 failures (AtumChat 1,435). The failure is the pre-existing
  `PersonAliasTests.testRequestsCarryNoAssistantOwnerOrTarget`, added in the base commit #189.
  It compares the bytes of two unordered `JSONEncoder` outputs, and a standalone probe shows
  Foundation reorders the keys in 199 of 200 encodes. It is unrelated to this change. All new
  and updated tests passed: `VoiceNoteProviderConsentTests` (5), `VoiceNoteCopyTests`, and
  `VoiceNoteEngineTests.testComposerVoiceNoteAsksForOpenRouterAndNeverReusesAnotherProvidersGrant`.
  `ios/.build` was removed afterwards.
- `python3 scripts/design_lint.py`: OK. `python3 -m unittest tests.test_app_review_hygiene`: OK.
- `xcodebuild` was not run on the MacBook Air (two-Mac policy). App-target tests
  (`CaptureOpenRouterUpgradeTests`, `VoiceCaptureSettingsStateTests`, the updated
  `VoiceCaptureSettingsUITests`) are parse-checked only. Run them on the Mac mini or CI next.

## Next

Run the app-target tests on the Mac mini or CI. Then do the cross-family review and the PR.
Delete `pendingDisplayName` when the export carries `provider=openrouter`. Fix the flaky
`PersonAliasTests` byte comparison separately (`.sortedKeys`).
