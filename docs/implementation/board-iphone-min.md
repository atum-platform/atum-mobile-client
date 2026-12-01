# Company board on iPhone, first slice

**Status: built on `feat/board-iphone-min`, local commits only. Not compiled with
Xcode, not on a device, not live.** The package layer passes its unit tests on this
Mac; the App target was type-checked with stand-in modules. The coordinator builds,
runs the app tests and takes screenshots on the Mac mini (commands at the end).

Authorization: owner, 2026-12-01, "go with your recommendations". Scope of this
slice: view the board and its cards, change status, comment, assign to yourself.
Creating and editing cards, dragging between columns and assigning other people or
agents are the next phone slice. Agent assignment waits for the execution-assignment
contract a parallel lane is adding (audit step 2D,
`_research/company-board-cos-1201/AUDIT.md` §1 "Card lifecycle and client reach").

## What the phone does now

| Surface | Behaviour |
| --- | --- |
| Chat · Board | The existing Team Space page menu (P6) switches to Board. The placeholder "Board is unavailable" page is replaced by the real board. Board · List and Mine stay in that menu. |
| Board view | One column per status (Suggested only while it has cards, then To do, In progress, Blocked, Done), paged sideways at 86% of the width, each column scrolling on its own. An empty column keeps an outlined slot (desktop's lane slot). |
| List view | The same cards grouped by status in a plain list. |
| Card tile / row | Title, then due date (danger colour when overdue), checklist progress, priority when not normal, and up to three owners' faces (+N). Faces are the app squircle inside Team Space. |
| Card details (sheet) | Title, status, owner(s), due, priority, description, checklist (read-only), attachments (name and size), Discussion → "Open thread", and Activity (latest first, "Show all" toggle, desktop's words). |
| Change status | A menu with only the statuses the platform will accept for this viewer (below). A Suggested card shows Accept (primary) and the menu offers accepting into To do, In progress or Blocked. |
| Assign to me | Shown only when the platform would take it (below). Sends owners, primary owner and participants together. |
| Comment | Comments are the card's channel thread, as on the desktop: Discussion → Open thread closes the sheet and opens that channel with the thread on top (the existing `threads.open` route), where the thread composer posts the comment. |
| Deep link | `https://atumplatform.com/#atum-board/<company>/<board>[/card/<card>]` (desktop `parseCompanyBoardLink`, already parsed and routed on the phone) now opens the board and the card's details. A linked card outside the list (for example hidden by Mine) is read on its own; one that is gone closes quietly. |
| Revision safety | Every edit carries `expectedCardRevision`. A stale edit shows the card as it now stands with "This task changed. The latest version is shown." A `1` server's 409 (no card in the answer) reads the card again. |
| Offline and errors | First read failed: "Board is unavailable." with "Check your connection and try again." when offline, and Retry. A later read failed with cards on screen: they stay, with "Not up to date · Retry". An edit with no answer: "Couldn't save the changes. Try again." with Retry, which sends the exact same command (same request id, same revision) so the platform replays instead of applying twice. Refused: "Could not complete that action. Try again."; a card that is gone leaves the board. Pull to refresh on both views and in the details. The board reloads on returning to the foreground. |

### Permission rules (mirroring the platform)

From atum-platform `supabase/migrations/0324_company_master_board.sql`
(`company_board_command`) and desktop `company-board.tsx` / `matrix-company-board-ownership.ts`:

- A Suggested card is only accepted (into To do, In progress or Blocked), and only
  when the card says `canAccept`. Patching a Suggested card's status is refused by SQL.
- An accepted card moves between To do, In progress, Blocked and Done when `canEdit`.
- Done is offered only to the card's owners and to company owners/admins (SQL
  completion authority). While the viewer's role is not known yet the phone offers it
  and lets the platform decide, as the desktop does.
- Moving a card back to Suggested is not offered (SQL allows it only for Chief of
  Staff cards; left to the desktop).
- Assign to me: needs `canEdit`, not already an owner, fewer than 20 owners; a member
  may claim only a card nobody owns, owners/admins may add themselves to any card.

## Routes used (existing Shell routes only)

Base `https://api.atumplatform.com/api/matrix/v1`, bearer from the existing domain
client, `X-Atum-Company-Board: 1.1`, falling back to `1` (no header) on 400/406/426
exactly as desktop `electron/matrix/company-board.ts`:

| Call | Route |
| --- | --- |
| Board | `GET /companies/{id}/board?due=all&includeArchived=false&limit=100[&cursor][&ownerMemberRef]` (follows `nextCursor`, at most 10 pages) |
| One card | `GET /companies/{id}/board/cards/{cardId}` |
| History (1.1 only) | `GET /companies/{id}/board/cards/{cardId}/activity?limit=100` |
| Edit | `POST /companies/{id}/board/commands`: `patch` with `status`, `accept` with `status`, `patch` with `owners`+`primaryOwner`+`participants` |

Not called in this slice: create, title/description/due/priority/project edits,
checklist and attachment edits, archive, undo, search, `/board/revision` polling.

## Code

| Piece | File |
| --- | --- |
| Wire: cards, pages (`CompanyBoardListPage`), history, command encoding and answers, failures, route builder and the approved-URL rule | `ios/Sources/AtumNativeAPI/CompanyBoard.swift` |
| What the board offers (status choices, Assign to me, columns, overdue) | `ios/Sources/AtumNativeAPI/CompanyBoardPolicy.swift` |
| View model (`CompanyBoardStore`, `@Observable`) | `ios/Sources/AtumNativeAPI/CompanyBoardStore.swift` |
| The one client module (`CompanyBoardAPI` on `NativeDomainClient`) | `ios/Sources/AtumNativeAPI/NativeDomainClient+Board.swift` |
| Transport hooks: `response` and `NativeDomainHTTPResponse` internal, `companyURL` internal, board URLs admitted by `CompanyBoardRoute.admits`, the board header allowed only on board routes | `ios/Sources/AtumNativeAPI/NativeDomainClient.swift` |
| Screens | `ios/App/Company/CompanyBoardViews.swift` |
| Words | `ios/App/Company/CompanyBoardCopy.swift`, generated `ios/App/Company/CompanyBoardPendingCopy.swift` (`scripts/generate-board-iphone-copy.py`) |
| Wiring | `CompanyWorkspaceViews.swift` (`TeamSpaceActions.boardClient`, viewer), `CompanyWorkspaceModel.swift` (`boardProvider`), `LiveAppModel.swift`, `AppRoot.swift`; placeholder removed from `CompanySpaceViews.swift` |
| Team Space squircle faces | `ios/Sources/AtumChat/AvatarShape.swift`, `ios/App/DesignSystem/AtumAvatar.swift`: byte-identical to the Team Space wave 1 branch's hunks so the later merge is clean; the board sets `.atumAvatarSurface(.teamSpace)` on its own page and sheet |
| Scripted board for captures (Debug only) | `ios/App/Debug/ScriptedCompanyBoard.swift`, `-AtumScriptedBoard` in `ScriptedHomeHost.swift` |
| Tests | `ios/UITests/TeamSpaceBoardUITests.swift` (scripted board, screenshots), `ios/Tests/CompanyBoardFixture.swift`, `CompanyBoardWireTests.swift` (wire, instants, policy), `CompanyBoardRouteTests.swift` (real transport with a stub protocol), `CompanyBoardStoreTests.swift` (view model with a fake client) |

## Copy

- 37 desktop words from atum-desktop `apps/desktop/shared/matrix-company-board-copy.ts`
  (atum-desktop `f74105e2`), all five locales, generated verbatim into
  `CompanyBoardPendingCopy.swift`. PENDING-COPY: proposed export keys are the desktop
  keys under `shared.matrix-company-board-copy.copy.*`; the export is read first.
- Exported words reused for the same meaning: `desktop.atum.agents.editFailed`,
  `desktop.atum.workspace.capability.actionFailed`, `desktop.atum.appView.rateLimited`,
  `desktop.atum.browser.errorBody`, `desktop.dm.you`, Team Space revamp
  `showAllActivity`/`showLessActivity`.
- PHONE-ONLY, one word: "Assign to me" (vi "Giao cho tôi", ja "自分に割り当て",
  zh "分配给我", zh-Hant "指派給我"). Proposed export key
  `shared.matrix-company-board-copy.copy.assignToMe`. The desktop assigns through its
  owner picker; a copy reviewer should confirm the four translations.

## Decisions (made here, per the no-stall rule)

1. **Comments are the card's thread.** The platform has no comment primitive on
   cards (board 1/1.1 commands are create/patch/checklist/attachment/accept/archive/
   undo); the desktop's comments are the card's channel thread ("Open thread"). The
   phone does the same. A company-wide card with no thread has no comment control,
   as on the desktop. A native card comment would need a Platform contract change
   first (DR-3) and is not invented here.
2. **No optimistic moves.** The card shows a spinner until the platform answers,
   then shows the platform's card. Simpler and honest on a phone; the desktop's
   optimistic move needs rollback machinery the phone does not need yet.
3. **No background revision polling.** The board reads on open, on returning to the
   foreground, on pull to refresh and after the details close. Desktop's foreground
   `/board/revision` polling is a candidate for the next slice.
4. **Suggested back-moves and "Remove me" are not offered** (outside the named scope).
5. **Faces**: the board applies the Team Space squircle itself (same code as the
   wave 1 branch) rather than depending on that unmerged branch.
6. **Scripted host**: with `-AtumScriptedBoard` the scripted company uses a UUID id and
   43-character member refs (needed by the strict board decoding); nothing changes
   without the flag.

## Verification on this Mac (no xcodebuild, disk ~5 GiB)

| Check | Result |
| --- | --- |
| Package tests (`CompanyBoardWireTests`, `CompanyBoardPolicyTests`, `CompanyBoardRouteTests`, `CompanyBoardStoreTests`) plus the existing transport suites `OwnerTimeZoneTests` and `PhoneRegistryTransportTests`, built with `swiftc` as dylibs + an xctest bundle and run with `xcrun xctest` | 49 tests, 0 failures (36 new) |
| App target type-check (`swiftc -typecheck -continue-building-after-errors -swift-version 6 -D DEBUG`) against the iPhoneSimulator 27.2 SDK, target iOS 26.0, package modules emitted as interfaces, empty stand-ins for MatrixRustSDK, Sentry, Textual and AtumVoiceNote | No diagnostics in any file added or edited here except stand-in noise: `ScriptedHomeHost.swift` reports missing `ScriptedRoster`/`ScriptedCast` (AtumChat's `Scripted/` folder was not in the scratch module) and `LiveAppModel.swift` missing Matrix SDK types, both pre-existing. One real finding fixed: the wire page type was renamed `CompanyBoardListPage` so it no longer collides with the App's `CompanyBoardPage` view. |
| `python3 scripts/design_lint.py` | OK (no new drift) |
| `git diff --check` | clean |
| `plutil -lint ios/AtumMobile.xcodeproj/project.pbxproj`; project entries identical to `xcodegen generate` output for the five new files | OK |
| `python3 scripts/public_guard.py --base origin/main --head HEAD` (exit code read directly) | PASS (see final commit) |

The scratch commands (scripts in the lane's scratchpad, not committed):

```bash
# Package: AtumChat and AtumNativeAPI as macOS dylibs, the board tests as an xctest bundle.
xcrun swiftc -sdk "$(xcrun --show-sdk-path)" -target arm64-apple-macosx14.0 -swift-version 5 -enable-testing \
  -emit-library -emit-module -module-name AtumChat -parse-as-library ios/Sources/AtumChat/*.swift ...
xcrun swiftc ... -module-name AtumNativeAPI -lAtumChat ios/Sources/AtumNativeAPI/*.swift
xcrun swiftc ... -framework XCTest -Xlinker -bundle -module-name BoardTests \
  ios/Tests/CompanyBoard*.swift ios/Tests/OwnerTimeZoneTests.swift ios/Tests/PhoneRegistryTransportTests.swift
xcrun xctest BoardTests.xctest
# App: package modules with -emit-module for arm64-apple-ios26.0-simulator, stand-in modules, then
xcrun swiftc -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -target arm64-apple-ios26.0-simulator \
  -swift-version 6 -D DEBUG -module-name AtumMobile -typecheck -continue-building-after-errors ios/App/**/*.swift ...
```

## For the coordinator on the mini

```bash
cd ios
# Package suites (wire, policy, routes, view model):
swift test --filter 'CompanyBoard'
# Neighbouring suites that share the transport and the Team Space policy:
swift test --filter 'CompanyWorkspacePolicy|CompanyInvites|CompanyBoardLink|NativeAuth'
# App build and app tests:
xcodebuild -project AtumMobile.xcodeproj -scheme AtumMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath /tmp/board-iphone-dd build-for-testing
xcodebuild -project AtumMobile.xcodeproj -scheme AtumMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath /tmp/board-iphone-dd test-without-building \
  -only-testing:AtumMobileTests/TeamSpaceDailyTests
# Board screens and the slice's edits on the scripted board (keeps screenshots as attachments):
xcodebuild -project AtumMobile.xcodeproj -scheme AtumMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath /tmp/board-iphone-dd test-without-building \
  -only-testing:AtumMobileUITests/TeamSpaceBoardUITests \
  -only-testing:AtumMobileUITests/TeamSpaceRevampUITests
```

Screens without a server: launch the Debug build in the simulator with
`-AtumScripted home.roster -AtumScriptedBoard`, open Team space, then the page menu
(top right, "Chat") → Board.

1. Board view (columns): Suggested with one Chief of Staff card, To do with three
   cards (one high priority with a due date and 1/3 checklist, one unassigned), In
   progress (overdue, yours), Blocked, Done.
2. Swipe to the next column.
3. Page menu → List, and Mine on (only your cards).
4. Tap "Draft the launch post": details with checklist, description, activity.
5. Tap "Collect three customer quotes" → Assign to me → your face appears.
6. Status menu on any To do card → In progress; it moves column.
7. "Edited elsewhere" → change status: the "This task changed" line, card now In progress.
8. The Suggested card → Accept.
9. Light and dark, and one larger Dynamic Type size.

Device round (needs a staging company with the board on): open a board link from a
Chief of Staff greeting on the phone and confirm the card opens; comment through
"Open thread" on a card created from a channel message and see it on the desktop.

## Open after this slice

- App target not compiled with Xcode here; app-level tests and screenshots on the mini.
- Copy review for the one phone-only word; export repin to carry the 37 pending keys.
- Next slice: create/edit cards, drag between columns, assign others, revision polling,
  search, and agent execution assignment once its contract freezes.
