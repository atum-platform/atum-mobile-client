# r16 beta gates: Team Space, Discover hires and skills, Researcher

> **Superseded for accounts without beta features (REL-B1, 1 Dec 2026).** An
> account without the entitlement gets no placeholder UI for these surfaces
> instead of greyed ones: no Team Space tab or Settings section, no unowned
> hires or skills in Discover, no Ready to hire shelf, and no "Find more
> skills". The App Review account has the entitlement and reviews every gated
> feature; the Notes for Review describe each one
> (`docs/release/app-review-1.0.12.md`). Entitled accounts are unchanged,
> except that 1.0.12 removes the empty Assistants "Coming soon" shelf for
> everyone. See `docs/plans/rel-b1-hide-placeholders.md`.

Branch `feat/r16-beta-gates`, based on the r15 integration
`origin/feat/r15-phone-parity` (`1d055e6b`).

## Owner asks

- 29 Nov 2026: "we also removed the bell icon, graying out team space and some
  items in store/ discover ... should we do the same to mobile". The answer was
  yes, match desktop.
- 30 Nov 2026: "team space still available". TestFlight r14 had none of this.

In scope: (a) Team Space is greyed "Coming soon" and can't be entered by
accounts without beta features. (b) Discover hires, skills and the Researcher
hire are greyed for the same accounts, and dimmed Discover rows say why
(desktop #191).

Out of scope: the bell, which another lane owns, and the screen titles, root
headers and roster filter row, which lane L1 owns. This branch doesn't touch
any of them.

## Desktop references (atum-desktop `origin/main` 0bd34f63, read-only)

- #132 (`70464afa`): Team Space rail item greyed, labelled `Team space · Coming soon`
  and shown with no badge (`app.tsx` `teamSpaceSoon`, `workspace.tsx`
  `data-team-space-coming-soon`). Store hires and skills: `store-card.tsx`
  `storeItemComingSoon`, `store-detail.tsx`. Hire shelf: `listing-hire.tsx`,
  `agent-roster.tsx`.
- bf588fcc (wave 4g phone copy): exports
  `src.matrix.mobile-device-copy.mobileDeviceCopy.teamSpaceSoon` in all five
  locales.
- #145 (`0dfff653`): the assistant card's Skills popover keeps its skills listed.
  "Find more skills" is disabled at 50% opacity and ends in "Coming soon", with
  the label `Find more skills: Coming soon` (`skills-popover.tsx`). The composer
  paperclip's "Add a skill" is greyed too.
- #191 (merged 29 Nov, `2c9ebc09`): a Discover app that can't open dims only its
  tile. In place of its subtitle it shows "Coming soon" (`roster_state:
  coming_soon`) or "Unavailable" (`discover-view.tsx`). A working app is never
  dimmed.

## Reused from the 26 Nov branches (never shipped)

The old commits were cherry-picked with `-x`, so each one names its source SHA:

| Old branch | Commits | Port notes |
| --- | --- | --- |
| `feat/w4-z-beta-flag` | `df587898`, `b478806b` | Two conflicts: `LiveAppModel.context.didSet` now also retires `assistantProjections`, and the domain allow-list now includes `lookGalleryURL`. Both resolved by keeping both sides. |
| `feat/w4-z2-store-researcher-gate-r3-ui` | `15fd08c5`, `f1feeab7`, `ee12f83c`, `2166cada`, `537ab565`, `08ab99bb` | Applied cleanly on the renamed Discover (the type and file names are still `Store*`). |
| `feat/w4-z2-store-researcher-gate-r3-sol` | `28e5b4bd` (StoreKit top-up dispatch gate, reversed-key retirement) | r3-sol and r3-ui split from `2166cada`, so both are taken. The only conflict was in the port doc: both round sections are kept. |
| `feat/w4-z3-team-space-gate` | `d6ddae90`, `aa29ba0e` | r15 replaced `openRequestGeneration` with `Router.navigationGeneration`. `landOnTeamSpaceComingSoon` now relies on `showTeamSpaceRoot()` → `claimNavigation()` to supersede in-flight opens. |

The old port docs stay as they were: `w4-z1-beta-features.md`,
`w4-z2-store-researcher-gate.md` and `w4-z3-team-space-gate.md`.

## r16 integration changes (new in this branch)

- **One scripted flag.** `ScriptedHomeHost` builds its Team Space gate from
  the same `betaFeatures` state that the Store and Researcher read
  (`AtumDebugLaunch.scriptedBetaFeatures`, `-AtumScriptedBetaFeatures NO`). Z3
  used to parse the flag a second time. A revocation walk now flips both.
- **Tab label from the export.** The gated tab's VoiceOver label is the exported
  `mobileDeviceCopy.teamSpaceSoon`, so the phone no longer joins the title and
  status itself. `TeamSpaceBetaGate.tabLabel` was removed.
- **Settings › Team Space** (W4-AJ1 added this section in r15). Without beta
  features, the section shows only the greyed page's two lines:
  `desktop.surfaces.comingSoon`, with a footer `desktop.surfaces.comingSoonHelp`.
  It shows no company, no tab links and no "Open Team space"
  (`AccountTeamSpaceSummary.gated(by:)`). Each of those rows would only lead
  to the Coming soon page.
- **Discover app rows (#191).** `LiveProductStoreApp.isComingSoon` comes from
  the catalog `roster_state`. An unavailable app's row shows
  `unavailableReasonKey` in place of its subtitle: `desktop.atum.discover.comingSoon`
  or `desktop.atum.discover.unavailable`. Only the tile dims, at
  `StoreBetaGate.dimmedOpacity` (0.55, the same rule as the desktop row). The
  whole row is no longer dimmed to 0.6, and the "Coming soon" text no longer
  repeats at the trailing edge.
- **Assistant card (#145).** Without beta features, "Find more skills" is
  disabled at 50% opacity and ends in "Coming soon" instead of the arrow. Its
  label reads "Find more skills: Coming soon" and its identifier is
  `assistant.card.skills.find.soon`. `ScriptedChatHost` now installs
  `\.atumBetaFeatures` from the scripted flag, so existing chat walks keep
  the beta-on card.
- The scripted Store has a new opt-in flag, `-AtumScriptedDimmedApps`. It adds
  a coming-soon app (Atlas) and an unavailable app (Orbit) to the Apps shelf.

## Decisions

- **Settings trip (gap).** Desktop lets a Settings trip open the workspace's
  settings while Team Space is Coming soon (`comingSoon={teamSpaceSoon &&
  !settingsTrip}`). On the phone, company settings live inside
  `TeamSpaceScreen`, which the gate takes out of the hierarchy. If it stayed,
  closing the sheet would show the workspace. The phone therefore greys the
  Settings section instead. Porting desktop's exception would need a company
  settings host outside Team Space.
- **Composer "Add a skill" (#145).** The phone composer has no skill entry, so
  there is nothing to grey.
- **Discover reason copy.** Desktop's "Coming soon" here comes from
  `t.surfaces.comingSoon`. The phone uses the existing
  `desktop.atum.discover.comingSoon`, which has the same text in all five
  locales. Desktop's "Unavailable" is the store copy's `unavailable`, which is
  exported as `desktop.atum.discover.unavailable`. That key's Vietnamese is
  "Chưa bán" ("not for sale"), the desktop's own Vietnamese text. No key is
  missing, and no new strings or keys were added.

## Gaps and follow-ups

- Settings-trip exception (above).
- The notification service extension still shows company notifications with
  their Team Space names. Only the tap is gated (carried from Z3).
- Home search still lists Team Space channels for a gated account. Opening one
  lands on Coming soon, which matches desktop `globalChannels` (carried from Z3).
- #191's squircle app faces on the roster and chat surfaces are not part of
  this lane.

## Verification (30 Nov 2026, no local xcodebuild: swap nearly full)

- `xcrun swiftc -parse` on every Swift file touched against the r15 base:
  clean.
- `swift test --filter 'TeamSpaceBetaGateTests|AccountBetaFeaturesTests|OIDCSignInTests|OIDCTests|NativeDomainClientTests|ApplePurchaseCoordinatorTests|PhoneTabAvailabilityTests|AtumCopyTests'`:
  232 tests, 0 failures (224 in the AtumDesignTests bundle and 8 in
  AtumChatTests). `AtumCopyTests` now also pins `teamSpaceSoon` and
  `discover.unavailable` in all five locales.
- `python3 scripts/design_lint.py`: OK (597 baseline findings, baseline unchanged).
- `python3 scripts/public_guard.py --base origin/main --head HEAD`: exit 0
  (`PASS: 59 new commits`, no leaks found). `git diff --check` is clean.
- Hosted CI should run: the AppTests `StoreCommercePresentationTests`
  (including the new `testOnlyAnUnavailableAppHasAReasonLine`),
  `ListingHireStateTests` and `AccountSettingsStateTests`, and these UI tests:
  - `TeamSpaceDailyUITests.testWithoutBetaFeaturesTeamSpaceIsComingSoon`
  - `HomeShellUITests.testWithoutBetaFeaturesTeamSpaceSettingsIsComingSoon` (new)
  - `StoreCommerceUITests`: the beta-off walks, the revocation and pending
    walks, and `testDimmedAppRowsSayWhyInPlaceOfTheirSubtitle` (new)
  - `ListingHireUITests`: all three
  - the beta-on regressions `HomeShellUITests` and `TeamSpaceDailyUITests` in full

## Lane check fix (coordinator, 30 Nov 02:1x ICT)

Hosted lane check 46296945165 failed `testEveryExportKeyThePagesReadExistsInAllFiveLocales`: it read `desktop.atum.protons.balance` with no arguments, and that key takes the total. The key is dropped from the no-argument sweep; `testTheBalanceLineCarriesOnlyTheTotal` already reads it with arguments in all five locales. Test-only, no visual change.

### 30 Nov 2026 · Researcher hosted UI checks

Run 46306473743 reached the disabled Coming soon action at AX5 and then
looked for the lazy shelf heading after scrolling it offscreen. The test
now checks the heading as it reveals the shelf, then checks the action's
layout, disabled state, lack of a hire request and the Make your own form.
The second failure timed out in XCTest's predicate waiter even though
the reported Researcher success label had identical UTF-8 bytes to the
expected value. The test now waits for a static-text query combining
identifier and exact localized label, one match per snapshot. The app's
copy, listings and beta gate keep their existing behavior. Rerun all
`ListingHireUITests`; the changed source parsed locally.
