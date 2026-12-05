# ROSTER-PREVIEW-EMPTY

December 6, 2026. `REQ-2026-12-05-02` is implemented locally for iOS v1.0.1 from `d7435dff`. The iOS runtime still needs verification before release. The Desktop reference is `atum-desktop#257` at `f3ba3173`.

## Implementation

- The room-list sync service requests 20 timeline events. The roster uses the SDK's contiguous live timeline and searches all loaded items. It reuses the existing message and media mapping, Work learning filter, cleared working-line marker, agent-turns/1.7 parser, and delivery-notice suppression.
- The room-list listener serializes preview changes with its existing room-list read fences. `AtumChat.RosterPreview` keeps one session-local entry per room with the original timestamp and backing IDs, including an SDK-supplied latest edit ID. Room start, membership loss, removal, ignore-list changes and matching redactions expire entries. Rooms with empty history at `m.room.create` still supply the Founder absence check with nil text and empty content.
- The SDK's live timeline updates cover new messages, edits and redacted items. The existing raw message-like subscription covers redactions after limited syncs. The pinned binding provides callback content only. For older redactions with a top-level target, the adapter asks the SDK's typed event loader to resolve the same event by ID.
- `AtumChat.RosterPreviewBackfill` debounces work for 150 ms, admits two rooms at a time, and permits three 20-event pages per loaded timeline. A reset or membership change invalidates the attempt. An SDK call occupies its slot until it returns. Finding a displayable message or reaching the start ends the attempt. Conversation attachment also supplies its actual live timeline and pagination state, for every joined room.
- Session teardown clears the retention map, pending attempts and retained row previews. Home's existing presentation snapshots keep their schema and scope. A live Matrix row can clear a cached preview during partial roster hydration. A preview supplied only by retention is omitted when producing a disk or replacement-session snapshot.

## Verification

- `swift test --package-path ios` passed 2,661 tests with zero failures. The AtumChat target accounted for 1,111 tests.
- Default and Swift 6 `xcrun swiftc -parse` passed on all changed Swift files. Design lint reported zero new findings. `git diff --check` passed.
- Local verification used the pinned SDK binding signatures and SwiftPM. App-target build and joined-room checks with the SDK, including a legacy redaction after limited sync and an encrypted history backfill, belong to iOS verification.

## Neon round 1 follow-up

- Room mutations are acknowledged only in a publication that includes the joined row and its resolved preview. Timeline registration initializes an empty window when the SDK omits an initial reset. A pagination status that reaches room start before the first diff survives that diff.
- An unresolved legacy redaction evicts the room's retained preview and lets normal resolution and backfill run. The adapter records an event ID only when the redaction identifies it.
- The adapter reads room-start and redaction metadata across the window, then decodes preview candidates newest first. It skips older payloads once each candidate category is satisfied, while keeping the existing SDK order, ignore rules, backing edit IDs, and local echo precedence.
- Transient pagination failures become eligible again when sync enters `.running`. Successful pages still count toward the three-page budget for the same timeline. Backfill waits for queue admission and publication through asynchronous continuations.
- App Bot shortcut rows without a loaded Matrix room preserve the disk preview during partial hydration. A suppressed delivery-notice tail preserves the cache-restoration flag when no preview entry is available.

### Follow-up verification

- `swift test --package-path ios` exited 0 with 2,665 passing tests and zero failures across five targets. AtumChat ran 1,115 tests, including four added regression cases for eviction, delivery notices, newest-first selection, and pagination recovery.
- Default and Swift 6 `xcrun swiftc -parse` both exited 0 on the four modified Swift files.
- `python3 scripts/design_lint.py` exited 0 with zero new findings. `git diff --check` exited 0 with no errors.
- The local handoff uses `bash scripts/pre-push-public d7435dff7acb5e4d214b01129e2bccc78c14ba15 HEAD` on the committed candidate. The app target and device scenarios remain for iOS verification.
