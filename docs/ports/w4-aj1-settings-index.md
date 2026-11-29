# W4-AJ1 One Settings index (desktop #190 slices 1–2)

Lane W4-AJ1, branch `feat/w4-aj1-settings-index`, from main `2f25e94b`. It
brings the phone's Settings to parity with the desktop's #190 Settings revamp,
slices 1 and 2, as a person sees it. There is one native Settings sheet. The
account face opens its index, App then Screens. A screen's entrance opens that
screen's section directly, with Back to the index. Old destination ids still
open their new home.

Scope came from the parity report `parity-190-20261129.md`, in these rows:
"One Settings index and entry points", "App sections", "Privacy, reporting,
wallet and Advanced", "Connections and Devices & Macs", "Chat settings", "Team
Space settings" and "Drive settings". Other lanes own these, and this lane
leaves them alone: the Store → Discover rename of the tab and screen title, the
roster search scope, the send arrow, model names, agent place, pets and look
packs. P6's header rules still hold: the bell sits in the account face, no root
title is drawn, and Home is "Chats".

## Adopt-first inventory

Desktop is atum-desktop `main` (`a0e27fd7`), read only. Paths are under
`apps/desktop/src/matrix/`. Phone paths are under `ios/App/`.

| Surface | Desktop source | Phone seam reused | Phone change |
| --- | --- | --- | --- |
| Section ids and groups | `settings-index.ts:11` (`SETTINGS_APP_SECTIONS`), `:24` (`SETTINGS_SCREEN_SECTIONS`), `:30` (`SETTINGS_INDEX`) | `Account/AccountSettingsState.swift` (the old `AccountSettingsSectionID`/`GroupID`, 9 ids in 2 hidden groups) | `AccountSettingsState.swift:15,43`: 14 sections in two named groups, App and Screens |
| Row routes | `settings-index.ts:56` (`SETTINGS_ROW_ROUTES`) | none | `AccountSettingsState.swift:73` (`AccountSettingsRow`) and `:87` (`AccountSettingsRoute.rowRoutes`). The page scrolls to the row: `AccountSettingsDetail.swift:177` |
| Old ids as aliases | `settings-index.ts:77` (`SETTINGS_LEGACY_ROUTES`) | the old phone ids (`assistants`, `protons`, …) | `AccountSettingsRoute.legacy` at `AccountSettingsState.swift:143` |
| Entrances | `settings-index.ts:123` (`SETTINGS_ENTRANCES`), `settings-sheet.tsx:32` | `Chat/Stores/Router.swift` `presentAccount` / `isAccountPresented`; `Shell/RootTabs.swift:56` sheet | `Router.swift:63,70,77`: `settingsRoute`, `presentSettings(_:)`, `presentSettings(entrance:)`. `AccountScreen.swift:337` applies a route once per ask |
| Index | `settings-revamp.tsx:125` (`SettingsRevampNavigation`) | `Account/AccountScreen.swift:141` (profile card and rows, `AtumSettingsRow`) | Group names are drawn as section headers (`AccountScreen.swift:330`). Glyphs are at `:378` |
| General | `settings-revamp.tsx:792` (`GeneralPane`) | the version row and language row from the old Help and General pages | `AccountSettingsDetail.swift:837` |
| Account | `settings-revamp.tsx:269,298` | `accountContent`, `signOutButton`, `deleteAccountButton` | `AccountSettingsDetail.swift:188`. Sign out and Delete stay last |
| Appearance | `settings-revamp.tsx:815` | `appearanceRow` (`AccountSettingsDetail.swift:1199`), the text-size row | `AccountSettingsDetail.swift:867` |
| Notifications | `settings-revamp.tsx:830` | the notification permission row and `AccountScreen.notificationTapped` | `AccountSettingsDetail.swift:883` |
| Connections | `settings-revamp.tsx:403` | `AccountConnectionsSections` (unchanged) | `AccountSettingsDetail.swift:910`, unchanged |
| Devices & Macs | `settings-revamp.tsx:365` (`DevicesPane`) | This iPhone row and `PhoneApprovalSettingsRow` | `AccountSettingsDetail.swift:314` |
| Privacy & security | `settings-revamp.tsx:722` (`PrivacyPane`) | recovery rows, `otherDeviceRows`, chats, memory, activity, ignored people, reporting toggles (from Help) | `AccountSettingsDetail.swift:217` in `PrivacyPageSection` order (`AccountSettingsState.swift:256`). Reporting is at `:569` |
| Billing & Protons | `settings-revamp.tsx:872` (`ProtonsPane`) | the old "How Atum answers" wallet row, `ProtonTopUpEntry`, the Discover row; `Store/StorePurchasedScreen.swift:10` | `AccountSettingsDetail.swift:241,255`. Purchased items pushes `StorePurchasedScreen` (`AccountScreen.swift:242`) using `StoreScreen.showsPurchasedEntry`/`itemTitle` (`Store/StoreScreen.swift:196,228`) |
| Help | `settings-revamp.tsx:851` (`HelpPane`) | contact (Founder or support mail) and Legal rows | `AccountSettingsDetail.swift:949`. The version and reports moved out |
| Advanced | `settings-revamp.tsx:1014` (`AdvancedPane`) | `connectionText` | `AccountSettingsDetail.swift:1000` |
| Chat | `settings-screens.tsx:72` (`ChatSettingsSection`) | `HomeRow.isMuted` (`Home/HomeScreen.swift:66`), `HomeAvatar`, the assistant index (`assistantsContent`) | `AccountSettingsDetail.swift:620,662,687`. `AccountMutedChat.from` is at `AccountSettingsState.swift:333`. A row closes Settings and opens through normal room routing (`AppRoot.swift:645`) |
| Team Space | `settings-screens.tsx:235` (`TeamSpaceSettingsSection`) | `CompanyOverviewSheet` (`Company/CompanySpaceViews.swift:86`), `CompanySettingsSections.available`, `CompanyMenuAllowed` | `AccountSettingsDetail.swift:719`. `AccountTeamSpaceSummary.make` is at `AccountSettingsState.swift:641`, `Router.openTeamSpaceSettings` at `Router.swift:95`, and the sheet opens on the tab at `CompanyWorkspaceViews.swift:241,247`, `CompanySpaceViews.swift:96` |
| Drive | `settings-screens.tsx:338` (`DriveSettingsSection`) | `DriveLayout.storageKey` / `DriveGroupBy.storageKey` (`Drive/DriveScreen.swift:96,97`), `DriveCopy` | `AccountSettingsDetail.swift:780`, on the same `@AppStorage` keys. The entrance is "…" › Settings (`DriveScreen.swift:321`) |
| Discover | `settings-screens.tsx:413` (`StoreSettingsSection`) | `Router.StoreDestination.purchased`, `openStorePurchased` | `AccountSettingsDetail.swift:814` and `Router.openStorePurchasedFromSettings` (`Router.swift:115`) |

## What each section shows

- **Index.** The profile card (FlowPhone2) stands for Account. It is followed by
  **App**: General, Appearance, Notifications, Connections, Devices & Macs,
  Privacy & security, Billing & Protons, Help, Advanced. Then **Screens**: Chat,
  Team Space, Drive, Discover. Both group names are visible headers, as the
  desktop draws them (`atum-settings-nav-label`).
- **General.** The current version comes first, then App language. App language
  opens iOS Settings, because iOS owns each app's language.
- **Account.** Profile (edited in place) and the public handle, then Sign out
  and Delete account.
- **Appearance.** System, Light or Dark, and Text size, which follows iOS.
- **Notifications.** The permission row. Before the first ask it requests
  permission; after that it opens iOS notification settings.
- **Connections.** Unchanged (#106 / W4-E6).
- **Devices & Macs.** This iPhone with how it is connected, and Approve on this
  iPhone.
- **Privacy & security.** Signed-in devices, chats, memory, activity,
  **Reporting** (crash reports and usage data, moved from Help) and ignored
  people. The recovery key comes last, or first when messages must be
  restored.
- **Billing & Protons.** The whole-Proton balance with Top up, the Discover
  row, and Purchased items once the purchase journal reads. It shows totals
  and StoreKit prices only: no paid/bonus split and no VND rate.
- **Help.** Contact (Founder or Email support), then Legal.
- **Advanced.** Troubleshooting: how this phone is connected right now.
- **Chat.** Muted chats, each with Home's face and name, opening its chat. With
  none it shows "No muted chats". Next comes the Notification preferences link,
  then Assistants, where a ready one opens its existing card.
- **Team Space.** With a company and tabs it shows the company, then Company
  settings › People / AI. Each closes Settings and opens the company sheet on
  that tab. With a company and no tabs it shows the company and Open Team
  Space. With no company it shows "No team space yet" and Open Team Space.
- **Drive.** View (Icons / List) and Group by, on the toolbar's own keys, so a
  change in either place shows in both. Sort stays in Drive's toolbar.
- **Discover.** Purchased items (Discover's own list, after Settings closes)
  and Billing & Protons.

## Decisions and deviations from desktop

1. **Section order follows desktop, not the brief.** The coordinator listed
   Privacy and Billing before Connections and Devices. Desktop renders
   `SETTINGS_APP_SECTIONS` as general, account, appearance, notifications,
   connections, devices, privacy, billing, help, advanced. Parity means
   behaviour as rendered, so the phone uses the desktop order.
2. **Account is the profile card.** Desktop lists Account as the second App row.
   The phone keeps FlowPhone2's profile card at the top, which opens Account.
   No separate Account row is drawn, so the account isn't listed twice.
3. **The account face opens the index, every time.** At narrow width the
   desktop's avatar opens the index (`settings-sheet.tsx`: General selected, its
   detail not opened). The phone's sheet is always narrow, so it matches.
4. **Work is left out of Screens.** The phone has no embedded Work host. The
   desktop's only Work-absent words name a Mac ("Work isn’t on this Mac"), and
   wave 4n held them back. `legacy("work")` opens the index. Drawing a truthful
   Work-unavailable row needs desktop to write device-neutral copy first.
5. **Discover, not Store.** Desktop's Settings still says "Store"
   (`settings-index-copy.ts:60`, a wave 4n follow-up). The phone's section reads
   `desktop.matrixShell.discover`, as wave 4n directs. The raw value is
   `discover`, and `store` resolves to it. The tab and screen title rename
   belongs to another lane.
6. **Entrances live inside existing header items.** P6 (`feat/polish-p6-root-headers`,
   not merged) approves only these trailing items. Home has compose. Team Space
   has its view menu, Activity and "…". Drive has "…". Store has its status and
   balance. A new gear would change the approved header. So:
   - **Drive:** "…" › Settings (`drive.settings`) opens Settings › Drive.
   - **Team Space:** the company "…" already has Company settings, which still
     opens the company sheet directly (desktop keeps that too). A second
     "Settings" item next to it would be ambiguous, so Team Space is reached
     from the index.
   - **Chat, Discover:** no header item is free. The account face opens the
     index, and both sections are one tap from it.

   The typed route (`Router.presentSettings(entrance:)`) is in place for every
   entrance. A later header revision can add a gear with one call.
7. **Devices & Macs holds this phone only.** Your Macs, the agent desk link and
   macOS permissions need Sol's remote Mac reach data or have no phone target
   (report row "Connections and Devices & Macs"). Signed-in Matrix sessions
   are in Privacy, as on desktop.
8. **General has no update row.** The App Store installs updates, so the
   version line stands alone. macOS Open at login has no iPhone counterpart.
9. **Notifications has no policy or quiet-hours rows yet.** That behaviour
   belongs to Sol's notification lane. This lane moves the permission row.
10. **Billing's history is purchase history.** The personal Proton ledger
    (`NativeDomainClient.walletHistory`, `ios/Sources/AtumNativeAPI/NativeDomainClient.swift:1436`)
    has no app caller yet, and mounting it is Sol data work. Billing reuses
    Discover's Purchased list instead (owned items, purchases, deliveries still
    being checked).
11. **Help has no feedback row.** The phone has no feedback flow. Desktop's
    `onOpenFeedback` opens a Mac-only composer.
12. **Advanced is this phone's connection diagnostic.** Desktop's Advanced is
    model setup, local assistant repair and the domain identity check, all for
    a local runtime. Under the exported "Troubleshooting" header the phone shows
    its own live connection state.
13. **Team Space tabs are People and AI only.** The phone's company sheet
    doesn't draw Workspace or Billing (`CompanySpaceViews.swift:117`), so
    those links never render. There are no dead links. Tabs are offered only
    to a member who may open the overview or company settings.
14. **Drive offers Grid and List.** Column and Gallery have no phone layout
    yet (report row "Drive settings").
15. **The company sheet waits for Settings to close.** Both sheets present on
    the same root, so Team Space presents its sheet 450 ms after the request
    (`CompanyWorkspaceViews.swift`), once the Settings dismissal has finished.
16. **Assistants' lead line is a footer.** Desktop titles the block
    "Assistants". The phone puts that title in the header and keeps the
    existing lead line as the footer (`account.settings.assistants.lead`
    is unchanged).

## Copy

Every visible word comes from the pinned export (`atum-design.lock`
`a0e27fd7`). It carries wave 4n's 16 `src.matrix.settings-index-copy.copies.*`
keys and the reuse table in desktop `docs/mobile-export-wave4n-settings-discover.md`:

- New keys read: `groups.screens`, `sections.{devices,billing,teamSpace,chat}`,
  `appLanguage`, `mutedChats`, `noMutedChats`, `notificationPreferences`,
  `noTeamSpace`, `openTeamSpace`, `purchased`, `reporting` and
  `companySections.workspace` (collected in `SettingsIndexCopyKey`).
- Reused keys: `desktop.atum.appView.title` (App),
  `desktop.atum.settings.{general,account,appearance,notifications}`,
  `shared.matrix-settings-revamp-copy.copies.destinations.{connections,privacy,help,advanced}`,
  `src.matrix.drive-copy.matrixDriveCopy.title`, `desktop.matrixShell.discover`,
  `desktop.atum.account.language`, `desktop.atum.roster.assistants`,
  `shared.matrix-team-space-copy.copy.companySettings`,
  `src.matrix.team-space.revamp-copy.copy.{people,ai,billing}`,
  `src.matrix.settings-copy.copy.troubleshooting` and `desktop.atum.settings.title`
  (Drive's "…" › Settings).
- **No PENDING keys were added.** Drive's View and Group by words come from
  `DriveCopy`, whose existing `PENDING-COPY` fallbacks are unchanged.
- Removed phone fallbacks that no longer render: `groupYou`, `groupApp`
  (hidden group names) and `howAtumAnswers` (the wallet left Account).
- The retired moniker isn't drawn anywhere here. There is no economic math: the
  wallet line is the whole-Proton total.

## Identifiers that moved

| Before | After | Why |
| --- | --- | --- |
| `account.settings.general.notifications` | `account.settings.notifications.permission` | Notifications has its own section |
| `account.settings.general.appearance(.<mode>)` | `account.settings.appearance.mode(.<mode>)` | Appearance has its own section |
| `account.settings.general.text-size` | `account.settings.appearance.text-size` | same |
| `account.settings.privacy.devices.current` | `account.settings.devices.current` | This iPhone is under Devices & Macs |
| `account.settings.group.{you,app}` (hidden) | `account.settings.group.{app,screens}` (visible) | desktop groups |

Unchanged: `account.version` (now in General), `account.share-crash-reports`
and `account.share-usage-data` (now in Privacy), `account.settings.protons.*`
(now in Billing), `account.settings.privacy.*`, `account.settings.help.*`,
`account.settings.assistants.*` (now in Chat) and
`account.settings.general.language`.

New identifiers: `account.settings.{chat,teamSpace,drive,discover,billing,appearance,notifications,advanced}`
(pages), `account.settings.chat.muted.<roomID>`, `account.settings.chat.muted.empty`,
`account.settings.chat.notifications`, `account.settings.teamSpace.{company,none,open,tab.<tab>}`,
`account.settings.drive.{view,group}`, `account.settings.discover.{purchased,billing}`,
`account.settings.billing.purchased`, `account.settings.advanced.connection`,
`drive.settings`.

The scripted shell takes `-AtumDebugSettings <id>` (Debug only). It opens
Settings on any section, row route or old id through `Router.presentSettings(.legacy(id))`.

## Tests

- AppTests `AccountSettingsStateTests`: section ids and order, groups, entrances,
  legacy and row routes, route → row lifecycle, Privacy order, muted-chat
  eligibility, the Team Space summary, all 14 section titles and both group
  names in five locales, and every read key present in five locales.
- AppTests `SettingsRouteTests` (new class, same file): the account face opens
  the index, entrances open their section, the Team Space hand-off, Discover
  Purchased, and an account reset clears the route.
- UI `HomeShellUITests`: `testSettingsIndexChatSectionOpensAMutedChat` (index
  groups and rows; mute on Home, then Settings › Chat lists it and opens it),
  `testScreenEntranceOpensItsSectionAndTeamSpaceTabOpensTheCompanySheet`
  (entrance → section, Back → index, AI tab → company sheet) and
  `testOldDestinationOpensItsNewSection` (`protons` → Billing).
- UI `DriveRevampUITests.testDriveSettingsEntranceSharesTheToolbarView`:
  "…" › Settings → Drive, List chosen there is Drive's list.
- UI tests updated for the moved structure: `SettingsUITestSupport` (folded
  pages became old-id aliases), `S6SystemUITests` (Notifications and General
  split, signed-in devices on Privacy) and `KitBoardCaptureUITests` (Appearance
  section). Both of the last two are `LOCAL_ONLY` in `ui-tests.yml`.

## Verification (this lane, no local Xcode build)

| Check | Exit |
| --- | --- |
| `xcrun swiftc -parse` on each of the 16 edited Swift files | 0 for each |
| `python3 -m unittest tests.test_copy_keys_in_pin tests.test_design_lint` | 0 (17 tests) |
| `python3 -m unittest tests.test_ios_project_sources` | 0 (6 tests) |
| `python3 scripts/public_guard.py --base origin/main --head HEAD` | 0 (PASS: raw paths/modes, ancestry, identifiers, secrets, metadata) |

Not run here: the Debug build, AppTests and UI tests. They run in the hosted
lane check below. Type errors that `-parse` can't see would show up there
first.

No pbxproj change: no file was added. The new test class shares
`AccountSettingsStateTests.swift`.

### Hosted lane-check inputs

- `app_tests`: `AccountSettingsStateTests SettingsRouteTests S2StateTests`
- `swift_filter`: `TeamSpaceRevampPolicyTests|DriveArrangementTests`
- UI classes: `HomeShellUITests DriveRevampUITests PhoneApprovalsUITests AccountConnectionsUITests`.
  `S6SystemUITests` and `KitBoardCaptureUITests` are LOCAL_ONLY and need the
  build Mac's content-size runner.

## Follow-ups

- Sol: mount `walletHistory` in Billing & Protons. Add notification policy and
  quiet hours. Add Your Macs and the agent desk link to Devices & Macs. Add
  company Workspace and Billing tabs (their links render once
  `CompanySettingsSections.available` gets `workspace`/`billing`).
- Desktop: a device-neutral Work-unavailable line (Screens › Work). Rename
  `sections.store` to Discover.
- P6 / header owner: if a visible gear is approved for Chat, Team Space or
  Discover, wire it to `router.presentSettings(entrance:)`.

## Review r1 fixes

Branch `fix/r15-settings-roster-looks-r1`, from the r15 integration head
`cccb35fb` (`feat/r15-phone-parity`). These are the cross-family review r1
findings for this lane.

1. **P1 · Settings → Team Space could land on a retained channel.**
   `Router.openTeamSpaceSettings` called the user tab callback
   (`onUserSelectedTab`). Live, that reopens Team Space's retained room, and it
   did so after the root had been cleared. It now goes through
   `showTeamSpaceRoot()`, the programmatic path, and never calls the callback.
   Tests: AppTests `SettingsRouteTests.testTeamSpaceSettingsFromHomeNeverReopensTheRetainedChannel`
   (a retained channel, then Home, with a live-style callback). UI
   `HomeShellUITests.testTeamSpaceSettingsFromHomeLeavesTheRetainedChannelForTheCompanySheet`
   runs on the new Debug flag `-AtumScriptedRetainedChannel`. The flag keeps
   `#general` open behind Home, as a notification would, and installs the
   live shell's tab callback: claim the route, reopen on the next turn.
2. **P1 · The company sheet raced the Settings dismissal.** The 450 ms task
   is gone. `openTeamSpaceSettings(_:companyID:)` holds a
   `Router.TeamSpaceSettingsIntent`. The intent carries the tab, the company,
   the account-scope generation and the navigation generation, plus a serial.
   It is armed only from the Settings sheet's `onDismiss`
   (`RootTabs` → `Router.accountSheetDismissed()`), and only while still
   current: the same account, no navigation since, and Team Space still
   selected. Team Space then revalidates it: the open company must be the
   intent's, and the tab must still be one this member may open. If so, it
   presents at once; if not, it drops the intent. It clears the request by
   serial. `presentSettings` and `resetAccountScope` drop a pending intent.
   Tests: `SettingsRouteTests.testTeamSpaceLinkClosesSettingsAndAsksTheCompanySheetOnceSettingsHasDismissed`
   and `testTeamSpaceHandOffIsDroppedWhenItIsNoLongerCurrent` (navigation,
   tab switch, sign-out, no company, stale serial). The UI fixture now seeds
   People and AI (`members` under the flag). Both UI tests assert which tab
   opened: People draws `company.overview.members`, AI draws
   `company.settings.hiringPreparing`, and neither draws the other's.
3. **P2 · Row routes reported success without reaching a row.**
   `AccountSettingsRow.plans` is now on the first row of Connections'
   Subscriptions in every state: loading, failed, the first plan, OpenCode Go
   alone, and the unwired-read fallback. `signedInDevices` is on the first
   row of the devices section in every state: loading, failed, the first
   device, and the unavailable-reader row. The section header carries it for
   an empty device list. Since a target now always exists, the 150 ms scroll
   lands. UI `HomeShellUITests.testRowRoutesLandOnARowWithoutTheirReaders`
   (`aiPlans`, `signedInDevices` at accessibility L) asserts each row is on
   screen.
4. **P2 · An empty Drive lost its Settings entrance.** The "…" is now always
   mounted. With nothing to arrange it holds only Settings: View, Sort and
   Group by appear once Drive has items, as before. Fixture: the Debug flag
   `-AtumScriptedDriveEmpty` (an empty root). Test:
   `DriveRevampUITests.testEmptyDriveKeepsItsSettingsEntrance`. The listing
   tests now wait for `drive.grid`/`drive.list` rather than for the "…".
   **Decision:** the menu keeps the `copy.viewMode` label even when it holds
   only Settings, so VoiceOver names one "…" the same way in every state.
5. **P2 · Billing said "Store" beside "Discover".** The balance line reads
   `desktop.atum.protons.balance` ("1,240 Protons" / "1.240 Proton"), the
   desktop's whole-Proton words. That is the total only: no split and no
   rate. The stale `protonsLeft` phone key ("… and the Store") and its
   five-locale fallback are removed. Test:
   `AccountSettingsStateTests.testTheBalanceLineCarriesOnlyTheTotal`, which
   checks that no locale names the Store. The key is also in
   `testEveryExportKeyThePagesReadExistsInAllFiveLocales`.

Copy: no new keys. `desktop.atum.protons.balance` is already pinned. No
PENDING keys were added. The retired moniker is not rendered.

### Hosted lane-check inputs (r1)

- `app_tests`: `AccountSettingsStateTests SettingsRouteTests S2StateTests`
- `swift_filter`: `TeamSpaceRevampPolicyTests|DriveArrangementTests`
- UI classes: `HomeShellUITests DriveRevampUITests AccountConnectionsUITests`

### 30 Nov 2026 · r16 hosted failure follow-up

- Run 46290812347 called the balance template without its required value in
  all five locales. The copy inventory now passes a sample total and
  requires it in the rendered string. The app already passes the formatted
  total, as desktop does. The test for the total-only line still runs.
- In run 46290816413 the Drive settings test selected List and then looked
  for Done on the pushed Drive settings page. It now goes Back to the
  Settings index, taps Done there and checks that Drive draws the list.

### 30 Nov 2026 · Billing & Protons link to Discover

Run 46306473743 found the existing “Khám phá” row under Billing & Protons
and tapped it, but the Discover catalog did not appear. The row is inside
the pushed section, so the catalog presentation now belongs to that
section in the Settings navigation stack. The row still opens the same
catalog from the wallet page. `HomeShellUITests` retains the catalog
assertion and adds the hierarchy to the failure message. The changed
Swift parsed locally. Rerun the Settings navigation on the assembled head.
