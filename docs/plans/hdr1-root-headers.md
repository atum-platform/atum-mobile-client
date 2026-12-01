# HDR1: one-row root headers and no header ledge

Lane HDR1, 1 Dec 2026. Branch `feat/hdr1-root-headers`, based on
`origin/feat/r17-integration` (release PR #129, which includes LOOK-EDGE and
APPS-CS).

## Owner requests (TestFlight r17a)

1. "Discover and Drive on phone have this problem - search bar and buttons on
   top are awkwardly separated like this ... shouldn't it be similar to Chats
   screen where they are fitted together on one row?" Discover showed the
   balance pill (Φ 104,702) alone on a top row and the full-width Search field
   on its own row below it.
2. "see the weird ledge on header we were talking about here, not just on chat
   but also on Discover (and I imagine other places) as well". When Discover
   scrolled, a hard-edged opaque band sat behind the header (the pinned
   "Featured" section title and the pill). It cut the content in a straight
   line where the system soft Liquid Glass edge belonged.

## Inventory (before HDR1, at the r17 integration base)

### Chats/Home header: the reference pattern

`ios/App/Home/HomeScreen.swift`:

- `homeBody` (was :547) hid the navigation bar (`.toolbar(.hidden, for:
  .navigationBar)`, :570) and stacked `header` above the roster in a
  `VStack`.
- `header` (was :780) is one `HStack`: account face (44), the Kit search field
  `HomeSearchField` (:1513, a `fill-quiet` capsule, 44 pt), the funnel
  (`HomeRosterFilterButton`, 44 glass circle) and the plus (44 glass circle,
  `LiveGlass`, radius 22). Cancel replaces the face and the plus while
  searching. At accessibility sizes the face and plus move to their own row.
- The header painted `.background(ground)` (:812), and the roster `List`
  started below it. Rows stopped at a straight cut under the header and never
  passed beneath it. There was no fade.

### Every screen: header, search and scroll edge

| Screen | Header | Search | Top scroll edge |
| --- | --- | --- | --- |
| Chats (Home root) | custom row, no nav bar (`HomeScreen.swift:780`) | Kit field in the row | none: list below an opaque row |
| Discover/Store root | system bar: connection glyph + balance `ToolbarItem`s (`StoreScreen.swift:73-85`) | `.searchable(.navigationBarDrawer(.automatic))` on the catalog list (`:185`), a second row | `automatic` → hard band, extended over the pinned plain-list section header |
| Settings › Store (pushed) | same `StoreScreen` (`AccountScreen.swift:226`) | same drawer | same |
| Drive root and folders | system bar: "…" `ToolbarItem` (`DriveScreen.swift:145`) | `.searchable(.navigationBarDrawer(.always))` (`:147`), a second row | `automatic` |
| Team Space root | system bar: company switcher leading, view/company menus trailing (`CompanyWorkspaceViews.swift:774-799`) | `.searchable(.navigationBarDrawer(.automatic))` (`:658`) | `automatic` |
| Team Space message search sheet | bar with Close (`TeamSpaceRevampViews.swift:143`) | drawer `.always` (`:139`) | `automatic` |
| Settings/Account | sheet bar, glass check (`RootTabs.swift:72`), connection glyph (`AccountScreen.swift:166`) | none | `automatic` |
| Chat transcript | system bar with face/title principal (`ChatScreen.swift:246`) | in-chat search bar | `.soft` vertical (LOOK-EDGE, `TranscriptView.swift:186`) |
| Chat info panel | sheet bar, Close (`ChatInfoSheet.swift:499`) | none | `automatic` |
| Start chat sheet | sheet bar, Close (`HomeScreen.swift:1627`) | drawer `.always` (`:1622`) | `automatic` |
| Forward picker sheet | sheet bar (`ForwardPicker.swift`) | drawer `.always` (`:144`) | `automatic` |
| Model picker | bar + bottom `safeAreaBar` (`PhoneModelPickerList.swift:221-223`) | none | bottom `.soft`, top `automatic` |
| Assistant routines | bar (`AssistantRoutinesView.swift:172`) | `.searchable` default (`:709`) | `automatic` |
| Media viewer | full-screen media, `toolbarBackground(.hidden)` (`MediaViewer.swift:32`) | none | n/a |
| Room upgrade band | contextual `safeAreaBar(.top)` notice (`ChatActionsHost.swift:87`) | none | inherits |

### Sources of a hard edge or an opaque header band

- **`automatic` scroll edges.** These are the ledge. No scroll view under a
  bar set a style except the transcript and the model picker's bottom. LOOK-EDGE
  verified on the iPhone 18 Pro simulator that the top edge's `automatic`
  resolves to the hard style under the glass bar (a divider and a flat band).
  Store's plain `List` uses the same `automatic`. The owner's Discover
  screenshot shows the hard style, with the band extended down over the pinned
  "Featured" section header.
- **Home's header `.background(ground)`.** This was an opaque row with no fade
  (above).
- **`b4e44fd`.** It set `.hard` on the tab bar's bottom edge and was already
  reverted by `8cbc09b` (PR #124). It is not a current cause. A sweep of
  `scrollEdgeEffectStyle`, `toolbarBackground`, `UINavigationBarAppearance`,
  `UIBarAppearance`, `safeAreaInset`/`safeAreaBar` found no other hard edge.
  The remaining `safeAreaInset(edge: .bottom)` bars are action bars in sheets,
  and the top `safeAreaBar` is the contextual room-upgrade notice.

### Native options (iOS 26 SDK in Xcode 27)

- `.searchable(placement:)`: `.navigationBarDrawer` is always a second row
  under the bar. `.toolbar` on iPhone moves search to the bottom toolbar.
  `.toolbarPrincipal` asks for the bar's principal slot, and the system falls
  back to its own placement where it declines.
- `scrollEdgeEffectStyle(_:for:)` applies to every scroll view in the
  hierarchy. The innermost modifier wins.
- `safeAreaBar(edge:)`: a custom bar that insets the content and takes part
  in the scroll edge effect. Content scrolls beneath it under the soft edge.
  Chat's composer already uses it at the bottom.
- iOS 26 toolbar items draw their own glass. Custom rows use `LiveGlass`
  (`glassEffect(.regular.interactive())`, opaque under Reduce Transparency).

## Decision

- **Adopt Chats' header for Discover and Drive.** Use the same component, Home's
  `HomeSearchField`, now internal with an `identifier`, and the same 44 pt
  glass controls, in one row. Mount it with `safeAreaBar(edge: .top)` and no
  navigation bar at the root. The shared pieces live in `RootTabs.swift`:
  `PhoneRootHeader`, `PhoneRootHeaderGlyph`, `phoneRootHeaderInsets` and
  `PhoneHeaderChrome`. They live there so no project file changes.
- **A pushed copy keeps the system bar,** so Back and the native swipe-back stay.
  This covers a Drive folder and Settings › Store. Their controls stay bar
  items and search asks for `.toolbarPrincipal`, on Back's row. The worst case
  is today's drawer, never "no search".
- **Fix the ledge once, app-wide.** `atumDesign(visual:)` now also sets
  `.scrollEdgeEffectStyle(.soft, for: .vertical)`. It installs the design on the
  tab view (`RootTabs`), the Settings sheet and every other sheet root, so every
  scroll view in the app now gets the system soft edge at the top and bottom. A
  view's own style still wins (the transcript's identical `.soft`). Home's header
  drops its opaque ground and moves into a `safeAreaBar`, so Chats, Discover and
  Drive render the same top edge.
- **Audit, not visuals.** The contrast audit used to rely on the hard band to
  hide scrolled content. It now treats content reaching above a root header
  row (`phone.rootHeader`) or a navigation bar as under the system top scroll
  edge, as the chat's top rule already did. The header's and bars' own
  identified controls are still audited.

## Built

| Screen | Change |
| --- | --- |
| All scroll views | soft top and bottom edges through `atumDesign` (`AtumKitAppSupport.swift`) |
| Chats/Home | header in `safeAreaBar(edge: .top)`, no ground. The roster/no-results/empty switch is one `ZStack`, so the bar attaches once and the field keeps the keyboard when results empty out. Controls, filter and search are unchanged. |
| Discover/Store root | one row: Kit search field (`store.search`), connection glyph in a 44 glass circle (only while offline), balance in a 44 pt glass capsule (`store.balance`, still the top-up button). No nav bar, no drawer. Cancel replaces the controls while searching. |
| Settings › Store | `isRoot: false`: system bar with Back, the balance bar item as before, search via `.toolbarPrincipal` |
| Drive root | one row: Kit search field (`drive.search`) and the "…" (`drive.viewOptions`) in Home's 44 glass circle. No nav bar, no drawer. |
| Drive folder | system bar with Back and the "…" bar item, search via `.toolbarPrincipal` |
| Team Space, sheets, chat info, pickers | soft edges only; headers unchanged |

Tests and audit:

- `TranscriptUITestSupport.isUnderTopScrollEdge` adds the top-edge exclusion
  to `auditIgnoringScrollEdges`. Excluded findings log
  `MEASURE audit.contrast ignored top-edge …`.
- `DriveRevampUITests` finds Drive's root field by `drive.search` and ends
  search with `drive.search.cancel`, as Home's tests do.
- Design-lint baseline: Home has one fewer raw padding. The two moved Home
  values in `RootTabs.swift` carry `design-lint: allow`.

## Verification

- `python3 scripts/design_lint.py` passes (`design lint: OK`).
- `python3 -m unittest tests.test_design_lint tests.test_ios_project_sources
  tests.test_copy_keys_in_pin` ran 24 tests, all OK.
- `xcrun swiftc -parse` passed on every edited Swift file (syntax only).
- `python3 scripts/public_guard.py --base origin/main --head HEAD` exited 0.
- **Local Debug compile: skipped.** `sysctl vm.swapusage` showed 526 MB
  free, below the 1.5 GB floor. No type check or simulator run happened
  locally. The hosted lane check is the first compile.

Lane check (coordinator, after pushing to `wip/hdr1`):

```sh
gh workflow run lane-check.yml --ref main \
  -f ref=wip/hdr1 \
  -f app_tests="AtumKitTests KitGlyphTests StoreCommercePresentationTests HomeSearchControllerTests HomeChatsWave3StateTests DriveShareFileTests" \
  -f swift_filter="DriveFeatureModelTests|DriveArrangementTests|DriveBrowsingTests"
```

On the PR, the UI shards that cover this lane are `HomeShellUITests`
(roster audit and the under-tab-bar capture), `DriveRevampUITests`,
`StoreCommerceUITests`, `HomeSearchM1CaptureUITests` and
`HomeChatsWave3UITests`. `S6SystemUITests` (Store captures) is LOCAL_ONLY.

## Open for the owner and the coordinator

- **Visual check needed on a simulator or TestFlight.** Check Discover and
  Drive's one row, the soft fade under the header on Chats/Discover/Drive, and
  the pinned plain-list section titles ("Featured") floating over the soft edge
  rather than a band.
- **Drive folder and Settings › Store search.** These ask for the bar's
  principal slot. If iOS declines it on iPhone, search stays in today's drawer
  under Back. A folder cannot use the root row without hiding the bar, which
  would lose the native swipe-back.
- **Team Space root has the same two-row shape.** That is the switcher and menus
  in the bar over a search drawer. It was outside this request, and it now has
  the soft edge. Converting it to the one row is a follow-up for the owner to
  confirm.
- **Store's search field.** It is now the Kit field, the same as Chats, not the
  system `UISearchBar`. It is visible while the first load runs, so the row
  does not jump when the catalog lands.

## Follow-up: HDR2

Sheets and covers are separate presentation hierarchies. Fifteen that did not
reinstall `atumDesign` kept the hard edge. HDR2 routes every presentation
through `atumSheet`/`atumFullScreenCover` and sets UIKit scroll views
directly. See [hdr2-ledge-inventory.md](hdr2-ledge-inventory.md).

## Status

These are local commits on `feat/hdr1-root-headers` and have not been pushed.
The order is plan, soft edges with the audit, shared header with Home, then
Discover and Drive. The coordinator pushes to `wip/hdr1` and dispatches the
lane check above.

- 1 Dec (SMALL1): Team Space's root now uses the one row as a coordinator
  decision; see `docs/plans/small1-ux-decisions.md`. Return in the root
  header's field also ends editing now.
