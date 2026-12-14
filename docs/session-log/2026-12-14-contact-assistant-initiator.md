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

## 3. Room-opening constraints for Slice B

Verified in `ios/App/LiveAppModel.swift` (`openRoom`, `acceptInvitationAndWait`, `waitForRoom`, `acceptKnownInvites`) and `ios/App/LiveMatrixSession.swift` (`acceptInvite`):

- `acceptKnownInvites` only auto-accepts invites from the signed-in user's own agents or catalog bots — **not** another contact's assistant.
- `LiveMatrixSession.acceptInvite(roomID:)` requires the room to appear in `session.invites` or `session.rooms` before calling `room.join()`.
- A public-agent start never grants company-directory join authority. A successful start must match the selected owner and resolve to a joined, routable Personal chat before dismissal.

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
  - On `.started`: `accepted` switches the card to preparing. Poll every 250 ms for up to 10 s, with a
    fresh 10 s after a single `session.acceptInvite(roomID:)`. Reject Team Space and hidden room types.
  - Unhide the joined room, wait for a non-invite `productRooms()` row with `canOpen` and a Personal
    `RoomRootDestination`, then clear the exit. A group-shaped DM may need a later classification update.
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

## Single-pass review and fix — 2026-12-14

Reviewed `cbd26b97..17b77240`. Bound successful attribution to the selected contact before any
room side effects; enforced the saved-contact MXID grammar and exact URL/body limits. Removed the
company-directory join override and replaced the one-shot row check with the bounded routing wait
above. Recheck the active contact across suspensions; Cancel, save and remove supersede the attempt
immediately, and the list ignores callbacks for a dismissed or replaced card.

Local verification: 106 selected Swift tests and 54 Python tests passed; design lint passed; all 292
app files parsed. Swift 6 iOS 26 Simulator typechecks passed for changed core files and extracted
app regions including the full detail sheet, with stand-ins for host dependencies. A temporary Swift
smoke harness exercised the actual start method and route decision with simulated restricted invites,
reused DM, delayed projection/classification, single join and stale contact/session/account/cancellation.
Built locally only. Live Matrix delivery, swipe dismissal and AX5 rendering still need device acceptance.
