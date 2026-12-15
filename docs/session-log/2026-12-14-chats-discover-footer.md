# 2026-12-14: End-of-Chats Discover row on iOS Home

Request: `REQ-CHATS-DISCOVER-FOOTER-01` (owner, 14 Dec 2026, 18:48 ICT): "at
the end of the chat rows, there should be a Discover button that leads users
to the discover screen - similar to how we have new assistant button at the
end of assistant list".
State: **built, not live.** Branch `feat/ios-chats-discover-footer`; ships with
the next iOS train.

## What changed

- `ios/App/Home/HomeScreen.swift`: the Personal Home roster `List` ends with a
  quiet Discover row (`home.chats.discover`) after the Chats rows: the Phosphor
  compass in the 52 pt avatar column (so the label lines up with the chat
  names), the existing pinned label `desktop.matrixShell.discover`, and a muted
  chevron. Tapping it settles any pending space restore and calls
  `router.select(tab: .store)`, the same entry the tab bar uses.
- `HomeDiscoverFooterPolicy.shows(isCompany:state:sections:)` decides when it
  shows: Personal space only (a company space draws no Discover tab,
  `RootTabs`), a non-empty listed roster, and a loaded state (`.ready` or
  `.empty`). It stays hidden while loading, offline or failed. With no listed
  rows Home draws its empty state, not the list.
- `ios/AppTests/HomeChatsWave2StateTests.swift`: policy coverage for Personal vs
  company, each load state, populated vs assistants-only vs requests-only
  Chats, an empty roster and a roster of only hidden upgrade predecessors.

## Decisions

- **No new copy and no new tokens.** The label, glyph and navigation all reuse
  existing pieces; insets and spacing use `atum.kit.space(_:)`, so
  `scripts/design_lint.py` counts are unchanged.
- **Kept mounted under the full-screen search.** The covered roster is already
  transparent, untouchable and hidden from accessibility while search is open;
  the row also carries `.accessibilityHidden(searchPresented)` like the roster
  cells. Removing it on search would change the list's content under the
  overlay and could move the saved scroll position.
- **Hidden when offline.** Discover's catalog needs the network, so the row only
  invites the tap when the roster has loaded.

## Verification

Run on the MacBook Air without `xcodebuild` (owner rule): `swift test --filter
Home`, a stand-alone iOS 26 simulator Swift 6 typecheck of the new policy and
view code against stubs of the APIs they use, a Swift 6 parse of every
`ios/App` file plus the changed test file, `scripts/design_lint.py`, the
project-source, copy-pin, App Review hygiene, scroll-edge and design-lint
Python suites, and `scripts/public_guard.py --base main`. The new AppTests case
runs in hosted CI (`xcodebuild test`).

## Review fix

Moved the footer test into `HomeChatsWave2StateTests`, which owns the private
`rows` fixture. Its original placement in `PersonHandleBindingTests` left
`rows` out of scope and would break the AppTests build. SwiftPM excludes
AppTests and a syntax parse cannot catch that error. A standalone Swift 6
XCTest run passed using the corrected test and fixture, the Home row fields
and initializer, the roster sections and policy, and the built AtumChat and
AtumNativeAPI modules. No production code changed in review.
