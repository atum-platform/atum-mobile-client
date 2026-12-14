# 2026-12-14 · Company Work M1a review

REQ-SPACE-WORK-SPLIT-01 Phase 2. Local review of `acf9cbe3` on the M1a branch. Core only. App wiring, live service acceptance and delivery remain separate.

## Contract and reuse

- Read both pins from platform revision `9088022b35ee1d8bbff01e07f69f97d55b4df02a`. Recomputed the 171-file Company Work digest in pack order with length prefixes. It matches `ea76cb7fee5e2e4ba2ffccdc61c5922f15fee125c747ab65e9235985fb525ffc`. Mobile API 1.7 pin matches `f57f0aadd8b21dc882939017a75e6d16896e625c445d3d1441f870e653dcb1c4`.
- Compared each of the 126 vendored manifest entries to that revision. The public subset omits 34 device fixtures, 7 door requests, 2 platform responses and 2 vector files. The test now always hashes the subset. Compact tokens in transport tests are assembled in memory.
- Reused NativeAPI.swift:11 for decoding, CompanyWorkspace.swift:165 for roster attribution, PhoneApprovalKeys.swift:9 for signing, and the isolated company profile pattern from CompanyInvites.swift:96. Mobile exposes read, Reply and Deny. The legacy capability calls remain unchanged.

## Corrections

- Check generation, selection, task cancellation and expiry across suspension points, including before installing a minted assertion. List and detail maintain their own verification times. An idle foreground view expires automatically. The assertion cannot roll forward underneath old content.
- Retire rendered content on transport loss. Drop assertions, pending operations and drafts on expiry, revocation and lifecycle wipes. Preserve a recoverable reply draft only for the lifetime of the original access. Never replace a newer edit with an earlier outcome.
- Reuse signed envelopes after ambiguous door results to avoid duplicate dispatch. Treat pruned committed outcomes as unknown. Bind the minted credential to the phone and compare the ticket, destination and authorization before sending text. Reject detail for a different thread or home.

## Verification and handoff

The initial SwiftPM run passed 57 tests under the CompanyWork filter, including 31 existing CompanyWorkspace cases. Added final coverage for independent list/detail ages, foreign home rejection, Deny at expiry and a malformed summary. The final commit gate runs the same SwiftPM filter, design lint and public guard against origin/main, then checks for a clean tree and absence of ios/.build. No changes to the release client, app targets, fixture bytes or public boundary policy. The coordinator owns integration and release checks.
