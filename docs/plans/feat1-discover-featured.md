# FEAT1 · Discover Featured on iPhone

Owner request, 1 Dec 2026 (TestFlight r17a)

> Right now in Discover, the Featured section is all coming soon. We should have at least some simple logic how to pick the Featured items here. For example the Moon app is clearly the most attractive right now and should be on top of the featured list

State · Implemented for r17 follow-up. Base `9dad5f2c` from release PR #129
includes APPS-CS `271e210c`.

## Inventory at the r17 base

- Discover uses the native signed-in Store and Apps reads, loaded alongside
  each other in `ios/App/LiveAppModel.swift:8086` and applied at
  `ios/App/LiveAppModel.swift:8118`. The endpoints are
  `GET /api/matrix/v1/store/catalog` and `GET /api/matrix/v1/apps`
  (`ios/Sources/AtumNativeAPI/NativeDomainClient.swift:57`, `:59`, `:399`,
  `:618`).
- The Store contract covers skills, hireable agents and pets. It supplies
  `featured` and `sortOrder`, plus offer, deliverability, ownership and Hub
  installation metadata (`ios/Sources/AtumNativeAPI/StoreCatalog.swift:23-49`,
  `:68-77`; `docs/contracts/provider/store/v1.1/contract.json:294-301`).
  iPhone filters to visible listings, sorts by ascending `sortOrder` then
  item ID and copies the flag into the live presentation
  (`ios/App/LiveAppModel.swift:8758-8788`). After search and the Hatch card fold,
  the shelf only checks the flag (`ios/App/Store/StoreCommercePresentation.swift:372-382`,
  `:398-415`). The beta gate runs later, when a row status is rendered
  (`ios/App/Store/StoreScreen.swift:396-411`,
  `ios/App/Store/StoreCommercePresentation.swift:146-165`). That is how the
  flagged hires and skills shown on r17a become “Coming soon”.
  The package's earlier read-only projection is exercised by
  `ios/Tests/AtumChat/StoreProjectionTests.swift:4-25`. The screen builds
  `StoreShelfPlan` at `ios/App/Store/StoreScreen.swift:149-163`.
- APPS-CS removes roster placeholders from iPhone Home and from the Store Apps
  shelf and its search (`ios/Sources/AtumNativeAPI/MobileMatrixPolicies.swift:310-327`,
  `ios/App/LiveAppModel.swift:8742-8752`,
  `docs/implementation/2026-11-30-drop-coming-soon-apps.md:10-22`).
  Featured could only hold Store items, so APPS-CS removed no Featured rows.
  The account-specific beta gate uses Store item ownership and kind, independent
  of app `roster_state` (`ios/App/Store/StoreCommercePresentation.swift:138-165`).
- The Apps contract supplies `availability`, optional `roster_state` and
  `roster_order`. The order is for the app roster and also orders the current
  phone Apps shelf. There is no Featured-specific flag/rank or install/open
  count on Apps, and Store has no popularity count or cross-catalog rank
  (`ios/Sources/AtumNativeAPI/AppCatalog.swift:60-92`,
  `ios/Sources/AtumNativeAPI/StoreCatalog.swift:23-40`,
  platform `packages/protocol/src/app-catalog.ts:55-85`,
  `packages/protocol/src/store-public/public.ts:17-40`,
  `docs/operations/roster-policy.md:5-14`). The platform applies owner policy
  and returns apps ordered by roster order then UUID
  (platform `apps/shell/src/lib/app-manifest.ts:205-223`,
  `apps/shell/src/lib/roster-policy.ts:79-90`,
  `apps/shell/src/lib/matrix-app-workspace.ts:50-75`). Roster order alone
  cannot guarantee Moon first. The vendored playground puts Moon at 5 and
  River at 0 (`ios/Vendor/AtumDesign/fixtures/playground.json:1100`, `:1143`,
  `:1157`, `:1173`).
- Desktop was inspected read-only at `origin/main` `a43bea606224`.
  The Matrix Store mounts `MatrixDiscoverView`
  (desktop `apps/desktop/src/matrix/apps.tsx:376-395`). Featured opens its
  Discover home, with an Apps preview first and then separate Agents and Skills
  previews (desktop `apps/desktop/src/matrix/store/discover-view.tsx:442-485`,
  `:686-691`). It drops app roster placeholders, ranks in-chats before add,
  uses `roster_order` then UUID within state and takes three. An openable app
  must be available and have a bot, surface, addressed context or link
  (desktop `apps/desktop/src/matrix/store/discover-view.tsx:277-283`,
  `apps/desktop/src/matrix/store/discover-sections.ts:17-27`, `:30-84`,
  `:111-137`). Each Store kind preview takes up to three, putting eligible
  flagged rows first, then other eligible rows, then coming-soon rows to fill
  the preview. It retains provider `sortOrder` and item ID within each
  group (desktop `apps/desktop/src/matrix/store/discover-view.tsx:165-167`,
  `:250`, `:269-275`, `:313-317`, `:446-454`,
  `apps/desktop/src/matrix/store/discover-sections.ts:111-129`).
- Desktop also has an Atum shell panel with two curated skills in
  `sort_order` and a pet gallery teaser that ranks bundled then curated pets.
  Its apps appear in their own tab (desktop
  `apps/desktop/src/app/atum/discover-panel.tsx:365-380`,
  `apps/desktop/src/app/atum/discover-skills-section.tsx:28-30`, `:92`,
  `apps/desktop/src/app/atum/skills.ts:89-105`,
  `apps/desktop/src/app/atum/discover-pets-section.tsx:83-90`).
  Neither desktop surface defines a unified editorial rank across apps and
  Store offers. The Matrix Store is the corresponding phone data path.

## Implementation

- Featured lists up to three apps with an existing Open or Start chat action
  and `availability: available`. APPS-CS already filters roster placeholders
  out of the app input. An eligible Moon leads. Other apps follow desktop's
  in-chats group before add, then catalog `roster_order` and UUID within each
  group. A joined app chat, linked account or visible shortcut counts as
  in-chats. Desktop can also open surface-only apps and links. iPhone
  Featured uses the actions its existing Store rows support
  (`ios/App/LiveAppModel.swift:8790-8822`,
  `ios/App/Store/StoreCommercePresentation.swift:395-398`,
  `ios/Sources/AtumChat/StoreFeaturedSelection.swift:1-17`).
- The mixed iPhone Featured shelf follows with desktop's Assistants and Skills
  previews, up to three each. Within a kind, provider-flagged rows lead and
  other eligible rows fill any remaining slots, preserving provider
  `sortOrder` and item ID within each group. It also retains catalog-featured
  pets from the phone shelf. Featured eligibility uses the actual row status,
  including ownership and pending delivery. Any row that would read
  “Coming soon” is excluded (`ios/App/Store/StoreCommercePresentation.swift:385-403`,
  `ios/App/Store/StoreScreen.swift:194-197`,
  `ios/Sources/AtumChat/StoreFeaturedSelection.swift:19-25`).
- The existing search predicates run before selection, and the existing
  Featured section appears only when there is a pick. App rows reuse the
  existing Open and Start chat handlers. The kind shelves keep their inputs
  and actions (`ios/App/Store/StoreCommercePresentation.swift:385-403`,
  `ios/App/Store/StoreScreen.swift:149-172`, `:294-353`).

## Platform and desktop follow-up

Add an optional `discover_featured_rank` to `atum.app-catalog/1` as additive
presentation metadata. Use the integer range 0…2,147,483,647 (0 is highest).
Assign Moon rank 0 on the platform. On both clients, filter to eligible apps
first, put ranked apps before unranked apps, order ranked apps by rank then
UUID, and keep the existing group/roster sort for unranked apps. Until rollout,
the phone's single slug fallback lives in
`ios/Sources/AtumChat/StoreFeaturedSelection.swift:5`. Remove it after both
clients consume the new metadata. Keep `roster_order` for roster and kind shelf
placement and keep the Store's existing `featured`/`sortOrder` contract for
offers. Desktop should also drop coming-soon filler from its Featured
previews. Contract tests should cover absent and duplicate ranks, an
unavailable ranked app, and mixed ranked and unranked apps on both surfaces.

## Verification

- Focused SwiftPM run on 1 Dec 2026 passed 167 tests with zero failures.
  It used the four suites in the dispatch command below, with
  `--scratch-path /Volumes/AtumTestFlight/feat1-discover-featured-spm`.
- Four shelf-plan cases also passed in a standalone macOS harness using
  the shelf projection and test cases with the SwiftPM libraries. It covered
  app and item membership, beta gating, empty Featured and query filtering.
- `python3 scripts/design_lint.py`, its 10 unit tests, `git diff --check`
  and Swift syntax parsing of the touched app and iOS test files passed.
- Check the committed revision with
  `python3 scripts/public_guard.py --base origin/main --head HEAD`.

The coordinator can dispatch the hosted check after staging the commit at
`wip/feat1-discover-featured` as described in [Hosted lane check](../ci-lane-check.md).

```sh
gh workflow run lane-check.yml --ref main \
  -f ref=wip/feat1-discover-featured \
  -f app_tests="StoreCommercePresentationTests S2StateTests" \
  -f swift_filter="StoreFeaturedSelectionTests|StoreProjectionTests|AppStartTests|NativeDomainClientTests"
```

The iPhone app build and AppTests await the hosted lane check. The existing
`S6SystemUITests` cases also cover Moon appearing in both shelves and opening
its chat from Featured. Those cases run with the UI suite.
