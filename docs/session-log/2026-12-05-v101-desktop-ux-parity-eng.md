# v1.0.1 desktop chat parity engineering

Lane 1 prepares the data for v1.0.1 transcript typing, roster typing, and roster timestamps. Lane 2 owns the SwiftUI presentation and device acceptance.

## Adopt and reuse inventory

References are to the starting tree at `4a0bf163` unless a dependency pin is named.

| Existing primitive | Use in this lane |
| --- | --- |
| `ios/Sources/AtumChat/TypingNames.swift:10`, `:57`, `:72` | Reuse typing order, filtering, and localized one/some/many input. Route every room kind to the transcript and add the desktop compact-name rule. |
| `ios/Sources/AtumChat/TypingNoticePolicy.swift:13`, `:43` | Keep the outgoing draft throttle and pause behavior. |
| `ios/Sources/AtumChat/RosterWorking.swift:23` | Replace assistant-only membership in the working set with live typing state for eligible Home rooms. |
| `ios/Sources/AtumChat/Projection.swift:120`, `:219`, `:271` and `ios/Sources/AtumChat/ChatItem.swift:271` | Keep the synthetic row ID, existing item kind and working-line metadata. Put participant data and the dot flag on the display row. |
| `ios/Sources/AtumChat/RowTime.swift:19` and `ios/Sources/AtumChat/Delivery.swift:168` | Add timestamp eligibility beside the formatter. Reuse the assistant no-answer decision and delivery state. |
| `ios/App/Chat/SDK/TypingController.swift:81`, `:134`, `:150` and `ios/App/Home/HomeAssistantActivity.swift:34` | Replace separate inbound listeners with one adapter. Use asynchronous SDK member lookup for a display name and an avatar in one read. |
| `ios/App/Chat/Stores/ConversationStore.swift:238`, `:1201` and `ios/App/LiveMatrixSession.swift:1949` | Preserve the pet stage's display names and use the existing membership-loss callback to withdraw a detached transcript's activity. |
| `ios/App/Home/HomeScreen.swift:17`, `:134` and `ios/App/AppRoot.swift:515`, `:991` | Attach live roster facts at the established Home model boundary. |
| MatrixRustSDK `b76612d8`, `matrix_sdk_ffi.swift:1627`, `:11436`, `:11724`, `:11841`, `:14353`, `:14762` | The generated Client and RoomList interfaces have no shared typing stream. Adopt room-level typing and sync-only message callbacks, and the account-level ignored-user stream. |

Desktop references are `apps/desktop/src/matrix/typing-indicator.tsx:45`, `apps/desktop/src/matrix/roster-conversations.tsx:1102`, and `apps/desktop/docs/roster-row-time-2026-12-03.md`.

## Engineering contract

- The footer continues to use `Projection.typingRowID` and `AccessibilityID.rowTyping` in every joined chat, including Team Space. Read `ChatRow.typingParticipants`, `typingCompactNames`, `typingAccessibilityLine`, and `showsTypingDots`. Use the first three participants for avatars and the existing typing copy keys for accessibility. An unnamed participant still signals activity and has a nil display name. Its Matrix ID is an identity key.
- The SDK message subscription clears that sender from the current typing list. A subsequent typing update can restore the sender. The message listener reports events delivered by sync, including messages decrypted during sync. The SDK does not replay messages decrypted later through this listener.
- `HomeRow.typing` is optional live state. `compactNames` is populated only for groups, using desktop's two-slot roster format. `HomeRow.isWorking` derives from assistant typing. Home follows all joined assistants it lists and up to 32 other joined chats by recency. The room and account handles end with the watch or session epoch.
- `HomeRow.showsRosterTime(searching:)` checks the timestamp of the displayed message. Stand-in subtitles have no message date. When the cache supplies a previous preview after a delivery notice, it supplies that message's date as well.

Lane 2 can wire the contract into `ChatRowView`, `TypingRow`, `WorkingLineRow`, the composer, and each Home row layout. The app-level state tests cover the Home and conversation adapters. Full Xcode and simulator verification belongs to hosted CI and Lane 2.
