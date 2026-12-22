# Native chat transcript review

REQ-CHAT-NATIVE-ELEMENTX-CUT-50-01, Slice C2. Local review of bb263443 on C1 at 973ffa79.

- Fixed a Swift 6 compile failure in the pending-send predicate. The nested closure referenced an argument it never received.
- Reconcile the bottom or the detached row after self-sizing and inset changes. Report settled geometry even for short rooms with no scroll events. This starts automatic history loading and updates the pager after prepends. A stationary touch no longer defers updates indefinitely. The hold probe checks actual row displacement on the next sample.
- Search and quote jumps detach first. Routed placement waits for a visible, measured match in the current generation. Folding resolves the current item after the layout changes. Dismantling clears visibility and active interactions.
- Key hosted state by row and controller state by conversation. Refresh surviving cells when the theme, look, layout direction, thumbnail loader, presenters or thread values change. Restrict the reserved receipt slot to its owner.
- Scope reply and hold gestures to message content. Exclude nested scrolling, controls and attachments. Recheck the lifted cell before presenting and reset the cell during reuse. Preserve the existing accessibility actions, sheet routing and soft scroll edges.
- Swift 6 parsing and a focused iOS SDK type check passed before commit. The latter used the real chat core and UIKit with stand-ins for unrelated app dependencies. New app tests cover gesture bounds and the hosted receipt height. SwiftPM excludes the app tests. Run the app, chat opening, paging, keyboard, search, fold and gesture suites on the simulator before release to confirm actual UIKit behavior and the zero-point receipt delta.
