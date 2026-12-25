# Native seam PR1 integration review

Reviewed the combined changes at `76285700` against `70a7933d` for
REQ-NATIVE-SEAM-CUSTOM-CUT-01. The app and its tests need a Swift 6
compiler pass in addition to the SwiftPM suite. The package does not
compile the app's view builders, Matrix adapters or scripted registry.

The room-look reader now uses the shared HTTP response body and status.
Capture and its tests import the Matrix types they use. The DEBUG phone
registry decodes its simulated replies through the public wire model.
This keeps software keys and fixture construction out of release code.
Explicitly typed consent actions let Swift check the scripted, group and
company thread views while preserving thread-specific consent and bot scope.

Token renewal can replace a Matrix session with one at the same epoch.
The chat dependencies now include the session object's identity in their
cache key. The info panel reads the current notification session and founder
state on each render. Board navigation checks the current Team Space gate.

The pinned SDK polls its Rust upload future without observing Swift task
cancellation. Capture stops waiting on cancellation or after the previous
300-second resource limit. A late ciphertext upload may finish on the
server, but its URL cannot advance the retired delivery. Existing attempt
IDs fence progress and room, encryption and consent checks still precede
the key-bearing send.

Local verification covers the iOS 26 deployment target with Simulator SDK
27.3, package tests, project and copy checks, design lint and public guard.
Isolated probes exercised scripted enrollment and revocation, plus upload
success, timeout, cancellation and late completion. All 461 strings across
16 new tables matched the original Swift text after accounting for the
positional formatting of interpolated values. Device presentation, live
network transfers and TestFlight upgrades still need runtime verification.
