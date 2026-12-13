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
