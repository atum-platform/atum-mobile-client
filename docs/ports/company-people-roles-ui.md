# Team Space People & roles on iOS (`REQ-CONTACT-MANAGEMENT-01` Slice 3B)

Slice 3A (`company-people-roles` v1 wire, `NativeDomainClient+CompanyPeopleRoles`,
`CompanyPeopleRolesStore`) landed the fixed-URL client and the authoritative,
account- and company-fenced store. This note covers the visible Team Space
surfaces built on it.

## Scope

- **Team Space only.** The surface is the company overview's People section
  (`CompanyOverviewSheet`). Nothing here touches Personal Home, Start chat,
  Personal Contacts or the device address book (`Contacts.framework` is not
  imported).
- **Two kinds of fact, kept apart.**
  - Server-authorized and read only: the Team Space membership role (`Owner`,
    `Admin`, `Member`) and channel lead badges. No control on the phone edits
    them.
  - Descriptive: job title and reporting line ("Reports to"). Everyone in the
    Team Space sees them; owners and admins edit them. They grant no
    permission.
- **Keys.** Rows, the person sheet and the editor are keyed by the opaque
  43-character `memberRef` (`CompanyMemberRow.id`). Names, photos and
  `@handle`s come from the existing Team Space roster; channel names come from
  the open company's channel list. A raw `memberRef` or channel ID is never
  drawn: an unnamed member is "someone" (`CompanyCopyKey("someone")`), an
  unknown manager leaves the "Reports to" line out, and a channel the viewer
  cannot see is only counted ("Leads 3 channels").

## Files

| Layer | File | Role |
| --- | --- | --- |
| Pure (AtumNativeAPI) | `ios/Sources/AtumNativeAPI/CompanyPeopleRolesPendingCopy.swift` | 72 keys × 5 locales, generated verbatim from the Neon lock `copy-company-people-roles-v1-20261213.md`; export lookup first; single-pass `{name}` interpolation |
| Pure (AtumNativeAPI) | `ios/Sources/AtumNativeAPI/CompanyPeopleRolesPresentation.swift` | `CompanyPeopleRolesProjection` (surface, rows, search, filter, list phase), `CompanyPeopleRolesScope` (account + company fence) |
| Pure (AtumNativeAPI) | `ios/Sources/AtumNativeAPI/CompanyPeopleRolesEditing.swift` | `CompanyMemberDescriptionEditSession` (tri-state diff, validation, `409` handling), `CompanyPeopleRolesNotice` (failure → copy key), `CompanyPeopleRolesEditing.save` |
| App | `ios/App/Company/CompanyPeopleRolesViews.swift` | Directory list, row, person sheet, owner/admin editor, manager picker |
| App wiring | `CompanySpaceViews.swift` (`CompanyOverviewSheet.peopleRoles`), `CompanyWorkspaceViews.swift` (`TeamSpaceActions.peopleRoles`, sync on company change), `LiveAppModel.swift` (store and `syncCompanyPeopleRoles`), `AppRoot.swift` (actions) | |
| Tests | `ios/Tests/CompanyPeopleRolesPresentationTests.swift` | Copy, surfaces, rows, editor, conflict, fencing, Sol R1 regressions (36 tests) |

## Surfaces (`CompanyPeopleRolesSurface`)

| Store | Surface | Drawn |
| --- | --- | --- |
| Not answered for this company (`!hasConfirmedAvailability`), or `.unavailable` (`404`, flag off) | `.fallbackToLegacy` | The existing `CompanyMembersView`, untouched; the overview row keeps its existing title |
| `.failed(.denied)` (`403`, no longer a member) | `.denied` | "You don't have access to this Team Space" (`deniedTitle`/`deniedBody`) with Try again; no rows, no edit control. The overview's cached member faces and count are hidden for that company too (`CompanyPeopleRosterGate`) |
| Answered, no snapshot, `.failed(...)` | `.failed(notice)` | Load-failed title and body (or the reauth line) with Try again; never an empty list |
| Answered, no snapshot, loading | `.loading` | Spinner with "Loading people & roles…" |
| Complete snapshot | `.directory` | Filter (All · Owners & admins · Channel leads), search, count, rows; the stale line with Try again when the last refresh failed |

A transport error before the first answer never confirms availability, so an
offline first open stays on the legacy list (fail closed). The People screen
draws from the store's existing binding on its first frame
(`CompanyPeopleRolesActions.currentScope`), so a `403` the overview already
learned never flashes the legacy roster.

## Editor (owners and admins only)

- **Edit role details** appears on the person sheet only when
  `viewerCanEditDescriptions` (owner/admin over a complete snapshot). A member
  viewer sees the read-only hint instead.
- **Job title:** one line, sanitized with `CompanyPeopleRolesText.sanitizeTitle`
  (NFC, single spaces, no control/bidi/line-separator characters, at most 160
  Unicode scalars). Blank clears. A live `n/160` count appears within 20 of
  the limit.
- **Reports to:** a searchable picker over the other members, with "No
  manager" first and "Remove manager". Choosing the member themself is refused
  with the locked line.
- **Save** sends the exact tri-state patch against the revision the draft
  started from. Membership role and channel lead are never in the patch.
- **`409`:** the draft is kept and the server's latest title and manager are
  shown under "These role details were updated on another device…".
  - *Use latest* (`conflictUseLatestAction`, `useLatestServerValues`) takes
    the latest values.
  - *Keep my changes* (`conflictKeepMyChangesAction`,
    `keepMyChangesRebasingOnConflict`, then save) rebases onto the latest
    revision. Fields the person changed keep their draft, and untouched fields
    take the latest value, so another device's edit to a field the person did
    not touch is never overwritten.
- **`403` on save** (demoted or removed): the store sets
  `writePermissionRevoked`, so `viewerCanEditDescriptions` is false at once
  (Save off, Edit hidden on reopen), and re-reads the viewer's role. The open
  editor keeps the draft with the denied line until the person closes it.
- **Other failures** (`404`, `429`, `503`, offline, reauth, `400` with a new
  manager) keep the draft and show the locked line. A client swap or sign-in
  renewal in the same account and company (`cancelled`, `unbound`) also keeps
  the editor, the draft and any conflict, with "Couldn't reach…". Only an
  account or company change retires the save and closes the editor.

## Scope fencing

- `LiveAppModel.syncCompanyPeopleRoles()` binds the store to
  `(companyAccountID, domainClient, open company)`. The open company is
  `companyWorkspace.activeCompanyID` unless a leave of it is in flight
  (`leavePending`) or acknowledged before the list refresh drops it
  (`departedCompanies`). The sync runs on account scope begin/clear, on a
  domain-client change, after every company workspace refresh, and through
  `CompanyWorkspaceModel.onActiveCompanyMayChange` on every selection
  (including room routing's `activateCompany`), list read, and leave start,
  finish or failure. A new account or company wipes the cache and fences late
  answers (store generation).
- `CompanyPeopleRolesStore.externalScopeCheck` (set by the app) is checked
  with the store's generation at every dispatch and every adoption, so a read
  or save for a company the app has just switched away from or is leaving
  never goes out or lands, even before the re-bind runs.
- Each sheet captures a `CompanyPeopleRolesScope` (account-scope generation and
  company ID). Every read and save checks `isCompanyPeopleRolesScopeCurrent`
  before sending and after the answer. The person sheet and editor close when
  the scope stops being current; the editor also closes on demotion.

## Not run on the Air

- `xcodebuild` / App target build: the App target is Swift 6 language mode
  and was checked with `swiftc -parse` only. The coordinator builds it on the
  Mac mini.
- Simulator or device QA with `company-people-roles` on and off.
