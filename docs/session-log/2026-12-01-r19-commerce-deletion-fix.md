# R19 fix round: commerce links and deletion replay custody, 2026-12-01

Branch `fix/r19-commerce-deletion` from `origin/feat/r19-integration`
`dadc7f85`. This answers the cross-family review (Sol) of `dadc7f85`, which
returned BLOCK. Commits are local only: nothing was pushed, no PR was opened
and no CI was triggered. A parallel lane (fix A, AI consent) owns
`LiveAppModel.swift`, `ChatScreen.swift` and the related files, and this
lane left all of them untouched.

## Findings and fixes

1. **Blocking: checkout links escaped the commerce policy (3.1.1).** In a
   people chat, a pasted `moon.atumplatform.com/top-up` link opened in
   `SFSafariViewController`. Now `LinkPolicy.decision(for:)` holds a known
   app origin's commerce page in every room. Known app origins are the
   first-party `atumplatform.com` hosts and every catalog app's `web_origin`,
   which the workspace now keeps along with its route paths. App-origin
   pages open in `AppContentBrowser` from any room. Details are in
   `docs/implementation/2026-12-01-rel-b4-b2-finalize.md`, under "Fix round
   r19". The partner requirement (no checkout UI in pages served to iOS) is
   recorded there, because `docs/release/b4-iap-position.md` is gitignored.
2. **Blocking: closing an unconfirmed deletion lost the replay.** The
   request's bearer and bytes now go into Keychain custody
   (`AccountDeletionPendingKeychain`, the receipt Keychain's pattern) before
   the first send. When the same account reopens the sheet, it resumes at
   "unconfirmed". The signed-out welcome entry also offers the replay, and an
   accepted replay leads to the receipt. Details are in
   `docs/plans/rel-del-account-deletion.md`, under "Replay custody".
3. **Non-blocking: U20 and U21 were not in the hosted shards.** Both are now
   in `HOSTED_TESTS`, and `only` accepts exact `Class/testMethod` selectors.
   See `docs/ci-ui-tests.md`.

## Verification

- `swift test` was **not run**. Swap use was about 8.5 GB, above the 6 GB
  limit, and `/Volumes/AtumTestFlight/.heavy-build.lock` exists. No
  xcodebuild or simulator was used.
- `swiftc -parse` passed on every changed Swift file (sources, app and
  tests).
- I ran the UI planner script from `ui-tests.yml` locally with several
  `only` values:
  - empty: 45 selectors;
  - the U20 and U21 method selectors: exactly those 2;
  - `S6SystemUITests`: its 5 hosted methods;
  - an unknown method of an eligible class: that 1 selector;
  - an unknown class: an empty matrix.
- `python3 scripts/design_lint.py`: OK, exit 0.
  `python3 -m unittest tests.test_ios_project_sources`: 6 OK.
  `git diff --check`: clean.
  `python3 scripts/public_guard.py --base origin/main --head HEAD`: PASS,
  exit 0.

## Still owed

The first compile of these changes happens in the hosted checks. Run
`swift test --filter "AppCommerceLinkTests|AppWorkspaceCommerceOriginTests|AccountDeletionReplayCustodyTests|AccountDeletionFlowTests|LinkPolicyTests|IAPPositionTests|AppPanelPagesTests"`,
then the lane check's app build (`SafariView.swift`,
`SharedCollectionsSection.swift`, `DeleteAccountRequestSheet.swift`,
`ScriptedAppPanel.swift`, `S6ScriptedHost.swift`). After that, dispatch
`ui-tests.yml` with
`only="S6SystemUITests/testU20GroupWithAssistantAsksBeforeContentReachesAI S6SystemUITests/testU21DeleteAccountInTheApp"`.
A device check: paste a Moon top-up link into a people chat and confirm the
held line shows.
