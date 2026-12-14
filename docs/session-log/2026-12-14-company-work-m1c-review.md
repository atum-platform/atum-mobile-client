# Company Work M1c review, 14 December 2026

REQ-SPACE-WORK-SPLIT-01 Phase 2, local review of `f38d508e..c4b1ee15`. The coordinator owns delivery. The capability stays off by default. Read, Reply and Deny are the only mobile actions. Gate G-ACP still excludes Allow once and Answer.

## Findings and changes

- An enrollment change during the first mint could arrive before there was an assertion or draft to invalidate. The store now tracks and cancels signed requests and Door operations on teardown, including the first mint. This reuses Swift task cancellation and the existing Secure Enclave cancellation handler in PhoneApprovalKeys.swift. Generation checks still discard late results. Full resets retire capability and summary reads separately so signer changes cannot mask capability withdrawal.
- Validate the live scene, owner, installation, selected company, current approval model, registration and identity key when resolving the signer. A client replacement retires the previous session. A refresh reporting unchanged enrollment leaves an active draft intact.
- The shell selects the company. A late Work view or summary load cannot take it back. Background and space changes drop the capability map. A fresh successful probe is needed before the entry can reappear. The existing effective page binding resolves an unavailable Work selection to Chat. Missing or stale snapshots still supply an unavailable roster.
- Require canonical Platform URLs before authorization. Keep the existing NativeDomainClient bearer and renewal path and the separate ephemeral Door transport. Match a minted Door origin to the active host before requesting threads. Structured 401 refusals retire the previous grant and drafts without rejecting the OAuth session.

## Local verification

The first focused SwiftPM run passed 91 tests. Added a further regression for structured refusal during a reply and explicit re-probe checks after the first run. The final local gate repeats the CompanyWork and CompanySpacePolicy filter, project and localization tests, project ID check, design lint and public guard against main.

Swift 6 simulator checks target arm64 iOS 26.0 with the installed 27.2 SDK. The focused app check includes all Company Work bodies, shell, workspace, copy, live model and Phone Approval files against the app sources and pinned Matrix SDK. The AppTests check uses an emitted app declaration module and the shared sign-out fixture. UI tests are typechecked separately. The harness uses import stand-ins for unrelated Textual and AtumRichText code and a resource bundle accessor. Hosted Xcode builds, simulator runs and device enrollment remain outside this local check.
