# Team Space native bottom navigation (REQ-TEAMSPACE-BOTTOM-NAV-WORK-01, part 1), 2026-12-20

Branch `feat/teamspace-native-bottom-nav` off `main` (`a17282e2`). Phone only,
no version bump, `RedesignGate.releaseFeatures` unchanged.

## What changed

With RD-5 company scope active (`router.spaceSwitchEnabled &&
router.spaceScope.isCompany`) the Team Space pages are now native Liquid Glass
bottom tabs instead of the segmented Chat · Board pill under the header and a
lone "Chats" tab:

- Slot order: **Chats** (always), **Board** (always), **Work** (only while
  `CompanyWorkStore.isEntryVisible`), **Marketplace** (only while
  `CompanyMarketplaceStore.isAvailable`). The list comes from the existing
  `CompanySpaceTabs.ids(marketplaceAvailable:workAvailable:)`, so the phone
  and the desktop share one policy.
- `Router.Tab` gains `companyBoard`, `companyWork`, `companyMarketplace`
  (Chats reuses `.home`). Each has its own `NavigationPath` and
  `NavigationStack`, so every page keeps its stack; a re-tap pops only that
  page. A company page can only be selected in a company space; leaving it
  (Personal, sign-out, account reset, lost company) returns to `.home` and
  wipes the page stacks.
- Company → company switches keep the selected page when the new company has
  it; otherwise `reconcileCompanyPages` falls back to Chats. Company →
  Personal → Company lands on Chats.
- Board deep links (`onOpenCompanyBoard`) call `Router.showCompanyPage(.board,
  …)`, which runs the same company/confirmation checks as a room switch and
  selects the Board tab. Push notifications and channel opens still land on
  Chats (`beginRoomSwitch` refuses company pages).
- `TeamSpaceScreen` reads a new `\.teamSpacePinnedPage` environment value.
  Each tab's instance draws only its page; only the Chats instance owns the
  structure reload, People roles sync, settings requests and badge task, and
  only the Board instance handles board links, so nothing runs four times.
  `surfaceTabs` is not drawn when pinned, so the header sits directly on the
  content with no gap. Legacy non-RD-5 `showsTeamSpaceTab` mode keeps the
  segmented pill unchanged.
- Labels reuse the locked copy (`PhoneTabCopy` Chats, `TeamSpaceCopy.page`
  Board/Work/Marketplace); `RootBarLayout.showsTitles` still decides whether
  they show. No new strings, no `.xcstrings` change.
- Glyphs: Work is the existing briefcase; Board and Marketplace use the
  curated Phosphor `ph.columns` / `ph.storefront` at the Personal bar weight
  (no Fill variants exist, so selected and unselected match), with the
  briefcase as fallback if an asset is missing.
- The Slice T accent tints the bar only while in company scope with a derived
  theme; tab content keeps the neutral ink tint. Personal never gets it.
- A10: the voice hero, recording accessory and voice capture are suppressed in
  company scope.
- Diagnostics map Board/Marketplace to `teamSpace` and company Work to `work`.

## Decisions and known behaviour

- Work capabilities are wiped when the app goes to the background, so a
  selected Work tab falls back to Chats then (the old pill also showed Chat
  while Work was hidden).
- A re-tap on Chats at its root does not scroll to top; there is no existing
  hook for the Team Space list.
- No new Swift files; `project.yml` and the Xcode project are untouched.
  `CompanyList`, `CompanySnapshot`, `x-atum-capabilities`, `spec/**`,
  `scripts/harness/**`, `ios/App/Calls/**` are untouched.

## Verification (MacBook Air, no `xcodebuild`)

- `swift test --package-path ios`: 1666 tests, 0 failures (package code is
  unchanged by this slice).
- Focused `xcrun --sdk iphonesimulator swiftc -typecheck -swift-version 6`
  against package modules built from source plus stubs for SDK-bound app
  files: 0 errors in `Router.swift`, `RootTabs.swift`,
  `CompanyWorkspaceViews.swift`; a harness with the `AppRoot` observer,
  diagnostics mapping and the new App tests compiled cleanly. Deliberate
  injected errors were reported in every file, so the check is real.
- `swiftc -parse -swift-version 6` on all six touched Swift files: OK.
- `python3 scripts/design_lint.py`: OK (no new findings).
- Python suites `test_app_review_hygiene`, `test_ios_project_sources`,
  `test_scroll_edge_seam`, `test_copy_keys_in_pin`: OK. The full
  `unittest discover` run reports 29 errors, all from tests that load
  scripts or contract files that are not on `main` (`probe-domain-keychain.py`,
  `probe-public-discovery.py`, `extract-ui-screenshots.py`,
  `sdk_handoff_host.py`, `sdk_longpoll_apple.py`, `study-*`, the
  owner-time-zone contract); pre-existing and unrelated.
- `python3 scripts/public_guard.py --base origin/main --head HEAD`: see the
  commit's handoff report.

## Needs the build host

- App unit tests (`TeamSpaceBottomNavTests`, updated
  `testCompanySpaceBarIsChatsThenTheCompanyPages`) and UI tests via
  `xcodebuild` on the Mac mini lane. UI tests use `phone.tab.team_space` and
  `company.page.*`, which legacy mode keeps.
- Device pass: light/dark accent on the glass bar, Reduce Transparency, large
  Dynamic Type with titles on/off, tab-bar hide on channel push, header with
  no strip gap.

## Combined 1.0.34 review and fix

Reviewed the native Team Space tabs and server-gated Personal Work together
on top of `bece58b3`. The scripted Team Space UI tests select the legacy
tab in `ScriptedHomeHost.applyDebugSurface`, so their existing page strip
assertions still apply. Native tab selection, paths, Board links, membership
changes and voice capture restrictions remain covered by the router tests.

Two Personal Work failures were reproduced by tracing the binding lifecycle.

- `PhoneApprovalLifecycle.refresh` returns the current status without a
  registration. Only the explicit setup action enrolls a phone. Resetting
  the store for an unenrolled account made its capability request a no-op.
  Discovery now binds the reconciled account and platform first. The live
  answer must match the principal, beta flag, entitlement and contract.
  The Work tab presents the existing Phone Approval setup page until the
  first enrollment completes. Only then can the live binding attach Door
  and signing keys. No automatic enrollment or new copy was added.
- Offline invalidation retained the entitlement and hosts, skipping the
  reconnect check. It now clears both and fences late responses. The
  cancellable model binding owns discovery across startup, beta changes,
  registration changes and reconnect. The shell observes the store directly.
  Account and client changes, sign-out and beta loss invalidate the binding.

The 26 focused Work store/client tests passed, including observation of the
first entitlement, denied and mismatched accounts, discovery without a
phone or host access, enrollment, and late completion after offline or reset.
Swift 6 simulator checks use the package modules, real router, tab bar, Work
and enrollment views, and extracted binding and shell code with unrelated
dependencies stubbed. The build host still needs to run the app and UI tests,
verify fresh phone setup against the internal audience, and inspect the
packaged artifact. Local source review does not establish TestFlight delivery.
