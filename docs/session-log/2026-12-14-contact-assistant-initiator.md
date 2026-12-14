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

---

# Slice B — Personal Contacts "Message assistant" UI + `LiveAppModel` wiring (Opus 5.5)

## What changed

- **Pure flow (`ios/Sources/AtumNativeAPI/AssistantReachabilityPresentationBridge.swift`):**
  `ContactAssistantInitiatorFlow` holds the card's state without SwiftUI:
  - `isOffered(subject:ownUserID:isSavedContact:subjectUnavailable:hasAction:)` shows the action only for a
    saved contact whose subject is a valid human MXID (`PublicAgentStartRequest` validation), not the
    signed-in account, not an unavailable subject, and only when the shell wired the closure. Fails closed
    when the own account ID is unknown.
  - Phases `.idle → .opening → .preparing → .idle | .failed(failure)`. `begin(subject:)` returns nil
    while an attempt runs (double-tap guard). Each attempt gets a ticket. `reset()` (dismiss, contact
    switch) makes any late answer `.ignored`, and so does a ticket whose subject is no longer on the card.
    `.cancelled` never shows an error. `statusKey` / `errorKey` map to Neon's locked copy only.
- **`LiveAppModel.startContactAssistantChat(ownerMxid:isCurrent:accepted:)`** (next to `openPerson`):
  - Gate: `accountScopeGeneration` unchanged, `domainClient === client`, `!signOutInProgress`,
    `liveMatrix === session`, caller `isCurrent()`. Rejects an empty or own MXID before the network call.
  - On `.started`: `accepted` (the card switches to "Getting this assistant chat ready…"), unhide room +
    save ledger, `clearPersonalChatExit`, then `waitForRoomOrInvite` (250 ms poll, ≤10 s, fenced). If the room
    is only invited, `session.acceptInvite(roomID:directoryConfirmedConversation: true)` and then `waitForRoom`.
  - Before `.started` it also requires an openable `productRooms()` row (`canOpen`). Without it the card
    would close and nothing would open, so the card shows `errorUnavailable` instead.
  - A broken fence returns `.failed(.cancelled)` (silent). A slow or failed arrival or join returns
    `.failed(.unavailable)` (calm copy).
  - Added `signedInMatrixUserID` (read-only) for the not-self guard.
- **`AppRoot.personalContactsActions`:** passes `messageAssistant` (wraps the model call with
  `isCurrent() && !Task.isCancelled`) and `ownUserID`.
- **`PersonalContactsActions`:** new optional `messageAssistant` closure + `ownUserID` (defaults nil, so
  every other constructor keeps compiling and hides the action).
- **`PersonalContactDetailSheet`:** a `.bordered` full-width secondary button right under the prominent
  **Message** button, in the same header stack, shown only where Message shows (Contacts list, not a
  person chat's info panel, which has no room-open path):
  - Label `messageAssistantAction` with `atum.symbol(.sparkles)` (the glyph Home's invite preview uses
    for "assistant"). Accessibility label `messageContactAssistantAccessibility(displayName)`.
    Identifier `contacts.detail.messageAssistant`. Height ≥ 44 pt. Stacked vertically, so long
    VI/JA strings and AX5 sizes wrap and are never truncated side by side.
  - While in flight: `ProgressView` + `openingAssistantChat` / `preparingAssistantChat`. The button and
    Message are disabled. The form, Cancel and swipe-to-dismiss stay live: the flow uses its own state,
    not `busy`.
  - On a refusal, one muted footnote under the button shows the locked copy
    (`contacts.detail.messageAssistant.error`). No status codes and no `.cancelled` text. The next tap
    or a dismiss clears it.
  - `.onDisappear` and `.onChange(of: request.subject)` cancel the task and `reset()` the flow.
    `.started` → `finish(.messaged(room))` → the list closes and `actions.openRoom` runs (the same path
    as Message).
  - Copy goes through `ContactAssistantInitiatorText`: the pinned export wins when
    `design.copy.contains(key)`, otherwise Neon's locked table (`// PENDING-COPY:` marker).
    `AssistantReachText.atumArgument` changed from private to internal so the helper can reuse it.

## Decisions / risks

- No new files and no `project.pbxproj` edits. The flow lives in an existing SwiftPM source, so it is unit
  tested without the app host.
- The action is hidden on the chat-info card (`showsMessage: false`): that sheet's outcome handler
  doesn't route rooms. Follow-up if wanted there.
- **Acceptance risk (needs a device):** the server-created room's type must not be
  `MobileRoomTypePolicy.isHiddenFromChats`, and the room must classify as an openable roster row.
  The `productRooms` guard turns a mismatch into a calm error rather than a dead tap, but only a real
  end-to-end run against `POST /public-agents/start` proves the happy path.
- `xcodebuild` was not run (MacBook Air rule). The app typecheck below is a verbatim-region stand-in.

## Verification (Slice B)

| Check | Result |
| --- | --- |
| `swift test --package-path ios --filter 'AssistantReachability\|PersonalContacts\|ContactsDiscoveryReachCopy'` (cleanup trap) | PASS, 0 failures; 5 new `testFlow*` cases |
| Swift 6 `-typecheck`, `arm64-apple-ios26.0-simulator`, iPhoneSimulator 27.2 SDK: changed regions verbatim (`ContactAssistantInitiatorText`, card button/flow/modifiers, `startContactAssistantChat` + `waitForRoomOrInvite`, AppRoot closure) against emitted `AtumChat`/`AtumNativeAPI` modules + minimal stubs | PASS, 0 errors / 0 warnings |
| `swiftc -frontend -parse -swift-version 6` on all 292 `ios/App/**/*.swift` | PASS |
| `python3 scripts/design_lint.py` | PASS (no new raw values; pre-existing under-baseline notes only) |
| `python3 -m unittest tests/test_ios_project_sources.py tests/test_copy_keys_in_pin.py tests/test_app_review_hygiene.py tests/test_scroll_edge_seam.py tests/test_design_lint.py` | PASS (54 tests) |
| `python3 scripts/public_guard.py --base main` | PASS (2 commits; no leaks) |
