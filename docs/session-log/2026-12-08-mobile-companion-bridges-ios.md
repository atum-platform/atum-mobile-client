# Mobile-first → Mac companion bridges on iOS

`REQ-NF4B-COMPANION-BRIDGES-01` (Decision B4, Path A). Atum works on the iPhone from minute 0; the Mac is an optional companion. The phone now offers the Mac app in four calm, contextual places, and only when the account read verifiably says the person has no Mac. Copy is Neon's locked copy (`copy-nf4b-mobile-companion-bridges-20261208.md`, 2026-12-08), verbatim.

## What changed

- **Honest presence (`AtumNativeAPI/MacPairingPresence.swift`).** `MacPairingPresence` is `.unknown`, `.confirmedNone` or `.paired`, resolved by a pure `resolve(_ Inputs)` from the shared, account-scoped `LiveModelBootstrapStore` (no new network client or polling).
  - `.paired` wins at once when any `.plan` registry row has a device (stale ones too), the ChatGPT relay is enabled, any account plan machine exists, or an assistant's home or plan machines name a Mac.
  - `.confirmedNone` only when the registry read is `.ready`, present and not degraded, the ChatGPT read settled (not loading or failed), and no plan-machine read is loading or failed.
  - Everything else is `.unknown`: cold start, offline, a failed or degraded refresh, a partial read, signed out. No bridge ever draws in `.unknown`, so offline never nags.
  - `store.macPairingPresence` is observable; `LiveAppModel.macPairingPresence` forwards it. `reset()` / `bind()` on sign-out or account switch return it to `.unknown`.
  - `hasRoutineSubscription`: `.paired`, or OpenCode Go connected in the cloud (registry or provider status).
- **Copy (`AtumChat/CompanionBridgePendingCopy.swift`).** 17 keys × en, vi, ja, zh, zh-Hant. Proposed export namespace `src.matrix.mobile-copy.mobilePhoneCopy.companionBridge.` (trailing dot: a run-time prefix, so `tests/test_copy_keys_in_pin.py` needs no `PENDING` entry). `CompanionBridgeText` reads the pinned export first (`design.copy.contains`), so the next re-pin replaces values with no call-site change. Not now and Copied reuse the pinned `mobilePhoneCopy.notNow` and `desktop.common.copied`. Download URL: `https://atumplatform.com/download`. No `ios/Vendor/AtumDesign/` edits.
- **Card (`App/Onboarding/MacCompanionBridgeCard.swift`).** One `MacCompanionBridgeCard` modeled on `WorkConsentCard` (Kit tokens only: `kit.space`, `kit.phoneRadius(.lg)`, `AtumPrimaryButtonStyle`, `AtumQuietButtonStyle`, `withMotion`), plus `MacCompanionBridgeActions`:
  - **Send Mac link:** native SwiftUI `ShareLink(item:subject:message:)`, no custom share sheet.
  - **Copy link:** `UIPasteboard`, a 1.6 s "Copied" beat with a check, one VoiceOver announcement ("Mac link copied").
  - **Not now:** optional, Surfaces 3 and 4 only.
  - The quiet row switches `HStack` → `VStack` with `ViewThatFits` at large type; quiet buttons keep 44 pt minimum height. Accessibility identifiers follow spec §4 (`companion.bridge.<surface>[.share|.copy|.dismiss]`, `connections.sheet.companion-bridge[...]`).
- **Surface 1 (model picker).** `PhoneModelPickerList` takes `macPresence` (from `bootstrapStore.macPairingPresence` in both pickers) and draws the card above the plans' Connect rows on `.confirmedNone`. `AccountPlanConnectSheet` takes `macPresence`; on `.confirmedNone` its body is `modelPickerPlanBody` ("Connect {Plan} in Atum on your Mac…") with Send Mac link and Copy link above Close. Its 3 s registry poll is unchanged, so pairing still flips it to "connected" and closes it. Otherwise the existing "Open Atum on your Mac to connect." line stays.
- **Surface 2 (routines).** `AssistantRoutinesView(showsMacCompanionBridge:)`, set by `AssistantCard` to `presence == .confirmedNone && !hasRoutineSubscription`. One card at the top of the list; never stacked under the AI consent card; never blocks drafting or editing.
- **Surface 3 (Mac action in chat).** A new structured notice, `MacCompanionBridgePrompt` (`AtumChat/MacCompanionBridgeNotice.swift`): an empty `m.notice` with `io.atum.presentation` `{"version":1,"code":"mac_companion_required","args":{}}`, optionally replying to a turn. It mirrors the Work consent notice exactly:
  - admitted only from the chat's own assistant in the owner's private assistant chat (`RoomContext.macCompanionMapping`, same fence as `admitsWorkConsentPrompt`); anyone else's, my own echo included, maps to hidden room state;
  - folded out of the transcript (`isFoldedNotice`, keeps `foldedNoticeEventID` as the read-receipt target), skipped by `latestAnswer`, and never the roster line (`RowPreview`);
  - `TimelineController` publishes `MacCompanionBridgeNotice.latest`, `LiveConversationStore.macCompanionNotice` exposes it (cleared on `detach()`).
  - `ChatScreen` shows the work-action card on `.confirmedNone`; Not now retires that notice's event ID for the account.
- **Surface 4 (after the first win).** `FirstWinCompanionBridgePolicy.hasCompletedFirstReply`: at least one of my messages and one finished reply from the chat's one assistant (no working line, interim text, outcome notice, folded notice or deleted message) and no typing row. `ChatScreen` shows "Use Atum on your Mac too" on `.confirmedNone` until Not now, a Copy (after the beat), a Share (when the card leaves, so the share sheet is never torn down), or the moment presence turns `.paired`.
- **One card above the composer.** In `composerArea`: AI consent card (replaces the composer) → Work consent card → Surface 3 → Surface 4. Bridges show only in the owner's own assistant chat (no company room, conversation, thread or Chief of Staff room).
- **Per-account latch (`MacCompanionBridgeLatch`, AtumChat).** `UserDefaults` keys are SHA-256 of `"atum.companion-bridge.first-win.v1\0<account>"` / `"…work-action.v1\0<account>\0<event>"` (as `RoutineRequestLedger`), never the raw Matrix ID; two accounts on one device never share a latch.

## Decisions

- **Notice wire shape.** The platform does not send `mac_companion_required` yet; the phone side is ready and strict (`args` must be `{}`). Until the platform emits it, Surface 3 stays dormant. The spec's alternative trigger (`latestAnswerFallback?.reason == .offline`) was not used: an offline fallback means a Mac exists, which contradicts `.confirmedNone`.
- **Routines editor.** The card sits on the routines list only (the view/enable entry point); the editor stays unobstructed.
- **Top-up notice priority.** `ProtonTopUpChatNotice` decides its own visibility, so a bridge card can sit under it; the Work consent card always takes precedence.
- **Settings › Connections sheet** keeps `.unknown` (no bootstrap store there), so it shows the existing line.
- **Not deferred:** no PII in `UserDefaults` (hashed keys); fail-closed presence.

## Verification

See the commit body / handoff for the exact table. Summary:

- `swift test --package-path ios`: full suite green; new `CompanionBridgeTests` (9, AtumChat) and `MacPairingPresenceTests` (6, AtumDesignTests, including a live-store path across cold → confirmedNone → paired → offline → sign-out → new account).
- Copy verbatim: a script compared all 85 strings (17 keys × 5 locales) with Neon's spec tables: 0 mismatches.
- App typecheck without `xcodebuild` (MacBook Air disk rule): `xcrun swiftc -parse -swift-version 6` on every touched App file against the iOS Simulator SDK; `-typecheck -swift-version 6` of `MacCompanionBridgeCard.swift` and `AccountConnectionsSection.swift` against iOS-simulator builds of AtumChat/AtumNativeAPI/AtumDesign with the DesignSystem closure (a planted error was caught, proving the check is live); the `ChatScreen` bridge logic typechecked verbatim in a probe view. Files that import MatrixRustSDK (ChatScreen, AppRoot, LiveAppModel, ItemMapper, TimelineController, ConversationStore, AssistantCard) were not fully typechecked; the full app build belongs to integration on the Mac mini.
- `scripts/design_lint.py`: OK, no new findings. `tests/` Python suite, `plutil -lint` on the project, duplicate-UUID check and `scripts/pre-push-public` as listed in the handoff.

## Follow-ups

- Platform: emit `mac_companion_required` where a Work/Mac action is requested on an account with no Mac.
- Desktop: adopt the `companionBridge.*` keys in `export:mobile` and re-pin.
- Integration: app build, XCUITest smoke (spec §6.3), AX3/AX5 and VoiceOver pass on device.
