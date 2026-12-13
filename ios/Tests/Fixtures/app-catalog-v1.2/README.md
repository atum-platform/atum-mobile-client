# `atum.app-catalog/1` About-section amendment (v1.2)

- **Status:** frozen additive amendment, 2026-12-13.
- **Protocol release:** `@atum/protocol` 0.11.0.
- **Platform migration:** none (operator-reviewed registration bytes only).
- **Profiles:** the wire profile remains `atum.app-catalog/1`; un-negotiated.

## Contract

An app registration may declare an optional `presentation.about` object with at
least one of five fields:

- `developer_name` — trimmed string, 1–120 UTF-16 code units.
- `website_url`, `privacy_url`, `terms_url`, `support_url` — canonical public
  HTTPS URLs matching `AppPublicUrlSchema`.

The Shell projects declared About fields as flat optional properties on each
descriptor in the Matrix catalog handler (`GET /api/matrix/v1/apps`), at the
same projection point as `web_origin`. They are **not** projected in
`resolveAppCatalogEntry`, so the embedded descriptor inside an un-negotiated
`atum.app-workspace/1` manifest response remains byte-identical even for an app
that declares `presentation.about`.

An app without `presentation.about` emits none of these keys and stays
byte-identical to v1.1. Older clients ignore unknown keys; released iOS builds
already read `terms_url` and `privacy_url` by key.

## URL rule (`AppPublicUrlSchema`)

Intersection of the platform HTTPS rule and iOS `validLegalURL`:

- 1 to 2,048 printable ASCII characters (`0x21..0x7e`; no whitespace or control characters);
- lowercase `https` scheme, non-empty lowercase ASCII DNS host (<= 253 chars,
  final label contains at least one `[a-z]` and is not WHATWG `0x` hex-IPv4 so
  IPv4 literals are refused while valid alphanumeric labels such as `9legal`
  are accepted), optional non-default port `1..65535` (not `443`);
- no credentials, no query (`?`), no fragment (`#`);
- WHATWG parser-canonical (`new URL(value).href === value`, so root paths carry
  `/` and dot-segments including `%2e`/`%2E` forms are refused);
- path characters restricted to RFC 3986 unreserved (`A-Za-z0-9._~-`), `/`,
  `%XX` (`%[0-9A-Fa-f]{2}`) and sub-delimiters (`!$&'()*+,;=`), so Foundation
  `URL(string:)` never re-encodes the string.

The exact same pattern string (`APP_PUBLIC_URL_PATTERN_SOURCE`) governs both
`packages/protocol/src/app-catalog.ts` and `contract.json#types.app_public_url.pattern`.

Cross-language test vectors live in `fixtures/public-urls.json`. TypeScript
(`packages/protocol/test/app-catalog.test.ts`) checks every accept and reject
vector against `AppPublicUrlSchema`; Swift checks that `validLegalURL` accepts
every value in `accept`.

## Failure modes

1. **Invalid registration (hard):** a registration with an empty `about`, an
   unknown key, an empty/oversized `developer_name`, or a URL outside
   `AppPublicUrlSchema` is refused at parse (`AppRegistrationSchema` /
   `appRegistrations()` / `scripts/app-registration.mjs --check`).
2. **Projection omission (soft, defence in depth):** the catalog handler
   `safeParse`s the projected About fields with `AppAboutSchema`. If that check
   ever fails, all five About fields are omitted for that app and the
   payload-free line `[apps] about_invalid app=<slug>` is logged.

## Fixtures

- `fixtures/public-urls.json` — unit-level cross-language URL vector file.
- `fixtures/signed.with-about.response.json`, `fixtures/signed.without-about.response.json`,
  `fixtures/signed.invalid-about-url.response.json` — unit-level schema fixtures
  for `signed.app_catalog.response`.
- **Pending DB-backed wire captures** (`fixtures/wire/desktop-catalog-about.json`,
  `fixtures/wire/ios-catalog-about.json`, documented in `WIRE-FIXTURES.md`):
  declared in `contract.json` (`pack_files` and `fixtures`) so validators fail
  closed until captured against the cloned local Supabase database on the Mac
  mini via `node scripts/run-app-manage-wire-seam.mjs --write` (not fabricated).

Checked by `python3 spec/_tools/contract_pack.py spec/app-catalog/v1.2`,
`node spec/_tools/contract_pack.mjs spec/app-catalog/v1.2`, and
`pnpm --filter @atum/protocol exec vitest run test/app-catalog.test.ts test/app-manage-pins.test.ts`.
