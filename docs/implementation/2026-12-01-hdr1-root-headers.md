# One-row root headers and the soft top edge (iPhone, HDR1)

Owner requests, 1 Dec 2026 (TestFlight r17a): Discover and Drive should fit
search and their buttons on one row as Chats does, and the hard "ledge" behind
headers should go everywhere, not only in chats.

## Behavior

- **Chats, Discover and Drive roots share one header row.** It has no
  navigation bar: the Kit search field (Home's `HomeSearchField`) and the root's
  own 44 pt glass controls sit in a top `safeAreaBar`. Discover shows the
  connection glyph while offline and the Proton balance, which still opens the
  top-up. Drive shows the "…" view options. Cancel replaces the controls while
  searching.
- **Pushed copies keep the system bar and Back.** These are a Drive folder and
  Settings › Store. Search asks for the bar's principal slot and otherwise
  stays in the system's own placement.
- **Every scroll view uses the system soft scroll edge at the top and bottom**
  (`atumDesign`). No header paints an opaque band; content fades beneath the
  bars.

Inventory, root cause, decisions and verification:
[docs/plans/hdr1-root-headers.md](../plans/hdr1-root-headers.md). Audit
change: [docs/ci-ui-tests.md](../ci-ui-tests.md) ("Top scroll edge: soft
everywhere").
