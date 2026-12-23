# iOS cold send queue and consent review

Reviewed e42222af against 782a82c9 for ATUM-MOBILE-IOS-4. The pinned SDK keeps
room queues in the client's map for the lifetime of the client. The client
subscription registers rooms on Tokio before reporting local echoes. Timeline
construction also subscribes on Tokio, including for threads. The timeline,
Share, and Forward paths await that construction before synchronous access.

An empty queue enabled through a timeline has no local echo. Removing admission
could therefore leave that queue enabled. Any removal now disables all queues
through the SDK before waking admitted, registered IDs. Pure additions still
wake only newly admitted queues. Synchronous calls resolve the IDs reported by
the same client. Global disable cannot recall an already dispatched request.

Membership changes during a restricted wake trigger a fresh local scope read
before enabling queues. A change during expansion supersedes the pending
enablement. Only local reads run on the serialized SDK path. Server reads
stay outside it.

Local verification included 48 focused SwiftPM tests, Swift 6 parsing, and a
standalone queue exercise using a simulated SDK for cold, pending, removed and
concurrently reclassified rooms. The lifecycle and affected XCTest methods
type-checked against the pinned b76612d8 Swift bindings and simulator headers
with stand-ins for app diagnostics. The app tests, including real SDK delivery
after restore and removal with an empty open timeline, still need the iOS lane.
