# 2026-12-13 — Person handle requests encode to stable bytes

## What changed
- `NativeDomainClient.aliasChange` (person handle claim and rename) now encodes with
  `JSONEncoder` `.sortedKeys`, so the same request always produces the same bytes.
- `PersonAliasTests.testRequestsCarryNoAssistantOwnerOrTarget` pins the sorted
  wire form and checks two sorted encodes match.

## Why
The test from #189 compared two encodes made with a default `JSONEncoder`. That
encoder doesn't fix key order, so the test failed intermittently: PR #186's `swift`
job on 250eadf reported `("90 bytes") is not equal to ("90 bytes")`. The client used
the same default encoder for the real request, so a resend with the same
`requestId` wasn't guaranteed to be byte-identical either. JSON key order doesn't
change what the platform reads.

## Verification
- `swift test --filter "PersonAliasTests|NativeDomainClientTests"`: 143 tests passed.
- `PersonAliasTests` repeated 30 times: 0 failures.
