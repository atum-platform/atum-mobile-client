# Integrated app panel: About, reachable Connect and agree again, Bot API Withdraw (iOS slices 2 and 5)

Owner request (2026-12-12): "yes let's do the account management and settings section too, make it
standard across all apps". Plan: account-settings plan revision 3 (coordinator session memory
`integration-seams-1212/account-settings-plan.md`, §2, §3 D2–D4, §4.2–§4.5, §5, §6, §7, §8.1–§8.2),
lane L4. Copy: the copywriting owner's locked L0 table (`account-settings-copy-l0.md`, all 77 keys
locked 2026-12-13). Desktop reference: atum-desktop #366 (slices 2–4, `main` 8efd429b), #367
(slice 5, `4f21df02`) and #372 (post-0630 Bot API Withdraw). Platform reference: atum-platform#1196
(`spec/app-catalog/v1.2`, live on prod Shell `1b28a4422`) and migration `0630` (live).
**Built, not live:** committed locally on `feat/app-manage-slice2-ios` from `origin/main` 5b1e201e
(iOS slice 1, #193). No push, PR, CI or release from this lane.

Slice 3 (`app_manage` management routes) is **not** here: it waits on open iOS PR #186 (the
route-review header).

## What changed

### 1. Slice 2: About

- **Catalog fields** (`ios/Sources/AtumNativeAPI/AppCatalog.swift`): `AppDescriptor` gains
  `developerName`, `websiteURL` and `supportURL` beside the existing `termsURL` and `privacyURL`.
  URLs go through the same `optionalLegalURL` helper and so the same rule
  (`AppOnboardingPolicy.validLegalURL`). A malformed About link is dropped on its own: it never
  fails the catalog and, unlike Terms and Privacy, never sets `hasMalformedLegalURL`, so it never
  blocks onboarding. `developer_name` is trimmed and kept only at 1–120 UTF-16 units. An entry
  without the fields decodes exactly as before.
- **About model** (`ios/Sources/AtumNativeAPI/AppAbout.swift`, new): `AppAboutPresentation(app:)`
  is nil (section hidden, heading and all) unless the descriptor has a description, a developer or
  at least one link the phone would open. Links come in the plan §6 order (Website, Privacy policy,
  Terms, Support), each only when `LinkPolicy.appContentDecision(for:) == .allow`, with its host as
  the trailing value.
- **Panel** (`ChatInfoSheet.swift`, `AppManageSections.swift`, `ChatPanelHost.swift`): the home
  gets "About {app}" (curated Phosphor `info`, present in `PhosphorSymbols.curatedNames` and the
  asset catalog) after the conversation controls and before Delete chat, in the locked §6 order:
  Identity → Pages → Account → Settings → Conversation → About → Delete chat. It pushes
  `ChatPanelPolicy.Page.appAbout` inside the sheet. The screen shows the description, the
  developer, and the link rows; each link row carries the accessibility hint "Opens in browser" /
  "Mở trong trình duyệt" and opens in the existing app-content viewer (`AppContentBrowser(url:)`,
  every navigation through `LinkPolicy.appContentDecision`), the same viewer the chat uses for an
  app's own terms page. The policy is checked again at the tap.
- **URL parity seam (plan §3 D2):** the platform pack `spec/app-catalog/v1.2` is copied verbatim
  into `ios/Tests/Fixtures/app-catalog-v1.2` (digest `81c57c3d…` re-verified). iOS accepts every
  `accept` vector unchanged, and refuses the malformed classes in the `reject` list cleanly (wrong
  scheme, credentials, fragment, whitespace/control/non-ASCII, broken percent escapes, empty, over
  2,048). Where iOS is looser than the platform (a query, an explicit port 443, an IP literal,
  dot segments), that is the plan's intersection rule: the platform refuses those at registration,
  so they never reach a catalog. `validLegalURL` itself is unchanged, so first-party copy-export
  legal pages are unaffected.

### 2. Slice 5: Connect, Reconnect and Agree again where reachable

- **Gate** (`AppManageReachability.onboardingReachable`, `AppManageState.swift`): a pure,
  side-effect-free check for `legacy_turn`, a startable app under `AppStartPolicy.action`
  and a resolved legal URL. The live model's `LiveAppModel.appOnboardingStart` is the
  guard of `prepareAppOnboarding` factored out unchanged (client, copy export, locale, signed-in
  session), and `appOnboardingReachable` requires both. So the panel offers exactly the flow that
  then runs.
- **Mapping** (`AppManageMapping.account/permission`, new `reach:` argument): Connect (never
  linked) or Reconnect (unlinked) only in a fresh, not-linked state; Agree again only in a fresh
  not-given or withdrawn state. Never while linked, allowed, stale, loading, unknown or can't-check.
  When the flow is not reachable the screen shows the locked line
  (`appManage.account.connectUnavailable`, `appManage.settings.consent.agreeUnavailable`), never a
  disabled button. The Bot API "may still recognise you through its own sign-in" note is kept.
- **Guest recovery.** An unlinked guest flow restores consent only. The account screen shows
  the unavailable line. Permissions offers Agree again when the bot status supports starting
  the flow, using the same guest mode selection as onboarding.
- **Action.** `AppManageSession.onboardingHandoff(for:)` captures the binding behind the tapped
  row. The chat consumes the handoff once in the panel sheet's `onDismiss`. The session checks
  the account generation, installation, app, version, active room and selected action again
  before running `prepareAppOnboarding`. A room change or a forced dismissal clears the handoff.
  The pages' own single Connect (`info.app.connect`) is untouched.
- **Refresh after it finishes:** `completeAppOnboarding` already re-reads the catalog
  (`refreshDomainReads`); it now also bumps `appOnboardingRevision`, which is part of the panel's
  `trigger`, so an open panel re-reads the connection and the status even when the catalog facts
  read the same (slice 1 review R1 P2-1).

### 3. Post-0630 Bot API Withdraw

`AppManagePolicy.botAPIWithdrawEnforced = true` (desktop `BOT_API_WITHDRAW_ENFORCED`, #372). Bot API
apps now offer Withdraw under the same confirmed-or-unknown rule. The wording stays neutral
(R3-A3): `withdrawConfirmBodyPages` says messages still reach the app; nothing says pages or
messages stop. The v2-only `manage.permission.withdrawn.v2` line waits for slice 3.

### 4. Slice 1 P2 follow-ups (waived in round 2, done here)

- **Post-confirm eligibility read (Sol R2 P1-2, reclassified P2):** a confirmed action records an
  `AppManagePendingDispatch` (binding, dispatch, ticket, write serial before its claim). A read
  begun before the confirmation that completes before the dispatch check now lands its values
  (`land`), so the gate sees it; it settles and reports nothing. After dispatch it is dropped, as
  before. A gate refusal is recorded (`AppManageDispatch.refuse`) and the action is dropped
  silently (nothing sent, nothing reported, the screen read again), matching the binding rule.
- **Failed-read provenance:** `AppManageRead.loading` carries `afterFailure`. Reloading a failed
  read keeps it marked, and the dispatch check (`settled`) treats it as stale, never as current.
  The agreed fallback still holds for a value kept from a fresh read.
- **Reviewer's test:** `testAnIneligibleReadLandingAfterConfirmBlocksTheStaleDispatch` (and the
  Withdraw twin): the write and the local closure never run.
- **Catalog-only refresh (R1 P2-3):** `LiveAppModel.refreshAppCatalogOnly()` reads and publishes the
  catalog alone, under the same `AppCatalogRefresh` revision fencing. The publish block was
  extracted from `refreshDomainReads` into `publishAppCatalog` (onboarding cancel, Bot API direct
  start, identity refresh unchanged) and both paths call it. The panel's post-action catalog read
  no longer waits on the roster, store or wallet.

### Copy

The 14 locked slice 2 and slice 5 strings are added to `AppManagePendingCopy` under desktop's
`manageCopy` paths (`sectionAbout`, `about.{row,title,developer,website,privacy,terms,support,
opensInBrowser}`, `account.{connect,reconnect,connectUnavailable}`,
`settings.consent.{agreeAgain,agreeUnavailable}`), verbatim (checked by script against the lock:
14 × EN/VI, 0 mismatches). `appManage.account.connectInChat` is desktop's hand-off to the chat's
setup card; the phone opens its onboarding sheet directly and does not use it. The pinned-export
refresh stays deferred: `AppManageCopy.text` asks the pin first, so the export replaces the table
with no code change.

## Native reuse (inventory, `file:line` at this commit, paths under `ios/`)

| Need | Reused | Where |
| --- | --- | --- |
| URL rule | `AppOnboardingPolicy.validLegalURL` and the catalog's `optionalLegalURL` helper | `Sources/AtumNativeAPI/AppOnboarding.swift:41`, `Sources/AtumNativeAPI/AppCatalog.swift:153` |
| Legal URL resolution | `hasRequiredLegalURL`, `resolvedLegalURL`, `legalURL` | `AppOnboarding.swift:81`, `:63`; `AppCatalog.swift:116` |
| Disclosure reader | `AppOnboardingPolicy.supports(disclosureVersion:for:)` | `AppOnboarding.swift:206` |
| Direct-intake start | `AppStartPolicy.action(for:…)` | `Sources/AtumNativeAPI/AppStart.swift:29` |
| Guest wording | `AppStartPolicy.guestReady` | `AppStart.swift:80` |
| Link filtering | `LinkPolicy.appContentDecision(for:)` | `Sources/AtumChat/LinkPolicy.swift:269` |
| Link viewer | `AppContentBrowser(url:design:close:)`, as for an app's terms page | `App/Chat/Views/SafariView.swift:841`, `App/AppRoot.swift:1283` |
| Onboarding flow | `prepareAppOnboarding` (guard factored into `appOnboardingStart`) and the root `AppOnboardingSheet` | `App/LiveAppModel.swift:4686`, `:4720`; `App/AppRoot.swift:1290` |
| Catalog re-read on Connect finish | `completeAppOnboarding` → `refreshDomainReads` | `App/LiveAppModel.swift:5885`, `:10585` |
| Catalog revision fencing | `AppCatalogRefresh`, publish block shared by both paths | `App/LiveAppModel.swift:10687`, `:10730` |
| Push inside the panel | `NavigationLink(value: ChatPanelPolicy.Page…)` + `ChatPanelHost.destination` | `App/Chat/Views/ChatInfoSheet.swift:698` (Members row) |
| Rows, screens, outcome rule | slice 1's `AppManageRow`, `AppManageLine`, `AppManageSession`, dispatch gate | `App/Chat/Views/AppManageSections.swift`, `Sources/AtumNativeAPI/AppManageState.swift` |
| Glyphs | `AppPanelGlyph.asset` over curated `info`, `arrow-square-out` | `App/Chat/Views/AppPanelPages.swift:102`, `App/DesignSystem/PhosphorSymbols.swift:319` |
| Pages' Connect | `info.app.connect`, unchanged | `App/Chat/Views/AppPanelPages.swift:167` |

Thin new code: three optional catalog fields; `AppAboutPresentation`; the reachability predicate;
the `reach` argument on the two mappings; the pending-dispatch late landing and the provenance
flag; one panel page case, one section and one screen; the catalog-only refresh; and the scripted
fixture modes. No slug, app name or app URL is in any of it (the scripted debug fixture's app is
the only named one).

## Decisions taken

1. **About reads the catalog only** (plan D3): no manifest, so a chat-only app shows it too.
2. **`validLegalURL` is not tightened** to the platform's full reject list. The seam's promise is
   that iOS accepts everything the platform accepts; tightening would risk first-party copy-export
   legal pages in released builds for no gain.
3. **A malformed About link never blocks onboarding.** Only Terms and Privacy keep the fail-closed
   legal rule.
4. **Connect closes the panel first** so the root can present onboarding after sheet dismissal.
5. **A gate refusal is silent** (nothing sent, nothing reported), the same as a binding change at
   dispatch; before, an eligibility refusal at dispatch showed "couldn't confirm".
6. **Scripted fixture:** `-AtumScriptedAppManage reconnect|unreachable` (through the real
   `AppManageReachability`, with or without a legal URL) and `-AtumScriptedAppAbout declared|none`
   (Support declared as a checkout page, so the link policy holds it).

## Verification (MacBook Air, Swift 6.4.2, Xcode 27.2)

See the session log `docs/session-log/2026-12-14-app-manage-slices2-5-ios.md` for the table.

The review fix adds guest-flow and room/account handoff regressions.
`cd ios && swift test --filter AppManageStateTests` passed all 43 cases during review.

Not run here: the app target build, `AtumMobileTests` and `AppSidePanelUITests` (six new or changed
cases). This Mac has about 2.5 GiB free and the app needs the MatrixRustSDK package; hosted
lane-check and the UI shard (or the Mac mini) are the verdict. Live acceptance (an adopter that
declares `about`; Withdraw on a Bot API app confirmed on a second device) is plan §8.6, not done.

## Left for later

- Slice 3 (`app_manage` management routes, `manage.permission.withdrawn.v2`) after iOS PR #186.
- Refresh the pinned desktop copy export; then drop `AppManagePendingCopy`.
- Retire `firstPartySlugs` / per-app terms keys once those apps declare `about` (plan §9).
