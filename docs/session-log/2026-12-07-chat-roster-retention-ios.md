# iOS assistant chat continuity, 2026-12-07

REQ-CHAT-DISAPPEAR-ELEMENTX-01 addresses the assistant conversations and
previews that could disappear from Home on the shipped `23622a03` (v1.0.2).
This implementation is verified locally and awaits integration and installed
device verification.

The app still uses the pinned MatrixRustSDK 26.10.15-atum.3-rc3
`RoomListService.allRooms()`, dynamic adapter diffs, membership callbacks,
and Home's viewport subscriptions. The filtered, paged SDK vector continues
to own diff indices and list coverage. The listener keeps already-mapped
joined rooms, redaction and membership watches across window changes.
The session combines those publications with rows already shown from the
SDK cache and downgrades coverage during recovery. An SDK lookup miss
has unknown membership. A leave, kick, or ban has positive evidence and
withdraws the conversation and its preview.

An accepted `/agents` response can be empty or partial, including an item
with no Matrix binding. The display roster retains known metadata across
those responses and transient failures. Raw responses still gate assistant
actions. A retirement receipt, retired status or a nested server retirement
record removes the assistant. Previously confirmed Matrix bindings prevent
an old one-to-one room from reappearing as a person chat. Home reuses the
same snapshot merge for cold hydration and live rendering. The merge
preserves the preview, event identity, and time for the same Matrix room.
Verified, joined upgrade successors use the existing bidirectional upgrade
check and retire the predecessor from the persisted roster.

The retained preview survives a temporary empty vector or timeline reset.
The resolver still walks back on a redaction, and fails closed when an old
preview has no event identity it can check. Signed-out, switched, and revoked
scopes clear their display projections. Old saves are fenced by the snapshot
generation, and a hard Matrix token rejection suspends roster publication.

SwiftPM passed 2,738 tests with zero failures. The Swift 6 room-list reducer
check passed empty reset, paging and confirmed exit. Default and Swift 6
Swift parsing passed for all changed files. Design lint and diff whitespace
checks passed. Xcode Simulator testing is unverified because the Xcode
package graph stalled on Sentry and the host has no installed simulator
runtime. Installed-device verification still needs a real switch across
offline recovery, a populated account, and a confirmed retirement.
