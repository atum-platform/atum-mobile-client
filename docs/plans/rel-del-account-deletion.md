# REL-DEL: in-app account deletion

App Store 1.0 hard blocker. Guideline 5.1.1(v) requires an app that lets
people create an account to also let them start deleting it inside the app.
Branch `feat/rel-del-account-deletion`, from client `origin/main` `7fb0dab3`
(r18). The wording is in [rel-del-copy.md](rel-del-copy.md).

## What the server does (atum-platform `origin/main`, read only)

| Behaviour | Where |
| --- | --- |
| `GET /api/matrix/v1/account/deletion` returns the state (`none`, `blocked`, `in_progress` or `completed`), the disclosure, the Proton balance with `refundEligible`, the blockers, and a one-use reauthentication nonce valid for 10 minutes. | `apps/shell/src/lib/account-deletion.ts:185-192`, `statusView` `:142-163` |
| While `ATUM_ACCOUNT_DELETION_ENABLED` is not `true`, both native routes and the public read return `503 deletion_unavailable`. This is the "capability" the client checks. | `apps/shell/src/lib/matrix-domain-server.ts:817-825`, `account-deletion.ts:18-20, :181` |
| `POST` takes `{confirmation: "delete_account", reauthIdToken, idempotencyKey, appleAuthorizationCode?}` and allows no other fields. The ID token must come from a fresh MAS sign-in: the audience must equal the bearer's client, the nonce must be the issued one, and `auth_time` must be at most 300 s old. | `account-deletion.ts:96-117`, `supabase/migrations/0561_account_deletion_request.sql:318-334`, `spec/account-deletion/d1-native-profile.md` P1 |
| Before it returns `202`, the server locks the MAS user, finishes all OAuth2 and compatibility sessions, suspends the Synapse account and drains Drive. Every device is then signed out. | `account-deletion.ts:219-229`, D1 profile "Request-time Matrix fence" |
| A lost answer can be recovered only with the original bearer and the exact same body, which returns the same request with a new status token. `503` means "ambiguous, retry the same body". | `account-deletion.ts:200-217, :245-251`, contract §3.4 |
| The signed-out progress read is `GET /api/public/v1/account-deletion/{id}` with the `Atum-Deletion-Status` header. A wrong token and an unknown ID both return `404`. | `account-deletion.ts:266-293`, contract §3.5 |
| There is no grace period and no cancel. The target is 24 hours, with a 30-day deadline (`completesBy`). | contract §3.4 and §11 (OPEN-2: none), `docs/operations/account-deletion.md` "Queue and release gates" |
| Retained data and how long it is kept: billing, Proton and AI usage records for up to 10 years; app-message records 90 days after reconciliation; error reports 90 days; logs and backups up to 30 days; copies other people already received; receipts; abuse reports. | contract §5, `DELETION_DISCLOSURE` `account-deletion.ts:24-44` |
| Apple: the shell records only whether an Apple code was presented (`p_apple_code`). It doesn't exchange the code. Step S7 revokes Apple using the token stored at Sign in with Apple. Sending a code would rule out the `apple_no_code` outcome, so the phone sends none. | `account-deletion.ts:214`, `0573_account_deletion_erasure.sql:1404-1416` |
| Protons: the balance is disclosed, a refund can be requested first, and the remaining Protons end. The commerce step currently completes only when the balance is 0 (`TODO(D4)`). | contract §3.1, `0573_account_deletion_erasure.sql:1417-1422` |

## What the phone does

- **Entry.** Settings › Account › Delete account… (`account.delete-account`).
  The sheet first reads the status. If the read returns `503`, `404`, `405` or
  `501`, or a `200` the flow can't use, the server isn't offering deletion.
  The sheet then becomes the existing email request
  (`DeleteAccountRequestSheet`), so deletion can always be started in the
  app. Other read failures show "Try again" or the option to use email.
- **Screens.** These follow the design export's `deletion`, `deletion-reauth`
  and `deletion-progress` screens:
  1. **Disclosure:** the title, the help line, the three rows (deleted,
     retained, Protons and purchases), the total balance if it's above 0,
     the refund line and link if eligible, and the timeline. The actions are
     "Continue to confirm identity" and Cancel.
  2. **Blocked:** the title and one line per blocker, plus the blocker's
     https page when the server sends one.
  3. **Confirm:** "Confirm it is you", the irreversible-action notice, and
     "Confirm deletion". This step reads the status again for a new nonce,
     then opens an **ephemeral** `ASWebAuthenticationSession` with
     `prompt=login` and that nonce. It uses the bearer's own client: the
     combined Matrix client or the domain client.
  4. **Working:** "Requesting deletion…".
  5. **Accepted:** the receipt (request ID, status token, `completesBy`) goes
     to the Keychain (`com.atum.mobile.account-deletion.receipt`, this device
     only, kept through sign-out). Then the app signs out locally. If sign-out
     fails, a Sign out button stays on screen.
  6. **Signed out:** on the welcome screen, the receipt opens the progress
     sheet once. After that, an "Account deletion" button stays until the
     deletion completes or the token is unknown. The sheet shows the
     in-progress body, the completion date, the timeline and "Check
     progress", or the done or token-lost text.
- **Errors.** Only a `4xx` refusal says "Nothing was changed". A cancelled
  sign-in shows "Deletion was not requested". `reauth_required` shows the
  expired text and lets the person confirm again, which takes a new nonce,
  a new sign-in and a new key. `reauth_subject_mismatch` shows the
  wrong-account text. `already_requested` and `request_conflict` show
  "already requested" with the privacy contact. `429` shows the rate-limit
  text and retries the same body. A timeout, `5xx` or a `202` the app can't
  read shows "unconfirmed", and Try again **replays the same bytes on the same
  bearer**: `AccountDeletionSubmission` captures the bearer once and never
  refreshes it.
- **Replay custody (fix round r19, Sol review of `dadc7f85`).** The sheet
  used to hold the only copy of the bearer and the exact request bytes. If
  the server fenced the account and the answer was lost, closing the sheet or
  relaunching left no receipt and no way to recover in the app. Now, before
  the first byte is sent, `AccountDeletionFlow` stores the bearer, the body,
  the Matrix user ID and the time in `AccountDeletionPendingKeychain`
  (`com.atum.mobile.account-deletion.pending`). This follows the receipt's
  pattern: the item stays on this device, is readable after first unlock,
  never syncs, and isn't purged by local sign-out. The item is removed on
  any definite answer (`202` → receipt; any refusal except a rate limit).
  After 30 days it is ignored and dropped.
  - Settings › Account › Delete account… for the same account resumes at
    "unconfirmed" without a status read, and Try again replays the stored
    request.
  - Signed out, the welcome screen's "Account deletion" entry offers the
    same replay (`AccountDeletionReplaySheet` → `AccountDeletionPendingReplay`
    → `AccountDeletionReplayClient`: one bounded, cookie-free,
    redirect-refusing POST). An accepted replay turns into the receipt's
    progress sheet.
  - Nothing here gates sign-in: the entry sits above the welcome screen,
    and Continue and sign-out work as before.
  - Another account's request is never resumed in the signed-in sheet.
  - Round 2 (cross-family review of `479b8542`):
    - Custody is required before the live POST. If the Keychain refuses
      the save, or the channel has no bearer to keep, nothing is sent and
      the sheet shows "Deletion wasn't requested" with the privacy contact.
    - Records are per account and per request. Each item's account
      attribute is `request.<sha256(accountID, 0, body)>`. A second request,
      or another account's, never overwrites one that is still waiting.
      The signed-in sheet resumes the newest record for its own account.
      The welcome entry offers the newest of any account, then the next
      one after it is closed.
    - A `202` removes only the matching record, and only once the receipt
      is durably kept. If the receipt can't be saved, the record stays, and
      a later replay returns the same request with a new receipt.
    - Age is checked again at replay time (`retry()` and
      `AccountDeletionPendingReplay.replay`), because a sheet can hold a
      request past the check made when it loaded. An expired request is
      removed and not sent, and the screen shows "not requested" with the
      privacy contact.
    - Scripted hosts still pass `custody: nil`, so they keep the replay in
      memory and send without custody. UI tests never write the real
      Keychain.
- **Grant hygiene.** The extra reauthentication grant is revoked through the
  durable `OIDCRevocationJournal` once the request has been sent, and also on
  any failure after the token was issued.
- **Never bricks auth.** The decoders are tolerant (`AccountDeletionWire`):
  unknown fields, categories and blockers are accepted. Nothing runs on the
  sign-in or launch path. The welcome-screen entry reads the Keychain with
  `load() -> nil` / `loadAll() -> []` on any error. The strict contract-pack decoders
  (`AccountDeletion.swift`) are unchanged and still pinned by their tests.

## Files

- `ios/Sources/AtumNativeAPI/AccountDeletionFlow.swift`: tolerant readers,
  the receipt, the `AccountDeletionStep` state machine and its driver,
  and the public progress client.
- `ios/Sources/AtumNativeAPI/AccountDeletionReauthentication.swift`: the
  fresh sign-in and the Keychain receipt store.
- `ios/Sources/AtumNativeAPI/AccountDeletionPendingCopy.swift`: the three
  approved overrides.
- `OIDCFlow.swift`: `Kind.reauthentication` and `beginReauthentication`.
  `OIDCRefresh.swift` refuses that kind.
- `NativeDomainClient.swift`: `accountDeletionStatus()` and
  `accountDeletionSubmission()`, with the route on the exact allowlist.
- App: `DeleteAccountRequestSheet.swift` (now also holds the native sheet, the
  progress sheet, the welcome entry and the live service),
  `MASWebAuthPresenter.authorize(_:ephemeral:)`,
  `LiveAppModel.accountDeletionService()`, `AccountActions.accountDeletion`,
  the Settings sheet switch, and the AppRoot wiring.
- No new app-target files: the Xcode project is maintained by hand and
  `xcodegen generate` rewrites it, so the app code lives in existing files,
  as REL-B2 did.
- Scripted scenarios: `account.deletion` and `account.deletion-off`.
  UI test: `S6SystemUITests.testU21DeleteAccountInTheApp`.

## Deferred, with reasons

- **Apple authorization code:** not sent. D1–D3 don't exchange it, and S7
  revokes Apple using the stored token. Revisit if the shell starts
  exchanging codes.
- **Accounts with Protons left:** the request is accepted, but the server's
  commerce step waits for D4. The wording stays true under Terms §12
  ("end when deleted").
- **Real-device proof:** checking the ephemeral sign-in with a real Google
  identity is the platform's release gate, and it stays with the owner and
  coordinator.

## Verification and session log, 1 Dec 2026

- **The build volume stalled.** During this lane, `/Volumes/AtumTestFlight`
  hung on writes for long stretches, and several other lanes' git checkouts
  sat stuck in `U` state. After 37 minutes, `swift build --build-tests` with
  `--cache-path /Volumes/AtumTestFlight/spm/cache` was still precompiling
  system module maps at 0% CPU, so it was stopped. **`swift test` was not run
  through SwiftPM.**
- **What ran instead.** The sources were copied to a scratch directory. There,
  `AtumChat` and `AtumNativeAPI` were compiled with `-enable-testing`, with
  single jobs and `-Onone`, because swap had about 1 GB free.
  `Tests/AccountDeletionFlowTests.swift` was then compiled against them and run
  through an XCTest suite runner. A shim for `NativeDeletionFixtures` read
  the same `provider-deletion-v1` fixture files. Result: **18 tests, 0
  failures**. `AtumNativeAPI` compiled with no errors, which includes the
  `OIDCFlow`, `OIDCRefresh` and `NativeDomainClient` changes.
- **App target: parse only.** `xcrun swiftc -parse` passed on every changed
  app and UI-test file. The app target was not type-checked, because that
  needs the Xcode build, which is the coordinator's hosted lane check. The
  hosted run is the first compile of `DeleteAccountRequestSheet.swift`,
  `LiveAppModel.accountDeletionService()`, `AppRoot`, `S6ScriptedHost` and
  `testU21DeleteAccountInTheApp`.
- **Public guard.** The first run flagged the fake JWT-shaped ID tokens in the
  scripted host and the test double as generic API keys. Both are now
  `header.payload.signature`, which still matches the contract's JWS
  pattern. The tests were re-run with 18 passing, and the guard was re-run.
- **Still owed:** the hosted lane check and UI-test shard
  (`S6SystemUITests/testU21DeleteAccountInTheApp`), a real-device run of the
  ephemeral fresh sign-in with the server flag on in a non-production stack,
  and a native copy review of the ja, zh and zh-Hant text.
- Next step: the coordinator pushes the branch, runs the hosted checks, and
  fixes anything the first app-target compile reports.

- 1 Dec 12:4x UTC (coordinator): the first hosted lane check (46644971165) failed to compile `MatrixSecurityTests.swift:1438` (switch not exhaustive after `OIDCFlow.Kind.reauthentication` was added). Added the case (XCTFail). Re-checking on hosted CI.
