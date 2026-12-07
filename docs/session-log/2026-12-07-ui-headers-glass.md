# UI-HEADERS-GLASS: a Liquid Glass veil under the root headers

7 Dec 2026. `REQ-MOBILE-UI-HEADERS-01`. Branch `feat/v104-ui-headers-glass`,
from `2ec2e082` (v1.0.3 train).

## Owner request

"let's get opus on polishing the UI UX of mobile. For example: I think we
should have some visual separation of the screen header (the sticky bit) with
the rest of the screens? We removed a 'weird ledge' from the headers a while
ago because it was badly done and looks weird, but like liquid glass friendly,
consistent with the rest of the app, I think it's good."

## What the ledge was, and what this must not bring back

HDR1/HDR2 (`docs/plans/hdr1-root-headers.md`, `docs/plans/hdr2-ledge-inventory.md`)
removed iOS 26's **hard** scroll edge: a divider over a flat opaque band that cut
the scrolled content in a straight line. The seam (`atumSoftScrollEdges`,
`atumSheet`, `atumFullScreenCover`) and `tests/test_scroll_edge_seam.py` stay
exactly as they were. Since then the root headers (Chats, Discover, Drive, Team
Space) have drawn nothing behind their row: the only separation is the system
soft edge, which blurs content but lets rows run straight into the search
capsule and the 44 pt glass circles. That is the collision the owner sees.

## Design

One modifier, `PhoneRootHeaderSurface` (`ios/App/Shell/RootTabs.swift`), drawn
behind the header row through `phoneRootHeaderInsets`, which every root header
already calls (Home's header, `PhoneRootHeader` on Discover/Drive/Team Space,
and Team Space's Board row). No call site changed, and every existing
signature (`PhoneRootHeader`, `PhoneHeaderChrome`, `PhoneRootHeaderGlass`,
`PhoneRootHeaderGlyph`, `phoneRootHeaderInsets`) is source-compatible.

- **The page's own ground, translucent.** A vertical gradient of the `ground`
  role from 92 % opacity at the top of the screen (through the status bar) to
  72 % at the row's bottom, then a 16 pt tail (`kit.space(.s4)`) that fades to
  clear on a smoothstep curve.
- **Invisible at rest.** Ground over ground: a list resting at its top shows
  no band, line or tint, so the screen looks exactly as today. The veil only
  appears as content scrolls beneath it, where it lays a calm frosted field
  under the glass controls; rows ghost through and fade instead of colliding.
  This is scroll-reactive without any scroll observation (and without touching
  the Drive/Team Space screens that own their scroll views).
- **No edge anywhere.** No hairline, no material band, no stop: the tail starts
  with a flat slope that meets the body's gentle gradient, so nothing draws a
  straight cut. It deepens the system soft edge (still blurring content), it
  does not replace it. The glass controls now refract a quiet ground field
  rather than busy rows.
- **Light and dark** follow the `ground` role per scheme.
- **Reduce Transparency / Increased Contrast** (the same test as `LiveGlass`):
  the body is solid ground, with the same soft fade below, so content stops
  cleanly under the header without showing through and without a boxed edge.
- **Dynamic Type:** the veil is sized by the row, so Home's two-row
  accessibility header gets a taller veil automatically.
- **Never in the way:** `allowsHitTesting(false)` and `accessibilityHidden(true)`.
  The 16 pt tail stays inside the UI audit's 24 pt top scroll edge pocket
  (`TranscriptUITestSupport.isUnderTopScrollEdge`), so the contrast audit's
  rule for content under the header is unchanged.

### Considered and skipped

- **An always-on hairline** under the header: at rest it is a divider over a
  resting list, which is the ledge. A scroll-reactive one needs each screen's
  scroll offset, which lives in files owned by other lanes; the ground veil gets
  the same "only when scrolled" behaviour for free.
- **A material (`.ultraThinMaterial`) or `.glassEffect` pane** across the header:
  its own tint differs from the ground, so it reads as a band at rest, and
  glass behind glass controls is against the iOS 26 guidance.
- **Pushed screens** keep the system navigation bar and its native soft edge.

## Files

- `ios/App/Shell/RootTabs.swift`: `PhoneRootHeaderSurface`,
  `View.phoneRootHeaderSurface()`, `phoneRootHeaderInsets` applies it; doc
  comments on `PhoneRootHeader` and `PhoneHeaderChrome`.
- `ios/App/Home/HomeScreen.swift`: comment on the header only.
- `tests/test_scroll_edge_seam.py`: one added guard (the veil is the ground,
  reached through the shared insets, honours Reduce Transparency, takes no
  touches or focus, and draws no divider, material, 1 pt line or hard edge).
  No existing assertion changed.

## Verification

| Check | Result |
| --- | --- |
| `xcrun swiftc -parse` and `-swift-version 6 -parse` on both Swift files | OK |
| `python3 scripts/design_lint.py` | OK |
| `python3 -m unittest tests.test_scroll_edge_seam tests.test_design_lint tests.test_ios_project_sources` | 23 tests OK |
| `git diff --check origin/main..HEAD` | clean |
| `sh scripts/pre-push-public origin/main HEAD` | PASS (gitleaks: no leaks) |
| `xcodebuild`, simulator UI tests | not run locally (lane rule); hosted CI is the first compile and runtime proof |

Hosted runs to read: the App target build, and
`HomeShellUITests/testEveryTabSettingsAndAPushedChatKeepTheSoftTopEdge` (the
probe still reads `soft`; the veil does not touch the scroll edge style),
plus the Home roster accessibility audit.

## Open

- **On-device look** in light and dark, with Reduce Transparency on: scroll
  the Chats roster and Discover catalog and check rows fade under the header
  with no band at rest. The opacities (0.92 / 0.72) and the 16 pt tail are the
  two knobs if the owner wants more or less separation.
