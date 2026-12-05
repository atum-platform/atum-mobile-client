# ROSTER-PREVIEW-EMPTY

December 6, 2026. `REQ-2026-12-05-02` is implemented locally for iOS v1.0.1 from `d7435dff`. The iOS runtime still needs verification before release. The Desktop reference is `atum-desktop#257` at `f3ba3173`.

## Implementation

- The room-list sync service requests 20 timeline events. The roster uses the SDK's contiguous live timeline and searches all loaded items. It reuses the existing message and media mapping, Work learning filter, cleared working-line marker, agent-turns/1.7 parser, and delivery-notice suppression.
- The room-list listener serializes preview changes with its existing room-list read fences. `AtumChat.RosterPreview` keeps one session-local entry per room with the original timestamp and backing IDs, including an SDK-supplied latest edit ID. Room start, membership loss, removal, ignore-list changes and matching redactions expire entries. Rooms with empty history at `m.room.create` still supply the Founder absence check with nil text and empty content.
- The SDK's live timeline updates cover new messages, edits and redacted items. The existing raw message-like subscription covers redactions after limited syncs. The pinned binding provides callback content only. For older redactions with a top-level target, the adapter asks the SDK's typed event loader to resolve the same event by ID.
- `AtumChat.RosterPreviewBackfill` debounces work for 150 ms, admits two rooms at a time, and permits three 20-event pages per loaded timeline. A reset or membership change invalidates the attempt. An SDK call occupies its slot until it returns. Finding a displayable message or reaching the start ends the attempt. Conversation attachment also supplies its actual live timeline and pagination state, for every joined room.
- Session teardown clears the retention map, pending attempts and retained row previews. Home's existing presentation snapshots keep their schema and scope. A live Matrix row can clear a cached preview during partial roster hydration. A preview supplied only by retention is omitted when producing a disk or replacement-session snapshot.

## Verification

- `swift test --package-path ios` passed 1,111 tests with zero failures, including 20 new cases.
- Default and Swift 6 `xcrun swiftc -parse` passed on all changed Swift files. Design lint reported zero new findings. `git diff --check` passed.
- Local verification used the pinned SDK binding signatures and SwiftPM. App-target build and joined-room checks with the SDK, including a legacy redaction after limited sync and an encrypted history backfill, belong to iOS verification.
