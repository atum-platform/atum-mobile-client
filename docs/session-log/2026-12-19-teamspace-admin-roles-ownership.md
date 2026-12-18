# Team Space access on iOS 1.0.32

REQ-TEAMSPACE-ADMIN-ROLES-OWNERSHIP-01 gives the owner controls for another
active member in People. The phone uses the dedicated wire 1.3 role change
and atomic transfer routes. A transfer makes the previous owner an admin.
The sheet keeps its confirmation visible after removing the owner controls.

## Review fixes

- The sheet checks live authority again at confirmation. The administration
  client checks both stores' original account and open company at dispatch,
  including after credential renewal. An answer for a company that is no
  longer open can only update its own entry. Changing the account or client
  retires the entire binding.
- A saved change retires any older People read before scheduling a new one.
  The store's generation and read nonce prevent a queued refresh from using
  a replacement client. Ordinary simultaneous reads still share one request.
- A refused owner write retires the rejected roster immediately. A refusal
  can clear the roster without forgetting the highest authority generation.
  Earlier reads at the saved generation cannot undo the write. Mismatched
  owner identities require a fresh roster. No conflict or lost answer is
  replayed.

## Verification

The contract tests use the four frozen Platform v1.3 JSON examples. Regression
tests cover a company switch, an earlier People request, client replacement,
inconsistent ownership, and stale reads after a save or refusal. Local checks
include the Swift package, Swift 6 parsing, simulator typechecks with host
stand-ins for the app, project hygiene, the copy lock, and design and public
boundary checks. The Pause switch UI test waits for a hittable stationary
frame before tapping. Device or simulator execution is still needed for the
scroll interaction, transfer alert, VoiceOver and accessibility text sizes.
