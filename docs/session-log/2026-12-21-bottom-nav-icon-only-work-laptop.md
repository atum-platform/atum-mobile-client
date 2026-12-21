# Bottom nav: icon-only, Work = laptop, Work next to Chats (REQ-MOBILE-WORK-GRAFT-NAV-01, part A), 2026-12-21

Branch `feat/bottom-nav-icon-only-work-laptop` off `a00225a5` (v1.0.34).
Phone only. No version bump, no change to `RedesignGate.releaseFeatures`,
no new strings, no new Swift files (`project.yml` and the Xcode project are
untouched).

Owner ruling, 2026-12-20 20:22 ICT, from the live TestFlight v1.0.34
screenshot: (1) the Work tab is a laptop, not a briefcase; (2) Work sits
right next to Chats, as on the desktop; (3) the mobile bottom bar shows only
icons, with no text underneath.

## What changed

- **Laptop glyph.** `phosphor-map.json` now maps the exported `Laptop` alias
  to Phosphor `laptop` (it was the nearest-computer stand-in `desktop`, from
  before the Kit pin carried a laptop; desktop's own `icons.ts` maps it to
  `laptop`). There is a new `LaptopFilled` alias (`laptop`, fill) for the
  selected state. The vendored subset was refreshed with
  `scripts/generate-phosphor-symbols.py --source … --icons … --revision
  f74105e2…`, pinned to the same atum-desktop revision and Kit export as
  before (SHA-256 `46de5811…`, unchanged). The only additions are the
  `laptop` fill paths and `ph.laptop.fill.symbolset`; `ph.laptop` (Light)
  was already bundled, and the curated count is still 287.
  `AtumGlyph.laptopFilled` is new. Other `AtumGlyph.laptop` callers
  (`AgentPlaceGlyph` for a MacBook, Work/Company Work "on host" chips) now
  draw a real laptop instead of the desktop monitor, which matches the
  desktop. `StoreDesktop` still draws `ph.desktop`.
- **Tab glyphs.** The mapping moved into a small non-generic `RootTabGlyph`
  enum (`RootTabs.swift`) so tests can reach it. `.work` and `.companyWork`
  use laptop Light, or Fill when selected. The legacy `.teamSpace` tab and
  the company settings/cards keep the briefcase.
- **Order.** Personal with Work: `Chats · Work · Drive · Discover`. With the
  centre hero this becomes `Chats · Work · ● · Drive · Discover`, and with
  the trailing mark `… · Discover · ●`. Company space:
  `Chats · [Work] · Board · [Marketplace]`. `CompanySpaceTabs.ids` (the one
  source for the bar, `Router.reconcileCompanyPages` and the legacy page
  strip) now puts Work right after Chat. The legacy
  `Chats · Drive · ● · Discover · Team space` bar is unchanged.
  `RootTabs.body` static declaration order, `RootTabSlot.slotOrder` and
  `Router.Tab.barOrder` agree. The personal and company Work tabs share one
  `if`/`else if` branch because they are mutually exclusive. Without that,
  the `TabView` builder would have 11 children and fail to compile, since
  the limit is 10.
- **Icon-only.** RD-2's drawn names are gone (the `Label` branch,
  `RootBarLayout.showsTitles` / `compactWidth` and the bar-width
  measurement). `RootTabs`' `labelledBar:` parameter is now
  `redesignedBar:`. It keeps exactly one job: `.tabBarMinimizeBehavior(.never)`
  for the redesigned bar (`redesignedBar || markRole != nil`), so beta
  accounts' bars still never minimise. The `RedesignFeature.labelledBar`
  case keeps its name, so the gate, its rollout, and the
  `-AtumScriptedLabelledBar` UI-test flag are unchanged. Spoken names
  (`accessibilityLabel(Text(verbatim: title))`), values, hints, the
  `phone.tab.*` identifiers and Large Content Viewer titles are the same
  as today's icon-only bar.

## Verification (MacBook Air, no `xcodebuild`)

See the commit's handoff table. In summary: `swift test --package-path ios`,
`swiftc -parse -swift-version 6` on every touched Swift file, a focused
iOS 26 simulator Swift 6 typecheck of the extracted `TabView` declaration
(a control with 11 children fails, so the check is real),
`generate-phosphor-symbols.py --check`, `design_lint.py`, `public_guard.py`,
and `unittest discover -s scripts/tests`.

## Needs the build host / device

- App unit tests (`SettingsRouteTests.testPersonalWorkSitsRightAfterChats`,
  `testWorkTabsDrawTheLaptopAndTeamSpaceTheBriefcase`, the updated company
  order test, `KitGlyphTests` for `ph.laptop.fill`) and `RootBarUITests`
  through `xcodebuild` on the Mac mini lane.
- Device pass: the icon-only bar in Personal (Work beta) and in a company
  space with Work; laptop Light/Fill; VoiceOver names; Large Content Viewer
  on a long press; the bar never minimising on scroll for a beta account.
