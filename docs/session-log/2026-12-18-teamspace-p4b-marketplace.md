# Team Space Marketplace on iOS (P-4b, browse only), 2026-12-18

Read-only phone slice of the company Store profile `atum.company-store/1`,
targeting TestFlight v1.0.28 (no version bump here; the captain bumps it).
Platform's profile is live (`X-Atum-Company-Store: 1`). The phone reads two
routes and nothing else: no hire, cancel, renewal, inventory or receipt
route, no price, and no link out. App Review 3.1.1 stays clean.

## What changed

- `AtumNativeAPI/CompanyMarketplace.swift`: closed decoders for
  `GET /companies/{id}/store/catalog` (`profile` must equal
  `atum.company-store/1`, `viewer.canAct`, up to 1,000 unique items) and
  `GET /companies/{id}/agents` (up to 500 unique agents, closed keys, state
  `preparing | ready | paused | ending`, nullable `matrixUserId`, `avatar` and
  `renewAt`, all validated when present; `renewAt` is never drawn). Each item
  reuses `StoreCatalogItem` and `StoreOwnership` and also requires
  `deliverable` and `ownership`. Its `#RRGGBB` accent is parsed to typed RGB
  (`CompanyWorkspaceThemeColor`, shared with Slice T), so views hold no hex.
  The Store credential keys plus `humanBearer` are refused at any depth
  (`StoreWire.forbiddenFields`, newly named in `StoreCommerce.swift`, plus a
  `nullableStoreTimestamp` helper).
- Visibility: an item shows when it is owned or visiting, or when it is
  available and deliverable. Order is featured first, then `sortOrder`, then
  `itemId`.
- `NativeDomainClient`: `companyStoreHTTP`. It allows exactly
  `companies/{id}/store/catalog` and `companies/{id}/agents`, GET only, with
  the profile header allowed on those two paths alone. Bearer custody, the
  single 401 refresh, redirect refusal and `NativeDispatchGate` are as for
  the theme route. A 403 or 404 on either route hides the page as soon as
  response headers arrive. Malformed responses also hide it. A timeout,
  rate limit or temporary server outage (408, 429, 500, 502, 503, 504) follows
  the transport failure policy.
- `AtumNativeAPI/CompanyMarketplaceStore.swift` mirrors
  `CompanyWorkspaceThemeStore`. It keeps a per-company cache for one account,
  with the generation and dispatch gate captured before yielding. Bind,
  sign-out and a new client wipe the cache and drop reads in flight.
  `A → Personal → B` never leaks. Failure handling:
  - A refusal on either read discards the cached answer for that company.
  - An initial catalog outage marks the company unavailable. A later outage
    retains the last answer and sets `refreshFailed`.
  - A team outage shows the fresh catalog and a warning. It retains the
    company's previous agents when present.
  - `isAvailable(for:)` is true only for the open company, and only when it
    has a visible card or a team agent, so the page is never a dead tab.
- `AtumNativeAPI/CompanyMarketplaceCopy.swift`: the 17 strings locked by the
  copy owner, verbatim in en, vi, ja, zh-Hans and zh-Hant. The app's `zh`
  maps to zh-Hans. The table sits in the package rather than `ios/App` so the
  package tests can check every locale; the app reads it with `design.locale`.
- `LiveAppModel`: `companyMarketplace` is bound beside the workspace theme
  (same account, client and `botCompanyID` fence). It reads when a company
  opens or changes and on every company directory or full product refresh,
  and is wiped on sign-out.
- `AppRoot` / `CompanyWorkspaceViews`: `TeamSpacePresentation.marketplaceAvailable`
  comes from the store for the displayed company only, and
  `TeamSpaceActions.companyMarketplace` carries the store. The tab strip, the
  remembered page and the overview's "hiring is being prepared" line all
  follow `marketplaceShown`, which needs both the answer and the actions.
- `App/Company/CompanyMarketplaceViews.swift` (registered in
  `project.pbxproj`), root `company.marketplace.page`, pull to refresh:
  - "On your team": a squircle face (an `mxc://` avatar, otherwise a
    monogram), the name, the matched catalog title and a semantic status pill.
  - "Available for your team": a glyph tile washed with the item's accent
    (the glyph stays in ink for contrast), localized title and summary, and
    kind and ownership pills that stack when they do not fit.
  - A tapped card opens `CompanyMarketplaceDetailSheet` (medium and large
    detents) with the description and a "Try asking" card. Its Copy prompt
    button shows "Copied" for 2 s and gives success haptics.
  - The agent row stacks at accessibility sizes. A themed company's
    "Visiting" pill is `accentText` on `accentSoft`.

No `x-atum-capabilities`, `CompanyList`/`CompanySnapshot`, `MARKETING_VERSION`
or `ios/project.yml` change.

## Review and fixes

- The general company transport cannot bypass the GET-only profile header.
  The public item decoder accepts additive fields, including a dual audience.
  Company items may also have a null install. A present install must match
  the item ID. The personal decoder keeps its existing rules. Both company
  timestamps require UTC and a valid calendar date.
- A retained pull action captures the company and binding generation.
  Cancellation propagates to its read. A directory or full refresh waits
  for the Marketplace read when the same company stays open.
- A company change resets the detail sheet. A refresh dismisses a changed
  or removed item. Large text stacks catalog rows, allows header and badge
  wrapping, and gives a wide tab strip horizontal scrolling.
- Five additional regression tests cover public item additions, generic
  transport rejection, both routes' outage and refusal behavior, late team
  answers, stale page actions and cancelled pulls. Checked all 85 translations
  against the original copy brief and verified sole app target membership.
  The focused Swift 6 simulator check uses the real API, Kit, visual system,
  theme, sheet helpers and tab strip with surrounding app dependencies stubbed.
  The installed SDK is 27.2 with a 26.0 deployment target. Device layout and
  the archived bundle still require the release lane.

## Initial verification before review

- `swift test --package-path ios`: all 4,001 tests passed (AtumDesignTests
  2,123, AtumChatTests 1,666, AtumDriveTests 102, AtumTelemetryTests 50,
  AtumRichTextTests 35, AtumVoiceNoteTests 25), including 15 new
  `CompanyMarketplaceTests`:
  - frozen fixture decode;
  - 20 malformed catalogs and 17 malformed agent lists, among them a wrong
    profile, unknown keys, a missing `deliverable` or `ownership`, duplicate
    IDs, a bad accent, forbidden fields and a bad state;
  - visibility and order;
  - client routes, header and refusals;
  - store scope and races;
  - degradation;
  - copy completeness;
  - no upload-gate term in the copy or fixtures. The test reads the gate's
    own `HARD_BANNED`/`WATCH` lists from `scripts/verify-app-review-bundle.py`.
- `swiftc -parse -swift-version 6` on every touched Swift file.
- Focused simulator typecheck of `CompanyMarketplaceViews.swift` with the
  theme style, in Swift 5 and Swift 6 modes, against the iOS 26 simulator SDK.
  It used the real `AtumNativeAPI` module (`swift build --triple
  arm64-apple-ios26.0-simulator`) with the surrounding app types stubbed
  (`LiveDesign`, `AtumKit`, `AtumVisualSystem`, `MatrixFace`, `atumSheet`):
  clean.
- Python suites: `test_ios_project_sources`, `test_app_review_hygiene`,
  `test_design_lint`, `test_scroll_edge_seam`, `test_copy_keys_in_pin`,
  `test_phosphor_symbols`, plus `scripts/design_lint.py`. No `xcodebuild` on
  the MacBook Air.

## Follow-ups

- Device and visual QA on the release build (Mac mini lane): light and dark,
  a themed company, AX3 Dynamic Type, and VoiceOver on the pills and sheet.
- `viewer.canAct` is decoded but unused: the phone has no actions, by design.
- Re-generate `ios/Tests/Fixtures/company-store-v1/` if the Platform contract
  changes.
