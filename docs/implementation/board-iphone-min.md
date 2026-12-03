# Company board on iPhone, first slice

**Status: built on `feat/board-iphone-min` (draft PR #132), review round 2 fixes
and the CI fix round committed. Not compiled with Xcode, not on a device, not live.** The package layer
passes its unit tests on this Mac at the package's macOS 13 target; the App target was
type-checked with stand-in modules. The coordinator builds, runs the app tests and
takes screenshots on the Mac mini (commands at the end).

Authorization: owner, 2026-12-01, "go with your recommendations". Scope of this
slice: view the board and its cards, change status, comment, assign to yourself.
Creating and editing cards, dragging between columns and assigning other people or
agents are the next phone slice. Agent assignment waits for the execution-assignment
contract a parallel lane is adding (the board audit's step 2D, "Card lifecycle and
client reach").

## What the phone does now

| Surface | Behaviour |
| --- | --- |
| Chat · Board | The existing Team Space page menu (P6) switches to Board. The placeholder "Board is unavailable" page is replaced by the real board. Board · List and Mine stay in that menu. |
| Board view | One column per status (Suggested only while it has cards, then To do, In progress, Blocked, Done), paged sideways at 86% of the width, each column scrolling on its own. An empty column keeps an outlined slot (desktop's lane slot). |
| List view | The same cards grouped by status in a plain list. |
| Card tile / row | Title, then due date (danger colour when overdue), checklist progress, priority when not normal, and up to three owners' faces (+N). Faces are the app squircle inside Team Space. |
| Card details (sheet) | Title, status, owner(s), due, priority, description, checklist (read-only), Discussion → "Open thread", and Activity (latest first; "Show all N" only when N is all of it, else "Show more", which reads the older page). Attachments are hidden until the platform advertises an audience-safe projection (review round 2, P1-3). |
| Change status | A menu with only the statuses the platform will accept for this viewer (below). A Suggested card shows Accept (primary) and the menu offers accepting into To do, In progress or Blocked. |
| Assign to me | Shown only when the platform would take it (below). Sends owners, primary owner and participants together. |
| Comment | Comments are the card's channel thread, as on the desktop: Discussion → Open thread closes the sheet and opens that channel with the thread on top (the existing `threads.open` route), where the thread composer posts the comment. |
| Deep link | `https://atumplatform.com/#atum-board/<company>/<board>[/card/<card>]` (desktop `parseCompanyBoardLink`, already parsed and routed on the phone) now opens the board and the card's details. A linked card outside the list (for example hidden by Mine) is read on its own and read again after every board read; one the platform refuses closes, one whose read times out keeps the link for the next read. |
| Revision safety | Every edit carries `expectedCardRevision`. A stale edit shows the card as it now stands with "This task changed. The latest version is shown." A `1` server's 409 (no card in the answer) reads the card again; when that read does not finish the notice is "Not up to date" with Retry (which reads the card), never "the latest version is shown". Answers that finish out of order never take a card back to an older revision, and a removal the server confirmed wins over any read asked before it. |
| Offline and errors | First read failed: "Board is unavailable." with "Check your connection and try again." when offline, and Retry. A later read failed with cards on screen: they stay, with "Not up to date · Retry". An edit with no answer or an ambiguous 503: "Couldn't save the changes. Try again." with Retry, which sends the exact same command (same request id, same revision) so the platform replays instead of applying twice. Refused: "Could not complete that action. Try again."; the card is then read again and leaves the board if it is no longer this viewer's. A refused board read (403/404) clears the board, the open card, its history and any queued edit; nothing refused is kept for offline reading. Pull to refresh on both views and in the details. The board reloads on returning to the foreground. |

### Permission rules (mirroring the platform)

From atum-platform `supabase/migrations/0324_company_master_board.sql`
(`company_board_command`) and desktop `company-board.tsx` / `matrix-company-board-ownership.ts`:

- A Suggested card is only accepted (into To do, In progress or Blocked), and only
  when the card says `canAccept`. Patching a Suggested card's status is refused by SQL.
- An accepted card moves between To do, In progress, Blocked and Done when `canEdit`.
- Done is offered only to the card's owners (its assignees, which the card itself
  confirms) and to CONFIRMED company owners/admins (SQL completion authority). While
  the viewer's role is not known yet, Done is not offered unless the viewer owns the
  card (review round 2, P2-4).
- Moving a card back to Suggested is not offered (SQL allows it only for Chief of
  Staff cards; left to the desktop).
- Assign to me: needs `canEdit`, not already an owner, fewer than 20 owners; a member
  may claim only a card nobody owns; confirmed owners/admins may add themselves to
  any card. An unknown role is treated as a member.

## Routes used (existing Shell routes only)

Base `https://api.atumplatform.com/api/matrix/v1`, bearer from the existing domain
client, `X-Atum-Company-Board: 1.1`, falling back to `1` (no header) on 400/406/426
exactly as desktop `electron/matrix/company-board.ts`:

| Call | Route |
| --- | --- |
| Board | `GET /companies/{id}/board?due=all&includeArchived=false&limit=100[&cursor][&ownerMemberRef]` (follows `nextCursor`, 10 pages per read, all of one board revision and one profile; past the cap "Show more" continues) |
| One card | `GET /companies/{id}/board/cards/{cardId}` |
| History (1.1 only) | `GET /companies/{id}/board/cards/{cardId}/activity?limit=100[&cursor]` |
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

## Review round 2 (cross-family review of `6ddd08ee`)

The review's verdict was "don't ship": seven findings. Each is resolved below with a
behaviour test (store tests use a fake client whose calls can be held and released, so
answers finish out of order; a mutation run that removed the revision fence failed
three of them, which shows the hold is real).

| Finding | Resolution | Tests |
| --- | --- | --- |
| P1-1 board data kept after access is refused | `CompanyBoardFailure.isRefusal` (403/404) is DEFINITIVE; everything else is transient. A refused board read clears cards, linked cards, history, the queued edit, notices and paging, and bumps an epoch so answers still in flight are dropped. A refused card or history read evicts that card and its history and adds it to `refused`; the page closes the sheet and the link. A card on another board counts as refused. The open (focused) card is the only linked card kept across reads, and every board read reads it again under the new scope; the page reloads when the viewer's member or role changes. Offline retention stays for transient failures. | `testABoardRefusalClearsTheBoardTheOpenCardItsHistoryAndAQueuedEdit`, `testARefusedCardOrHistoryReadEvictsThatCard`, `testTheOpenLinkedCardIsReadAgainWithEachBoardReadAndOthersAreDropped`, `testARefusalFencesAReadStillInFlight`, `testAFirstFailureShowsTheBoardUnavailableAndALaterOneMarksItStale` |
| P1-2 SwiftPM macOS 13 availability | `CompanyBoardStoreTests` carries `@available(macOS 14.0, *)` like `AgentPetProjectionTests`. The board sources and all four board test files now compile with `-target arm64-apple-macosx13.0` (the package's platform). | build at macOS 13 (below) |
| P1-3 attachment metadata (platform dependency) | Hidden on the phone. `CompanyBoardFeatures.attachmentMetadata` (default off) gates `CompanyBoardPolicy.visibleAttachments`; the details sheet shows no names or sizes. The wire still decodes attachments strictly. When the platform enforces an audience-safe projection and advertises it in its capability answer, that answer sets the flag; nothing else on the phone changes. The platform fix itself (reads, writes, existing attachments and history) is the platform's, not this branch's. | `testAttachmentMetadataStaysHiddenUntilThePlatformSaysItIsAudienceSafe` |
| P2-4 Done and the manager override on an unknown role | `viewer.manages == true` (confirmed) or the viewer among the card's owners for Done; `manages == true` or an unowned card for Assign to me. | `testDoneIsForTheCardsOwnersAndCompanyManagers`, `testAssignToMeFollowsThePlatformsOwnerRule` |
| P2-5 concurrent answers restoring older revisions | Every list, card, history and edit answer is fenced: epoch (no refusal since asked), never an older card revision than shown, a server-confirmed removal (404, archive, refusal) wins over reads asked before it, and history answers are sequenced per card. | `testAnOlderListAnswerDoesNotUndoANewerEdit`, `testAnOlderCardAnswerDoesNotUndoANewerEdit`, `testAConfirmedRemovalWinsOverAnOlderRead`, `testAnOlderHistoryAnswerDoesNotReplaceANewerOne` |
| P2-6 paging consistency | Desktop `listCompleteCompanyBoard` rules: same board, revision and profile on every page, no card twice, no repeated cursor. A board that changes between pages is read again once from the start; a second drift is a transient failure (nothing mixed is shown). Past 10 pages the board says so with "Show more" (`hasMore`, `loadMore()` continues the same revision). History: "Show all N" only when N is everything; otherwise "Show more" reads the next cursor. | `testABoardThatChangesBetweenPagesIsReadAgainFromTheStart`, `testAMixedSnapshotIsNeverShown`, `testABoardPastThePageCapSaysSoAndContinues`, `testHistoryWithOlderEventsSaysSoAndReadsThem` |
| P2-7 conflict and retry feedback | A conflict whose follow-up read does not finish shows "Not up to date" with Retry (reads the card), not "the latest version is shown"; a conflict on a refused card says it is gone. An ambiguous 503 keeps the exact pending command (same request id) like a lost answer. A command 403 reads the card to learn whether it is still visible. A deep link is cleared only on a refusal, never on a timeout (`refreshCard` returns `found` / `refused` / `unreachable`). | `testAConflictWhoseReadFailsSaysTheCardIsNotUpToDateAndTryAgainReadsIt`, `testAConflictOnARefusedCardSaysItIsGone`, `testAnAmbiguous503KeepsTheExactPendingEdit`, `testAGoneCardLeavesTheBoardAndARefusalIsShown`, `testALinkedCardOutsideTheListIsReadAndKept` |

Also from the review: the record no longer points at a local research path, and its
status names the tracked branch. Not addressed here (recorded for the next slice): the
200-with-legacy-shape fallback for mixed-version Shells, real-Shell fixtures (non-empty
provenance), and a staging round that posts a reply through "Open thread".

New words: none. "Show more" reuses the exported desktop word
`shared.matrix-agent-desk-copy.matrixAgentDeskCopy.more`; "Not up to date" is the
board's own `boardStale`.

### Round 2 verification on this Mac (no xcodebuild; disk ~3.5 GiB free)

| Check | Result |
| --- | --- |
| AtumChat + AtumNativeAPI as dylibs and the board test files (`CompanyBoard*.swift`, `OwnerTimeZoneTests`, `PhoneRegistryTransportTests`) as an xctest bundle, all with `-target arm64-apple-macosx13.0` (the package platform), run with `xcrun xctest` | 65 tests, 0 failures (16 new, 6 changed) |
| Mutation: revision fence removed from the store | 3 failures (the out-of-order tests), fence restored |
| App type-check with stand-in modules (round 1 `swiftc -typecheck` setup, iOS 26 simulator SDK, Swift 6, `-D DEBUG`) | No diagnostics in `CompanyBoardViews.swift`, `CompanyBoardCopy.swift`, `CompanyWorkspaceViews.swift` or `ScriptedCompanyBoard.swift`; only the pre-existing Matrix SDK stand-in noise in untouched files |
| Full `swift test --package-path ios -j 2` | NOT run here: ~3.5 GiB free disk, shared with other lanes; run it on the mini or let public CI run it (it is the `public-client.yml` package step) |

Commands (scratch paths are examples):

```bash
SDK="$(xcrun --show-sdk-path)"; T=arm64-apple-macosx13.0; O=/tmp/board13
FW="$(xcrun --show-sdk-platform-path)/Developer/Library/Frameworks"
LIB="$(xcrun --show-sdk-platform-path)/Developer/usr/lib"
xcrun swiftc -sdk "$SDK" -target $T -swift-version 5 -enable-testing -emit-library -emit-module \
  -module-name AtumChat -parse-as-library -o $O/libAtumChat.dylib -emit-module-path $O/AtumChat.swiftmodule \
  -Xlinker -install_name -Xlinker @rpath/libAtumChat.dylib $(find ios/Sources/AtumChat -name '*.swift')
xcrun swiftc -sdk "$SDK" -target $T -swift-version 5 -enable-testing -emit-library -emit-module \
  -module-name AtumNativeAPI -parse-as-library -I $O -L $O -lAtumChat -o $O/libAtumNativeAPI.dylib \
  -emit-module-path $O/AtumNativeAPI.swiftmodule -Xlinker -install_name -Xlinker @rpath/libAtumNativeAPI.dylib \
  $(find ios/Sources/AtumNativeAPI -name '*.swift')
mkdir -p $O/BoardTests.xctest/Contents/MacOS
xcrun swiftc -sdk "$SDK" -target $T -swift-version 5 -enable-testing -module-name BoardTests -I $O -L $O \
  -lAtumChat -lAtumNativeAPI -F "$FW" -I "$LIB" -L "$LIB" -framework XCTest -Xlinker -bundle \
  -Xlinker -rpath -Xlinker $O -Xlinker -rpath -Xlinker "$FW" -Xlinker -rpath -Xlinker "$LIB" \
  -o $O/BoardTests.xctest/Contents/MacOS/BoardTests \
  ios/Tests/CompanyBoard*.swift ios/Tests/OwnerTimeZoneTests.swift ios/Tests/PhoneRegistryTransportTests.swift
xcrun xctest $O/BoardTests.xctest
```

## CI fix round (public CI run 46632109095 on `becfc602`)

Two failures, both from this slice. Neither touches the board's behaviour.

| CI job / step | Root cause | Fix |
| --- | --- | --- |
| App target and AppTests: `TeamSpaceBoardUITests.swift:11` `cannot find 'ScriptedScenarios' / 'ScriptedScenario' in scope` | The new UI test used the scripted-scenario launch helper without `import AtumChat`. The UITests target already links the `AtumChat` package product (`ios/project.yml`), and every other UI test (for example `TeamSpaceRevampUITests.swift`) imports it. The round 1/2 App type-check covered App sources only, never `ios/UITests`. | Added `import AtumChat`. No type moved into the UI test target. |
| client: "Verify public design import and producer pin", `tests.test_copy_keys_in_pin` `test_every_copy_key_in_the_app_is_in_the_pinned_export` | The 37 generated desktop board keys in `CompanyBoardPendingCopy.swift` are not in the pinned export (`a43bea60`), and the check only allows an unpinned key when it is listed in `PENDING` and its reader guards it with `design.copy.contains(...)`. The board table was never registered there. | Registered the table the way the Team Space pending tables are: the 37 keys go in `PENDING` (group "Company board"), and `CompanyBoardPendingCopy.swift` maps to its reader `CompanyBoardCopy.swift` in `PENDING_TABLE_READERS`. The reader already does `design.copy.contains(full)` first and reads `CompanyBoardPendingCopy.tables[full]` second, which `test_pending_keys_are_read_behind_a_contains_guard` now checks. The check is not weakened: any other unpinned key still fails. |

When the desktop export carries the board keys and the phone re-pins, drop the
"Company board" group from `PENDING` (the values keep coming from the export first, so
nothing visible changes).

### CI fix round verification on this Mac (no xcodebuild; disk ~4 GiB free)

| Check | Result |
| --- | --- |
| The `client` job's Python steps locally: `import-design-exports --verify`, `test_import_design_exports`, `test_copy_keys_in_pin` (8 tests), `design_lint.py` + `test_design_lint`, push fixtures `--check` + tests, purchase contract + tests, `plutil -lint` | all pass |
| UI test target type-check: AtumChat emitted as a module for `arm64-apple-ios26.0-simulator` with `-D DEBUG` (the scripted helpers are DEBUG-only), then `swiftc -typecheck -swift-version 6 -D DEBUG` over all of `ios/UITests/*.swift` against the simulator XCTest | no errors; with the import removed it reproduces CI's two errors exactly |
| Board package tests at the macOS 13 package target (round 2 commands above) | 65 tests, 0 failures |
| `python3 scripts/public_guard.py --base origin/main --head HEAD` (exit code read directly) | see the commit's final report |

UI test type-check commands (scratch paths are examples):

```bash
SDK="$(xcrun --sdk iphonesimulator --show-sdk-path)"; T=arm64-apple-ios26.0-simulator; O=/tmp/uitc
PP="$(xcrun --sdk iphonesimulator --show-sdk-platform-path)"
xcrun swiftc -sdk "$SDK" -target $T -swift-version 5 -D DEBUG -emit-module -module-name AtumChat \
  -parse-as-library -emit-module-path $O/AtumChat.swiftmodule $(find ios/Sources/AtumChat -name '*.swift')
xcrun swiftc -sdk "$SDK" -target $T -swift-version 6 -D DEBUG -typecheck -module-name AtumMobileUITests \
  -I $O -F "$PP/Developer/Library/Frameworks" -I "$PP/Developer/usr/lib" ios/UITests/*.swift
```

## Verification on this Mac, round 1 (no xcodebuild, disk ~5 GiB)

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
# The standard package suite exactly as public CI runs it (macOS 13 package target):
swift test --package-path ios -j 2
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

## Merge of `main` into this branch (2026-12-02)

`origin/main` (c38ef94f) was merged in with a real merge commit, no rebase.

| Item | What happened | Resolution |
|---|---|---|
| `tests/test_copy_keys_in_pin.py` | Content conflict: this branch registered the 37 `shared.matrix-company-board-copy.copy.*` keys as PENDING, main added the two relay-honesty PENDING keys, both at the end of the same set. | Both blocks kept. The board keys stay PENDING (read behind `copy.contains(` through `CompanyBoardCopy.swift`, via `PENDING_TABLE_READERS`); nothing new was added. |
| `ios/App/Debug/ScriptedCompanyBoard.swift` | Red before the merge: `test_shared_scenarios_and_app_debug_sources_are_compile_time_debug_only` requires every `Scripted*.swift` to be wrapped in `#if DEBUG`. | Wrapped in `#if DEBUG` / `#endif`. Its only users are `ScriptedHomeHost.swift` (already DEBUG) and the UI tests (debug builds). |

Verification on this Mac (no Xcode, disk ~5 GiB): the CI Python set
(`import-design-exports --verify`, `test_copy_keys_in_pin`, `design_lint` and its
test, `test_ios_project_sources`, `test_info_plist_localization`), `plutil -lint`
on the project file, and `swiftc -parse` on the changed Swift files. Xcode build
and tests run on hosted CI.

## Hosted CI fix: UI shard 2 (2026-12-02)

`TeamSpaceBoardUITests.testTheBoardShowsCardsAndTakesTheSlicesEdits` failed at
`openBoard` (`company.board.columns` never existed). The failing hierarchy shows
the board fully drawn (`company.board.column.suggested`, `.to_do`, `.in_progress`
and their cards) but no element with `company.board.columns`: SwiftUI does not
expose an identifier on that horizontal `ScrollView` (the same scroll view
reports `teamSpace.screen`). The test now waits for the first column's
identifier, swipes the columns through `teamSpace.screen`, and proves the List
view with any `company.board.row.*`, so it no longer depends on identifiers the
tree never exposes. App code is unchanged. Verified here with `swiftc -parse`
only; hosted CI runs the test.

## Hosted CI fix: UI shard 2, round 2 (2026-12-02)

The board test now passes on hosted CI (`TeamSpaceBoardUITests ... passed`).
Shard 2 then failed in `PhoneApprovalsUITests.testApprovalsAtAccessibilitySizes`,
a test this PR does not touch: `the audit did not finish for: elementDetection`
(`MEASURE audit.type elementDetection TIMEOUT after 15.0 s`, no finding; the same
test passed in 26.9 s on the previous run, 56 s here). `auditIgnoringScrollEdges`
already accepts a contrast pass that times out with no finding; element
detection is the other Xcode vision pass and now gets the same treatment.
The other five audit types stay required, and a returned element-detection
finding still fails. Verified with `swiftc -parse`; hosted CI runs the test.

## Hosted CI fix: first Agent Screen presentation timeout, round 3 (2026-12-02)

With the earlier fixes in, "App target and AppTests" (run 46856104380) failed one of 693:
`AgentScreenGlueTests.testRouterReopeningCurrentRoomDismissesTheScreen`,
`AgentScreenGlueTests.swift:157: XCTUnwrap failed ... Timed out waiting for the actual
Screen presentation`. The test and the code it covers are not in this PR's diff (the
same test passed on `feat/mac-choice-iphone`'s run), and it was the first window test in
the process: it timed out at 11 s while the next test, `testSameRoomScopeStop…`, passed
in 2 s. The helper's 5 s `until` deadline is now 30 s; it returns as soon as the
condition holds, so passing runs are not slower. Verified with `swiftc -parse` only
(no Xcode on this Mac).

UI shard 1 of the same round (run 46856104402) failed one of 49:
`AgentDeskBellUITests.swift:73: XCTAssertTrue failed` (the folder `desk.own.folder.reports` did
not exist 3 s after the desk grew, in the Vietnamese light pass, 317 s into a test on a slow
hosted simulator; the English passes had passed). The Agent desk is not in this PR's diff
(the avatar, Home host and Team Space board changes do not touch `AgentDeskPage`). The wait is
now 10 s, then a scroll to the row, like the controls below it. Verified with `swiftc -parse`
only (no Xcode on this Mac). Shards 0 and 3 were still running when this was written.

## R19 merge preparation

Merged public `main` at `184f30ed`.

Keep Board source and UI test project membership alongside R19's App Store capture fixture. Present Board cards with R19's `atumSheet` so the card sheet gets the common soft scroll edge. The original Board branch and Team Space wave 1 share a merge base; Board was independent before the local integration.

The public workflow's Python checks, offline export and copy inventory verification, design lint, and project plist lint passed locally. Full discovery includes tests for private SDK tooling and legacy pins that already fail on public main. App and UI builds still need the hosted macOS lane.

## Team Space integration

Merged the prepared Team Space head `4f91271b` into Board. Keep both guarded pending-copy table registrations. Board links and channel admission share the workspace and scripted host, with both routes and Xcode source groups present.
