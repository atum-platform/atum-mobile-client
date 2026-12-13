# `atum.work-route/1.7` — RD-7 Work Phone Mac operations

This additive amendment extends `atum.work-route/1.6` (base pin `b2d8ad946e22b767713da626eeceff59d5a07546592b24e65aec915fafe01c46`) with the six Mac owner-bearer device-services operations required by RD-7 Work on iPhone (`atum.work-phone/1`, pinned `d7ff6fe32498c238c5065bfb44c9dc7631a5ef53ef8326a699080718816e1729`). All `/1` through `/1.6` shapes, rules, and fixtures remain byte-identical.

## Added Mac Operations (`POST /api/matrix/v1/device-services`)

All six operations ride the authenticated owner's signed-in Mac session (`device-services` POST). Platform derives the owner principal from the verified bearer token and enforces the client-trust invariant: owner, state, epochs, key IDs, classification, basis, generation, and timestamps are written by SQL only.

| Operation | Request | Response | Authority / Rules |
|---|---|---|---|
| `work_phone_host_set` | `work.1.7.phone_host_set.request` | `work.1.7.phone_host_set.response` | Carries a signed `HostStatement` (ES256 P1363 Mac identity signature + Ed25519 `environmentSig` over SHA-256 of signed bytes) plus wrapper `ttlMs` (`1..900,000` ms). Both `contract.json` (`difference_bounds` + `eq`) and `schemas.json` (`x-atum-invariants`) enforce `1 <= statement.expiresAt - statement.issuedAt <= 900,000` and `statement.expiresAt === statement.issuedAt + ttlMs` independently of wrapper `ttlMs`. Cleared on revoke, epoch change, sign-out, account switch, or teardown. |
| `work_phone_host_clear` | `work.1.7.phone_host_clear.request` | `work.1.7.phone_host_clear.response` | Deletes the stored host statement for `deviceServiceId` under owner scope. |
| `work_phone_directory_read` | `work.1.7.phone_directory_read.request` | `work.1.7.phone_directory_read.response` | Empty request `{}`. Returns up to 8 active registered phones for the authenticated owner so the Mac can compute the 6-digit pairing code and manage grants. |
| `work_project_classify` | `work.1.7.project_classify.request` | `work.1.7.project_classify.response` | Carries a Mac-identity-signed `ProjectAttestation` with `workspaceDigest` (`HMAC-SHA256(Mac-local secret, canonical workspace root)` — never a raw path or project name). Platform evaluates C1 (`company_host` → `restricted`) > C2 (`managed_mac` → `restricted`) > C3 (`company_claim` → `company`) > C4 (`owner_attested` → `personal`), first match wins. |
| `work_project_classification_clear` | `work.1.7.project_classification_clear.request` | `work.1.7.project_classification_clear.response` | Clears the project classification row when the workspace root changes, the project is deleted, a thread moves, or the owner withdraws attestation. Advances `generation`. |
| `work_project_classifications_read` | `work.1.7.project_classifications_read.request` | `work.1.7.project_classifications_read.response` | Returns the Mac's current classification `generation` and records for `personalScope()` admission checks. |

## Verification

```bash
pnpm verify:work-phone-contract
```
