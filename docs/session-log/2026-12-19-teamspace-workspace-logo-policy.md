# Team Space workspace logo and channel policy on iOS

REQ-TEAMSPACE-WORKSPACE-LOGO-POLICY-01 adds the company logo and "Who can
create channels" to Team Space › Company settings › Workspace for active
owners and admins, matching Production and Desktop 0.20.87.

- Logo: the phone crops the picked photo to a centre square of at most
  512×512 (JPEG, or PNG when it has transparency) off the main actor and
  uploads it to the account's Matrix media. It then sends only the `mxc://`
  URI to `POST /companies/{id}/set-avatar` under `Atum-Company-Wire: 1.8`
  (closed schemaVersion 8). The saved logo appears in the sheet, the header
  and the switcher right away, until the company's rooms catch up. The
  workspace accent then re-reads `/theme` so Match company logo writes against
  the new avatar revision.
- Policy: `GET /companies/{id}/administration` and `POST /companies/{id}/policy`
  under `Atum-Company-Wire: 1.3` (closed schemaVersion 4). The control is drawn
  only after the read answers for an owner or admin. It shows the choice
  straight away and goes back to the saved value if the write is refused. The
  write sends the read's `authorityGeneration`. A conflict or a lost answer
  re-reads the snapshot and never sends the write again.
- Store: entries are kept per company and scoped to (account, client,
  generation). Authority generations only move forward. A slow read refusal
  never removes a saved write, and each company has at most one write in
  flight.

Verification covers the Swift package suite, Swift 6 parsing, a focused
simulator typecheck of the new sections with stand-ins, project registration,
design lint, the locked copy and the public boundary. Live photo picking,
VoiceOver and the full app target still need simulator or device acceptance.
