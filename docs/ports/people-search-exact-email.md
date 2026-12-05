# Exact email people search

CONTACTS-1A (`REQ-2026-12-04-07`) adds exact email discovery for v1.0.1 through
the existing Add Friend, New Group, and Home People search entry points.

## Existing implementation used

- `ios/Sources/AtumNativeAPI/NativeDomainClient.swift:64,680,2201,2227` on the
  base revision provides the alias lookup, fixed URL allowlist, and shared
  transport. `CompanyInvites.swift:139` already used the same email pattern.
- `ios/App/LiveRosterRows.swift:18,50` and `ios/App/LiveAppModel.swift:1804` on
  the base revision provide input handling, alias/directory orchestration, and
  session checks. `HomeScreen.swift:1764` already forwards email-length input.
  `Account/AccountModels.swift:166` provides the display-safe naming policy.
- Existing regression coverage starts at `ios/Tests/NativeDomainClientTests.swift:446,703`,
  `ios/AppTests/HomeChatsWave3StateTests.swift:176`,
  `ios/AppTests/HomeChatsWave2StateTests.swift:294`, and `ios/AppTests/S2StateTests.swift:548`
  on the base revision. [The handle port](people-search-handle.md) describes
  the additive handle behavior and its failure handling.
- Desktop's [alias contract and transport](https://github.com/atum-platform/atum-desktop/blob/6dcef7d19ff846a4b0fded979ab1e6f7c41c9d47/apps/desktop/electron/matrix/aliases.ts#L235-L260)
  and [people resolver](https://github.com/atum-platform/atum-desktop/blob/6dcef7d19ff846a4b0fded979ab1e6f7c41c9d47/apps/desktop/electron/matrix/main-people-search.ts#L89-L103)
  establish the request and exact match behavior.

## Contract and behavior

The client sends `POST /api/matrix/v1/aliases/search` with one `email` field.
Email normalization trims whitespace, lowercases the address, checks its shape,
and enforces the desktop wire limit of 254 UTF-16 code units. The company invite
query shares that validator. The response requires a nullable, typed `matrixUser`
and accepts the desktop wire discriminator `kind: "search"` when present. The
existing alias transport handles 400, 401, 403, 404, 409, and 429, including the
single authentication refresh and typed `Retry-After` parsing.

An explicit null, the signed-in user, or a known non-person returns an empty
list. An alias request failure follows the existing search failure state. A
successful hit queries Matrix by the returned ID and uses only the exact
matching profile. If the directory cannot provide that profile, the existing
safe person label is used. Non-email queries retain the 2–200 character bound
and additive handle and directory behavior.

## Verification and handoff

Package tests cover the HTTP contract, validation, and error mapping. App tests
cover email routing, exact profile preservation, misses, exclusions, failures,
and handle regressions. Local verification uses the package suite, default and
Swift 6 app-source parsing, the diff check, and the public-boundary preflight.
The assembled change needs hosted AppTests to execute the iOS app test cases.
