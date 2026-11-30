# iOS domain sign-in loop

## Incident

After signing out of TestFlight r16, the iPhone could reauthorize Matrix and open the account-services browser, then return to the domain-required status screen on every attempt. The HTTP requests succeeded. The native `/me` response gained `handle` after platform migration 0424, and the closed `OIDCMe` decoder rejected it before three-way account binding. The domain sign-in coordinator revoked the newly issued grant and kept the Matrix session. The status screen offered only another domain authorization attempt. The platform projection is tracked separately in atum-platform/atum-platform#965.

## Behavior

- `OIDCMe` reads its known fields on initial sign-in, domain retry, reauthorization, and the restored account's optional identity read. HTTPS issuer pattern and length, subject length, principal format, and the type of an explicitly supplied `betaFeatures` are validated. The restored identity still reconciles against the persisted issuer, subject, and principal. The default for an absent `betaFeatures` is false.
- A restored `/me` response can also carry additional fields in its error body and details. It still requires a known error code that matches the HTTP status, validates known details, and preserves the optional read's single-request behavior on a 401.
- The domain-required screen exposes the existing Sign out action and confirmation. The ordinary local sign-out transaction deactivates the exact installation, including a domain record marked as awaiting revocation, and returns the app to Welcome. Access-token expiry can fall back to rechecking the exact stored Matrix ticket and marker. Domain retry and sign-out are mutually exclusive.
- The `com.atum.mobile` session logger emits `atum.auth failure` with a fixed phase and classified code in Release and Debug. Known decode and contract failures get specific codes. Debug also retains its existing latest-result file.

## Decoder inventory

“Closed” describes unknown-key handling before the fix. “Already open” describes known-field or synthesized decoding. The existing recursive credential-field rejection still applies to native responses that use it.

| Decoder | Path | Previously closed? | Change |
| --- | --- | --- | --- |
| `OIDCMe` | `OIDCIdentity.swift`, through `MASHTTP.domainMe` and `NativeDomainClient.me` | Yes | Open for live reads |
| `NativeErrorResponse` and `Details` | `Failure.swift`, restored `NativeDomainClient.me` failures | Yes | Open for this read |
| `NativeErrorResponse.HirePrice` | `Failure.swift`, optional nested error metadata | Already open | None |
| `MASMetadata.Payload` | `OIDCFlow.swift`, MAS discovery for bootstrap and authorization | Already open | None |
| OAuth callback parser | `OIDCFlow.swift`, browser authorization and reauthorization | Accepts additional unique query items within its existing bound | None |
| `OIDCTokenResponse.Payload` | `OIDCRefresh.swift`, MAS code exchange and Matrix, domain, and Drive refresh | Already open | None |
| `OIDCVerifier.KeySet` and `Key` | `OIDCIdentity.swift`, JWKS for sign-in and refresh | Already open, private-key parameters refused | None |
| `OIDCVerifier.Header` and `Claims` | `OIDCIdentity.swift`, signed token verification | Already open, header restrictions and claim checks enforced | None |
| `MatrixAuthenticatedDevice.Whoami` | `MatrixCustody.swift`, Matrix device proof | Already open | None |
| `PhoneRegistryList`, `PhoneRegistryRecord` and nested `Matrix`, `PhoneRegistryError` and `Details` | `PhoneRegistry.swift`, `PhoneApprovalKeys.swift`, phone-approval cleanup during normal sign-out | Already open | None |
| MAS revocation, Matrix pusher removal | `MASHTTP.swift` status acknowledgement and `MatrixLiveRuntime.swift` SDK operation | No app response decoder | None |
| `AliasCurrentResponse`, `AliasContactsResponse` and `AliasContact` | `Identity.swift` and `AliasContacts.swift`, handle presentation after the signed-in stage | Yes, affects handle loading only | None |
| Matrix profile | `MatrixLiveRuntime.swift`, SDK profile read after the signed-in stage | No app response decoder | None |
| `OIDCBindingFacts`, nested `Token` and `me`, `OIDCClientRegistration` | `OIDCIdentity.swift`, `OIDCContract.swift`, conformance fixtures | Yes | Closed fixture validation retained |
| Installation, Matrix custody and stored session, domain envelope and account binding, stored grants | `OIDCInstallation.swift`, `MatrixSessionReader.swift`, `MatrixCustody.swift`, `OIDCDomainKeychain.swift`, `OIDCRefresh.swift`, `OIDCDriveKeychain.swift` | Local Codable with version, attribute and identity checks | Validation retained |
| Recovery key, recovery receipt, and sign-out journal | `MatrixRecoveryKeychain.swift`, `MatrixRecoverySetup.swift`, `LocalSignOut.swift` | Local Codable with custody and journal checks | Validation retained |

## Verification

- 111 focused SwiftPM tests passed. They covered additive and malformed identity bodies, the scripted MAS sign-in and restored-account read, frozen contract fixtures, domain revocation, custody, and local sign-out.
- The app-model regression seeds a ready Matrix ticket and a pending-revocation domain grant, then exercises the production local sign-out coordinator with isolated storage. It checks the Welcome stage and removal of both grants, the marker, and the Matrix store. The scripted UI test checks the Sign out affordance and Welcome transition.
- Local app and UI test execution requires the Xcode simulator build. Free swap was below the 1.5 GB build threshold. Swift parsing and design lint checked the edited sources locally.

## Hosted CI follow-up (30 Nov)
Hosted run 46366215312 passed 640 of 641 app tests. The new
`testDomainStatusSignOutReturnsToWelcomeAndRemovesBothGrants` failed in its fixture setup
(`storageUnavailable` thrown before the model is constructed), so it never exercised sign-out.
It is skipped with a reason; AUTH-F1 (`fix/auth-escape-recovery`, audit F2) rebuilds the
revoking-envelope sign-out test with a working fixture. Review r1 findings for the sign-out exit
are also tracked there.

## Generated HTTP contract and adjacent decoders

`ios/Tests/Fixtures/native-auth-http-v1` contains the platform's synthetic v1 HTTP
export. `PROVENANCE.json` identifies the source commit, the generator command,
and the SHA-256 of `responses.json`. The response bundle preserves the exact
JSON text from the handlers with status and the headers the decoders consume.
The Swift package tests replay it through sign-in and restore and check the
incident-era closed `/me` field list. The regression signs out through the
actual local transaction, verifies removal of both grants and the old store,
and signs in again as a different synthetic account. Browser callbacks, MAS
and Synapse responses, Keychain, and SDK device keys/files are synthetic.

Public CI runs `python3 scripts/verify-native-auth-fixtures.py` without private
repository credentials. For a release, run the platform comparison test on
the candidate revision, then check the checked-in export with
`--platform-pack <platform-checkout>/spec/native-auth-http/v1`. When an intended
producer change updates the export, regenerate on the platform, copy both
files together, and run the Swift contract tests and public guard against the
new commit.

| Adjacent decoder | Compatibility contract |
| --- | --- |
| `DriveModels.swift` · `DriveAccount.Payload` | `atum.mobile-drive/1` requires the known state and a valid HTTPS server origin. The bootstrap authority object stays closed. OpenCloud read-side display metadata permits additive fields, with recursive credential-field rejection. |
| `Failure.swift` · native error envelope and details | Unknown error metadata is ignored. The code, HTTP status, known details, `Retry-After`, and recursive credential-field checks still apply. Versioned Company refusals keep their closed field list. |
| `ApplePurchases.swift` · products, account token, transactions | Versioned catalog amounts, account binding, and settlement responses stay closed. Purchase error extensions are ignored while known status/reason pairs stay validated. |

The focused Swift package run passed 256 tests, including both generated
account lifecycles and the frozen Company refusal, Drive and purchase
contracts. The provenance check passed against the platform export and
rejected an edited copy. The public guard passed for the phone branch.

## TestFlight release checklist

- For every TestFlight build, install the candidate on a real iPhone and use
  a test account that already has an assigned handle. Sign in and verify
  that Chats and account services load.
- Use the app's Sign out action, save a recovery key first if prompted, and
  confirm the app returns to Welcome. On the same installation, sign in
  again through the real hosted browser and universal-link callback.
  Complete both grants and verify that Chats and account services load.
  Then quit and relaunch to confirm the new session restores. Verify that
  Drive availability does not block reaching Chats.
- Record the build number, iOS version, platform revision, and pass/fail
  result in the release notes. A failure blocks promotion. Keep raw callback
  URLs, account identifiers, and response bodies out of the record.
