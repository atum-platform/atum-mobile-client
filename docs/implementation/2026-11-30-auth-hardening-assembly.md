# iOS auth hardening assembly

The assembly starts at the sign-in loop hotfix (`cfba97db`). AUTH-F1 (`6fa752dc`) merges cleanly and supplies offline sign-out, installation-scoped quarantine, and custody recovery coverage. AUTH-F2 (`3126bd83`) and AUTH-F3 (`218df5f7`) follow as separate merge commits.

AUTH-F2 is merged with the following resolutions.

- `LiveAppModel.swift` retains offline inventory, app-stage fences, lossless status exit and the runtime fixture seam. It waits for grant refresh to stop, then queues revocation without making local sign-out depend on MAS. Continue resumes a pending binding before opening another browser.
- `LocalSignOut.swift` takes the Matrix refresh lease and matches the latest custody to the same device. It quarantines unusable domain custody and transfers staged production grants to the revocation journal after local deactivation.
- `MASHTTP.swift` classifies a single bounded HTTP response for both flows and carries dispatch uncertainty and OAuth refusal into refresh policy.
- `OIDCDomainKeychain.swift` uses exact-generation quarantine for Retry and unusable sign-out custody. Pending archive labels survive a failed queue transfer. Legacy failed-grant replay remains compatible.
- `OIDCSignIn.swift` combines installation and callback fences with resumable verified domain binding and failed-delivery cleanup.
- `StrandedSessionArchive.swift` keeps the lossless moves, including damaged local identity material, and durably flags eligible grants for the revocation journal.

AUTH-F3 resolves the `MatrixSecurityTests.swift` conflict by retaining F1's executable offline tests and consolidating both lanes on F3's shared Keychain fixture, with F1's archive-failure injection. The 24 platform fixtures, replay tests, decoder checks, and release checklist are included.

## Hotfix review findings

| Finding | Resolution |
| --- | --- |
| P1. Notification extension rotation strands domain status | AUTH-F2's teardown check compares the current Matrix custody with the runtime's installation, account, device and keys while allowing the tokens to rotate. The status path preserves history after the recovery and phone-approval checks and fences the active installation before archiving. The F1 AppTest now rotates the tokens after creating the model and checks that sign-out reaches Welcome with both grant slots inactive. |
| P1. An older recovery root blocks sign-out | Transactional cleanup excludes a validated different installation's key from its journal. The contextless archive leaves that key in place, and sign-in can proceed beside it. Unreadable or damaged orphan bytes still move to the lossless archive. |
| P2. A staging journal can still own the fixed Matrix slot | Bootstrap and explicit sign-in replay the journal and check its persisted phase before allowing credential creation. Only a deactivated journal may remain for a later purge. Staging replay takes the production refresh lease. |
| P2. Bootstrap retry races with sign-out | `runBootstrap` sets `.booting` and takes ownership of the bootstrap task before a runtime pause. Status and Account sign-out are fenced until that task completes. |
| P2. Domain repair can change the principal | The binding commit checks the principal against archived bound grants for the same installation and Matrix subject, including after a process restart or a temporary identity read failure. |
| P3. Skipped status sign-out test and scripted confirmation | F1's isolated Keychain and directory regression replaces the skipped hotfix test. F3's shared fixture serves the app and package tests. The S6 status UI test mounts the real `AppRoot`, verifies cancellation leaves the domain status visible, then confirms and waits for Welcome after a real marker archive in an isolated sandbox fixture. |

Once local sign-out commits, protected queue entries and flagged archives can be replayed in the background, including at Welcome after a relaunch. A clean Welcome does no discovery until a sign-in gesture.

## Verification

- Focused Swift package tests covered the touched auth, custody, recovery, contract, purchase, company and Drive suites. 170 tests passed, exit 0.
- `python3 scripts/design_lint.py` exited 0.
- `python3 scripts/verify-native-auth-fixtures.py` verified provenance for all 24 responses, exit 0.
- `python3 scripts/public_guard.py --base origin/fix/auth-signin-loop --head HEAD` exited 0.
- Swift parser checks for modified app, AppTest and UI test sources and `git diff --check` exited 0.
- The build preflight acquired the heavy-build lock with the required temporary directory and measured 887.06 MiB of free swap. It exited 75 before starting Xcode because the minimum was 1,536 MiB. App compilation, AppTests and the S6 UI test remain for hosted verification.
