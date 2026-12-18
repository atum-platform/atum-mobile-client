# Team Space logo-derived theme on iOS (Slice T, `T-M`), 2026-12-18

Render-only phone slice of the logo-derived workspace theme, targeting
TestFlight v1.0.27 (no version bump here). Platform `T-P` (migration
`0658_company_workspace_theme_v1.sql`, atum-platform #1315) is live and is
the only source of colour: the phone never derives, blends or invents one.

## What changed

- `AtumNativeAPI/CompanyWorkspaceTheme.swift`: closed-key decoder for
  `GET /api/matrix/v1/companies/{companyId}/theme` (envelope, theme, tokens
  and the six roles `accent`, `onAccent`, `accentText`, `accentSoft`,
  `focusRing`, `sidebarWash` per appearance). Every value must be strict
  `#RRGGBB` and is parsed into `UInt8` RGB here, so views hold no hex.
  `state` is `derived | neutral | off`; revisions are non-negative integers;
  `derived` requires tokens. Only `derived` paints (`activeTokens`).
- `NativeDomainClient`: the fixed `theme` route, GET only, through the same
  bearer custody, single 401 refresh, redirect refusal and dispatch gate as
  the bot profile. A foreign `companyId`, 403, 404 or malformed body throws
  and reads as no theme. `CompanyList`/`CompanySnapshot` decoders and the
  `x-atum-capabilities` header are untouched.
- `AtumNativeAPI/CompanyWorkspaceThemeStore.swift`: per-company cache for one
  account. Only the open company's tokens are published; Personal selects
  nil. A late answer lands only under its own company's key; a newer read for
  the same company always wins. A new account, sign-out or new client wipes
  the cache and bumps the generation so prior answers are dropped.
- `LiveAppModel`: the store is bound with the company bot profile (same
  account, client and open-company fence, `botCompanyID`), reads on opening or
  switching to a company and on every company workspace refresh.
- `DesignSystem/CompanyWorkspaceThemeStyle.swift`: `\.companyWorkspaceTheme`
  environment value (default nil) and the root modifier, applied only to
  `TeamSpaceScreen` in `TeamSpaceTabHost`, for the displayed company's own
  tokens. It tints native controls with `accent` (falling back to the shell's
  ink, so identity and state never reset when a theme arrives).
- Painted pairs, all server contrast-checked: the Team Space root ground is
  `sidebarWash` (ink and muted ink on it); the chosen page tab is
  `accentText` on `accentSoft`. Danger, warning and other kit roles stay
  neutral. No new copy; no `.xcstrings` change.

Personal Chats, Drive, Work, Settings, Account/Welcome and the space switcher
(presented from the shell, outside Team Space) never receive the theme.
Pushed chat rooms are outside the modifier and stay neutral.

## Verification

- `swift test --package-path ios --filter
  "CompanyWorkspaceThemeTests|CompanyWorkspaceContractTests|CompanyBotProfile"`:
  9 new theme tests (frozen fixture decode, neutral/off, strict hex, 13
  malformed shapes, client route and 403/404/foreign refusals, A → Personal → B
  with A delayed, account switch and sign-out, failures not poisoning another
  company, older-read ordering) plus existing suites: all passed.
- Adjacent client suites (`NativeDomainClientTests`, People & roles, channel
  admission, Work, contacts, reachability): passed.
- `swiftc -parse -swift-version 6` on every touched app file, `plutil -lint`
  on the project, the iOS project/design-lint/app-review Python suites and
  design lint: passed. No `xcodebuild` on the MacBook Air.

## Review fixes

- Matched the Shell discriminated union. Both `off` and `neutral` require
  explicit null tokens. The new test failed on both states with a palette
  before the fix. Zero revisions remain valid, UUIDs are lowercase as in
  Shell, and RGB hex digits accept either case.
- The store now captures the selected company and client before scheduling
  the read. Previously the task could start after a rebind and send the old
  company ID with the replacement account's client. A rebind cancels all
  reads and a newer read cancels only the same company's predecessor.
  Responses that ignore cancellation still have to pass the dispatch gate.
- Full product refresh now shares the directory and theme refresh with
  Team Space. A logo change on the same company replaces the published
  palette without clearing it while the request runs.
- 388 focused Swift tests passed, including 12 theme tests covering queued
  reads, delayed replies, client replacement and publisher updates. All 39
  project, design and review hygiene tests passed. Swift 6 parsing and a
  focused simulator typecheck used the real package modules and stubbed
  surrounding app dependencies. The fixture matches Platform byte for byte.
  Selected tab contrast measured 4.53:1 in both appearances, and the lowest
  Kit text contrast on the sample wash was 5.61:1.

## Follow-ups

- Device/visual QA of light and dark, Reduce Transparency and large Dynamic
  Type on the release build (coordinator, Mac mini lane).
- `focusRing` and `onAccent` are decoded but not painted yet; they become
  useful if a filled accent control or a keyboard focus ring is added.
- The fixture copy in `ios/Tests/Fixtures/company-workspace-theme-v1/` must be
  re-copied from Platform if the contract changes.
