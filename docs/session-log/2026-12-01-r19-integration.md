# R19 integration, 2026-12-01

The integration starts at R18 `ff57d0b8`. Its one-row headers, full-screen
search, Team Space beta gate, AI consent and first Element X gestures are
the baseline for the lanes below.

## Merge sequence

1. `feat/w4-turn-state` (`d07289a2`). Applies the interim, status, Company
   binding and scheduled Stop rules.
2. `feat/w4-data-parity` (`40485a31`). Adds the dispatch fence, roster
   redaction lookback and wallet projection.
3. `feat/w4-d-repin-wave4-catchup` (`b814ad50`). Imports the Wave 4 copy and
   switches the app panel to pinned strings.
4. `feat/read1-one-read-signal` (`deb69f79`). Keeps reader avatars as the read
   indicator and removes the duplicate checkmarks.
5. `feat/small1-ux-decisions` (`ad70f797`). Hides unavailable models, puts Team
   Space on a one-row header, and updates unread and search interactions.
6. `fix/ui-shards-by-class` (`5735e9dc`). Selects hosted UI tests by class and
   adds bounded package-resolution retries.
7. `feat/touch2-element-x` (`387cc461`, hosted run 46593043151). Adds swipe to
   reply, sender faces, an emoji picker and Reduce Motion handling. Git
   combined the gesture changes with READ1 in the message row.
8. `feat/w4-ui-a-work-connections` (`e6af3237`, hosted run 46593619818).
   Resolved the picker conflict by keeping SMALL1 filters and W4-UI-A subtitles.
   Real Work models whose Macs are off remain visible and cannot be staged.
   The catalog test covers the combined rule.
9. `feat/w4-ui-b-panel-hire-stop` (`af5a5e29`, hosted run 46593800351). Adds
   desk overflow, the updated bell list, hire copy, persona About and Stop hints.
10. `feat/rel-shots-capture` (`8fe4506a`, hosted run 46595354128). Adds scripted
    App Store captures. Git combined the local-only capture class with
    class-based UI sharding and preserved the existing hosted consent selectors.

The model picker was the only merge conflict.

## Verification

- SwiftPM resolved the dependencies and `swift build --package-path ios -j 2`
  passed with a scratch directory on the build volume. The changed Swift files
  also passed parsing.
- `swift test --package-path ios -j 2` passed all 2,405 tests across five
  XCTest bundles, including the combined picker rule.
- The design pin, design lint, project source checks, `plutil`, public Megolm
  vectors, and native push, purchase and authentication fixture checks passed.
- The workflow's shard planner produced 43 selectors over four shards. It
  selected separate classes from the shared composer and menu file, kept the
  three hosted consent and status selectors, and excluded screenshot capture.
- Local free swap measured 1,164 MiB at app-build preflight, below the build
  Mac's 1,536 MiB threshold. The hosted lane covers the unsigned simulator
  build, the changed AppTests and focused picker package tests. Local
  verification used no UI tests or screenshot captures.
- The outbound push gate is
  `python3 scripts/public_guard.py --base origin/main --head HEAD`.

## Second fold: R18 main and the release lanes (evening)

Built on `origin/feat/r19-integration` `3971069a` in a fresh worktree. The
local `feat/r19-integration` branch is checked out in another worktree, so
the commits sit on that worktree's branch and fast-forward
`origin/feat/r19-integration`. No history was rewritten. Each step is one merge
commit.

1. `origin/main` `7fb0dab3` (R18 PR #130). Clean.
2. `fix/look-pack-title-ink` `9b98fb38` (LOOK-TITLE). Clean.
3. `fix/pet-seat-on-composer` `4ab4c3ed` (PET-SEAT/SIZE/DRAG). Clean.
4. `fix/hdr2-ledge-everywhere` `cf987df3` (HDR2). Conflicts:
   - `ios/App/Chat/Views/AssistantCard.swift` (About editor sheet, ~L346):
     R19's W4-UI-B persona About editor sheet sat next to HDR2's
     `.sheet` to `.atumSheet` rewrite. Kept the R19 sheet and presented it
     through `atumSheet`.
   - `ios/App/Chat/Views/MessageMenu.swift` (~L710): TOUCH2's emoji picker
     sheet sat next to HDR2's rewrite. Kept the picker and presented it
     through `atumSheet`.
5. `feat/rel-b4-b2-finalize` `dc5c1234` (REL-B4, B2/B6). Conflicts:
   - `AppBots/AppOnboardingViews.swift` (~L72), `AppRoot.swift` (~L182),
     `Chat/Views/AppPanelPages.swift` (~L236) and `Chat/Views/ChatScreen.swift`
     (~L445). HDR2 had moved each presentation onto `atumSheet` or
     `atumFullScreenCover`. REL-B4 replaced `SafariView` with
     `AppContentBrowser` and added the AI-consent settle `.task`. Kept REL-B4's
     content and HDR2's seam.
6. `feat/rel-del-account-deletion` `886421c6` (REL-DEL). Conflicts:
   - `Account/AccountSettingsDetail.swift` (~L113): kept REL-DEL's
     `AccountDeletionSheet` with its email-request fallback, presented through
     `atumSheet`.
   - `UITests/S6SystemUITests.swift` (~L723): both lanes added a `testU20`.
     REL-B4's `testU20GroupWithAssistantAsksBeforeContentReachesAI` keeps its
     number. REL-DEL's test is now `testU21DeleteAccountInTheApp`, with
     screenshots `U-S6-21-deletion-*`, and `docs/plans/rel-del-account-deletion.md`
     uses the new name.
   - The merge also changed one line outside the conflicts. REL-DEL's new
     deletion-receipt sheet (`Account/DeleteAccountRequestSheet.swift:637`)
     used a bare `.sheet`, which failed HDR2's `tests/test_scroll_edge_seam.py`.
     It now uses `atumSheet`.
7. `fix/app-chat-plus-menu` `9e5832fe` (APP-PLUS). Conflict:
   - `Chat/Views/ScriptedChatHost.swift` (~L645): kept REL-SHOTS's
     `setupComplete: Self.appStoreCapture` and added APP-PLUS's
     `composerActions`.
   - The `+` menu still excludes commerce routes. APP-PLUS removed
     `allowsComposerRoute` and filters on `AppOnboardingPolicy.allowsLaunch`.
     After REL-B4, that check is `!LinkPolicy.isCommerceRoute`, so the
     `+` menu uses REL-B4's single `LinkPolicy.commerceRouteIDs` list. The
     `AppComposerActionsPolicy.actions` doc comment now names that list, and
     `AppComposerActionsTests.testCommerceRoutesAreNeverActions` covers it.

This fold did not include widgets, capture, Team Space or board branches
(1.0.1 or later).

### Post-merge fix

`scripts/design_lint.py` failed on PET-DRAG's raw
`.easeIn(duration: PetCarry.fallSeconds…)` in `AgentPetStage.swift`. It is
now `Motion.fall(duration:)`, a new non-token helper in
`DesignSystem/Motion.swift` beside `Motion.travel`, with the same curve. The
rendered result does not change.

### Verification (local, Mac mini)

- `python3 scripts/design_lint.py`: exit 0 after the fix above.
- `python3 scripts/public_guard.py --base origin/main --head HEAD`: exit 0.
- `python3 -m unittest tests/test_scroll_edge_seam.py`: 4 tests OK.
- `python3 -m unittest discover -s tests`: 41 failures and errors, the same set
  as untouched `origin/feat/r19-integration` `3971069a`. They come from
  environment-dependent scripts, not from this fold.
- `swift test`: skipped. Swap was 7.86 GB of 8 GB used, above the 6 GB gate.
- Not run here: xcodebuild, the simulator and UI tests. The coordinator runs
  the hosted lane check.
