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
- **The switch only asks.** Flipping the toggle opens the turn-on or turn-off
  confirmation. The turn-off sheet opens with the D6 warning that new messages
  may be saved as soon as turning off begins.
- **Disclosures.** The "How pausing memory works" sheet carries all seven §12
  disclosures. Between them, the turn-on and turn-off sheets carry all seven,
  and each links to "How this works". Tests enforce the lock's §7.2 coverage
  table.
- **Held sends (§9.2).** Each hold reason maps to one dialog. The draft stays
  in the composer, and every dialog ends with Cancel. "Send with memory on"
  appears only where the lock's body offers it: no longer paused, turning back
  on, capability lost, or not available here. It is never offered for an
  unknown status or a newer paused generation. "Send with memory paused"
  (`confirmSendPaused(generation:)`) runs the fresh check again against the
  newer generation. It never sends without that check.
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
  any `.hold` through `ChatMemoryPresentation.hold(.init(reason, turningOn:))`.
- `LiveAppModel`: own one `ChatMemoryStore` per signed-in account, and call
  `beginAccountScope` / `clearAccountScope` on account changes.
- `project.pbxproj`: add the four `ios/App/ChatMemory/*.swift` files to the
  app target.
- Chat details (`ChatInfoSheet`): embed `ChatMemoryDetailsSection` for
  personal assistant rooms.

## Verification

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
