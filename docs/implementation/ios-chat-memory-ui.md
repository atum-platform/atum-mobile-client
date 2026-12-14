# iOS chat memory UI (C2b)

`REQ-AGENT-INCOGNITO-01` / `atum.chat-memory/1`, "Pause memory for this chat".
This adds the UI layer on top of the C2a core (`ios-chat-memory-core.md`). It
is modular: no existing screen, `LiveAppModel`, `AppRoot`, `RootTabs`,
`ChatScreen` or `project.pbxproj` changes here. The coordinator wires the views
in when the PR is assembled.

## Layers

| File | Role |
| --- | --- |
| `ios/Sources/AtumChat/ChatMemoryPendingCopy.swift` | Neon's locked copy (`copy-chat-memory-v1-20261213`), verbatim: 115 keys in 5 locales (575 NFC strings). Export key `src.matrix.chat-memory-copy.copies.<key>`. Single-pass positional formatter (`%N$@`, `%N$lld`). The pinned export wins once `ios/Vendor/AtumDesign` carries a key. |
| `ios/Sources/AtumChat/ChatMemoryPresentation.swift` | Pure, `Sendable`, SwiftUI-free mapping from display state, knowledge-base state, ineligible reason, error code and send-hold reason to copy keys, badge visibility, toggle state, sheets and §9.2 hold actions. |
| `ios/Sources/AtumNativeAPI/ChatMemoryPresentationBridge.swift` | One-to-one mapping of the C2a types (`ChatMemoryRoom`, `ChatMemoryStore`, toggle outcomes, `ChatMemorySendHoldReason`) onto the presentation mirror. AtumNativeAPI imports AtumChat, never the reverse, so the mirror types live nested under `ChatMemoryPresentation`. |
| `ios/App/ChatMemory/ChatMemoryCopyResolver.swift` | `ChatMemoryText`: `LiveDesign`-backed resolver (`design.copy.contains` first, pending table second). Formats the resume time. |
| `ios/App/ChatMemory/ChatMemoryBadgeAndBannerViews.swift` | `ChatMemoryHeaderBadge` (Liquid Glass pill), `ChatMemoryComposerStatusBanner` (waiting line or held-send card), `ChatMemoryMenuActions` (overflow menu). |
| `ios/App/ChatMemory/ChatMemorySettingsSheet.swift` | `ChatMemoryRoomController` (bound to `(accountID, roomID)`), `ChatMemorySettingsSheet`, `ChatMemoryDetailsSection`, `ChatMemoryConfirmSheet` (turn on/off), `ChatMemoryInfoSheet`. All presentations use `.atumSheet`. |
| `ios/App/ChatMemory/ChatMemorySendGuardViews.swift` | `ChatMemorySendHoldCard` (inline) and the `chatMemorySendHold` alert for a held protected send. |

## Rules carried into the UI

- **Badge.** It shows only when the room is eligible, excluded and confirmed,
  its capability is enforced, and no toggle is in flight. It disappears at
  phase 1 of turning off. `ChatMemoryStore.presentsProtectedBadge` requires
  the store's rule and the presentation rule to agree.
- **No early "paused".** In turning on, turning off, unknown or refused, the
  UI never shows the "Memory paused" title, the `badgeActive` chip, or the
  "paused" toggle subtitle.
- **Unknown is unknown.** A timeout or 5xx maps to `errorNetworkUnknown` with
  "Refresh status". It never says the change did not apply. Refresh replays
  the retained toggle with its original request id when one exists.
- **The switch only asks.** The switch reads ON only under the badge rule.
  Applying, resuming and refused states offer a refresh once the PUT finishes.
  A confirmation captures the account, canonical room, direction and generation.
  A change invalidates the open sheet. The PUT uses that captured generation.
  The turn-off sheet leads with the D6 warning that new messages may be saved
  as soon as turning off begins. A later state change hides stale confirmation text.
- **Disclosures.** The "How pausing memory works" sheet carries all seven §12
  disclosures. Between them, the turn-on and turn-off sheets carry all seven,
  and each links to "How this works". Tests enforce the lock's §7.2 coverage
  table.
- **Held sends (§9.2).** Each hold reason maps to one dialog. The draft stays
  in the composer, and every dialog ends with Cancel. "Send with memory on"
  appears only for no longer paused, capability lost, or not available here.
  Resuming ends protection immediately but the server boundary is unsettled
  (§5.1), so the held draft offers Retry check and Cancel. Unknown and newer
  paused generations never offer an ordinary send. The card and alert share
  one `ChatMemoryHeldSend` per decision. It checks for stale options, consumes
  one tap and calls the C2a fresh GET gate for Retry check or Send with memory
  paused. The latter uses the generation just confirmed.
- **Room identity.** `ChatMemoryRoomController.isBound` requires the store to
  serve the same account and a canonical room id. When the room is not bound,
  the controller displays unknown and makes no reads or changes.

## Wiring left to assembly

- `ChatScreen`: put `ChatMemoryHeaderBadge(isShown: controller.showsBadge)` in
  the header, `ChatMemoryMenuActions` in the overflow menu, and
  `chatMemorySettingsSheet` on the screen. Show
  `ChatMemoryComposerStatusBanner` from
  `ChatMemoryPresentation.composerNotice(controller.input)` while a toggle is
  in flight. Show `.checkingStatus` while `authorizeProtectedSend` runs. Route
  a `.hold` through `ChatMemoryHeldSend(store:key:intendedGeneration:reason:)`
  using the original draft's key and intended generation. Retain that instance
  across redraws. Pass it to the banner or bind it to `chatMemorySendHold`.
  Match the callback key and draft before dispatch. Only `.checked(.allow)`
  releases a protected message. Keep `.checked(.hold)` in the composer and
  present the new decision. Only `.sendWithMemoryOn` requests an ordinary send.
  Menu actions open a confirmation from `store.confirmation(for:excluded:)`.
- `LiveAppModel`: own one `ChatMemoryStore` per signed-in account, and call
  `beginAccountScope` / `clearAccountScope` on account changes.
- `project.pbxproj`: add the four `ios/App/ChatMemory/*.swift` files to the
  app target.
- Chat details (`ChatInfoSheet`): embed `ChatMemoryDetailsSection` for
  personal assistant rooms.

## Verification

The C2b review compared every localized value with the copy lock, including NFC,
positional placeholders and prohibited terms. Regression tests exercise stale
room, account and generation confirmations, duplicate taps, rechecking a newer
pause, a resuming response, regressive reads and invalidated ordinary sends.
All 58 chat memory tests passed under complete concurrency checking, as did
the Swift 6 simulator SDK view type-check, parsing, design lint, public guard,
23 scroll-edge and app-review tests, and whitespace checks. The app screen
and actual message dispatch remain assembly work.

### Original builder checks

- `swift test --package-path ios -Xswiftc -strict-concurrency=complete --filter ChatMemory`:
  54 tests passed. These are 27 `ChatMemoryPresentationTests`, 5
  `ChatMemoryPresentationBridgeTests` and the 22 existing C2a tests. The new
  sources produced no warnings.
- `swiftc -parse ios/App/ChatMemory/*.swift`: OK. The four views were also
  type-checked under complete concurrency checking against the iOS 26
  simulator SDK. The check used the package modules and the app's
  `LiveDesign` and `DesignSystem` sources, with zero errors and zero warnings,
  and needed no `xcodebuild`.
- `scripts/design_lint.py`, `scripts/public_guard.py`,
  `tests/test_scroll_edge_seam.py` and `tests/test_app_review_hygiene.py` all
  passed. The last two ran through `python3 -m unittest`, because this host
  has no `pytest`.

## C2c shell review and dispatch

The shell now reserves a protected check on the main actor at the Send tap.
The account epoch, room, intended generation, text, reply or edit target and
staged attachment IDs must still match when the check returns. The banner
accepts a callback only from its retained decision. A retry uses the generation
the owner confirmed. If a PUT reply was lost, Retry can replay that request
and must still obtain a fresh single-room GET before releasing the message.

The native conversation store carries a veto through its existing send queue
and consent checks. A protected item that would lose its authorization in the
ordinary offline queue stays in the composer or is restored. Voice notes keep
the original pause intent by recording URL through transcription consent and
retry. The existing Matrix currentness callback checks it again after upload.
A transport replacement retires old controllers and callbacks while preserving
the same account's unresolved PUT and protection requirement. Account or
installation changes clear the scope.

The protocol's list response is the only capability discovery source in this
client. An empty or unenforced list stops background polling for the binding.
Opening an unadvertised room and sending ordinary messages add no requests.
The four view sources belong only to the app target. The copy table is unchanged.

Local verification covers the chat-memory package tests, project and seam
checks, design lint, Swift parsing and a focused Swift 6 simulator type check
using the package modules and stand-ins for unrelated host dependencies. Full
app compilation and on-device send checks remain integration work.
