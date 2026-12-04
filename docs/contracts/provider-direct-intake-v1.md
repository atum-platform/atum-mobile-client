# Provider-direct native intake v1

This iOS slice adds `atum.app-intake-direct/1` after the existing Connect
consent, exact-account link and ready-state checks. The existing native sheet
renders the provider's questions. The provider receives the answers, and
Atum verifies completion and returns the canonical bot room.

The reference platform checkout was `76e06d3754747eeaa2a77e5c73935e7e9dc81ce7`.
Its current `app-intake.ts` projects fields from the specialist registration and
forwards values to the specialist with a server credential. The approved active
registration already binds `surface.web_origin` to the version digest. Signed
app launch v1 verifies origin, audience, version and current link epoch before
creating a provider session. Intake adopts those authority boundaries and uses
its own grant and receipt. Existing launch v1, launch v2, chat, and guest
contracts keep their existing routes.

## Catalog and registration

Include `"intake_profile":"atum.app-intake-direct/1"` on the authenticated
`atum.app-catalog/1` app entry when the approved active app version enables
this capability. Omit the field for deployed legacy apps. The existing catalog
reader accepts an additive member. A client that recognizes v1 uses the v1
routes for that pinned version. An unknown, invalid or failed declaration
ends the attempt. A rollback to the legacy submission path is a new registration
decision, outside the current attempt.

The v1 app must publish an HTTPS `web_origin` through its existing authenticated
`/api/matrix/v1/apps/:slug/manifest` workspace response. The client freshly reads
that manifest, checks the slug and the catalog's `app_version_id`, and matches
its origin against the grant response. Origins use the signed-launch origin
grammar, including rejection of credentials, paths beyond the root, query,
fragment, default port and IP literals. The optional terminal slash normalizes
away. The Atum account API host is excluded from provider destinations. Both
provider requests use the fixed path `/api/atum/native-intake/v1`. Chat setup
actions select the catalog app. In a Bot API room, a v1 registration admits
only the existing authenticated `open_setup` notice action with `needs_intake`
or `needs_setup`. The app ID, slug and Matrix bot sender must match the catalog.
Schema data contains field copy and choices only.

Moon has five existing legacy questions. Andy and Skinexa have no declared
intake and stay on their existing paths, including Skinexa's guest entry.
No production registration or provider behavior was changed in this slice.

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
  "token": "1111111111111111111111111111111111111111111",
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
- `schema_revision` is an opaque 1 to 128 character URL-safe identifier.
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

The client presents `{profile,binding,receipt}` alone at
`POST /api/matrix/v1/apps/moon/bot/intake/complete`, authenticated to Atum.
The server resolves the receipt against the recorded provider completion,
rechecks the current linked account, app version, initiation and consent, and
returns `{profile,binding,room_id:"!intake:example.invalid"}` on HTTP 200.
Identical retries return the same canonical room while the binding remains
current. A receipt from another session or without provider completion cannot
open a room. Atum refusals use the existing Matrix-domain error envelope,
for example HTTP 403 with `{"error":"matrix_403"}`. An expired input grant
does not invalidate a committed completion
under a refreshed grant for the same binding. If the confirmation response is
lost, the client reads provider status first and confirms the recovered receipt.

Platform, provider and desktop coordination remain required for a live release.
Desktop can use the same wire through its privileged process and the approved
origin, including the same expiry, redirect, schema and completion checks.
Keep form bodies, credential headers, and receipts out of desktop guest
content and telemetry.

## Local verification

The focused Swift package run passed 185 tests.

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
