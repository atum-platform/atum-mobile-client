# Plug-and-Play Wave A — Slice A5 (iOS), 2026-12-14

Governing plan: Plug-and-Play Platform Architecture, Revision 3a (SHIP), §3 **A5. iOS**
(`I-a1`–`I-a7`, `I-c1`). Copy: Gemini 4 Neon's 5-locale lock (`plug-and-play-copy-lock.md`
§2.1, §2.3–§2.7). No migration. Branch `feat/plug-and-play-a5-ios`.

## What changed

### `I-a1`, `I-a3`, `I-a4` — `LegacyContainedOnboarding`

- New frozen type `ios/Sources/AtumNativeAPI/LegacyContainedOnboarding.swift` with exactly two
  entries:
  - `moon`: disclosure `3`, the five typed fields (`preferred_name` text, `dob` date,
    `birth_time` time, `birth_city` text, `gender` select with options exactly
    `{male, female}`), birth intake copy.
  - `andy`: disclosure `2`, complete with no fields and nothing missing, no birth copy.
- `AppOnboardingPolicy.supports`, `AppOnboardingPolicy.acceptsIntake` and
  `AppOnboardingCopy.hasBirthIntakeCopy` read it. Every other app keeps the generic rule
  (`genericDisclosureVersion == 1`; the intake schema the provider declares, already validated
  by `AppIntakeStatus`).
- The decision is keyed by the table's slug, never by the intake's field names: the consent copy
  is built before any intake result exists. A test shows a generic app sending Moon's exact field
  names is still read generically.
- `LegacyContainedOnboardingTests.testTableIsFrozenAtExactlyMoonAndAndy` refuses a third entry.

### `I-a2` — explicitly unchanged

`AppOnboardingPolicy.firstPartySlugs` and the Terms export (`AppOnboardingCopy.swift`
`exportTermsState` / `termsKey`) are untouched until Moon and Andy declare `about.terms_url` on the
release matrix. A test pins `firstPartySlugs == ["moon", "andy"]`.

### `I-a5` — cold-start hide-only protection (P0-6)

New `ios/Sources/AtumNativeAPI/MobileBotRoomExitGuard.swift`:

- `MobileAppBotRoomPolicy.officialBotLocalparts` stays the permanent, protection-only bootstrap,
  frozen at `["app-moon", "app-andy"]` by `BotRoomColdStartTests.testBootstrapIsFrozenAtItsTwoValues`.
- `BotIdentityCache` / `BotIdentityCacheStore`: persisted per `(account user id, homeserver)` in
  the app's defaults (key = full SHA-256 of the scope). Additive only: every successfully parsed
  catalog response's bot IDs are absorbed in `LiveAppModel.readApps`, even when superseded for display. A response never
  removes an entry; entries leave only on sign-out of that account (`LiveAppModel.signOut`).
  Bounded at 256 IDs — when full, new IDs are not added (eviction would be a reduction); an
  uncached bot is still protected because only a loaded marker + pointer state can resolve an
  `@app-…` room as a person's.
- `MobileBotRoomExitPolicy.resolve`: a one-to-one room is **hide-only** when the live catalog, the
  cache, the bootstrap, the room marker (`io.atum.app_bot.dm`) or any pointer
  (`io.atum.app_bot.dm.<appID>`) names it. A destructive leave/forget is allowed only when the
  other member is in none of catalog/cache/bootstrap and a live marker probe returns 404.
  A non-`@app-` peer then establishes a person unless a pointer names the room. For an `@app-` peer
  the policy would also require an exhaustive pointer read. The SDK reads individual keys and the
  v1 catalog can omit apps, so this case stays hide-only on the phone, including for a person
  with that prefix. Failed probes and incomplete membership hide. Synchronized membership with
  two or more distinct peers still permits Leave group.
- `MobileRoomExitCoordinator.perform` re-evaluates at the moment of the action (`LiveAppModel.exitRoom`
  now gathers evidence when the action runs: SDK-cached marker then one homeserver state read,
  homeserver-synchronized membership, pointers re-read from synced account data after initial
  sync with a fresh catalog). A marker or pointer arriving after the menu was opened still turns
  the action into a hide. The hide uses the existing `MobileHiddenRoomLedger` (a bot room hides
  with its duplicates; any other unresolved room is hidden on this phone until a newer message).
- Cached hints protect only: nothing in this slice routes a send, creates a room or grants a bot
  affordance from the cache, bootstrap, marker or pointers. Row classification is unchanged.
- `LiveMatrixSession` conforms to `MobileRoomExitSession`; its `exit(roomID:forget:)` is the only
  leave/forget the Delete chat / Leave group path calls.

### `I-a6` — Featured without `pinnedSlugs`

`StoreFeaturedSelection.apps` no longer names any app. Rank: `0` already in the person's chats,
`1` available with `roster_default == true`, `2` any other available app; an explicit stable sort
by catalog index keeps catalog order (platform: `roster_order` then `app_id`) within a rank.
An explicitly shown shortcut counts as in chats. A default suggestion alone remains rank 1.
Fill-to-three and search-before-selection are unchanged. `roster_default` was already decoded
(`AppCatalog.swift` `rosterDefault`); it now flows through `LiveProductStoreApp.isRosterDefault`
(`LiveAppModel.storePresentation`) into `StoreShelfPlan` (`StoreCommercePresentation.swift`).

#### Production catalog — before and after

Inputs: catalog order troly (`roster_order` 0), moon (1), andy (2), skinexa (5); bundled
`roster_default` is `true` for Skinexa only (`apps/shell/src/lib/app-registrations.json`). An
operator `roster_policy` row (migration `0271`) can change these per audience; the phone reads only
the effective values. Featured shows at most three available, startable apps.

| Person's state | Before (`pinnedSlugs = ["moon"]`) | After (A5) |
| --- | --- | --- |
| Nothing in chats, all four startable | moon, troly, andy | skinexa, troly, moon |
| Moon in chats | moon, troly, andy | moon, skinexa, troly |
| Andy in chats | moon, andy, troly | andy, skinexa, troly |
| Troly not startable on the phone, nothing in chats | moon, andy, skinexa | skinexa, moon, andy |

Moon leads only while the person already chats with it or the operator's roster data puts it
first — the accepted behaviour change in the plan. Pinned by
`StoreFeaturedSelectionTests.testProductionCatalogSelection` and
`StoreCommercePresentationTests.testFeaturedRanksRosterDefaultAfterOpenChatsBeforeOtherApps`.

### `I-a7`, `I-c1` — notice reader and locked copy

- `AppBotMessage.Code` gains `groups_unavailable` and `direct_only_leaving` (the frozen v1 wire
  codes `andy_group_declined` and `andy_leaving` are unchanged). An unknown code still fails
  `AppBotMessage.parse`, so the row renders as ordinary text
  (`AppBotPolicyTests.testUnknownNoticeCodeRendersAsOrdinaryText`).
- Every notice except `rate_limited` now takes the app's display name. Missing or blank names use
  Desktop's localized `botFallbackName`. The generic pair is display-only on Bot API transport.
- `AppBotNoticePendingCopy` (AtumChat) holds Neon's locked strings verbatim for `now_group`,
  `needs_intake`, `groups_unavailable`, `direct_only_leaving`, `andy_group_declined`,
  `andy_leaving` in `en`, `vi`, `ja`, `zh`, `zh-Hant`, interpolated in one pass and NFC-normalized.
  (`andyGroupNote` is Desktop-only and has no iOS consumer.)
- `AppBotNoticeCopy` (App) reads the export first **only once it carries the lock**: the lock's
  re-export adds `direct_only_leaving` together with the other keys, so that key's presence plus a
  one-string argument contract for both the marker and requested key marks the export current. Today's pinned export predates the lock
  (Moon/Andy named, birth wording), so the pending table is shown. Nothing was hand-edited in
  `ios/Vendor/AtumDesign`.

## Deferred / follow-up

- Re-export and re-pin `ios/Vendor/AtumDesign` from Desktop A4's `mobile-copy.ts` (copy lock §3.4
  step 5), then move `.appBotNoticeAndyGroupDeclined`, `.appBotNoticeNowGroup`,
  `.appBotNoticeAndyLeaving` into the `[.text("Lan")]` branch of `ChatCopyContractTests` and
  delete `AppBotNoticePendingCopy`.
- The Delete chat confirmation wording still says "Delete chat" when the action resolves to a
  hide; a hide-specific line needs a copy-lock row.
- `AtumMobileTests` (incl. the updated `StoreCommercePresentationTests`) and
  `AppSidePanelUITests` run on the Mac mini; they were not run on the Air (disk).

## Verification

See the session log entry `docs/session-log/2026-12-14-plug-and-play-a5-ios.md` for the exact
command outputs.
