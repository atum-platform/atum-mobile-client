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

## Sol R1 fixes (six P1 blockers)

1. **Project file loads.** `RedesignCopy.swift` had been spliced above `isa = PBXGroup;` in the
   Shell group, which Xcode refuses to load. It now sits inside `children`. `plutil -lint` passes,
   and `tests/test_ios_project_sources.py` gained a check that every top-level object opens with
   its `isa`, so the old splice would fail it.
2. **Hold on the voice mark.** `TabContent.contextMenu` never fires on an iPhone bottom bar, so
   it is gone (with the unused `VoiceMarkDestinationMenu`). `VoiceMarkHold` is a UIKit
   `UILongPressGestureRecognizer` (0.4 s, cancels touches in view), one per
   `UITabBarController`, on the `UITabBar`. It only accepts touches that start on the mark: the
   view tagged with the mark's pinned identifier, or else the bar's item control in the mark's
   slot (`VoiceMarkHoldTarget`, mirrored in right-to-left). That covers both the hero slot and
   the detached iOS 27 prominent tab. On `.began` it fires a light impact and opens the chooser.
   `VoiceHeroTabBarDelegate` ignores a selection UIKit reports on lift, so a hold never also
   records. A quick tap still records. The chooser lives in Router
   (`isVoiceMarkChooserPresented`) and opens only in Personal, never over Settings or the
   switcher. Any space change, a Settings request or an account reset closes it. The VoiceOver
   "Choose destination" action uses the same path.
3. **Company scope and workspace move together.** A board link (with space switching) needs a
   confirmed company and calls `showTeamSpaceRoot(companyID:confirmedCompanyIDs:)`. Settings ›
   Team Space passes `confirmedCompanyIDs`, and `openTeamSpaceSettings` refuses before closing
   Settings when the company would be denied. `routeRoom` activates the room's company only
   after `prepareRoot` succeeds. Team Space's company picker in a company space and the switcher
   both go through `RootShell.chooseSpace`, which requires a confirmed company and moves the
   workspace and the scope in one turn. Home search refuses an unconfirmed company. A guard in
   `RootTabsHost` makes the workspace follow the scope in a company space, so a selection that
   moved on its own (an accepted invitation, a denied route) is pulled back.
4. **No blank chat back in Personal.** `chooseSpace`, a membership-revocation fallback, an
   entitlement loss and switching space switching off all call `reopenDisplayedRetainedRoom`:
   if Chats' stack for the shown space names a room whose conversation is not loaded, it
   reopens it with `requestRoomOpen` (company rooms are fenced on that company). A failed open
   pops to the root through `routeRoom`. `Router.open(app:)` leaving a company space shows
   Chats from its root.
5. **Switcher hand-off is bound to its sheet and account.** `SpaceSwitcherSheetState`
   (AtumChat) has three states: closed, presented, and dismissing(generation, next). A second
   Settings request while the sheet is dismissing only updates `next`. `onDismiss` passes the
   generation captured at render, and the hand-off fires only if that generation is still
   current. `resetAccountScope` resets the state (bumping the generation) and clears the
   chooser, so a late `onDismiss` opens nothing for the next account.
6. **Saved space survives relaunch.** `SpaceScopeMemory` (AtumChat) stores
   `SpaceScope.storageValue` under `atum.space-scope.` plus the first 32 hex characters of
   SHA-256 of a versioned seed and the account ID. No raw ID is stored, and each account has its
   own key. A user's choice (`chooseSpace`) saves it. Once per account scope (`spaceRestoreEpoch`),
   after the directory is `.ready`, `restoreSavedSpace` decides via
   `SpaceScopeMemory.restore`: it waits while that company's members are loading, restores a
   confirmed company, and otherwise fails closed to Personal and saves Personal.
   `Router.restoreSpace` applies the restore only if nothing has claimed navigation since the
   scope began (a cold notification, a widget, a tap or Settings all claim it). The launch chat
   restore does not count as navigation. Automatic scope changes, such as account resets or
   notification routes, are not saved.

### Verification (Sol R1 fixes)

- `plutil -lint ios/AtumMobile.xcodeproj/project.pbxproj`: OK.
- `swift test --package-path ios --filter "RedesignGateTests|SpaceScopeTests|RootAccessoryItemTests|VoiceMarkPlacementTests|RedesignPendingCopyTests|CompanyWorkspacePolicyTests|SpaceShellStateTests"`:
  79 tests (AtumChatTests 54, AtumDesignTests 25), 0 failures. The new `SpaceShellStateTests`
  (10) cover a reset during dismissal, a fast second Settings request, a plain close,
  re-presenting, the opaque per-account key, fail-closed restore, and the hold's frame and
  right-to-left order.
- `swiftc -typecheck -swift-version 6`, `arm64-apple-ios26.0-simulator` (iPhoneSimulator 27.2
  SDK), against AtumChat, AtumNativeAPI and AtumDesign modules built for the simulator:
  `Router.swift` with the extracted AppRoot additions (`chooseSpace`,
  `reopenDisplayedRetainedRoom`, `restoreSavedSpace`, the restore and workspace observers, the
  switcher `onDismiss`, the board link, Settings › Team Space, the company picker, reconcile,
  entitlement and the switcher actions) plus `HomeSearchRoute`: clean. `RootTabs.swift` (with
  `VoiceMarkHold`), `Router.swift`, `VoiceMarkChooser.swift`, `SpaceSwitcherSheet.swift`,
  `RedesignCopy.swift` and `RootAccessory.swift` as `-primary-file`s, with the other 194 App
  files that do not import the SDK as declarations and stubs for five types in SDK-importing
  files: no errors in those files. A deliberately injected error in `VoiceMarkHold` was caught,
  so the check is real. `CompanyWorkspaceViews.swift` and all of `HomeGlobalSearch.swift` cannot
  be checked this way: their types live in `CompanyWorkspaceModel.swift`, which imports the
  Matrix SDK. Their changed code (`HomeSearchRoute`) was checked in extraction, and
  `CompanyWorkspaceViews` is unchanged in this round.
- `swiftc -parse` on every changed Swift file; the three Python suites; `design_lint.py`;
  `git diff --check`; `public_guard.py`.
- Not run: `xcodebuild`, App, UI and test targets, simulator, device.

### For the device pass

- Holding the mark (both the hero slot and the iOS 27 trailing circle) opens the chooser after
  about 0.4 s with a light tap, and the lift records nothing. A quick tap still records. Other
  tabs and the bar's drag lens behave as before. If the bar's item views are neither UIControls
  nor tagged with the identifier, the hold does nothing (VoiceOver's action still works). Check
  this first.
- Company notification → back to the company root → switch to Personal: the Personal chat
  shows, not a blank background.
- Relaunch in a company space, and after leaving that company (it lands in Personal).
