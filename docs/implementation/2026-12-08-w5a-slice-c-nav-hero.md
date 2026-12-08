# W5a Slice C: voice capture hero in the bottom nav

`REQ-W5A-NAV-HERO-FABLE-UX-01`, Slice C. Branch `feat/w5a-slice-c-nav-hero` from
`main@46d36983`. Built in parallel with Slices A and B (whole-screen recorder),
which own `ios/App/Capture/*`, `AppRoot.swift`, `LiveAppModel.swift` and the
project file. This slice touches none of them.

Sources: Fable's plan (`plan-mobile-voice-hero-ux-20261208.md`, Part 2 and
Slice C) and Astra's plan review (P1 #5: zero-flash selection interception).

## What changed

| File | Change |
| --- | --- |
| `ios/App/Shell/RootTabs.swift` | Adds the `onVoiceCapture: (() -> Void)? = nil` parameter, the shell-local `RootTabSlot` (`.destination(Router.Tab)` / `.voiceCapture`), the one ordering function `RootTabSlot.slotOrder(showingTeamSpace:showingVoiceHero:)`, `RootTabSelection` (what a bar selection does), `VoiceHeroTap` (one tap, one capture), the hero tab and its icon, and `VoiceHeroTabBarDelegate` (the UIKit refusal). `Router.Tab` and `barOrder` are unchanged. |
| `ios/App/Debug/ScriptedHomeHost.swift` | Wires `onVoiceCapture`. Each tap writes the shell state at that moment (selected tab, all four stack depths, `navigationGeneration`) to the `home-actions.txt` probe. |
| `ios/AppTests/AccountSettingsStateTests.swift` | Unit tests: slot order for all four gate combinations, identifiers, `Router.Tab` stays four destinations; a hero selection never touches `Router`; `VoiceHeroTap` fires once per turn. |
| `ios/UITests/HomeShellUITests.swift` | UI tests for both Team Space gates (see below). |

## Design

- **`Router.Tab` stays destination-only.** The hero is not a tab. Deep links,
  badges, `Router.select(tab:)` and the existing `barOrder` contract are unchanged.
- **One ordered source.** `slotOrder` drives the `TabView`'s `ForEach`, the
  pinned `phone.tab.*` identifiers (`phone.tab.voiceCapture` for the hero),
  and the hero's index for the UIKit refusal. These three can't disagree.
  The identifier pinning still does nothing when the item count differs.
  Because both lists come from the same function, the counts always match.
  - With 4 destinations: `Home · Drive · ● · Store · Team Space` (true centre).
  - With 3 destinations (`TeamSpaceBetaGate.hidden`): `Home · Drive · Store · ●`
    (trailing end-cap). The policy is one line,
    `count.isMultiple(of: 2) ? count / 2 : count` (owner decision OD-1).
  - With no hero (`onVoiceCapture == nil`): exactly `barOrder`, so nothing changes.
- **Zero-flash interception (Astra P1 #5).** When SwiftUI refuses a
  `Binding` write, UIKit's `UITabBarController` can still select the empty tab
  for a frame. The bridge already walks up to that controller to pin
  identifiers. It now also wraps the controller's delegate in
  `VoiceHeroTabBarDelegate`. That wrapper returns `false` from
  `tabBarController(_:shouldSelect:)` and from the iOS 18
  `tabBarController(_:shouldSelectTab:)` for the hero's index, then runs the
  capture. This is UIKit's standard way to make a tab item act as a button. The
  hero is never highlighted, its empty content never shows, and the current tab
  is never re-selected, so no stack pops and Home never scrolls to the top.
  Every other delegate message is forwarded to the delegate SwiftUI installed
  (`responds(to:)` / `forwardingTarget(for:)`). Without a hero, nothing is
  wrapped, and any earlier wrapper is removed.
- **Defense in depth.** The `TabView` selection binding's getter only returns
  `.destination(router.selectedTab)`. If a `.voiceCapture` write ever gets
  through (for example, the wrapper wasn't installed yet), it runs the capture
  without touching `Router`. `VoiceHeroTap` drops a second report of the same
  tap in the same main run-loop turn. The binding path and both UIKit questions
  can't double-fire.
- **Look.** The Kit microphone (`design.symbol("Mic")`, the same mark as
  `VoiceCaptureMicBadge`) sits in on-ink on an ink disc. Both are pre-drawn and
  use original rendering, so the bar never tints the hero as a selected or
  unselected tab. The image is redrawn when the colour scheme changes, so Light
  and Dark both work. The disc is `icon.xl + icon.sm / 2` = 32 pt around an
  `icon.sm` = 16 pt glyph. That is larger than the 24 pt destination glyphs but
  stays inside the bar item's image area, so the glass pill doesn't clip it
  (Astra P2). Fable's 36 pt stays a device check (V-4). If the symbol is
  missing, the bare template glyph is used. The bar stays system-drawn, so
  Liquid Glass, Reduce Transparency, Increased Contrast, the Large Content
  Viewer, and hiding on chat push and swipe-back all come free.
- **Accessibility.** The label is `CaptureCopy.title` ("Voice capture" /
  "Ghi âm nhanh"). The id is `phone.tab.voiceCapture`. There is no badge and no
  value. `TabContent` has no traits modifier, so the UIKit item carries
  `.button` and has `.selected` removed. VoiceOver may still count it as a tab,
  which Fable's plan accepts. No hint key is exported yet, so no hint is shown.
  Slice B owns the new copy.

## Assembly (coordinator)

`AppRoot.swift` compiles unchanged because the parameter defaults to `nil`. To
turn the hero on, add one argument at the `RootTabs(` call site
(`AppRoot.swift:589`):

```swift
teamSpaceGate: teamSpaceGate,
onVoiceCapture: { /* Slice A/B: open the whole-screen recorder, source .in_app */ }
```

## Verification

| Check | Result |
| --- | --- |
| `swift test --package-path ios` | See the commit report. |
| Scratch `swiftc -typecheck`, iOS 26 simulator SDK 27.2, Swift 6 and 5, with and without `DEBUG` | 0 errors, 0 warnings. The real `RootTabs.swift` shell section was checked against thin stubs for the app types and an emitted `AtumChat` module. Also checked: the slot, selection and tap unit tests with XCTest; `ScriptedHomeHost`'s new function and a `RootTabs(...)` call with and without `onVoiceCapture` (the unchanged `AppRoot` shape). The whole `ios/UITests` target was checked with `DEBUG` `AtumChat` (0 diagnostics in `HomeShellUITests`). The full app module needs MatrixRustSDK, so only hosted Xcode can build it. |
| `python3 scripts/design_lint.py` | OK, 0 new findings. |
| Public CI Python checks | All passed. |
| `bash scripts/pre-push-public 46d36983 HEAD` | See the commit report. |

## Hosted evidence still needed

- `HomeShellUITests.testVoiceHeroCentresFourTabsAndCapturesWithoutSelecting` and
  `testVoiceHeroEndCapsThreeTabsWithoutBetaFeatures`. They check: slot order and
  the hero centre; a tap from a scrolled Home (no scroll to top), twice in a row
  (identical probe state, no navigation claim), from Team Space (still selected,
  mention mark intact) and from Store with Home's chat open (the chat is still
  there on return); the hero hiding with the bar on a chat push; one capture
  per tap; and every `phone.tab.*` id resolving.
- The existing tab tests (`testPersonalRosterHeaderAndFourDistinctDestinations`,
  `testRetappingHomeAtRootScrollsRosterToTop`, `testChatsTabReturnKeepsRosterOrOpenChat`,
  `testRosterAccessibilityAudit`) now run with the hero in the bar.
- `AppStoreCaptureUITests.testChats` screenshots now include the trailing hero
  (beta features off).
- Device checks V-4 (the original-rendered disc in the glass bar, Light and
  Dark) and V-5 (no selection flicker), from Fable's plan.
