# REL-B1: hide gated and unavailable placeholders (iPhone)

> **The rule, stated honestly (ASC 2.5.19 remediation, 9 Dec 2026,
> `REQ-ASC-2519-REJECT-01`).** An account without the entitlement (`/me`
> `betaFeatures`) gets **no placeholder UI** for a gated feature. The App
> Review account **has** the entitlement and reviews every gated feature; the
> Notes for Review name each one and where it is
> (`docs/release/app-review-1.0.12.md`). Nothing here hides a feature from
> App Review. In 1.0.12 the two "Coming soon" surfaces this plan left visible
> to entitled accounts are gone for everyone: the empty Assistants shelf (row
> 6) and the model picker's announced row (row 14). See "1.0.12 update" at the
> end.

Branch `feat/rel-b1-hide-placeholders`, based on the r17 integration
`origin/feat/r17-integration` (release PR #129, which already includes APPS-CS
`271e210c`).

## Why

The App Store 1.0 submission audit (`docs/release/app-store-1.0.md` B1 on
`origin/docs/rel-sub-app-store-pack`) flagged placeholder UI as a likely 2.1 /
2.3 rejection. Every public account (one without `betaFeatures` on `/me`)
saw a "Team space · Coming soon" tab, "Coming soon" hires and skills, and a
Connections row titled "Not available yet".

Owner decisions:

- 1 Dec 2026: ship once the hard blockers are cleared (audit B1, option a).
- Earlier: "Remove coming-soon app placeholders"; Team Space should not be
  available to non-beta users.

Goal: for accounts without beta features, gated or unavailable features do not
appear at all. There is no tab, no row, no "Coming soon" badge and no dead-end
screen. Beta accounts keep what they see today.

## Inventory (before this change)

Line numbers are on the base commit `9dad5f2c`.

### Gates in use

- `betaFeatures`: native `/me` → `AccountBetaFeatures`
  (`ios/Sources/AtumNativeAPI/AccountBetaFeatures.swift`, a per-account cached
  answer) → `LiveAppModel.betaFeatures` (`ios/App/LiveAppModel.swift:129`).
  It reaches views through the `\.atumBetaFeatures` environment value
  (`ios/App/AppRoot.swift:187`, `ios/App/Store/StoreScreen.swift:11`).
  - Scripted hosts read `-AtumScriptedBetaFeatures NO`
    (`ios/App/Debug/DebugLaunch.swift:57`).
- `teamSpaceGate`: `TeamSpaceBetaGate(betaFeatures:)`
  (`ios/Sources/AtumChat/TeamSpaceBetaGate.swift`), built in
  `AppRoot.teamSpaceGate` (`ios/App/AppRoot.swift:1485`).
- `StoreBetaGate` (`ios/App/Store/StoreCommercePresentation.swift:146`):
  hires (`agent`) and skills need beta. Pets and apps don't, and owned items
  are never gated.

### Surfaces

| # | Surface | Where (base) | Gate | Shown to |
|---|---|---|---|---|
| 1 | Team Space tab, drawn subdued, labelled "Team space · Coming soon" | `ios/App/Shell/RootTabs.swift:117-142` | `teamSpaceGate` | non-beta |
| 2 | Team Space page "Coming soon / This place is not ready yet." (`TeamSpaceComingSoonView`, `.teamSpaceComingSoon`) | `ios/App/Shell/RootTabs.swift:243-261`, `:378-388`; applied at `ios/App/AppRoot.swift:589` | `teamSpaceGate` | non-beta |
| 3 | Routes into company rooms (notification, room link, search, board link) land on page 2 | `ios/App/AppRoot.swift:1065-1071`, `:1419-1421`, `:1454-1458`, `:1493-1498` | `teamSpaceGate` | non-beta |
| 4 | Settings › Team Space: "Coming soon" row and help footer; still listed in the Settings index | `ios/App/Account/AccountSettingsDetail.swift:737-743`; index `ios/App/Account/AccountScreen.swift:145` | `teamSpaceGate` via `AccountTeamSpaceSummary.gated` | non-beta |
| 5 | Discover: unowned hires and skills read "Coming soon" in place of the price, dimmed | `ios/App/Store/StoreScreen.swift:399-412` (status), `:595` (pill), `:642` (a11y) | `StoreBetaGate.rowStatus` | non-beta |
| 6 | Discover: empty Assistants shelf reads "Coming soon" | `ios/App/Store/StoreScreen.swift:166-169`, `:194-208` | none | everyone with an empty Assistants shelf |
| 7 | Discover item sheet: disabled "Coming soon" in place of Get | `ios/App/Store/StoreItemSheet.swift:374-382`, `:506-513` | `StoreBetaGate.comingSoon` | non-beta (via rows 5) |
| 8 | New assistant sheet, Ready to hire: "Coming soon" disabled hire button | `ios/App/Chat/Views/AssistantNewSheet.swift:299-310` | `betaFeatures` | non-beta |
| 9 | Assistant card › Skills: "Find more skills · Coming soon", greyed and disabled | `ios/App/Chat/Views/AssistantCard.swift:932-962` | `betaFeatures` | non-beta |
| 10 | Settings › Connections › Apps: row titled "Not available yet" | `ios/App/Account/AccountSettingsDetail.swift:959-965` | none, unconditional | everyone |
| 11 | Settings › Connections › Google: row titled "Not available yet" (the capability is never live on the phone) | `ios/App/Account/AccountSettingsDetail.swift:951-958` | `settingsCapabilities.google`, always `.unavailable` | everyone |
| 12 | Listing hire view: disabled "Coming soon" after beta is revoked mid-hire | `ios/App/Home/ListingHireView.swift:97-103`, `:226`, `:280-288` | `betaFeatures` | only an account whose beta is revoked during a hire |
| 13 | Item sheet review: disabled "Coming soon" after beta is revoked mid-purchase | `ios/App/Store/StoreItemSheet.swift:630-632`, `:755-764` | `StoreBetaGate.comingSoon` | only an account whose beta is revoked during a review |
| 14 | Model picker: "Sonnet 5.5 · Coming soon" announced row | `ios/App/Chat/Views/PhoneModelPickerCopy.swift:142`; `ios/Sources/AtumNativeAPI/PhoneModelPickerProjection.swift:445-447` | none | everyone |
| 15 | Settings › Privacy › Memory: "What it remembers" value "Not available yet" | `ios/App/Account/AccountSettingsDetail.swift:546-552` | `settingsCapabilities.memory`, always `.unavailable` | everyone |
| 16 | Settings › Privacy: other devices fallback, recovery status unknown | `ios/App/Account/AccountSettingsDetail.swift:345`, `:1081` | capability/unknown state | only when the reader is missing or unknown |
| 17 | Connections subscription "Not available yet" | `ios/App/Account/AccountSettingsDetail.swift:937-947` | `actions.accountConnections == nil` | never in the live app (`AppRoot.swift:834` always wires it) |
| 18 | Drive placeholder (`PhoneComingSoonView`) | `ios/App/Shell/RootTabs.swift:204-236` | `PhoneTabAvailability` | scripted host only; live Drive is always available |

Catalog apps with `roster_state: coming_soon` are already hidden from Home and
Store by APPS-CS (`docs/implementation/2026-11-30-drop-coming-soon-apps.md`).

### What the desktop does for non-beta users

The desktop (`atum-platform/atum-desktop`, `apps/desktop/docs/beta-features-2026-11-25.md`)
**greys every one of these and hides none**:

- The rail's Team space item is `coming_soon` with a popover.
- Team Space routes land on a calm "Coming soon" page.
- Store hire and skill cards read "Coming soon".
- Ready to hire buttons read "Coming soon".
- "Find more skills" is greyed.
- Settings shows "Not available yet" rows (`settings-revamp.tsx:427, 486, 741, 763, 1058`).

There is nothing desktop hides that the phone should copy. The phone departs
from desktop parity here on purpose, under the owner's 1 Dec App Store
decision (audit B1 option a, against `docs/ports/r16-beta-gates.md`).

## What was built

All changes are visibility gating on the existing gates. No copy, colours or
layout changed for any surface that stays.

- **Team Space tab (1):** `RootTabs` builds the Team Space `Tab` only when
  `!teamSpaceGate.isHidden`, so a public account has three tabs. The subdued
  icon, the "Team space · Coming soon" label and `TabBarItemIdentifiers`' fixed
  four-item order are gone. `Router.Tab.barOrder(showingTeamSpace:)` gives the
  drawn order.
- **Team Space page (2):** `TeamSpaceComingSoonView` and `.teamSpaceComingSoon`
  are deleted; nothing can reach a Team Space page without the tab.
- **Never land on a hidden destination (3):**
  - `Router.setTeamSpaceHidden(_:)` / `hidesTeamSpace`. While hidden,
    `select(tab: .teamSpace)`, `showTeamSpaceRoot`, `openTeamSpace`,
    `stageColdTeamSpaceRoom` and `openTeamSpaceSettings` do nothing.
  - Hiding while Team Space is on screen moves to Chats and drops Team Space's
    path, room and any Settings hand-off.
  - `AppRoot` syncs the flag on `model.betaFeatures` (with `initial: true`).
    The scripted host does the same before any debug route runs.
  - `routeRoom` sends a company-room route (notification, link, search) to
    `landOnHiddenTeamSpace`, which shows Chats at its root (S2's safe landing)
    and opens no room.
  - A board link opens nothing.
  - `TeamSpaceBetaGate` cases are renamed `.comingSoon` → `.hidden`
    (`isHidden`, `TeamSpaceRouteLanding.hidden`).
  - Restored state is safe because chat restore only ever reopens personal
    chats (`Router.chatRestoreIsCurrent` requires the Home tab). A Team Space
    selection from an earlier account is reset by `resetAccountScope` and by
    `setTeamSpaceHidden(true)`.
- **Settings › Team Space (4):** `AccountTeamSpaceSummary.comingSoon` → `.hidden`.
  `AccountSettingsState.visibleSections(in:teamSpace:)` drops Team Space from
  the index, and `resolved(_:teamSpace:)` turns a Team Space entrance or legacy
  route into the index. The detail's Coming soon section is gone.
- **Discover rows and sheet (5, 7):** `StoreShelfPlan` takes a `listed`
  filter. `StoreScreen.listed` drops any row whose status would be
  `.comingSoon` (`StoreBetaGate.listsRow`), so unowned hires and skills are
  not in Featured, Skills, Assistants or search, and their sheet can't be
  opened. Owned items, pets and apps are unchanged. A catalog left with
  nothing shows the existing empty state.
- **Empty Assistants shelf (6):** drawn only with beta features. Beta accounts
  are unchanged. *Superseded in 1.0.12: the shelf is deleted for every
  account (see "1.0.12 update").*
- **Ready to hire (8):** `StoreBetaGate.hireShelf` returns no listings without
  beta. The sheet is then the make-your-own form, exactly as for an account
  with no listings. The non-beta "Coming soon" button branch is removed.
- **Find more skills (9):** drawn only with beta features. The assistant's own
  skills stay listed.
- **Connections (10, 11):** the Apps section is removed, and the Google
  section is drawn only once its capability is live. Both apply to **every
  account**: neither row is a beta feature, and both only ever said "Not
  available yet". When Google goes live, its row is exactly as before.

## Left visible, and why

- **12, 13 (beta revoked mid-flow):** only an account that had beta features
  when it started a hire or purchase can reach these. They keep the
  in-progress flow honest (`testRevokingBeta…` UI tests). A public account
  never starts the flow, because `ListingHireFlow.press` and the Store gate
  refuse without beta.
- **14 (model picker "Sonnet 5.5 · Coming soon"):** not beta-gated; it is the
  desktop's line-up announcement and shows to beta accounts too. Hiding it
  changes the model picker for everyone, which lane rules and "beta keeps what
  it sees" keep out of this lane. **Owner decision needed** before 1.0: it is
  the one remaining "Coming soon" a reviewer can see. *Resolved: SMALL1
  (1 Dec) stopped listing it; 1.0.12 removes the row from the projection
  entirely (see "1.0.12 update").*
- **15 (Memory "Not available yet"):** part of the memory disclosure row
  (audit B2's privacy surface), not a feature entry point. Changing it belongs
  with B2's consent work.
- **16, 17, 18:** fallbacks that don't render in the live app for a normal
  account (missing reader, unknown state, scripted host only).

## Verification

- `swift`/`xcodebuild` Debug compile: **skipped**. `sysctl vm.swapusage` showed
  637 MB free, below the 1.5 GB bar. The hosted lane check does the full
  compile and tests.
- `TeamSpaceBetaGateTests` (AtumChat): built as a standalone XCTest bundle from
  `Badge.swift`, `TeamSpaceBetaGate.swift` and the test file. 5/5 passed.
- `ios/UITests/*.swift`: type-checked against the iPhone Simulator SDK
  (`-D DEBUG -enable-bare-slash-regex`), with an `AtumChat` module built from
  current sources. No errors.
- Every changed Swift file parses (`swiftc -parse`).
- `python3 scripts/design_lint.py`: OK. `tests.test_design_lint`,
  `tests.test_copy_keys_in_pin` and `tests.test_ios_project_sources`: OK.
  `git diff --check`: clean.
- `python3 scripts/public_guard.py --base origin/main --head HEAD`, run on its
  own after the commit: `PASS`, exit 0.

New and updated tests:

- `AppTests/AccountSettingsStateTests`:
  - `testHiddenTeamSpaceIsNotListedAndItsRouteOpensTheIndex` (non-beta and beta)
  - `SettingsRouteTests.testHiddenTeamSpaceIsNeverADestination` (every Router
    route, hide while shown, show again)
  - `testBarOrderDropsTeamSpaceOnlyWhenHidden`
- `AppTests/StoreCommercePresentationTests`:
  - `testWithoutBetaComingSoonRowsAreNotListed`
  - `testShelfPlanDropsUnlistedHiresAndSkillsEverywhere` (with a beta control)
  - `testHireShelfNeedsBetaFeatures`
- `Tests/AtumChat/TeamSpaceBetaGateTests`: renamed to the `.hidden` gate.
- UI:
  - `TeamSpaceDailyUITests.testWithoutBetaFeaturesTeamSpaceTabIsAbsent`: a
    Team Space route stays on Chats; no tab, page or "not ready" text.
  - `testWithBetaFeaturesTeamSpaceTabIsPresent`.
  - `HomeShellUITests.testWithoutBetaFeaturesSettingsHasNoTeamSpace`.
  - `ListingHireUITests.testWithoutBetaFeaturesThereIsNoHireShelfAndMakeYourOwnWorks`,
    plus the revocation test's last step now expects no shelf.
  - `StoreCommerceUITests.testWithoutBetaFeaturesUnownedHiresAndSkillsAreHiddenAndPetsStayForSale`.
  - `testWithBetaFeaturesHiresAndSkillsAreListed`.

### Hosted lane check

After the coordinator pushes this commit to `wip/rel-b1` (see
`docs/ci-lane-check.md`):

```sh
gh workflow run lane-check.yml --ref main \
  -f ref=wip/rel-b1 \
  -f app_tests="AccountSettingsStateTests SettingsRouteTests StoreCommercePresentationTests" \
  -f swift_filter="TeamSpaceBetaGateTests|PhoneTabAvailabilityTests"
```

The changed UI test classes run in `ui-tests.yml` on the pull request:
`TeamSpaceDailyUITests`, `HomeShellUITests`, `ListingHireUITests` and
`StoreCommerceUITests`.

## Merge notes

- Lane HDR1 (root headers, scroll edges) also touches `RootTabs.swift`. This
  diff there is limited to the tab list, the tab label/value and icon tint,
  the deleted Team Space page and the `barOrder` helper. The bar's scroll-edge
  comment block is untouched.
- Lane SRCH1 (Chats search): no shared files.

## 1.0.12 update (ASC 2.5.19, 9 Dec 2026)

Branch `fix/v1012-asc-2519-slice-b` (Slice B of `REQ-ASC-2519-REJECT-01`).
The rejection was Guideline 2.5.19 ("hidden, dormant, or undocumented
features"). The gate itself is kept for 1.0.12 (option D in the remediation
plan): it is an account entitlement, the review account is enrolled, and the
notes describe every gated feature. What changed:

- **Row 6, empty Assistants shelf:** `assistantsSoonSection` and its
  `store.assistants.soon` identifier are deleted from
  `ios/App/Store/StoreScreen.swift`. An empty Assistants shelf is not drawn for
  any account. In 1.0.12 no account has assistant listings (Platform P-4), so
  an entitled reviewer would otherwise have seen "Coming soon" here.
- **Row 14, model picker announced row:** `ManagedModelLineup.announcedID`,
  `Tagline.flagship`, `PhonePickerCopyKey.taglineFlagship` (and its pending
  strings) and `PhoneModelPickerCatalog.Entry.isComingSoon` are deleted. The
  projection's `lineupRows` lists only the served aliases (and a separately
  named saved alias), so the row is no longer in the binary, not just filtered.
- **Wording:** this plan, `docs/ports/r16-beta-gates.md` and
  `TeamSpaceBetaGate`'s doc comment now state the rule as above. No behaviour
  of `betaFeatures` changed.

Rows 12 and 13 (beta revoked mid-flow) are unchanged: they need an account
whose entitlement is withdrawn during a hire or purchase, and hires are not
offered in 1.0.12. Row 15 (Memory "Not available yet") is unchanged and is
on the coordinator's acceptance walk (`docs/release/app-review-1.0.12.md` §4
item 5).
