# 2026-12-14: App panel About, reachable Connect/agree again, Bot API Withdraw (iOS slices 2 and 5)

- **What changed:** every integrated app's side panel gains an **About** section (description,
  developer, and the declared Website, Privacy policy, Terms and Support links the phone's link
  policy allows, each with its host) from three additive catalog fields (`developer_name`,
  `website_url`, `support_url`) beside `terms_url`/`privacy_url`. The Account and Permissions
  screens offer **Connect / Reconnect / Agree again** only where the phone's one onboarding flow
  (`prepareAppOnboarding`) can run, else the locked "can't from here" line, never a disabled
  button. **Bot API Withdraw is on** (`AppManagePolicy.botAPIWithdrawEnforced = true`, 0630 live).
  The waived slice 1 P2s are done: a read completing after confirmation but before dispatch is
  seen by the dispatch check; failed-read provenance survives a reload; a catalog-only refresh
  path; an open panel re-reads after an onboarding finishes. Details and the `file:line` reuse
  inventory: `docs/ports/app-manage-slices2-5-ios.md`.
- **Why:** owner request of 2026-12-12 ("make it standard across all apps"), account-settings
  plan revision 3, lane L4 slices 2 and 5; slice 1 round 2 adjudication (P2 follow-ups with
  slice 2); platform #1196 (`spec/app-catalog/v1.2`) and 0630 live on prod Shell `1b28a4422`.
- **Decisions:** About is catalog-only; `validLegalURL` is unchanged (iOS accepts every platform
  `accept` vector, refuses the malformed classes; the platform's stricter rejects never reach a
  catalog); a malformed About link never blocks onboarding; Connect closes the panel, then starts
  the existing flow; a dispatch-check refusal is silent. Slice 3 waits on iOS PR #186.
- **Verified** (MacBook Air, Swift 6.4.2, Xcode 27.2, in `ios/`):

| Check | Command | Result |
| --- | --- | --- |
| Package tests | `swift test` | pass: AtumDesignTests 1,733, AtumChatTests 1,499, AtumDriveTests 51, AtumRichTextTests 35, AtumTelemetryTests 50, AtumVoiceNoteTests 25; 0 failures |
| New and changed focused | `swift test --filter 'AtumDesignTests.AppManageStateTests'`; `… AppCatalogAboutTests` | 41 pass (9 new, 2 changed for the flip); 8 pass (new) |
| Mutation checks | remove the pre-dispatch landing; drop the `afterFailure` mark | each fails its tests (two race tests; two provenance tests); restored |
| URL seam | `AppCatalogAboutTests` over the verbatim `spec/app-catalog/v1.2` copy (`contract_pack.py`: sha `81c57c3d…` OK) | every `accept` vector accepted unchanged; 25 malformed `reject` vectors refused; real iOS and desktop catalog captures decode |
| Locked copy | script against `account-settings-copy-l0.md` | 14 keys × EN/VI, 0 mismatches |
| Syntax | `xcrun swiftc -parse` on each changed file under `ios/App` and `ios/UITests` | pass (6 files) |
| Project file | `python3 -m unittest tests/test_ios_project_sources.py`; `plutil -lint` | 10 pass; OK (no new app files) |
| Copy keys / design lint | `python3 -m unittest tests.test_copy_keys_in_pin`; `scripts/design_lint.py`; `tests.test_design_lint` | 9 pass; OK (pre-existing baseline note on two unrelated files); pass |
| Whitespace | `git diff --check`; `git diff --cached --check` | clean |
| Public guard | `bash scripts/pre-push-public "$(git rev-parse origin/main)" "$(git rev-parse HEAD)"` | PASS on b535434e (gitleaks: no leaks): raw paths/modes, ancestry, identifiers, secrets and metadata |

  **Not run here:** the app target build, `AtumMobileTests` and `AppSidePanelUITests` (five new
  cases, one rewritten for the flip). The Air has about 2.5 GiB free and the app needs the
  MatrixRustSDK package, so hosted lane-check and the UI shard (or the Mac mini) are the verdict.
- **Next:** coordinator review, push and PR; slice 3 after #186; pinned copy-export refresh.
