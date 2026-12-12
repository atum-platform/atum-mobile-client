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
`AccountHandleNotice` in `ios/App/Account/AccountHandleChanges.swift`.

Refresh after a failed availability check also asks `check` again for the same
typed handle (`AccountHandleRefresh.rechecks`). Without it the check task,
keyed by the typed text, would not run again, and Save would stay off. A spent
check budget still waits for its `Retry-After`.

## Kept change, order and replay (`AccountHandleChanges`)

The editor holds no change state of its own. `LiveAppModel.handleChanges`
(`ios/App/Account/AccountHandleChanges.swift`) outlives every editor, sheet and
navigation, and does the following per account:

- **Kept before dispatch.** On confirm, the change is written to
  `Application Support/HandleChanges/<sha256(Matrix ID)>.json`
  (`AccountHandleChangeStore`, modelled on `LiveListingHireStore`). The write
  is atomic and file-protected and holds only the kind, the handle(s) and the
  request UUID. Only then is the change queued. If the file cannot be written
  or read, the change is refused (`storageUnavailable`) and nothing is sent.
  Reading never creates a file.
- **Resent only by Retry.** After a relaunch or a reopened sheet, the editor
  restores the kept change and shows "Check earlier change" with **Retry**.
  Nothing resends by itself. Retry sends the stored UUID and body unchanged.
- **Cleared on a definitive outcome.** A success, any refusal, or a `current`
  that already shows the target clears the file. This clears only the request
  it observed. A lost answer or a dispatch fence keeps it. Sign-out keeps it,
  because the answer is still owed to that account. Account deletion removes
  it (`LiveAppModel.signOut(deletingAccount:)` → `forgetAccount`).
- **One lane.** Every `current` read, claim and rename for the account runs on
  one serial lane (`AccountWriteLane`), whichever editor asked. A read from a
  reopened editor waits for a rename still on the wire, so its answer is
  published after the rename's, and an older answer never lands over a newer
  one.
- **Replay reads fresh.** When the answer carries `replayed: true`, the lane
  reads `current` again and publishes that instead of the historical answer.
  If that read fails, the change still counts as answered and is cleared.
  Change then waits for Refresh.
- **Account fence.** `isCurrent` is checked when the change is kept, at
  dispatch, after the answer and after the follow-up read. A change that
  reaches dispatch after an account switch is not sent and stays kept for its
  own account.

`VerifiedHandleStore` adds `ownChangeStarted(for:)` and `ownChangeEnded(for:)`.
While a claim or rename is out, no background own read starts or publishes.
A read in flight when the change began is retired, even if the change ends
without an adopted answer. `bind(owner:)` drops an open change, so it never
holds back another account.

## Profile photo order

`LiveAppModel.saveProfilePhoto` now runs each account's photo writes one after
another on `profilePhotoLane`, across editors and reopened sheets. A slow
upload finishes before a later removal or upload starts, so it can never land
after the later write and undo it. A write still queued when the account
changes is dropped before it reaches the SDK.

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
(avatar lane), `project.yml`, and #185's capture and auth changes. The
review-fix pass adds `App/Account/AccountHandleChanges.swift` and
`AppTests/AccountHandleChangesTests.swift` to `project.pbxproj` by hand (four
lines each, next to `AccountModels.swift` and `AccountProfileEditorTests.swift`).
It does not regenerate the project with XcodeGen.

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
-only-testing:AtumMobileTests/AccountHandleChangesTests
```

Review-fix pass (same day): the package's `VerifiedHandleStoreTests` (23,
including `testOwnReadOverlappingAChangeNeverPublishes`,
`testOwnReadStartedBeforeAnUnansweredChangeIsRetired` and
`testAnOpenChangeDoesNotCrossAccounts`) all passed. So did
`AccountHandleChangesTests` (11), three runs in a row. Both ran as `xctest`
bundles built with `swiftc` against standalone `AtumChat` and `AtumNativeAPI`
static libraries in a scratch directory, not through SwiftPM or Xcode. The app
file `AccountHandleChanges.swift` compiled in Swift 6 language mode. The
editor, `AccountModels.swift` and the `LiveAppModel` wiring were only
parse-checked, so the coordinator's app build is the first full typecheck.

The app build must also compile `AccountHandleEditor`. It and the
`LiveAppModel` wiring have only been parse-checked here. Possible follow-up:
a scripted-host UI test that drives `account.settings.account.handle.*`
(edit / field / save / confirm / pending / retry / failure).
