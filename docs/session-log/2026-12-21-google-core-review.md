# Google connections and write proposal core

REQ-AGENT-CONTEXT-APPLE-GOOGLE-RELIABILITY-01, Track B core. Local review of
4f73bf1d against the Platform contract at e1cd3fcc. The app presentation,
release metadata, and frozen capability and company contracts are unchanged.

## Wire and store changes

- The standalone registry tolerates additive cloud rows and fields. Reserved
  device plans and device lists stay out of cloud rows. Work bootstrap still
  rejects unknown nested device and model keys. The bootstrap switch is the
  only exhaustive switch on the connection kind.
- Platform returns integer milliseconds for Google authorization expiry and
  connection time. The previous string-only expiry decoder rejected a valid
  connect reply. The client now checks the OAuth v2 endpoint, exact mobile
  callback, UUID operation IDs and revoking receipt. Both Google route families
  use the same cookie-free bounded MAS transport with one gated 401 replay.
- Bind each store to its account before use and reset when the session ends.
  Capture pendingAuthorization.operationId when presenting the web session
  and pass it back to completeCallbackAndRefresh(url:operationId:). A callback
  only triggers a status read. Concurrent mutations are refused and an earlier
  status response cannot undo a disconnect.
- Pass the displayed GoogleWriteProposal to markDelivered, approve and decline.
  Looking up an ID at tap time could submit a newer draft. Unknown or partially
  decoded previews cannot be approved. A late list or delivery conflict cannot
  undo a decision, and a stale action cannot remove a replacement digest.

## Local verification

The 32 focused tests passed. Regression coverage exercises wire requests, nested schema checks, account
changes, conflicting receipts, duplicate taps and delayed responses. The
Swift 6 simulator check targets arm64 iOS 26.0 with SDK 27.2, including the
changed source bodies and extracted app and test registry constructors.
A separate Swift 6 code generation probe reproduces the existing region
isolation diagnostic at MASHTTP.swift line 79 on the unmodified base.
The connect fixture generates its synthetic operation UUID at runtime after
a fixed sample UUID in an assertion triggered the public guard.
Run the package, parsing, simulator typecheck, design lint, Python suites
and public guard on the stacked commit before handoff. UI integration and
live OAuth or proposal actions are outside this core review.
