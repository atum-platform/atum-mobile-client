# Settings › Account › Public handle: claim and rename

Contract: platform `spec/public-handles/v1` (`atum.public-handles/1`), the rename
from migration 0208 (G4-18b). Platform confirmed the reserved-roots policy is
approved in production, so claims and renames are open. Base: `main` at
`e76b9c7a`. This is the phone's own-handle counterpart of the assistant card's
`AssistantHandleEditor` (AS-5). It reuses that editor's patterns, the existing
native `aliasChange` transport and the five-language
`shared.matrix-alias-copy.*` strings. No new copy was added.

## What the person sees

- **Summary row** ("Public handle"): the handle the directory holds (`@handle`,
  monospaced, selectable) with **Change**, or "No handle yet" with **Choose a
  handle**, and the help line ("How people find you on Atum. You can change it
  once every 30 days."). Until this row's own `current` read answers, it shows
  the cached handle (or "Checking…") and Change stays off.
- **Editor**: an `@` field. Typing folds only a leading `@` and ASCII capitals.
  Accents, hyphens and dots are refused, never mapped. People never end in
  `_bot` (`PersonHandleRules`). One advisory `check` is sent 600 ms after typing
  pauses, never per keystroke, only for a well-formed handle that differs from
  the current one.
- **Confirm** (an explicit alert): a first handle uses `claimTitle` /
  `claimTextSelf`. A change uses `renameTitle` / `renameTextSelf`, which says
  the old handle stays theirs for 30 days and the next change is possible in
  30 days. Nothing promises a redirect or an undo.
- **After success**: "Saved.", and the new handle is adopted into the
  verified-handle cache. The account header, account menu and Settings repaint
  at once.

The handle is an alias over the permanent Matrix ID. It is not the sign-in
name and not the display name, and nothing here touches either.

## Wire (no `assistantId`, owner or target, ever)

| Call | Phone API |
|---|---|
| `GET aliases/current` | existing `NativeDomainClient.aliasCurrent()`, strict `AliasCurrentResponse` (`{handle,generation}` or `null`) |
| `GET aliases/check?handle=` | new `aliasCheck(handle:)` (bearer names the person) |
| `POST aliases/claim {handle, requestId}` | new `aliasClaim(_: PersonAliasClaimRequest)` |
| `POST aliases/rename {from, handle, requestId}` | new `aliasRename(_: PersonAliasRenameRequest)` |

The new overloads go through the same fixed-origin, no-cookie, no-redirect,
bounded `aliasChange` / `read` transport as the assistant calls, with the same
response checks (a claim has no `previous`; a rename's `previous` must equal
`from`). The outbound URL guard now also accepts `aliases/check` with exactly
one `handle` query item. The assistant form (`handle` + `assistantId`) is
unchanged.

## Refusals and retries

| Answer | Shown | Kept for resend? |
|---|---|---|
| 429 + `details.reason: alias_rename_too_soon` (rename) | `tooSoon` with the date (now + `Retry-After`); Save stays off until then | no |
| 429 without that reason (a spent check budget: 30 per 10 min, 200 per day) | `limit`; checks pause for `Retry-After` (default 60 s) | no |
| 403 + `alias_claims_closed` | `closed` ("not open yet"), never a permission message | no |
| 403 | `denied` | no |
| 409 (taken, or replaced since shown) | `conflict`, then `current` is read again and the typing re-checked | no |
| 400 / 401 | `invalid` / `authentication` | no |
| 404 (a Shell without the route) | `failed` (a person has no assistant to lose) | no |
| 503, transport loss, invalid answer | `failed` + "Check earlier change" | **yes** |
| account or session replaced (`cancelled`) | `cancelled` | **yes** |

A change with no known answer is kept and resent exactly as built: the same
request ID (a lowercase UUID) and the same body, so the platform replays it.
While it is pending, no other change can start. A later `current` read that
already shows the target handle clears it. A failed `current` read is never
treated as "no handle". Change stays off and Refresh is offered. Mapping:
`AccountHandleNotice` in `ios/App/Account/AccountModels.swift`.

## Account scoping

`LiveAppModel.accountHandleActions()` binds every call to the signed-in account
(`ticket.session.userID`) and to the domain client it was built with. After
sign-out, an account switch or a replaced session, a call throws `cancelled`
before sending, and a claim or rename stops at dispatch (`isCurrent`). The
editor is keyed by `accountID` (`.id`), so no pending change, check or notice
crosses accounts. `VerifiedHandleStore.adoptOwnHandle(_:for:)` accepts an answer
only for the bound owner. It also moves an own-read revision, so an older
in-flight `current` cannot publish the old handle over a rename. Nothing new is
stored: the cache already holds public handles only, never credentials.

## Ownership boundaries (this lane)

The lane changed these files: `AccountSettingsDetail.swift` (handle row and
`AccountHandleEditor`), `AccountModels.swift` (`AccountHandleActions`,
`AccountHandleNotice`), the wiring in `LiveAppModel.swift` and `AppRoot.swift`,
the person request types and overloads in `AtumNativeAPI`, `PersonHandleRules`
in `AtumChat`, and tests. Left alone on purpose: `AccountProfileHeader.swift`
(avatar lane), `project.pbxproj` and `project.yml` (no new App or AppTests
files, so no project change is needed), and #185's capture and auth changes.

**Integration with #185** (`fix/ios-held-recovery-check`). #185 edits
`LiveAppModel.swift` (around lines 239, 7068, 8943–9161, 10297–11603) and the
`AgentsRead` region of `NativeDomainClient.swift` (around lines 123–160). This
lane edits `LiveAppModel.swift` near `assistantHandleActions` (around line
3425), and `NativeDomainClient.swift` near the alias calls (around lines
990–1070) and in the outbound URL guard (around line 2708). The hunks do not
overlap, so a merge in either order is expected to be clean. #185's shared 401
renewal applies to these calls without changes, because they use the same
`response(...)` path.

## Verification

Only lightweight local checks were run. No build ran on the Air or the mini,
no simulator was booted, and nothing was sent to production.

- `xcrun swiftc -parse` on all 12 touched Swift files: zero diagnostics.
- `xcrun swiftc -typecheck` of the whole `AtumChat` module (macOS SDK): zero
  diagnostics.
- `git diff --check`: clean.

Test selectors for the coordinator's locked run:

```sh
# Package (AtumDesignTests target)
swift test --package-path ios --filter \
  'PersonAliasTests|VerifiedHandleStoreTests|NativeDomainClientTests/testPersonHandleCallsNameNoAssistantOwnerOrTarget|NativeDomainClientTests/testPersonRenameRejectsAnAnswerForAnotherChange|NativeDomainClientTests/testPersonRenameTooSoonCarriesItsWaitButACheckBudgetDoesNot|NativeDomainClientTests/testOwner|AgentAliasesTests'

# App unit tests (AtumMobileTests target)
-only-testing:AtumMobileTests/S6PresentationTests/testHandleNoticeSeparatesTheRenameCooldownFromRateAndClosed
-only-testing:AtumMobileTests/S6PresentationTests/testHandleChangeIsKeptOnlyWhenItsAnswerIsUnknown
-only-testing:AtumMobileTests/S6PresentationTests/testASpentCheckBudgetPausesChecksForItsWait
```

The app build must also compile `AccountHandleEditor`. It and the
`LiveAppModel` wiring have only been parse-checked here. Possible follow-up:
a scripted-host UI test that drives `account.settings.account.handle.*`
(edit / field / save / confirm / pending / retry / failure).
