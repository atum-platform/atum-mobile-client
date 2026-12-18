# Team Space Board on iOS (`X-Atum-Company-Board: 1.1`), 2026-12-18

Turns the Team Space › Board placeholder into a live, interactive native board
for TestFlight v1.0.29 (no version bump here; the captain bumps it). Branch
`feat/teamspace-board-v11` from `main@f0aa720b`, mirroring the Slice T theme
and P-4b Marketplace slices: closed decoders in `AtumNativeAPI`, a per-company
store fenced by account, client and open company, a narrow transport rule,
and one registered app view file.

The phone uses three routes, each with `X-Atum-Company-Board: 1.1`:

- `GET /companies/{id}/board?includeArchived=false&limit=100[&cursor=…]`
- `GET /companies/{id}/board/cards/{cardId}`
- `POST /companies/{id}/board/commands` (create, patch title / description /
  status / priority, accept into to_do / in_progress / blocked, checklist
  toggle / add, archive)

The execution routes (`/board/execution-capability`, `/cards/{id}/executions`)
are not reachable from the phone.

## What changed

- `AtumNativeAPI/CompanyBoard.swift`: closed decoders for the board page, card
  and command result.
  - Card invariants enforced: `accepted == (status != suggested)`, the primary
    owner is one of the owners, owners and participants are unique, `origin`
    matches `createdBy.kind`, and company or channel scope matches the
    conversation and citations. The checklist order is contiguous, and `done`
    holds exactly when `completedBy` and `completedAt` are set. Attachment IDs
    and file keys are unique. UTC timestamps must round-trip.
  - Text limits are counted in UTF-16 units: title 160, description 2,000,
    checklist item 240.
  - Credential-shaped keys (`token`, `leaseToken`, `humanBearer`,
    `claimToken`, …) are refused at any depth.
  - A page holds at most 100 unique cards, and its cursor must match
    `[A-Za-z0-9_-]{1,512}`.
  - A stale-revision answer decodes as `.conflict(currentCard:…)` only when the
    expected and current revisions differ and the card matches.
  - Commands are validated on construction (lowercase UUID command IDs,
    `expectedRevision`) and encode byte-for-byte like the Platform fixtures.
    The protocol's board object is named `CompanyBoardSummary` because
    `CompanyBoardView` (Board · List) already exists.
- `NativeDomainClient`: `companyBoardHTTP`.
  - The board header is allowed only on `board`, `board/commands` and
    `board/cards/{uuid}`. POST with a body is allowed only on `/board/commands`;
    everything else is GET with no body.
  - The page query is exactly `includeArchived=false&limit=100`, plus an
    optional valid cursor.
  - Bearer custody, the single 401 refresh, redirect refusal and
    `NativeDispatchGate` work as on the other company routes. The general
    company transport cannot reach board paths.
  - A 403 or 404 ends the request as `CompanyBoardRefused` as soon as the
    headers arrive. 408, 429, 500, 502, 503 and 504 follow the transport
    failure policy.
- `AtumNativeAPI/CompanyBoardStore.swift`: per-company cache for one account.
  Bind, sign-out and a new client wipe it, and `A → Personal → B` never leaks.
  - A refresh follows cursors up to 10 pages, removes duplicate cards, and
    requires the same `boardId` on every page.
  - A refusal or malformed answer makes the board unavailable. An outage keeps
    the last board with `refreshFailed`.
  - Commands use the cached revision of the open company's card. A command
    still in flight when the account or company changes is dropped.
  - Results merge only newer revisions. Archived cards leave the board and
    keep a revision tombstone, so a late page cannot bring them back. A
    conflict replaces the card with the server's current copy.
- `AtumNativeAPI/CompanyBoardCopy.swift`: the 28 copy-owner strings, verbatim,
  in en, vi, ja, zh-Hans and zh-Hant. Locales are resolved by
  `CompanyMarketplaceCopy`. Cancel and Done reuse the pinned shared keys.
- `LiveAppModel`: `companyBoard` is bound beside the Marketplace (same account,
  client and `botCompanyID` fence). It refreshes when a company opens or
  changes and on every company directory refresh when the same company stays
  open. It is wiped on sign-out.
- `AppRoot` / `CompanyWorkspaceViews`: `TeamSpaceActions.companyBoard` carries
  the store. The Board page gets the workspace members and the thumbnail
  loader, and is keyed by the company ID.
- `App/Company/CompanyBoardViews.swift` (registered in `project.pbxproj`):
  - The toolbar keeps `company.board.toolbar`, `.views`, `.view.board`,
    `.view.list` and `.mine`, and adds a themed `+` button
    (`company.board.create`).
  - Board view: horizontal columns (`company.board.columns`). Suggested shows
    only while it holds a card, then To do, In progress, Blocked, Done. List
    view (`company.board.list`) groups cards by column and supports pull to
    refresh. Mine filters to the viewer's cards. The page shows a loading
    state and empty board / empty Mine states.
  - Card rows show the title, a priority pill (not for normal), the due date,
    checklist progress and owner faces.
  - The detail sheet edits title, description, status and priority. It also
    accepts a Suggested card into To do, toggles and adds checklist items,
    lists attachments (never opened from here) and archives with
    confirmation. It shows conflict and failure notices and runs one command
    at a time.
  - The create sheet has one focused title field. All sheets use
    `.atumSheet`.
  - A deep-linked card opens: it is loaded if missing and the selection is
    cleared if it cannot be read or when the sheet is dismissed.
  - When the Board cannot be read (refusal, malformed answer, initial outage,
    no store) the page keeps `team.boardUnavailable` under
    `company.board.unavailable`. Scripted UI-test hosts pass no store, so
    the existing Board UI tests are unchanged.
- `ios/Tests/Fixtures/company-board-v1.1/`: byte copies of the Platform v1.1
  fixtures plus the v1 command fixtures, with a README recording the source
  digest. `Package.swift` copies them into the test bundle.

No `x-atum-capabilities`, `CompanyList`/`CompanySnapshot`, `MARKETING_VERSION`
or `ios/project.yml` change.

## Verification

- `swift test --package-path ios`: all 4,026 tests passed (AtumDesignTests
  2,148, AtumChatTests 1,666, AtumDriveTests 102, AtumTelemetryTests 50,
  AtumRichTextTests 35, AtumVoiceNoteTests 25). That includes 20 new
  `CompanyBoardTests`:
  - frozen fixture decode, including the page, conflict and applied answers;
  - 31 malformed card edits, plus malformed pages and command answers;
  - exact command encoding against the fixtures, and refused commands,
    including the UTF-16 emoji bound;
  - client routes, header, query, refusals, 503, the dispatch gate, a bad
    cursor and body rules, and that the general transport cannot reach board
    routes;
  - store scope: `A → Personal → B`, account switch, sign-out (a held command
    is dropped) and queued reads;
  - refusal and outage behavior, cursor following, conflict, applied, create,
    archive tombstone, checklist and other-company results, `loadCard`, and
    columns and Mine;
  - copy completeness and verbatim strings;
  - no upload-gate term in the copy, fixtures or new sources. The test reads
    the gate's own `HARD_BANNED`/`WATCH` lists from
    `scripts/verify-app-review-bundle.py`.
- `swiftc -parse -swift-version 6` on every touched Swift file.
- Focused simulator typecheck, in Swift 5 and Swift 6 modes, against the
  installed iOS 27.2 simulator SDK with a 26.0 target: clean.
  - Typechecked app files: `CompanyBoardViews.swift`, the tab strip and
    `CompanyBoardPage` from `CompanySpaceViews.swift`, with the real Kit,
    visual system, `LiveDesign`, avatar, `MatrixFace`, copy tables, theme
    style, motion and sheet helpers.
  - Modules: the real `AtumNativeAPI`, `AtumChat` and `AtumDesign`, built with
    `swift build --triple arm64-apple-ios26.0-simulator`.
  - Stubbed: only `CompanyMemberRow`, `LiveProductRemoteArt`,
    `LiveProductAvatar` and `PeopleNameWords`, because their files need
    MatrixRustSDK.
  - The `AppRoot`, `LiveAppModel` and `TeamSpaceScreen` wiring, which also
    needs MatrixRustSDK, was checked by hand against the store and page
    signatures.
- Python suites: `test_ios_project_sources`, `test_app_review_hygiene`,
  `test_design_lint`, `test_scroll_edge_seam`, `test_copy_keys_in_pin` and
  `test_phosphor_symbols`, plus `scripts/design_lint.py`. No `xcodebuild` on
  the MacBook Air.

## Follow-ups

- Device and visual QA on the release build (Mac mini lane): light and dark, a
  themed company, AX3 Dynamic Type, VoiceOver on the columns, pills and detail
  sheet, and a real stale-revision conflict.
- Not in this slice: due-date editing, owner reassignment, drag between
  columns, and archived cards (`includeArchived=true`).
- Re-generate `ios/Tests/Fixtures/company-board-v1.1/` if the Platform
  contract changes.

## Single-pass review of 881c814d

- The Board host now observes the store and passes the binding generation by
  value. The page, link resolver, pull-to-refresh and both sheets check that
  generation and the displayed company before using a queued action. Create
  opens detail after dismissal. Directory refresh starts the Board read with
  Marketplace and awaits the Board result.
- Each page read owns its cancellation cleanup and tracks cards reconciled
  during that read. An old page cannot remove a concurrent create or link
  result. Later independent pages can still remove cards. Archive revisions
  also fence individual card results. A 403 or 404 on any route hides the
  cached board and retires a pending refresh.
- The client accepts a matching stale revision projection on HTTP 200 or 409.
  The native handler normally returns HTTP 200. A plain 409 error lacks a
  projection and remains a failed command. The draft keeps its original text
  so a refresh cannot turn unchanged text into a patch or silently overwrite
  another member's change. Checklist add uses the current count and a fresh
  item ID. Its field and button reuse the locked placeholder and Create key.
- The focused suite passed all 26 Board tests. New coverage includes channel
  and file citations in both provenance objects, both file versions, instant
  due dates, HTTP conflicts, cancellation, client replacement, simultaneous
  denial and refresh, archive, create and text races. All 13 JSON fixtures
  matched Platform bytes and all 140 translations matched the original brief.
  The six Python suites passed 57 tests. The project parsed with 1,291 unique
  object IDs. Swift 6 simulator typechecking covered the Board views and
  extracted page with package modules and app dependencies. Full app linking,
  interactive VoiceOver and device layout checks remain on the release lane.
