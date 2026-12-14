# 2026-12-14 — `REQ-A-TALKS-TO-B-BOT-INITIATOR-01` Slice A (Core Wire + Copy)

- **Branch:** `feat/ios-contact-assistant-initiator` (branched from `main@cbd26b97`)
- **Scope:** Slice A (core wire transport, strict request/response decoder, fail-closed error mapping, locked 5-locale copy, SwiftPM unit tests). Slice B UI (`ios/App/Contacts/PersonalContactsViews.swift`, `ios/App/LiveAppModel.swift`, `ios/App/AppRoot.swift`) is owned next by Opus 5.5 in this same worktree.

## 1. Wire Transport & Models (`AtumNativeAPI`)

- **Route allowlist (`ios/Sources/AtumNativeAPI/NativeDomainClient.swift`):**
  - Exact fixed route: `POST https://api.atumplatform.com/api/matrix/v1/public-agents/start`
  - Rejects non-POST methods, query strings, fragments, empty/nil bodies, >8,192 B request bodies, redirects (`redirectRefused`), and stale gates (`isCurrent() == false`).
  - Reuses `NativeDomainClient` OAuth bearer custody, single-flight `401` refresh + terminal rejection reporting, `dispatchGate: isCurrent`, `Content-Type: application/json`, `Accept: application/json`, zero cookies, zero `x-atum-principal`.
- **Types (`ios/Sources/AtumNativeAPI/AssistantReachability.swift`):**
  - `PublicAgentStartState` (`.active`, `.preparing`)
  - `PublicAgentStartRequest(ownerMxid:introNote:)` — validates human MXID (`@local:domain`, rejects `@agent-*` / `@app-*`, whitespace, commas); omits `introNote` when nil/blank.
  - `PublicAgentStartAttribution` (`ownerMxid`, `ownerDisplayName`, `assistantDisplayName`, `kind == "assistant"`).
  - `PublicAgentStartResponse` (`room` validated `!id:domain`, `state`, optional/null `sessionId`, `attribution`, optional Bool `reused` defaulting to `false`).
  - `PublicAgentStartFailure`: `.invalidOwnerMxid`, `.cancelled`, `.unauthorized`, `.notAllowed`, `.noAssistantAvailable`, `.rateLimited(retryAfterSeconds:)`, `.unavailable`, `.network`, `.malformed`.
  - `PublicAgentStartResult`: `.started(PublicAgentStartResponse)` | `.failed(PublicAgentStartFailure)`.
- **Entrypoint (`ios/Sources/AtumNativeAPI/NativeDomainClient+AssistantReachability.swift`):**
  - `PublicAgentStartAPI` protocol & `NativeDomainClient.startContactAssistant(ownerMxid:introNote:isCurrent:) async -> PublicAgentStartResult`
- **Copy bridge (`ios/Sources/AtumNativeAPI/AssistantReachabilityPresentationBridge.swift`):**
  - `PublicAgentStartFailure.copyKey: ContactAssistantInitiatorCopy.Key?` (`nil` for `.cancelled`)
  - `PublicAgentStartFailure.localizedMessage(locale:) -> String?`

## 2. Locked 5-Locale Copy (`ios/Sources/AtumChat/ContactAssistantInitiatorCopy.swift`)

Namespace: `src.matrix.contact-assistant-initiator-copy.copies.` (`en`, `vi`, `ja`, `zh`, `zh-Hant`, NFC-normalized, positional `%1$@`, zero jargon, zero banned App Review terms):

| Key | Args | `en` |
| --- | --- | --- |
| `.messageAssistantAction` | `[]` | `Message assistant` |
| `.messageContactAssistantAccessibility` | `[.text]` | `Message %1$@’s assistant` |
| `.messageContactAssistantSubtitle` | `[.text]` | `Start a chat with %1$@’s assistant` |
| `.openingAssistantChat` | `[]` | `Opening assistant chat…` |
| `.preparingAssistantChat` | `[]` | `Getting this assistant chat ready…` |
| `.errorNotAllowed` | `[]` | `This contact’s assistant isn’t open to messages right now.` |
| `.errorNoAssistantAvailable` | `[]` | `This contact doesn’t have an assistant available to message.` |
| `.errorRateLimited` | `[]` | `Too many requests right now. Try again in a little while.` |
| `.errorUnavailable` | `[]` | `Couldn’t open this assistant chat right now. Try again.` |
| `.errorSignInRequired` | `[]` | `Sign in again to open this assistant chat.` |

## 3. Exact 10-Line `LiveAppModel` Room-Opening Hook for Slice B (Opus 5.5)

Verified in `ios/App/LiveAppModel.swift` (`openRoom`, `acceptInvitationAndWait`, `waitForRoom`, `acceptKnownInvites`) and `ios/App/LiveMatrixSession.swift` (`acceptInvite`):

- `acceptKnownInvites` only auto-accepts invites from the signed-in user's own agents or catalog bots — **not** another contact's assistant.
- `LiveMatrixSession.acceptInvite(roomID:)` requires the room to appear in `session.invites` or `session.rooms` before calling `room.join()`.
- `POST /api/matrix/v1/public-agents/start` creates/reuses the DM and invites the caller; if the room was previously hidden or exited, unhide and clear exit before opening.

Exact hook to add on `LiveAppModel` (and pass through `PersonalContactsActions` in `ios/App/AppRoot.swift`):

```swift
func startContactAssistantChat(ownerMxid: String, isCurrent: @escaping NativeDispatchGate) async -> PublicAgentStartResult {
    guard let client = domainClient, let session = liveMatrix, session.isReady, isCurrent() else { return .failed(.unavailable) }
    let result = await client.startContactAssistant(ownerMxid: ownerMxid, isCurrent: isCurrent)
    guard case let .started(started) = result else { return result }
    if hiddenRooms.unhide(roomID: started.room) { hiddenRoomStore?.save(hiddenRooms) }
    clearPersonalChatExit(started.room)
    guard await waitForJoinedOrInvitedRoom(started.room, session: session, isCurrent: isCurrent) else { return .failed(.unavailable) }
    if !session.rooms.contains(where: { $0.roomID == started.room }) {
        guard await session.acceptInvite(roomID: started.room), await waitForRoom(started.room, session: session) else { return .failed(.unavailable) }
    }
    return .started(started) // Caller closes sheets and calls `actions.openRoom?(started.room)` (`shell.requestRoomOpen`).
}
```

Where `waitForJoinedOrInvitedRoom` polls every 250 ms (up to 10 s, guarded by `liveMatrix === session && !signOutInProgress && isCurrent()`) until `session.rooms.contains(where: { $0.roomID == roomID }) || session.invites.contains(where: { $0.roomID == roomID })`. Once returned `.started(started)`, `PersonalContactDetailSheet` dismisses and triggers `actions.openRoom?(started.room)` (same path as `.messaged(roomID)` in `PersonalContactsViews.swift:184-186`).
