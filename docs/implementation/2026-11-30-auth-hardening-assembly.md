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

## Round 2 fixes

| Finding | Resolution |
| --- | --- |
| P1-1. Preparation could revoke ready Matrix custody | A successful Keychain promotion transfers cleanup ownership before readback and before the final SDK checks. If the write result is uncertain, cleanup requires a fresh read of the exact prepared record. Bootstrap Retry can reopen ready custody after a runtime setup failure. |
| P1-2. A damaged Matrix refresh lock could strand the session | App and notification extension use the same repair path. It restores permissions on the same regular inode and serializes replacement of nonregular entries under a lease on the app-group directory. Recovery sign-out skips Matrix locking when custody is empty. |
| P2-3. Continue used a stale Matrix runtime | Continue refreshes an expired grant or reloads a grant already rotated by the extension, verifies the same installation and device, and reopens the existing SDK store. It resumes the pending domain binding with the new runtime. |
| P2-4. Recovery could leave staged revocations behind | After deactivating the active namespace, the recovery exit moves the exact grants staged by a readable transaction into the pending-revocation archive before retiring the journal. Background replay can pick them up even if the queue was unavailable during the exit. Damaged journals and unscoped quarantine bytes remain available for recovery. |
| P3-5. Scene activation could escape the S6 fixture | The real AppRoot runs against a scripted Retry outcome, including foreground Retry. The hosted matrix selects its status escape test. Appearance evidence stays in the local runner suite. |

Hosted AppTests on `e4d8ce58` stopped both status sign-out regressions at the live phone-approval vault on the unsigned simulator. The context-bearing status fixtures now use the same isolated cleanup boundary as the contextless fixtures. Product sign-out checks the phone-approval vault and uses the verified Matrix ticket's device ID even before Chats starts. The recovery-timeout test now seeds its installation marker and ready custody so the actual teardown check can find the pending save. The sign-out prompt uses the same identity check, so token rotation preserves access to the local receipt.

Free swap was below 1,536 MiB during this round. Verification used Swift parsing in both build modes, native and stand-in type checks, a local lock repair smoke check, the hosted test selection planner, design lint, public guard and diff checks. Simulator AppTests and the hosted S6 test still need to run on this revision.

## Final targeted review fixes

| Finding | Resolution and regression coverage |
| --- | --- |
| P1. Phone-approval cleanup on the domain status | Sign-out uses the verified Matrix ticket's device ID, including before the product client exists. A bound grant for the same installation and Matrix subject can supply a temporary registry client while its bearer is current. The temporary client cannot spend a refresh token. Confirmed deletion or a settled device sweep permits sign-out under the lifecycle's existing unresolved-attempt rule. If authority remains uncertain, the recovery status keeps Matrix custody active and offers sign-in for the same account or a cleanup retry. The status AppTests inject the cleanup result and exercise both decisions. A package test with two registered phones verifies the sweep revokes only the ticket's device even when the vault cannot confirm deletion. |
| P2. Pending recovery key with a stale SDK runtime | The pending-key sheet offers a separately confirmed **Sign Out and Keep Recovery Data** action on the status and Account paths. The sign-out gate verifies the receipt ID and takes the existing recovery archive path to retain the receipt, legacy recovery material and encrypted SDK store. Ordinary sign-out and the timeout override still require a pending key to be saved. The rotation AppTest seeds a non-empty receipt, verifies the stale runtime rejects reveal and save, then checks that the explicit exit reaches Welcome with the same receipt and store. |
| P2-4. Recovery journal read fails before transfer | A missing file and readable corrupt contents are distinct from a read failure. Recovery leaves the transaction in place on I/O failure, and staging replay checks that the active marker or its exact transaction quarantine still authorizes it. After unlock, recovery transfers the staged grants and retires the journal. The package regression changes the journal's permissions, verifies the journal and staged grants survive, then restores readability and verifies transfer without moving the encrypted store. |

The free-swap check measured 765.88 MiB against the 1,536 MiB minimum. Swift parsing in Debug and Release, native source and test type checks, and Debug and Release sign-out stand-in type checks passed. The SwiftUI action wiring also passed a stand-in type check. Design lint and the diff check passed. Focused Swift tests and simulator AppTests remain to be run.

## CI fix on `647af82b` (coordinator, 30 Nov 09:4x UTC)

Hosted `client` failed `test_every_copy_key_in_the_app_is_in_the_pinned_export`: the three sign-out keys from AUTH-FX2 (`phoneApprovalSignOutBlocked`, `signOutKeepingRecovery`, `signOutKeepingRecoveryBody`) aren't in the desktop export yet. Their readers already check `design.copy.contains` and fall back to English, so the keys were added to `PENDING` in `tests/test_copy_keys_in_pin.py`. This is a test-only change. `python3 -m unittest tests.test_copy_keys_in_pin`: 8 tests OK. UI shard 3 failed `PhoneModelPickerShortlistUITests.testThePickerOpensShortAndShowAllListsTheRest` (the "Show all" button had no tappable point). #126 doesn't touch the picker and main passes it; the new head gets one fresh run, with no rerun of unchanged code. Desktop export follow-up: add the three keys in the next wave.
