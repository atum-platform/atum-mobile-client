# `atum.mobile-native-api/1.6`: RD-7 `/me` capability block & Work phone route admission (amendment to `/1.5`)

- **Row:** RD-7 Work on iPhone (read, approve, reply) — P-0 capability negotiation & P-1 phone route admission.
- **Base:** `atum.mobile-native-api/1.5` at `spec/mobile-native-api/v1.5`, pinned `cac60389eaf22085b8b96350676c25c6d1aea30a4e822a673fbb22f4cc49f9cd`. `/1` through `/1.5` remain byte-unchanged.
- **Dependency:** `atum.work-phone/1` at `spec/work-phone/v1`, pinned `d7ff6fe32498c238c5065bfb44c9dc7631a5ef53ef8326a699080718816e1729`.
- **Status:** frozen.

## 1. Header-gated `capabilities` block on `GET /api/matrix/v1/me` (§8.1)

When a non-browser caller sends `GET /api/matrix/v1/me` with request header `x-atum-capabilities: 1`, the response adds one field:

```json
"capabilities": {
  "revision": "<opaque>",
  "account": {
    "work_relay": { "contract": "atum.work-phone/1", "entitled": true }
  },
  "companies": {}
}
```

### Block-presence rules (mandatory)

1. **Header present (`x-atum-capabilities: 1`), non-browser caller:** `capabilities` is **always** present. When `ATUM_WORK_PHONE_ENABLED` is off, or when the roster audience lookup fails, `account` is `{}` (empty object) and `work_relay` is omitted.
2. **Header absent, non-browser caller:** `capabilities` is **never** present, regardless of whether `ATUM_WORK_PHONE_ENABLED` is off or on (byte-identical to `/1`..`/1.5`).
3. **Browser caller:** neither `betaFeatures` nor `capabilities` is **ever** present, with or without `x-atum-capabilities: 1`, and regardless of `ATUM_WORK_PHONE_ENABLED`.
4. **Audience lookup failure:** retains existing behavior byte-for-byte (`betaFeatures: false` and the existing `atum_matrix_beta_audience_unavailable` note) and omits `work_relay`.
5. **Personal-only boundary:** `company_work` is strictly absent in v1 (`forbidden_fields`).
6. **Entitlement:** `work_relay` appears only when `ATUM_WORK_PHONE_ENABLED=true` and audience lookup succeeds; `entitled` is `true` when the roster audience is `internal` or `ATUM_WORK_PHONE_AUDIENCE=public`, and `false` otherwise.
7. **Refresh rule:** clients refresh `/me` at launch, on foreground, on account change, and on any `426 contract_unsupported` or `403 capability_off`. Missing, unknown, or undecodable capability entries are treated as off.

## 2. iOS admission for `/api/matrix/v1/work/phone/*` (§8.4)

The configured iOS native domain client (`ios_domain`) and combined client (`ios_combined`) are admitted to the four RD-7 P-1 phone routes under `/api/matrix/v1`, using the unchanged `/1`, `/1.3`, and `/1.5` MAS introspection, configured-client separation, no-cookie, no-`Origin`, `Cache-Control: no-store`, server-derived principal, and surface-budget rules, plus required header `x-atum-work-phone-contract: 1`:

| Route | Method | Request / Response contract |
|---|---|---|
| `/api/matrix/v1/work/phone/registration` | `POST` | `atum.work-phone/1` `platform.register.request` → `platform.register.response` |
| `/api/matrix/v1/work/phone/registration/{phoneId}` | `DELETE` | empty body → `platform.revoke.response` |
| `/api/matrix/v1/work/phone/{phoneId}/hosts` | `GET` | none → `platform.hosts.response` |
| `/api/matrix/v1/work/phone/{phoneId}/assertion` | `POST` | `platform.mint.request` → `platform.mint.response` |

The public key set `GET /api/work/phone/jwks` is unauthenticated (`platform.jwks.response`).

## 3. App Review freeze byte-identity vectors (`B-1`–`B-6`, §15)

`fixtures/vectors/me-byte-identity-b1-b6.vectors.json` pins exact compact JSON byte digests for comparisons `B-1` through `B-6`:

- **B-1 vs B-2:** native caller without `x-atum-capabilities: 1` produces byte-identical `/me` responses with `ATUM_WORK_PHONE_ENABLED` off and on.
- **B-3:** browser caller produces byte-identical `{ issuer, subject, principal }` with header absent or present and flag off or on.
- **B-4:** shipped native build's exact request (header absent, audience lookup succeeds) is byte-identical.
- **B-5:** audience lookup failure produces identical `betaFeatures: false` and omits `work_relay`.
- **B-6:** native caller with `x-atum-capabilities: 1` and flag off adds only `capabilities` with `account: {}` and `companies: {}`.
