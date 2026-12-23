# Team Space S4 and S5 mobile review

Reviewed a702504e against a624e764 for REQ-TEAMSPACE-SIMPLE-BASE-01.
The owner status decoder now requires all sixteen keys, including nullable
`setupHints`, and requires `isOwner` to be true. It follows the Platform
number and display-name types. Both onboarding methods accept empty or HTML
404 and 503 responses for the legacy channel path. A successful response
still requires JSON and the requested company ID.

Create selects the workspace and router together before starting the bounded
status task. A newer selection, account reset or dismissal invalidates the
task through navigation. The ordinary DM entry points wait for readiness.
Opening requires joined presence and a current positive private CoS binding
for the same company, room and supplied agent. A failed verification or open
keeps a retry destination. Retry uses the onboarding POST and a read-only
binding check. The original invite and channel flows retain their own paths.
The conversation copy now imports its chat module directly.

Local verification covered 928 focused SwiftPM tests, including the frozen
company, purchase, roster, notification and account connection suites. Swift 6
simulator checks used an iOS 26 deployment target, the pinned Matrix Swift
bindings and checksum-verified headers. AppTests were typechecked only.
The new switcher cases cover a missing binding followed by a legacy retry
and a selection change during create. No Xcode project changes, archive,
device execution, CI or release. Live owner greeting and follow-up delivery
still require integrated proof.
