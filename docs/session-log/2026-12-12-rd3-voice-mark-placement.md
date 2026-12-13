# RD-3 placement and tap: the floating voice mark (gated off)

- **Plan:** `docs/plans/2026-12-12-ios-redesign-plan.md` at `73e5fa30`, A4 and RD-3
  (placement and tap only). Lane A (Shell). Built by Claude Opus 5.5
  (implementation sub-agent).
- **Branch:** `t3/ios-rd3-placement-tap`, from `main` `ecd8dee1`,
  fast-forwarded to the assembled RD-1 + RD-2 commit `149764f1` (no merge
  commit), so this slice's base is `149764f1`. **For coordinator assembly:**
  the RD-3 changes are the one commit after `149764f1`; cherry-pick it onto
  the assembled RD-1/RD-2 head.
- **Status:** built-not-live. The gate (`RedesignFeature.floatingMark`) is
  **not** in `RedesignGate.releaseFeatures`, so every live account keeps
  today's hero. It stays off until the hold flow and a device sign-off.

## Evidence this rests on

Spike S1/S1b/S1c (`docs/session-log/2026-12-12-s1-voice-mark-spike.md`, probe
`17f4477e`, never merged), on the iOS 27.0 simulator:
- `TabRole.prominent` draws the detached 62 pt medallion circle; a tap fires
  exactly once through today's refusal (`VoiceHeroTabBarDelegate`); RTL
  mirrors; the label is the capture's ("Ghi âm nhanh"), not "Search"; the
  circle leaves on push, stays away after a cancelled interactive pop, and
  returns on pop.
- `TabRole.search` on iOS 27 stays inline and does not mirror. Nothing on
  iOS 26.x is verified (no 26 runtime on either Mac).

## Native first

| Need | Native API used | Custom code |
|---|---|---|
| Detached trailing circle | SwiftUI `Tab(value:role:content:label:)` with `TabRole.prominent` (`anyAppleOS 27.0`; Apple: "a separate, trailing position") | none |
| Tap = action, never selection | Today's `VoiceHeroTabBarDelegate` refusal and `VoiceHeroTap` guard, unchanged | none |
| Hide on push, RTL, Large Content Viewer, lens | The system tab bar, unchanged | none |
| SDK/OS gate | `#if compiler(>=6.4)` + `#available(iOS 27.0, *)` (the spike's verified shape) | `VoiceMarkRole.prominent`, 6 lines |

Reused from the spike: only the role selection (`heroRole`) and the "declare
the hero last" idea. The debug host, the hold recogniser, the chooser, the nav
probe and the spike suite were **not** copied.

## What changed

| File | Change |
|---|---|
| `ios/Sources/AtumChat/RedesignGate.swift` | `RedesignFeature.floatingMark` (client-only, personal space only per A10, not in `releaseFeatures`). Pure `VoiceMarkPlacement` (`.hero` / `.trailing`): trailing only with the gate on **and** the prominent role available; `index(destinationCount:)` holds today's centre/end-cap rule and the trailing slot. |
| `ios/App/Shell/RootTabs.swift` | `floatingMark: Bool = false` input. With a mark role the hero is declared last as `voiceMarkTab(role:)` (same content, label, identifier, artwork, refusal); otherwise the `if` chain is today's. `RootTabSlot.slotOrder(…, placement:)` (default `.hero`) so the bridge's identifiers and refusal index follow the drawn order. `VoiceMarkRole.prominent`. `.tabBarMinimizeBehavior(.never)` also when the mark is trailing (A5). |
| `ios/App/AppRoot.swift` | Passes `redesignGate.isAvailable(.floatingMark, space: .personal)`: always false in this build. No live activation. |
| `ios/App/Debug/ScriptedHomeHost.swift` | `-AtumScriptedFloatingMark`: synthetic opt-in that compiles `.floatingMark` into this host's gate only, with the beta-features entitlement. `-AtumScriptedLabelledBar` behaves exactly as before, and the two flags are independent. |
| `ios/Tests/AtumChat/VoiceMarkPlacementTests.swift` (new, SwiftPM `AtumChatTests`) | Off for every input in this build; compiled-in truth table (personal only); independence from the labelled bar; placement needs gate and role; slot index. |
| `ios/UITests/VoiceMarkUITests.swift` (new) | Trailing detached circle after every destination (≥ 56 pt square, gap after the capsule, same row, label not "Search", button, not selected, Team space badge kept); tap from each root records once with no selection, morph or stack change; RTL; chat push, cancelled swipe-back, pop; notification entry into a retained Team space room; 320 pt; gate off and iOS < 27 keep today's bar frame for frame. The iOS 27 tests `XCTSkip` below 27. |

Unchanged: no new strings (the mark reuses `CaptureCopy.title`), all badges
and routing (Team space included), the recorder and every system capture
entry point, `RootBarUITests.swift`, the project file and RD-4 files. No hold
menu, VoiceOver custom action or waiting count: those are separate slices
(the hold needs Neon's copy, A13), and no hook for them was added.

## Verification on the Air (no build, no simulator, by brief)

| Check | Result |
|---|---|
| `swiftc -parse` on every touched Swift file, with and without `-D DEBUG` for the host and `RootTabs` | pass |
| `RedesignGate.swift` emitted as module `AtumChat`; `VoiceMarkPlacementTests` + `RedesignGateTests` typechecked against XCTest (Swift 6) | pass, 0 diagnostics |
| Executable harness on the pure logic (placement, index, gate off, compiled-in, company off, independence) | pass |
| iOS 27.2 SDK harness, `-target arm64-apple-ios26.0`, Swift 6: the new `TabContentBuilder` shapes (`if … , markRole == nil`, `else if`, `if let markRole`), `Tab(value:role:)` with a `TabRole`, `VoiceMarkRole` gate, `tabBarMinimizeBehavior` | pass, 0 diagnostics |
| `VoiceMarkUITests.swift` typechecked on the iOS simulator SDK against XCTest with stubs for the base-class helpers | pass, 0 diagnostics |
| `python3 scripts/design_lint.py` | OK (three pre-existing below-baseline notes in unrelated files) |
| App build, unit and UI test runs | **not run** (no `xcodebuild`, no package build, by brief). The coordinator's run is the first full compile of `RootTabs.swift` in its module. |

## For the coordinator

- **Project registration:** `ios/UITests/VoiceMarkUITests.swift` is new in the
  `AtumMobileUITests` target and needs registering in
  `AtumMobile.xcodeproj` (coordinator-only, §5.2). The unit test is in the
  SwiftPM `AtumChatTests` target and needs nothing.
- **Run on the mini (iOS 27.0):**
  `-only-testing:AtumMobileUITests/VoiceMarkUITests`, plus
  `RootBarUITests` and `AtumChatTests` as regressions. Below iOS 27 the six
  trailing tests skip and `testOlderOSAndGateOffKeepTodaysBar` runs.
- **Known limits:** no iOS 26.x runtime, no device VoiceOver or Large Content
  Viewer pass; the cancelled swipe-back test fails with `HARNESS:` if neither a
  15 % nor a 25 % slow drag leaves the chat in place. If a build toolchain is
  older than Swift 6.4, `VoiceMarkRole.prominent` is nil and the bar is
  today's on every OS.
- **Next:** the hold flow (destination chooser, VoiceOver action, Neon copy),
  then a device sign-off, then add `.floatingMark` to `releaseFeatures`.

## T1 integration

Fast-forwarded the assembled shell branch from 149764f1 to 6de66448 and
registered VoiceMarkUITests with the four generated Xcode project entries.
The isolated Swift package containing RedesignGate and both test files passed
all 13 tests. Project source and lint tests passed (18). The mini has Swift
6.4 and the iOS 27 simulator. The planned native run includes the seven voice
mark tests and eight root bar regressions. The release gate remains off.
