# 2026-12-13: Personal Contacts UI on iOS (`REQ-CONTACT-MANAGEMENT-01` Slice 2)

- **What changed:** iOS now has visible Personal Contacts. There is a Contacts
  sheet from the Home header and from Start chat's top row. It has search, a
  contact count, stale, empty, loading and failed states, and Add contact
  through the existing people search. A contact card handles save, edit and
  remove, with relationship suggestion chips, inline validation, conflict
  handling, and Message through `openPerson`. One-to-one Personal chats with
  a person get a **Personal contact** section in Chat info. Design and wiring
  are in `docs/ports/personal-contacts-ui.md`.
- **Why:** the owner reported no discoverable access to Contacts on mobile.
  Slice 1 (`atum.contacts/1` wire and store) had landed with no UI.
- **Decisions:**
  - The pure logic is in AtumChat and the wire mapping in a thin AtumNativeAPI
    seam, because AtumChat cannot import AtumNativeAPI. Both run under
    `swift test` on the Air.
  - Entry points stay hidden until Contacts has answered with something other
    than `404`, so the default-off flag never flashes a button. A failed read
    keeps them, and the list then says it could not load.
  - Chat info offers **Save to Contacts** only after a complete book read, so
    a failed read never claims someone is unsaved.
  - A create that hit only a book-revision conflict retries once. A removed
    contact turns the card into a new-contact card that keeps the typed text.
  - The Contacts glyph is the Kit `User`. `HomeDiscoveryPersonRow` became
    internal so Add contact reuses it.
- **Verified:** see the lane report: `swift test` filter, project/seam/hygiene
  unittests, `plutil -lint`, design lint, and `swiftc -parse` on every
  touched App file, plus the public guard.
- **Not run:** App target build (no `xcodebuild` on the Air). The coordinator
  runs it, along with simulator QA of the three entry points with Contacts on
  and off.
- **Next:** a cross-family review of the assembled branch. Then flip
  `ATUM_MATRIX_CONTACTS_ENABLED` for internal accounts and do device QA.

## Review-fix pass (same day, cross-family R1 on `c046245c`)

- **What changed:**
  - The card keeps the contact as loaded (`PersonalContactCardSession.base`).
    It diffs against that copy and fences updates and removes on its revision,
    so a background refresh's newer edit comes back as a `409` and reloads the
    form.
  - An item `404` detaches the card into create mode with the draft intact,
    without re-adopting the stale cached row.
  - Contacts refresh and the open sheets are fenced by the account-scope
    generation and the store owner.
  - `personalContactPeer` requires `hasCreateState`.
  - Entry points need `PersonalContactsStore.hasConfirmedAvailability`, set
    only by a non-`404` service answer, never a transport error, so an
    offline first launch stays hidden.
  - Polish: Home's dismissal handler also closes Contacts; create retries only
    on a book-only conflict; Clear and chip targets are 44 pt.
- **Why:** the review's five P1 and three P2 findings.
- **Verified:**
  - The `swift test` filter: `PersonalContactsPresentationTests` 24,
    `NativePersonalContactsPresentationTests` 18, `PersonalContactsTests` 19,
    all passing.
  - The project, seam and hygiene unittests; `plutil`; design lint;
    `swiftc -parse` on the touched App files; the public guard.
- **Not run:** the App target build (unchanged constraint).
