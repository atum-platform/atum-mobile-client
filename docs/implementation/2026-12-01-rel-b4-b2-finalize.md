# 2026-12-01: REL-B4 and REL-B2/B6 finalize (App Store 1.0 blockers)

Branch `feat/rel-b4-b2-finalize` from `origin/main` `7fb0dab3`, worktree
`/Volumes/AtumTestFlight/wt/rel-b4-b2`. Owner decision, 1 Dec 2026: "go with
your recommendations on all". Opus is the UI and copy authority. Commits are
local only: no push, PR or CI from this lane.

## What changed

### B4: third-party paid content (guidelines 3.1.1 / 3.1.3(b))

Full position, tables and the review-note sentence:
`docs/release/b4-iap-position.md`.

- `LinkPolicy` (AtumChat) is the one list for commerce:
  - `commerceRouteIDs` and `isCommerceRoute` moved here from
    `AppOnboardingPolicy`, which now reads it.
  - Every commerce route is held, not just the catalog's purchase route.
  - Added hosted checkout, payment-link, billing and wallet hosts (Stripe,
    PayPal, Paddle, Lemon Squeezy, MoMo, ZaloPay, VNPay).
  - New `appContentDecision` for navigation inside third-party app pages.
- App panel: commerce pages are no longer drawn (before, they were drawn
  disabled).
- New `AppContentBrowser` (`WKWebView`, non-persistent store) replaces
  `SFSafariViewController` for third-party app pages: route launches, panel
  pages, app terms and links in app chats. Blocked navigations are cancelled
  silently and logged as `atum.session stage=app_content
  outcome=navigation_blocked`.
- No "buy elsewhere" text was added anywhere.

### B2: third-party AI consent

- **(a) Wording.** The new phone copy is `AIConsentPendingCopy`, in five
  locales, read through `AIConsentText` with PENDING-COPY markers so a later
  export pin wins. It names the processor (the model's AI provider, through
  OpenRouter) and the scope (assistant, group and team chats). It also says
  that Not now keeps chats with people working and where to change the
  choice. The Settings switch now has a statement-style label and help (copy
  gap 2 from the r18 plan is closed). Allow and Not now remain the export's
  words.
- **(b) Gate scope.** `AIProviderConsentPolicy.roomReachesAssistant` and
  `gatesRoom` gate:
  - the person's assistant chat;
  - a Team Space private Chief of Staff room;
  - a company thread bound to its agent;
  - any group, company DM or channel where one of the account's agents or a
    company (CoS) agent is a member.

  App bots keep their own server-recorded disclosure. The gate applies to the
  composer (`AppRoot` → `ChatScreen.aiConsentAllow`), to Forward destinations
  (`RoomForwarding.forwardScope`) and to Share targets
  (`ShareDirectory.admittingAssistants(_:gatedRoomIDs:)`). The Agent Screen
  gate from r18 is unchanged.
- **(c) Per-account storage.** r18 stored the choice only on the device
  (UserDefaults, keyed by a digest of the account). The account's record now
  lives in the person's Matrix global account data,
  `io.atum.ai_provider_consent` = `{"v":1,"choice":…,"updated_at":ms}`. The
  device store is its cache.
  - `AIProviderConsentSync.resolve` applies "newest wins; a tie keeps the
    account copy" after the session is ready or the initial sync completes.
  - Each answer writes the cache at once, then the account copy in the
    background. A failed write is retried by the next sync.
  - The post-sign-in sheet waits until the account copy has been read (or for
    8 s), so a second device never asks again.
  - r18 cache values without a time read as time 0.
- **(d) Privacy label.** `docs/release/privacy-label-1.0.md` adds Other Data ›
  Other Data Types (Moon birth data: linked, App Functionality, not tracking).

### B6: usage data

- The help line on the welcome screen and in Settings now names PostHog,
  keeps "not linked to your account", and says where to change it.

## Decisions logged (no owner wait)

- App bots (Moon, Andy) stay outside the AI gate: each has its own
  server-recorded consent, as on desktop.
- A group with an assistant gates the composer for everyone's sake. The
  card's Allow opens it. People-only groups are never gated.
- A denylist, not an allowlist, for app pages: the catalog declares no web
  origins. Switch to an allowlist once the platform declares origins.
- The label keeps Product Interaction as "linked" (conservative, REL-9), even
  though PostHog only receives an installation ID. See the privacy-label doc.

## Verification

- `swift test --cache-path /Volumes/AtumTestFlight/spm/cache --filter
  "AIProviderConsentTests|AIProviderConsentScopeTests|IAPPositionTests|LinkPolicyTests|AppPanelPagesTests|AppOnboardingTests|AppBotPolicyTests|ShareQueueTests"`:
  76 tests, 0 failures. That is 45 in AtumChatTests (Scope 13, Consent 7,
  IAP 6, LinkPolicy 6, AppBotPolicy 13) and 31 in AtumDesignTests
  (AppOnboarding 6, AppPanelPages 5, ShareQueue 20). All SwiftPM targets
  compile.
- `xcrun swiftc -parse` on every changed app file: OK.
- `python3 -m unittest tests.test_ios_project_sources`: 6 OK. design_lint:
  OK. `git diff --check`: OK.
- `python3 scripts/public_guard.py --base origin/main --head HEAD`: exit 0.
- No local Xcode build, per the lane brief: the hosted
lane check is the type check for app-target code (`AppContentBrowser`,
`AppRoot`, `LiveAppModel`).

Hosted commands for the coordinator:

```sh
gh workflow run lane-check.yml --ref main -f ref=<pushed branch> \
  -f app_tests="S6PresentationTests AccountSettingsStateTests" \
  -f swift_filter="AIProviderConsentTests|AIProviderConsentScopeTests|IAPPositionTests|LinkPolicyTests|AppPanelPagesTests|AppOnboardingTests|AppBotPolicyTests|ShareQueueTests"
gh workflow run ui-tests.yml --ref <pushed branch> \
  -f only="S6SystemUITests/testU18UsageSwitchAndAIConsentOnceAfterSignIn S6SystemUITests/testU19AssistantChatAsksBeforeContentReachesAI S6SystemUITests/testU20GroupWithAssistantAsksBeforeContentReachesAI"
```

## Next steps

1. The coordinator pushes, runs the hosted lane and UI checks, and opens the
   PR.
2. In ASC, enter the Other Data row and paste the B4 review note.
3. Ask the Moon and Andy partners not to send purchase prompts to iOS clients
   (residual risk 1 in the B4 doc).

## R19 fix round (2026-12-01)

The consent rule now also covers focused threads, failed-send retries and
queue wakes, with a dispatch fence on every chat store. Unknown membership
fails closed (`AIProviderConsentMembership`). Assistant sends need an Allow
backed by a fresh server read of the account copy (120 s), re-read on
foreground and sync recovery. Details and trade-offs are in
`docs/session-log/2026-12-01-r19-consent-fixes.md`.

## R19 consent round 2 (2026-12-01)

Superseding the 120 s proof: every assistant handoff (send, edit, retry,
token-parked retry, queue wake, Agent Screen entry and continuation) reads the
account copy from the homeserver right then; offline holds the item in the
composer. Session-start, foreground and sync-recovery wakes resume only
admitted room queues. The `/agents` roster loading counts as "unknown", and an
undecided room holds the send as a row that retries; the AI card shows only on
positive assistant identification. A refused send restores the whole item,
also after Back. Details: `docs/session-log/2026-12-01-r19-consent-round2.md`.

## Fix round r19 (Sol review of `dadc7f85`, BLOCK finding 1)

**Gap.** `ChatLinkRouter` held a commerce path only inside an app's own chat.
If `https://moon.atumplatform.com/top-up` was pasted into a people chat, the
router checked only the host and opened the page in `SFSafariViewController`.
Branch `fix/r19-commerce-deletion` closes the gap as follows:

- `LinkPolicy.decision(for:)` applies the same REL-B4 decision in every room.
  It holds a payment host (`purchaseHosts`, as before) and a known Atum app's
  commerce page (`isAppCommerceLink`). A host counts as a known app origin
  when it is under `firstPartyAppDomains` (`atumplatform.com`) or is a
  catalog app's declared `web_origin`. The page counts as commerce when one
  of its path segments is in `commerceRouteIDs`, or when its path is one of
  that app's commerce route paths. Every link source uses this one gate:
  message links, bot buttons and shared links.
- `AppWorkspaceSnapshot` now keeps the manifest's `web_origin` (`webOrigin`,
  read leniently, so a bad value never fails the manifest) and each route's
  `path`. `AppWorkspaceReads` records both in `LinkPolicy.appOrigins` after
  every successful read, together with the catalog's `purchase_route_id`.
  This holds a purchase route whose path has a neutral name (for example
  `/gems`). The record only grows, so a stale entry can hold a link but can
  never open one.
- `appContentDecision` also cancels navigations to recorded commerce route
  paths.
- From any room, a page on a known app origin opens in `AppContentBrowser`,
  not `SFSafariViewController` (`ChatLinkRouter.isAppChat`, `ChatLinkPage`
  for shared links). An allowed Moon page therefore can't be tapped through
  to Moon's checkout.
- A held link shows the existing neutral held-link line, which says the
  link can't open on iPhone. No new copy was added, and nothing says where
  else to buy.

**Partner requirement (server side, no client change).** An app page the
phone is allowed to open may still draw its own checkout UI, such as a price
table or a card form, without navigating anywhere. The client can't detect
that. Moon and Andy (and any catalog app) must not include checkout,
pricing or top-up UI in pages they serve to iOS clients. This adds to
residual risk 1 in `docs/release/b4-iap-position.md`. That file is not
tracked: `docs/release/` is ignored by `.gitignore:44`, and the copy lives
only in the B4 lane's worktree. Its "Why a denylist" paragraph is now out of
date, because the workspace does declare `web_origin` and the phone now
records it.

Tests: `ios/Tests/AtumChat/AppCommerceLinkTests.swift`, and
`AppWorkspaceCommerceOriginTests` in `ios/Tests/AppPanelPagesTests.swift`.
