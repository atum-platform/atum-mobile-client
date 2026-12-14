# Personal Contacts UI on iOS (`REQ-CONTACT-MANAGEMENT-01` Slice 2)

Slice 1 (`atum.contacts/1` wire, `NativeDomainClient+PersonalContacts`,
`PersonalContactsStore`) is described in `ios/Tests/Fixtures/contacts-v1/README.md`.
This note covers the visible Personal Contacts surfaces built on it.

## Scope

- **Personal mode only.** No Team Space roles, company membership, guest or
  audience eligibility, or device address book (`Contacts.framework`,
  `AppleSourcesState` and `LiveAppleSourcesService` are never touched).
- **Manual first.** Add contact reuses the existing people search
  (`HomePeopleSearch`: name, exact `@handle`, exact email `CONTACTS-1A`).
  Picking a person opens their card to save. Saving never creates a chat.
  **Message** on a card calls the existing `openPerson`.
- **Keys.** Rows, cards and the chat-info section are keyed by `contactId` and
  the subject's Matrix ID. Names, photos and `@handle`s are display only.

## Files

| Layer | File | Role |
| --- | --- | --- |
| Pure (AtumChat) | `ios/Sources/AtumChat/PersonalContactsPresentation.swift` | `ContactsPendingCopy` (five-locale Neon lock, verbatim), `PersonalContactsListProjection` (phases, stale line, entry visibility), `PersonalContactsFilter` (alias, relationship, note, profile name, verified handle), `PersonalContactsEditor` (create plan or tri-state patch, validation order) |
| Wire seam (AtumNativeAPI) | `ios/Sources/AtumNativeAPI/PersonalContactsEditing.swift` | `PersonalContactText.sanitize` as the editor's sanitizer, `PersonalContactFieldPatch` mapping, `PersonalContactsFailure` → copy key |
| App | `ios/App/Contacts/PersonalContactsViews.swift` | `PersonalContactsListView`, `PersonalContactAddView`, `PersonalContactDetailSheet`, `PersonalContactChatInfoSection` |
| App wiring | `LiveAppModel` (store, lifecycle, `personalContactPeer`, `personalContactProfile`), `AppRoot` (`RootShell.personalContactsActions`), `HomeScreen` (header button, Start chat row, sheet), `ChatInfoSheet` (section) | |

AtumChat sits below AtumNativeAPI in the package graph, so the pure layer has
no wire types. The seam file only adapts the two.

## Entry points

1. **Home header:** a 44 pt glass Contacts button between search and `+`. At
   accessibility sizes it sits on the face-and-plus row. No screen title is
   added, and `RootTabs` is unchanged.
2. **Start chat (`+`):** a **Contacts** row at the top while not searching.
   It closes Start chat and opens the Contacts sheet.
3. **Chat info, one-to-one Personal chat with a person:** a **Personal
   contact** section. It shows the saved name, relationship and note with
   **Edit contact details**, or **Save to Contacts** once the book has been
   read in full. A failed read never claims "not saved". Assistants, app
   bots, groups, Team Space rooms and conversations, private Chief of Staff
   rooms, neutral bot-DM faces and rooms whose `m.room.create` has not
   arrived (`hasCreateState`) are excluded, by both
   `LiveAppModel.personalContactPeer` and the panel.

## Feature flag and states

`ATUM_MATRIX_CONTACTS_ENABLED` is off by default, and then every route
returns `404 not_found`.

- The store is bound in `refreshPersonalContactsQuietly()`. That runs on
  sign-in, on a new domain client, at launch, on pull to refresh and on each
  foreground return. It reads in the background and never blocks launch.
- `personalContactsEntryVisible` requires
  `PersonalContactsStore.hasConfirmedAvailability` and a store that is not
  `.unavailable`. The flag is set only once the Contacts service has answered
  this account with something other than `404`: a `200`/`201`, a `409`,
  `401`/`403`, `429` or `503 unavailable`. A transport error, a cancelled
  request or an unreadable body never sets it, and `bind`, `signOut` and a
  `404` clear it. So an offline first launch stays hidden. Once confirmed, a
  later offline or `503` read keeps the entry points and shows the stale or
  load-failed UI. A phone with Contacts off never flashes a button, an error
  banner or a dead button.
- Account fencing: every quiet refresh is pinned to the
  `accountScopeGeneration` and store owner it was asked for.
  `PersonalContactsActions` carries `accountGeneration` and `isCurrent`. The
  list and the card close when the generation changes, and the card checks
  `isCurrent()` before every store call and after every `await`. Nothing runs
  against a rebound account.
- An open Contacts sheet or card closes itself if the store turns
  `.unavailable`.
- List phases come from `PersonalContactsListProjection.phase`. A failed first
  read shows **Couldn't load contacts** with **Try again**, never the
  empty-book copy. Search-empty and empty book are distinct. The stale line
  and **Refresh** show over a drawn book whenever `store.isStale`.
- `invalidateAppAccount` calls `personalContacts.signOut()` and resets the
  observable flags.

## Card behaviour

- Clear buttons and relationship chips have 44 pt tap targets.
- Fields: Name (`alias`), Relationship (free text, with six suggestion chips
  that only fill the box), and Private note (multiline). Each has a Clear
  control.
- The card's state is a `PersonalContactCardSession`. `base` is the contact
  exactly as the person last loaded it: on open, after a conflict reload, or
  after a save. Every diff, and the `expectedRevision` of each update and
  remove, comes from `base`, never from the store's newer copy. A background
  refresh to a newer revision therefore comes back as a `409` and reloads
  the form. It is never silently overwritten or deleted.
- Save runs `PersonalContactsEditing.plan` (via the session). The first failing field, in form
  order, stops the save with its own line under the field (too long or
  unsupported characters). An unchanged edit says **Make a change before
  saving.**
- A create with no book revision reads the book first. A create retries
  once by itself only on a book-only conflict (`scope == .book`, no
  `current`). A conflict whose `current` is another person is never adopted.
- `409 conflict` with the latest contact shows **updated on another device**
  and reloads the boxes from the store's adopted contact. Without one, or on
  an item `404`, it shows **removed on another device**, and the card
  detaches into a new-contact card that keeps what was typed. It never
  re-adopts the cached row for that person.
- `limit_reached`, `subject_unavailable`, `429`, `401`, and `503` or transport
  errors map to the locked copy (`PersonalContactsEditing.notice`).
- An unavailable subject shows **Account unavailable** and its detail line.
  Message is hidden, and edit and remove still work.
- Remove asks first (`removeConfirmTitle` / `removeConfirmBody`).

## Copy

`ContactsPendingCopy` holds the Neon lock of 13 Dec 2026 verbatim for `en`,
`vi`, `ja`, `zh` and `zh-Hant`, under export keys
`src.matrix.contacts.copy.copies.*`. The app reads the design export first
(`PersonalContactsCopy`), so re-pinning `copy-contract.json` swaps values with
no code change. `count` uses `%d` (the lock's mobile spelling of `{count}`).
Message failure and people-search failure reuse Start chat's existing export
strings (`startFailed`, `searchFailed`).

## Verification

```bash
swift test --package-path ios --filter "PersonalContactsPresentationTests|NativePersonalContactsPresentationTests|PersonalContactsTests"
python3 -m unittest tests/test_ios_project_sources.py tests/test_scroll_edge_seam.py tests/test_app_review_hygiene.py
plutil -lint ios/AtumMobile.xcodeproj/project.pbxproj
python3 scripts/design_lint.py
```

The App target was parse-checked (`swiftc -parse`) but not built in this
lane, because there are no `xcodebuild` runs on the Air. The coordinator's app
build is the type-check of record.

## Deferred

- Contacts tab in Home's full-screen search (desktop parity item).
- Team Space people and roles (Slice 3, separate Platform contract).
- Outbound `0558` email invitations (out of v1).
