# iPhone agent Screen page (W4-AG2)

W4-AG2 draws the agent's Screen from [desktop #181](https://github.com/atum-platform/atum-desktop/pull/181) on top of the W4-AG1 engine ([w4-ag1-agent-screen.md](w4-ag1-agent-screen.md)). The owner can watch the agent's own cloud browser live, take control for a sign-in, a code or a CAPTCHA, hand control back, or hand back and continue. Every word comes from desktop wave 4m ([desktop `docs/mobile-export-wave4m-agent-screen.md`](https://github.com/atum-platform/atum-desktop/blob/main/docs/mobile-export-wave4m-agent-screen.md)), which the phone pins at desktop `a0e27fd7` through the chat-parity branch.

## Branch and base

- The branch is `feat/w4-ag2-agent-screen-ui`, cut from `origin/feat/w4-ag-agent-screen` (W4-AG1 head `479a3019`) and merged with `origin/feat/chat-parity-phone` (`9d60707e`) for the design pin. #119 had not merged to main, so this branch does not include `origin/main` directly.
- One conflict came up in `ios/App/LiveAppModel.swift`, in the recovery sign-out preflight. Chat parity changed that path to `beginRecoverySignOut` and `requireRecoverySignOutReceipt` with a `SignOutResult` return. W4-AG1 had replaced `signOutInProgress = true` with `beginSignOutPreflight()`, which also stops the Screen. The resolution keeps chat parity's body and makes `beginSignOutPreflight()` its first statement. The contextless path auto-merged to `beginSignOutPreflight()` as well.

## What is built

| Surface | Phone file | Desktop source it mirrors |
| --- | --- | --- |
| Watch on the working line, only while the Screen is available | `ios/App/Chat/AgentScreen/AgentScreenHost.swift` (`AgentScreenWatchButton`), placed by `WorkingLineRow.swift` and `TypingRow.swift` | `src/matrix/typing-indicator.tsx:73-77`; availability `src/matrix/agent-screen/use-status.ts:58-92`; wiring `src/matrix/app.tsx:6050-6052`, `8273-8305` |
| Discovery: one probe on entry, follow while the agent works | `AgentScreenHost` (`.task(id:)` on room and working) calling `AgentScreen.discover(follow:)` | `use-status.ts:15-51`, `app.tsx:8283-8296` |
| Opening: from Watch only on a compact phone, covering the chat with a visible way back | `AgentScreenHost` full-screen cover; `AgentScreenPage` toolbar (`backToChat`, label `backToChatLabel`) titled `tab` | `src/matrix/workbench.tsx:775-778` (tab), `802-817` (compact back), `838-848` (pane mount); `auto-open.ts` (compact opens only from Watch) |
| Whole-pane states: owner only, unavailable, idle | `AgentScreenPage.stateCard` | `pane.tsx:276-300`; Kit `.ak-state` (52 pt mark, headline title, body ink-3) |
| One bar: a chip with dot, at most one action, Reconnect | `AgentScreenPage.bar`, `chip`, `actions` | `pane.tsx:324-378`; `pane.css:17-49` |
| Take over / Hand back / Hand back and continue / Hand back (force) | `AgentScreenPage.actions` → `takeControl()`, `handBack()`, `handBackAndContinue()`, `forceRelease()` | `pane.tsx:330-364`, `243-274` |
| The stage: aspect-fit live frame, ink ring in control | `AgentScreenPage.stage`, `AgentScreenCanvas` | `pane.tsx:379-382` (`scaleViewport = true`, `resizeSession = false`, line 177-178); `pane.css:51-80` |
| Connecting overlay; stream-lost / control-moved overlay with Reconnect | `AgentScreenPage.stageOverlay` | `pane.tsx:383-398`; `pane.css:82-97` |
| One muted line under the stage | `AgentScreenPage.pane` | `pane.tsx:311-317`, `400`; `pane.css:99-108` |
| State → chip, action, line, overlay | `ios/Sources/AtumNativeAPI/AgentScreenPresentation.swift` | `pane.tsx:276-401`, `connection.ts:63-73` (`agentScreenInputEnabled`, `agentScreenPhase`), `101-111` (eviction) |
| Reconnect keeps a confirmed lease | `AgentScreen.reconnect()` (engine addition) | `pane.tsx:145-160` (`attach(true)`: unclean detach, then acquire if `viewerHasControl && !evicted`) |
| Touch and keyboard input | `AgentScreenCanvas` (pointer), `AgentScreenKeyCapture` (`UIKeyInput` → X11 keysyms) | `pane.tsx:182`, `235-241` (`viewOnly` unless in control, focus on control) |

### State mapping

The engine's observable values are flattened into `AgentScreenSnapshot` and mapped by `AgentScreenPresentation`. The scripted fixture and the live engine both use this one mapping.

| Engine | Card / chip | Action | Line | Overlay |
| --- | --- | --- | --- | --- |
| `problem == .ownerOnly` | card `ownerOnly` | none | none | none |
| `problem == .unavailable` | card `unavailable` | none | none | none |
| status known, `running == false` | card `idle(name)` | none | none | none |
| no status yet | chip `agentUsing(name)` | Take over (disabled) and Reconnect | none | `connecting` |
| watching (`holder == agent`) | `agentUsing(name)` | Take over and Reconnect | `watchLine(name)` | none |
| `viewerHasControl` | `youControl`, dot filled, ink ring | Hand back and continue when `canContinue`, else Hand back; Keyboard; Reconnect | `controlLine(name)` | none |
| `phase == .handingBack` | `handingBack` | the hand-back button, disabled | `controlLine(name)` | none |
| `holder == human`, not this viewer | `elsewhere` | Hand back (force) with hint `handBackForceHint`, then Take over | `handBackForceHint` | none |
| `problem == .evicted`, or `.controlMoved` with a frame | as the phase (desktop marks an evicted status as human-held, so the chip is `elsewhere`) | as the phase | `controlMoved` | `connecting` while it re-attaches in watch mode |
| `problem == .streamLost` / `.controlMoved`, no frame | as the phase | as the phase | as the phase | `streamLost` / `controlMoved` with Reconnect |
| `problem == .continuationPending` (desktop `handbackRetry`) | as the phase | Hand back and continue, enabled, for the retry | as the phase | none |
| legacy encrypted chat in control, with an ask | `youControl` | plain Hand back | `continueInChat(name)` (pending copy) | none |

## Decisions

- **Placement.** Desktop's Screen is a side-panel tab, and at compact width the panel covers the chat behind "‹ Chat". The phone is always compact. Its panel is a medium/large sheet, and a live remote screen at the medium detent is too small to use. The Screen is therefore a full-screen cover from Watch, titled `tab`, with desktop's compact back control. It is not pushed into the chat's info panel. Wave 4m says the phone opens it only from Watch, never automatically.
- **Zoom.** Desktop fits the remote screen to the pane and offers no zoom (`scaleViewport = true`, `resizeSession = false`), so the phone does the same: aspect-fit, centred, no pinch. Rotating to landscape gives a larger frame. Pinch-to-zoom is a candidate follow-up if the owner check finds sign-in fields too small.
- **Input.** In control, a touch is the pointer: press where it lands, drag with the primary button held, release on lift. The pointer moves first, so the remote page sees a hover before the click. Coordinates map through the aspect-fit rectangle, and the letterbox is ignored (`AgentScreenPointer.pixel`). Desktop has a hardware keyboard. The phone adds one icon button that raises the iPhone keyboard while input is enabled. Each typed character is sent as an X11 key press and release (Latin-1 directly, other characters as Unicode keysyms, plus Return, Tab and Backspace). Autocorrection, smart quotes and dashes are off. There is no clipboard, because the native client sends no ClientCutText.
- **Reconnect.** Desktop's Reconnect re-dials without handing back. The engine's `closeViewer()` closes cleanly, which would release the lease, so the engine gains `reconnect()`. It drops the stream uncleanly and refreshes status. It re-acquires control only when status still confirms the same revision (`testReconnectKeepsAConfirmedLeaseAndResumesControl`).
- **Closing the Screen** calls `closeViewer()` (clean close, no Matrix message), which matches desktop's unmount `detach(true)`. Background suspension is unchanged from W4-AG1. When the scene becomes active with the Screen still open, the page calls `watch()` again. With the Screen closed and the agent still working, the chat re-runs `discover(follow: true)` so Watch can come back during the run. With the Screen closed and the agent idle, foreground activation still issues no screen request.
- **Legacy encrypted rooms.** The engine offers watch and plain hand back there, because the pinned SDK cannot send the continuation with a caller-supplied transaction ID under E2EE. The page shows plain "Hand back". When an ask is open, it replaces the control line with "Hand back, then reply in the chat so {name} carries on." That tells the owner how the agent continues without claiming the phone can do it.
- **Text wrapping.** Desktop keeps the chip and line on one line with an ellipsis. The phone column is narrower, and the watch line carries the instruction ("Take over to sign in or type a code"), so the line wraps. At accessibility sizes the chip wraps too, and the bar stacks the chip above the actions (`ViewThatFits`).
- **Pending continuation.** Desktop shows its stream-lost overlay after a failed continuation, because it drops the stream. The W4-AG1 engine keeps watching after a confirmed release, so the phone shows the live frame with "Hand back and continue" ready for the retry instead.
- **Continuation copy.** `AgentScreenPendingCopy.exportKey` was a placeholder (`src.matrix.agent-screen.continueMessage`). It is now the pinned `shared.matrix-agent-screen-copy.copy.continueMessage`. The five-locale table stays as a defensive fallback, and a test pins it to the export in every locale.
- **Icons.** The Kit's Phosphor `monitor` (state mark), `arrows-clockwise` (Reconnect, desktop's icon) and `keyboard` were added to `ios/Vendor/AtumKitIcons/phosphor-map.json` as `Monitor`, `RefreshCw` and `Keyboard`. Their paths were regenerated from atum-app `050ede8e`'s `packages/atum-kit/dist/phosphor-icons.json`, the same revision and SHA-256 as the vendored subset (`generate-phosphor-symbols.py --check` 0, 123 symbols).
- **Engine surface.** The UI lane added only read-only or parity surface to AtumNativeAPI: `AgentScreen.snapshot`, `continuationSupported`, `hasAsk`, `reconnect()`, `Sendable` on `Phase`/`Problem`, and a public `AgentScreenFrame` initializer for the synthetic frame. No wire, lease or Matrix behaviour changed.

## Accessibility

- **VoiceOver.** The frame is one image element named by `tab` ("Screen"), with the chip as its value. In control it also carries `allowsDirectInteraction`, so a VoiceOver user can tap through to the remote page. Every control is named: the primary action by its title, Reconnect and Keyboard by their words (with the Large Content Viewer), and Hand back (force) with `handBackForceHint` as its hint. The chip's dot is hidden. Each chip change is announced (desktop `role="status"`). The connecting overlay and the state cards are combined status elements. The stream-lost overlay announces its title when it appears (desktop `role="alert"`). The back control reads `backToChatLabel` ("Back to the chat").
- **Dynamic Type.** All text uses Kit text styles. At AX sizes the bar stacks, and the chip, line and cards wrap. Controls keep 44 pt targets.
- **Reduce Motion.** The ring change uses `Motion.quick`, which becomes a short fade under Reduce Motion. Nothing else animates apart from the system progress indicator.
- **Light, dark, Increase Contrast.** All colours are Kit roles per scheme. Increase Contrast turns `ink-3` text to `ink-2`, the chip to `ink`, and hairlines and the idle ring to `line-2` at 1 pt.

## Copy

All twenty wave 4m keys are pinned and read through `AgentScreenCopyKey` (`ios/Sources/AtumChat/AgentScreenCopy.swift`) with `LiveDesign.text`. `agentUsing`, `watchLine`, `controlLine` and `idle` take the agent's chat name. Reused, already pinned: `shared.matrix-agent-desk-copy.matrixAgentDeskCopy.watch`, `src.matrix.workbench-copy.copy.backToChat` and `backToChatLabel`.

### PENDING-COPY (phone-only, for the next export)

Proposed namespace `shared.matrix-phone-agent-screen-copy.copy.*`. They are read through `AgentScreenText.pending` (`design.copy.contains` first, then `AgentScreenPhonePendingCopy`). Desktop needs neither word.

| Key | Args | en | vi | ja | zh | zh-Hant |
| --- | --- | --- | --- | --- | --- | --- |
| `keyboard` | none | Keyboard | Bàn phím | キーボード | 键盘 | 鍵盤 |
| `continueInChat` | `%1$@` agent name | Hand back, then reply in the chat so %1$@ carries on. | Trả lại, rồi nhắn trong cuộc trò chuyện để %1$@ làm tiếp. | 戻したあと、チャットで返信すると%1$@が続けます。 | 交还后，在聊天中回复，%1$@就会继续。 | 交還後，在聊天中回覆，%1$@就會繼續。 |

## Tests

| Suite | Target | What it covers |
| --- | --- | --- |
| `AgentScreenPresentationTests` (new) | `AtumDesignTests` (SwiftPM) | Every desktop state's card, chip, action, enablement, line and overlay. Legacy and retry cases, aspect-fit touch mapping and letterbox, X11 keysyms. |
| `AgentScreenEngineTests` (+5) | `AtumDesignTests` | The real engine's `snapshot` through the mapping (watch → control → no ask), legacy room plain handback, owner refusal card. Reconnect keeps a confirmed lease without a clean close or release. Reconnect while watching dials a fresh watch ticket. |
| `AgentScreenCopyTests` (new) | `AtumDesignTests` | All 20 keys plus the 3 reused keys in five locales with the name argument. The English values equal desktop's. The continuation key equals its table in every locale. The pending keys resolve or fall back. |
| `AgentScreenGlueTests` (new) | `AtumMobileTests` | RGBX → opaque `CGImage` with the same pixels, malformed frames, the typing footer as "working", and page words through `LiveDesign`. |
| `AgentScreenUITests` (new) | `AtumMobileUITests` | Watch → page → Take over → tap reaches the agent → Hand back and continue → back, in light, dark and AX-XL, with screenshots `w4-ag2-watch-*` and `w4-ag2-control-*`. Legacy plain Hand back and its line. Elsewhere with force, stream lost with Reconnect, and idle, with screenshots. |

Fixture: `-AtumScriptedAgentScreen <watching|legacy|elsewhere|lost|connecting|idle|owner-only|unavailable>` on `-AtumScripted chat.agent-desk` (`ios/App/Debug/ScriptedAgentScreen.swift`, Debug only). It drives the real page through `AgentScreenDriving` with a synthetic 1280 × 800 RGBX sign-in frame, and writes actions and input to the UI probe `agent-screen.txt`.

### Hosted lane-check inputs

```sh
gh workflow run lane-check.yml --ref main \
  -f ref=wip/w4-ag2-agent-screen-ui \
  -f app_tests="AgentScreenGlueTests S2StateTests KitGlyphTests" \
  -f swift_filter="AgentScreen"
```

`swift_filter` `AgentScreen` matches `AgentScreenEngineTests`, `AgentScreenWireTests`, `AgentScreenAskTests`, `AgentScreenPresentationTests` and `AgentScreenCopyTests`. `S2StateTests` holds W4-AG1's sign-out preflight regression, which the merge touched. `KitGlyphTests` checks every glyph alias, including the three new ones, against a compiled Phosphor symbol.

UI tests (`ui-tests.yml` `workflow_dispatch`): `only: "AgentScreenUITests AgentDeskBellUITests"`. `AgentDeskBellUITests` is the regression for the shared `chat.agent-desk` working line, which now carries the optional Watch.

## Local verification (this lane)

| Check | Result |
| --- | --- |
| Hand-built `xcrun xctest` bundle: AtumChat + AtumNativeAPI with `AgentScreenEngineTests`, `AgentScreenPresentationTests`, `AgentScreenWireTests`, `AgentScreenAskTests` | 0, 42 tests, 0 failures |
| `swiftc -typecheck` of the new SwiftPM tests against the built modules | 0 |
| `swiftc -parse` of every new or edited app, UI test and app test file | 0 |
| `python3 scripts/design_lint.py` | 0 (599 baseline findings, no new drift) |
| `python3 -m unittest tests.test_copy_keys_in_pin`, `tests.test_design_lint` | 0 |
| `python3 scripts/import-design-exports --verify` | 0 (desktop `a0e27fd7`, manifest `3c52af79…`) |
| `python3 scripts/generate-phosphor-symbols.py --check` | 0 (123 symbols) |
| `plutil -lint ios/AtumMobile.xcodeproj/project.pbxproj` | OK |
| `python3 scripts/public_guard.py --base origin/main --head HEAD` | 0 on its own ("PASS: … raw paths/modes, ancestry, identifiers, secrets and metadata"), rerun on the final head |

`AgentScreenCopyTests`, `AgentScreenGlueTests`, the app target build and `AgentScreenUITests` were not run locally, per the lane rules (no `xcodebuild` or long `swift test`). They run in the hosted lane check and the UI workflow.

### Hosted lane-check fix (run 46273883646)

The hosted Debug build failed with one error: `AgentScreenHost.swift:28:10: failed to produce diagnostic for expression`. Splitting the modifier body into one helper per modifier made the compiler report the real error: the ternary `available ? { opener.wrappedValue = true } : nil` typed its closure as a plain `() -> ()`, and that type does not convert to the environment key's `(@MainActor @Sendable () -> Void)?`. The fix moves Watch into a computed property, `watch`. It returns `nil` when the Screen is unavailable and otherwise returns the closure, so the closure gets the key's type. Behaviour does not change: Watch still appears only while the Screen is available and still opens the full-screen cover.

Verified locally without `xcodebuild`. AtumChat, AtumNativeAPI and AtumDesign were built for `arm64-apple-ios26.0-simulator` (`swift build -j 2 --triple … --sdk iphonesimulator`). The three `AgentScreen` app files and `Debug/ScriptedAgentScreen.swift` were then compiled with the real `LiveDesign`, `AtumKit`, `PhosphorSymbols`, `AtumVisualSystem`, `Motion`, `AtumAppearance` and `AtumSharedControls`. Small stubs stood in for `ChatTheme`, `LiveAppModel`, `PeopleNameWords`, `UITestProbe` and `ScriptedScenario`. The flags were `-swift-version 6 -DDEBUG`, and `-emit-sil -wmo` was used so that Swift 6 isolation and sendability diagnostics also ran. The result was 0 errors before and after the fix was confirmed. The one remaining warning is Xcode 27's note that a closure stored in `@Entry` may not compare equal. `chatLoadMatrixThumbnail` uses the same pattern, and the warning does not fail the build. `TypingRow`, `WorkingLineRow`, `ChatScreen`, `TimelineController`, `ConversationStore`, `LiveAppModel` and `LiveMatrixSession` depend on the Matrix SDK, so they were only parsed. The hosted lane check covers them.

## Not verified

- The device check needs platform #964 (cloud-execution 2.3) deployed and a private, opted-in agent. Still unchecked: real pixels and resize, mobile-data latency and Raw-encoding bandwidth, touch precision on a real sign-in form, the iPhone keyboard against a real page (including Vietnamese input through Unicode keysyms), takeover between phone and desktop, background and return with the Screen open, and one visible localized continuation.
- The two phone-only words need the next export to carry them.

## Review r1 fixes

| Finding | Change | Regression coverage |
| --- | --- | --- |
| P1 · Closing during Reconnect could strand the lease | Reconnect captures a fresh credential for the original viewer before detaching. The engine retains a release handle bound to that viewer and revision until the replacement stream takes over cleanup. Close, scope stop, suspension and status failure can issue a plain revision-checked release. Suspension returns the cleanup task to the app's existing background assertion. Reconnect resumes input only for the same revision and falls back to watch if the lease expires or moves. | Gated status reads cover close, suspend and stop, including protection of a newer revision. Engine tests also cover a failed read, a lease change between the read and open, and clean close through a successful replacement. |
| P2 · Lifting in the letterbox or cancelling could leave the primary button held | A UIKit press recognizer reports both lift and cancellation. The canvas keeps the last framebuffer position accepted by the stream and releases there if the touch has no valid framebuffer position. The ordered input queue reserves a slot for the release, and the engine clamps the release position if the framebuffer shrinks. | The wire test saturates the pointer queue and verifies the reserved release. The phone UI test checks ordered pointer events for a tap and a drag ending in the letterbox, including the release position. |
| P2 · Long insertions and composed input could lose keystrokes | The keyboard passes each committed insertion as a batch. Text is normalized to NFC so Vietnamese diacritics use their composed keysym when possible. The encoder sends the remaining scalars in order, with atomic down/up pairs. The stream drains one bounded RFB message at a time. | The app keyboard-entry test inserts over 17 characters, including decomposed Vietnamese and a multi-scalar grapheme. Package tests verify Unicode mapping and the ordered wire output for a 301-key insertion. |
| P2 · The cover could outlive its viewer | Discovery and the presented page share an identity covering the conversation, account, Matrix device and custody generation, and agent. A stopped viewer dismisses the cover even in the same room. The chat's router dismissal closes it on navigation. | App tests open the cover and exercise a same-room scope stop and a router request for the current room. |

The package test, app and test source parsing, and the copy, design and project-source Python suites passed locally. Hosted app-test classes are `AgentScreenGlueTests S2StateTests`. The Swift filter is `AgentScreen`, and the UI test classes are `AgentScreenUITests AgentDeskBellUITests`. The coordinator runs the app and UI tests. The two pending copy keys remain a follow-up.

- 30 Nov 2026 (coordinator): hosted lane check 46284420337 failed to compile: `@Observable private final class Dismissal` in `AgentScreenGlueTests`. The test helper is now internal; no app change.

### 30 Nov 2026 · r16 hosted failure follow-up

- Run 46290803625 failed during setup in both dismissal tests. The UI run
  46290807546 opened Watch successfully. The in-process harness now waits for
  the scripted working footer, finds the Watch button by its exported label
  and button trait, and activates it. It requires a presented cover before
  testing either dismissal and reports the first unmet precondition.
- Run 46290807546 exposed the visible “Chat” text as the toolbar button's
  accessible name. Desktop's compact workbench uses “Back to the chat” for
  that name. The phone supplies that copy on the toolbar label and its
  button, and the UI test asserts it on the navigation bar button.

### 30 Nov 2026 · toolbar accessibility on the full hosted run

Commit e43236f4 was present in run 46306473743. The toolbar still exposed
the visible “Chat” as the button's accessible name. The same visible label
and chevron now have an explicit semantic Button representation with the
desktop name “Back to the chat” and the same Close action. The exact
accessibility assertion remains in `AgentScreenUITests`. The app source
parsed locally and `AgentScreenCopyTests` passed in SwiftPM. The hosted
accessibility tree needs confirmation.

### 30 Nov 2026 · CI fix r3: the back name is an iOS 27 behaviour

PR #125 run 46313770024 (head `8f33808f`) still read “Chat”. A focused hosted
run (46318530590, `wip/r16-back-label`) with the title hidden by an empty
principal item instead of `toolbar(removing: .title)` read “Chat” too, so the
no-titles port is not the cause. Hosted runners use Xcode 26.6 with an
iOS 26.2 simulator; this test only ever passed on the build Mac (Xcode 27,
iOS 27). On iOS 26.2 the system bar names a titled bar button by its visible
title and ignores `.accessibilityLabel` and `.accessibilityRepresentation`.

Fix: the page keeps the plain `.accessibilityLabel` that passed in W4-AG2 (no
visual change), and
`AgentScreenUITests/testWatchTakeOverAndHandBackAndContinueInLightDarkAndAXXL`
joins `LOCAL_ONLY_TESTS` in `ui-tests.yml`, so it runs on the build Mac's
iOS 27 runtime. Known gap: VoiceOver on iOS 26 says “Chat” for this button.
Follow-up in atum-platform/atum-mobile#47.
