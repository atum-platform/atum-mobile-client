# 2026-12-13 — iOS redesign train T2 UI (RD-1b, RD-3, RD-4, RD-5)

Branch `feat/ios-redesign-t2-ui`, on top of the T2 core (`feat/ios-redesign-t2-core`).
Plan: `docs/plans/2026-12-12-ios-redesign-plan.md` (A1–A14). Copy: the Neon five-locale
lock of 13 Dec 2026 (`src.matrix.mobile-redesign.copy.copies.*`, 40 keys × 5 locales).

## What changed

- **Copy.** `RedesignPendingCopy` (AtumChat) carries the 40 locked keys in en, vi, ja, zh and
  zh-Hant, generated from the lock and NFC-checked. `RedesignCopy` (app) asks the pinned export
  first, then the table, with single-pass `{name}` interpolation. Reused keys (Settings,
  Personal, Member, Admin, Record now, Default, Voice capture, …) stay with the export or
  `CaptureCopy`; nothing is duplicated. A test pins the table to the lock with a digest.
- **Gate.** `RedesignGate.releaseFeatures` is now `labelledBar, floatingMark, statusAccessory,
  spaceSwitch`. Work stays out (and its contract lists no version). Entitlement is still the
  signed-in account's beta features, so non-beta and signed-out accounts keep the legacy shell.
- **RD-5 space switch.** The shell sets `Router.setSpaceSwitchEnabled` from the gate. The faces
  on Chats (`HomeAccountFace`), Drive and Discover (`SpaceSwitchPersonFace`) and Team Space
  (`SpaceSwitchCompanyFace`) open `SpaceSwitcherSheet`: account card with Settings (Atum
  Settings inside a company), Personal, confirmed companies only (workspace order, role,
  unread mark), invitations and Create company. Settings from the switcher waits for the
  switcher's `onDismiss` (`Router.presentSettings` hand-off), so two sheets never collide.
  Accounts with nothing to switch to (no confirmed company, invitation or create right) keep
  the face opening Settings. A company space draws Chats only: no personal Drive or Discover
  (A1/A10), no voice mark, no capture accessory. Switches and a revoked membership are
  announced to VoiceOver with the locked words.
- **RD-3 voice mark.** The hero/trailing mark has the waiting count as its system badge, a
  needs-action dot and a measured-upload ring drawn into its artwork (D7, never processing),
  the locked hint, and a hold menu (`TabContent.contextMenu`: Record now, destinations with a
  check and Default). VoiceOver gets "Choose destination" as a custom action on the tab item,
  opening `VoiceMarkDestinationSheet`. Choosing selects and announces; Record now records.
- **RD-4 accessory.** `RootAccessoryMount` mounts `RootAccessory` with
  `tabViewBottomAccessory(isEnabled:)` on iOS 26.1+, re-chosen at the next report expiry. On
  26.0 no accessory is drawn (the only 26.0 form always draws a capsule, and attaching it
  conditionally would rebuild the `TabView`). Locked RD-4 words for sending, held and sent;
  "{sent} of {total}" only beside the measured fraction. Tap opens Settings › Voice capture.
- **RD-1b.** One `PhoneRootHeaderPreferences` (sliders, "Preferences" + section value) on
  Chats, Discover and Team Space; Drive's menu item says Preferences.
- **Fix in the core.** `Router.activeRoomID` and `retainedRoomID(for:)` mixed `return` with
  bare switch values, which does not compile; every branch now returns.

## Verification

- `swift test --package-path ios --filter "RedesignGateTests|SpaceScopeTests|RootAccessoryItemTests|VoiceMarkPlacementTests|RedesignPendingCopyTests|CompanyWorkspacePolicyTests"`: 69 tests, 0 failures (run before the last app-only edits; the package sources did not change afterwards).
- `swiftc -typecheck -swift-version 6`, `arm64-apple-ios26.0-simulator`, against modules built
  from AtumChat, AtumDesign and AtumNativeAPI: the new shell files, `RootTabs`, `RootAccessory`,
  `Router`, `HomeAccountFace` and the new `AppRoot` hosts (extracted, with stubs for the model
  and shell) — clean.
- `swiftc -parse` on every changed Swift file: clean.
- `python3 -m unittest tests/test_ios_project_sources.py tests/test_scroll_edge_seam.py tests/test_app_review_hygiene.py`: OK.
- `python3 scripts/design_lint.py`: OK. `git diff --check`: clean.
- Project file: only the three new `ios/App/Shell` files were added (xcodegen output, other
  generator drift left out).
- Not run: `xcodebuild`, App/UI test targets, simulator or device.

## For the device pass

- Whether `TabContent.contextMenu` opens on the iPhone tab bar (hero and iOS 27 prominent
  mark) and whether the tab item's custom action reaches VoiceOver. If the context menu does
  not open on the bar, the VoiceOver sheet is the fallback path to add a touch hold to.
- Accessory on 26.1+: appears and goes with state, no empty capsule; 26.0 shows none.
- Company space: one-tab bar, header tile opens the switcher, Personal is one tap back.
