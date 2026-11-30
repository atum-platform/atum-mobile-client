# iOS auth hardening assembly

The assembly starts at the sign-in loop hotfix (`cfba97db`). AUTH-F1 (`6fa752dc`) merges cleanly and supplies offline sign-out, installation-scoped quarantine, and custody recovery coverage. AUTH-F2 and AUTH-F3 follow as separate merges. Verification is pending.

AUTH-F2 is merged with the following resolutions.

- `LiveAppModel.swift` retains offline inventory, app-stage fences, lossless status exit and the runtime fixture seam. It waits for grant refresh to stop, then queues revocation without making local sign-out depend on MAS. Continue resumes a pending binding before opening another browser.
- `LocalSignOut.swift` takes the Matrix refresh lease and matches the latest custody to the same device. It quarantines unusable domain custody and transfers staged production grants to the revocation journal after local deactivation.
- `MASHTTP.swift` classifies a single bounded HTTP response for both flows and carries dispatch uncertainty and OAuth refusal into refresh policy.
- `OIDCDomainKeychain.swift` uses exact-generation quarantine for Retry and unusable sign-out custody. Pending archive labels survive a failed queue transfer. Legacy failed-grant replay remains compatible.
- `OIDCSignIn.swift` combines installation and callback fences with resumable verified domain binding and failed-delivery cleanup.
- `StrandedSessionArchive.swift` keeps the lossless moves, including damaged local identity material, and durably flags eligible grants for the revocation journal.

AUTH-F3 resolves the `MatrixSecurityTests.swift` conflict by retaining F1's executable offline tests and consolidating both lanes on F3's shared Keychain fixture, with F1's archive-failure injection. The 24 platform fixtures, replay tests, decoder checks, and release checklist are included.
