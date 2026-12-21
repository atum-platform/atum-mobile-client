# Apple bridge reliability review, 2026-12-21

REQ-AGENT-CONTEXT-APPLE-GOOGLE-RELIABILITY-01, Track A

The internal archive flag accepts YES, true or 1 and still requires account beta features in Release. A Debug launch argument can enable proof runs. An account or installation change detaches the old bridge. Rebinding the same account restores its switches to the authorization fence. The cold-start fallback uses the current account and installation's eligible roster and still requires the encrypted room proof for requests.

The synchronous to-device listener precedes sync. The asynchronous Matrix send listener has a one-second startup budget. A delayed listener can attach only while its epoch is live. During the delay a send may lack an origin hint. The SDK cannot replay those sends. Keep-alive can wait only above the ten-second expiry margin and only for a valid session without a ready successor.

Teardown claims unanswered requests before yielding, revokes access and drains status-only replies concurrently for up to one second total. Saves with uncertain results return outcome_unknown. The sender retains ownership once a normal reply starts. Delivery remains best effort offline. Background presence uses a four-second deadline and the existing idempotent UIKit assertion end path.

Only confirmed ledger persistence produces a save notice. The presenter scopes notices to room and event identity. A ContactsUI approval reuses the admitted query, prioritizes approved matches within the original limit and rechecks room proof, consent, expiry and the active picker. EventKit grant transitions reset an existing store. A nil reminder fetch is a read failure.

Local verification included 75 bridge tests with fake services in an isolated macOS XCTest harness, 16 policy tests and Swift 6 Simulator SDK typechecking of the app changes and both test files in Debug and Release. The harness excludes the live Matrix adapter and UIKit entry points. The release owner still needs device proof of Apple permission dialogs, background expiration and delivery across notification extension sync. No archive or deployment was performed.
