# Provider-direct native intake v1

The native intake sheet renders an approved app's questions and sends answers
to its provider. Atum verifies completion and returns the canonical bot room.
The wire follows platform checkpoint `4f8b33ec`,
`spec/app-intake-direct/v1`. The iOS transport fixture uses a byte-for-byte
copy of its [synthetic fixtures](../../scripts/fixtures/provider-direct-intake-v1.json).

The approved active registration binds `surface.web_origin` to the version
digest. Intake uses the signed app-launch origin, audience, version and link
epoch boundaries, with its own grant and receipt.

## Catalog and registration

Include `"intake_profile":"atum.app-intake-direct/1"` on the authenticated
`atum.app-catalog/1` app entry when the approved active app version enables
this capability. Omit the field for deployed legacy apps. The existing catalog
reader accepts an additive member. A client that recognizes v1 uses the v1
routes for that pinned version. An unknown, invalid or failed declaration
ends the attempt. A rollback to the legacy submission path is a new registration
decision, outside the current attempt. A staged declaration leaves the old
approved version on the legacy path until the direct version becomes active.
Once it is active, the legacy Matrix intake route returns HTTP 409
`{"error":"direct_intake_required","action":"upgrade_client"}` before consuming
the submitted answers.

The v1 app must publish an HTTPS `web_origin` through its existing authenticated
`/api/matrix/v1/apps/:slug/manifest` workspace response. The client freshly reads
that manifest with `Atum-App-Intake-Profile: atum.app-intake-direct/1` and checks
the catalog slug and version against the workspace as well as
`manifest.intake_profile` against the catalog. It matches the workspace origin
against the grant response. Origins use the signed-launch origin
grammar, including rejection of credentials, paths beyond the root, query,
fragment, default port and IP literals. V1 requires the origin without a
trailing slash. The Atum account API host is excluded from provider destinations. Both
provider requests use the fixed path `/api/atum/native-intake/v1`. Chat setup
actions select the catalog app. A catalog Start chat tap enters setup for a
v1 app without a room. A v1 app's existing chat `+` menu offers Fill in details
even when the thread has no native setup notice. In a Bot API room, a v1 registration admits
only the existing authenticated `open_setup` notice action with `needs_intake`
or `needs_setup`. The app ID, slug and Matrix bot sender must match the catalog.
Schema data contains field copy and choices only.

Moon has five existing legacy questions. Andy and Skinexa have no declared
intake and stay on their existing paths, including Skinexa's guest entry.
Production registration and provider activation are separate rollout work.

## Read the current setup state

Opening setup is navigation. When current disclosure consent is required or
revoked, the sheet displays the disclosure and available terms and waits for
Allow before it sends the consent POST. With already accepted consent, a
direct attempt can proceed without rewriting that consent. The form uses
provider copy and the notice uses a generic localized prompt.

`GET /api/matrix/v1/apps/:slug/bot/intake/setup` is an authenticated Atum read.
Every 200 response carries the profile and `app_version_id`. State `connect`
starts the existing exact-account browser Connect and confirm flow. State
`waiting` polls for provider acknowledgement. State `ready` carries
`initiation_id` for the ready link. A prelinked account can receive the ID of
its settled lifecycle event. Direct setup doesn't require a room at this step.
Once the attempt pins an initiation, a different link requires a new attempt.
Direct Connect can be dismissed during the request that precedes the browser.
After a refused or lost confirm response, the phone reads setup again. If it
reports `connect`, Retry opens a fresh Connect session in the same sheet. If
setup reports `waiting` or `ready`, the phone follows that link's status.

## Request authority after linking

`POST /api/matrix/v1/apps/moon/bot/intake/authority` carries the Atum account
bearer in the Authorization header. The client sends only this body.

```json
{
  "profile": "atum.app-intake-direct/1",
  "app_version_id": "00000000-0000-4000-8000-000000000001",
  "initiation_id": "00000000-0000-4000-8000-000000000002",
  "locale": "vi"
}
```

A successful response has HTTP 200 and this shape.

```json
{
  "profile": "atum.app-intake-direct/1",
  "binding": {
    "app_version_id": "00000000-0000-4000-8000-000000000001",
    "initiation_id": "00000000-0000-4000-8000-000000000002",
    "link_epoch": 12,
    "session_id": "00000000-0000-4000-8000-000000000003"
  },
  "origin": "https://provider.example.invalid",
  "token": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
  "issued_at": "2026-12-04T02:00:00.000Z",
  "expires_at": "2026-12-04T02:05:00.000Z"
}
```

Platform authorizes the signed-in owner using the approved active app version,
current accepted consent and locale, consumed initiation, ready link and
canonical room. The server resolves and binds the grant to the provider's
pairwise subject, installation and link epoch. It never needs to expose those
identifiers to the client beyond the binding above. The token is opaque
256-bit base64url without padding, scoped to provider intake status and submit,
with a maximum lifetime of five minutes. Keep token material out of logs,
analytics, URLs and ordinary provider sessions. The provider validates it
through the authenticated binding backchannel and resolves it to the exact
local linked account. Grant validation and completion must reject stale
registration, revoked consent, changed initiation or link epoch, and a different
provider or account. The provider must couple validation of the exact local
account binding to its save so disconnecting or relinking cannot retarget a write.

An authority refresh for the same current link, initiation and app version
keeps the same logical session and recovers committed status, including an
already-issued receipt. A grant sent to the wrong origin is refused locally.

## Read and submit at the provider

`GET https://provider.example.invalid/api/atum/native-intake/v1` uses
`Authorization: Bearer <intake-grant>` and `Accept-Language: vi`. The transport
uses an ephemeral HTTP session, system TLS trust, and refuses redirects, cookies
and ambient credentials. Localized labels and choices are plain text.

```json
{
  "profile": "atum.app-intake-direct/1",
  "binding": {
    "app_version_id": "00000000-0000-4000-8000-000000000001",
    "initiation_id": "00000000-0000-4000-8000-000000000002",
    "link_epoch": 12,
    "session_id": "00000000-0000-4000-8000-000000000003"
  },
  "state": "form",
  "schema_revision": "moon-1",
  "locale": "vi",
  "fields": [
    {"name":"preferred_name","type":"text","label":"Tên gọi của bạn","required":true},
    {"name":"dob","type":"date","label":"Ngày sinh","required":true},
    {"name":"birth_time","type":"time","label":"Giờ sinh","required":true},
    {"name":"birth_city","type":"text","label":"Thành phố sinh","required":true},
    {"name":"gender","type":"select","label":"Giới tính","required":true,"options":[
      {"value":"female","label":"Nữ"},
      {"value":"male","label":"Nam"}
    ]}
  ]
}
```

- The client requires the exact grant binding and requested locale. Locale
  values are `vi`, `en`, `ja`, `zh`, and `zh-hant`.
- A form contains 1 to 32 unique fields in display order. Names match
  `[a-z][a-z0-9_]{0,63}`. The four field types are `text`, `date`, `time`,
  and `select`. A select declares 1 to 64 distinct nonblank choice values.
  Other types omit `options`. Unknown types, keys and states fail closed.
- Field and choice labels are nonblank and up to 1,000 Unicode scalars.
  Submitted values and choice IDs are up to 512 Unicode scalars. Labels and
  choice IDs exclude control characters. Dates and times use `YYYY-MM-DD`
  and `HH:mm`. Form values stay in the setup attempt in memory.
- `schema_revision` is an opaque 1 to 128 character identifier using ASCII
  letters, digits, dots, underscores and hyphens.
  A provider changes it when the locale's displayed schema or allowed
  values change. It can return only the fields it needs to collect.

POST to the same provider path with the same credential and locale. The
schema revision must still be current for the session. The native request drops
blank optional fields. The provider validates types, requirements and its own
domain rules before persisting. Request and response bodies use
`application/json` and are bounded to 128 KiB.

```json
{
  "profile": "atum.app-intake-direct/1",
  "schema_revision": "moon-1",
  "values": {
    "preferred_name": "Fixture Moon",
    "dob": "1990-06-02",
    "birth_time": "08:10",
    "birth_city": "Mẫu Hà Nội",
    "gender": "female"
  }
}
```

HTTP 400 returns `{profile,binding,state:"invalid",field:"birth_city"}`.
Use `field:null` for a general rejection. Do not echo values or freeform
errors. HTTP 409 returns the current form envelope with a new schema revision.
The client replaces the form and discards the prior draft. HTTP 200 can return
a further form or completion. If a submit response is lost, Retry gets fresh
authority and reads provider status without resubmitting the draft.

## Confirm completion with Atum

After saving, the provider authenticates to the platform backchannel and
reports completion for the validated binding. Atum mints a 256-bit opaque
base64url receipt for that session. The provider makes the receipt available
in status for recovery and returns
`{profile,binding,state:"complete",receipt:"<opaque receipt>"}` on HTTP 200.
A provider with already complete intake can use that same response on GET
after obtaining the authoritative receipt.

The client presents `{profile,binding,receipt}` at
`POST /api/matrix/v1/apps/moon/bot/intake/complete`, authenticated to Atum.
The server resolves the receipt against the recorded provider completion,
rechecks the current linked account, app version, initiation and consent, and
returns `{profile,binding,room_id:"!intake:example.invalid"}` on HTTP 200.
If redemption returns HTTP 409 with exactly `{"error":"room_pending"}`, the
client completes the existing `POST /bot/start` canonical-room arbitration.
Each new Start attempt generates a fresh `requestId` independent of the
setup initiation UUID. The initiation remains part of the receipt binding.
The phone writes the Start UUID atomically before dispatch. The journal holds
the local account installation, app ID, version, link initiation and epoch,
intake session ID, and Start UUID. It stores no answers, bearer, or receipt.
An ambiguous response retains the Start UUID through Retry, reopening, and
process restart for the same binding. Successful redemption or terminal
`unavailable` clears it. An explicit retry after terminal unavailability
generates a fresh UUID. Sign-out, an account switch, registration withdrawal,
or a different verified link or intake session invalidates old state.
On retry the phone reads the provider's authoritative status to recover
the receipt. Once Start succeeds, it retries that same receipt. The confirmed
room must match the arbitration result.
Other refusals stop the attempt. This includes HTTP 403
`{"error":"intake_authority_invalid"}` for a stale or unverified receipt.
Identical redemptions return the same room while the binding remains current.
A receipt can be replayed for 30 minutes after attestation. If the response is
lost, the client reads setup and provider status before retrying.

Direct setup can be dismissed while reading status, submitting, or confirming.
Account, catalog and attempt fences discard late results. After successful
redemption the phone suppresses the initiating notice in the current account
session. The phone takes a snapshot of authenticated notices already known
when setup opens, including from the composer's Fill in details action.
Suppression uses the account, exact room and row, app version, and verified
initiation. Failed catalog or setup reads keep the last verified scope.
Successful refreshes can retire it when the registration or link changes.
New notices remain eligible for setup.

Legacy drafts are discarded on a catalog version or profile switch. Each
legacy intake send, including the bearer-refresh replay, checks the current
account, app registration and attempt at dispatch.

Platform, provider and desktop coordination remain required for a live release.
Desktop can use the same wire through its privileged process and the approved
origin, including the same expiry, redirect, schema and completion checks.
Keep form bodies, credential headers, and receipts out of desktop guest
content and telemetry.

## Local verification

The focused Swift package run passed 191 tests. The byte-for-byte platform fixture has SHA-256
`e0527f68e857367e357b803d2f5ad1e3bf81525de090822a7d5f8bc5b9c42d1f`.

```sh
swift test --package-path ios --filter 'ProviderDirectIntakeTests|AppOnboardingTests|AppStartTests|NativeDomainClientTests|AppBotPolicyTests'
```

The macOS fixture binds two actual loopback HTTP listeners and uses the
existing test transport seam to map the two logical HTTPS origins to them.
It exercises the production native API codecs and dispatch, including the
existing consent/connect/confirm wire with a locally generated return, the
provider-only value request, provider backchannel, and Atum room confirmation.
The fixture records destination, request shape and call counts. Production
TLS, live browser login, Matrix event delivery and the server implementations
remain production acceptance work. The unsigned arm64 iOS simulator build checks
the actual onboarding sheet and app-model integration at compile time.
