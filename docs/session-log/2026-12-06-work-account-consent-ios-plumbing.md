# Work account consent on iOS

`REQ-WORK-CONSENT-UX-01` Slice 3A adds the SwiftPM client and Matrix notice parser.

- `NativeDomainClient` reads, sets, and revokes the signed-in owner's Work consent through the existing device-services POST. Each result passes the closed record schema, counter bounds, pause list checks, and state invariants. The two writes check that the returned record acknowledges the requested change.
- The relay 1.6 catalogue and migration 0605 use `codex`, `claude`, `antigravity`, and `opencode-go`. `openai-codex` is a Picker ID. The iOS registry's `AccountPlan` describes three legacy plans. The consent API takes the existing four-case `ChatSubscriptionFallback.Plan` through `WorkAccountConsentRecord.Plan`, with the Work IDs mapped at the wire boundary. This lets a prompt's `plan` go directly into `resumePlan`.
- `PhoneRegistryError.isWorkConsentRequired` recognizes HTTP 403's `matrix_403` and `details.reason`. Work selection writes keep their existing negotiation and conflict handling. Shell's explicit `requireConsent` write opt-in is separate from the consent operations.
- `AtumTurnMarkers.workConsentPrompt` and `WorkConsentPrompt.parse` expose the typed plan, scope, trigger, and optional reply ID. The parser shares the existing Matrix envelope, descriptor, event ID, and integer handling. It checks the original notice when replacement content is present. Sender and room admission belong to the app mapper.
- Slice 3B should carry `markers.workConsentPrompt` from the admitted assistant notice through `ChatItem` into the timeline card. Routine notices may have no reply target. The existing fallback line and picker copy retain their wording while `Why.consentOff` stays distinct for callers.

The focused SwiftPM run passed 1,125 tests. The full SwiftPM run passed 2,675 tests across five targets. Both had zero failures. All 11 changed Swift files passed syntax parsing in default and Swift 6 mode. The app build and on-device card flow belong to integration.
