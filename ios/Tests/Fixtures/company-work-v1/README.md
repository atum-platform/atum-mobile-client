# `atum.company-work/1` — Shared Company `T3 Work` Coding Sessions

- **Contract ID:** `atum.company-work/1` (frozen v1; Plan Rev 4 + §20 Amendments R4-1 & R4-2).
- **Binding Gate `G-ACP` Decision (`W1c` `bb908b1435`, 2026-12-14):** **HOLD `AllowOnce`** — frozen WITHOUT `AllowOnce` enabled (`allowOnce: false`). `AllowOnce` and `Answer` are specified as **reserved kinds marked NOT enabled**; Platform refuses them with `403 kind_not_enabled`. v1 ships `read`, `Reply`, `Stop`, and `Deny`.
- **Related packs:** `atum.work-route/1.8` (`spec/work-route/v1.8`), `atum.mobile-native-api/1.7` (`spec/mobile-native-api/v1.7`).
- **Mirror:** `packages/protocol/src/company-work.ts` (`@atum/protocol/company-work`).
- **Scope:** One designated dedicated macOS host per company project (and per company in v1), paid exclusively from the company wallet via the dedicated gateway admission class. Personal Work and company hosts mutually exclude each other in SQL (`B1`–`B5`) and locally via `~/.atum/cw/custody.json`.

## 1. Core Invariants

1. **One Host = One Company Project = One Audience (`P0-1`):**
   - The designation row *is* the binding `(company, companyProject, deviceServiceId, environmentId, workProjectId, workspaceDigest, homeId)`.
   - `id` and `homeId` never change for the life of a home; `designationEpoch` rises on every resume.
   - Changing project or company requires a confirmed **erase** receipt or a clean macOS account.
2. **Personal Exclusion & Acceptance Floor (`P0-2`, §4.4, §20 R4-2):**
   - Designation executes complete Personal Work cutoff, clears stored acceptance, sets an irreversible `personal_floor_epoch = route_epoch + 1`, deletes MCP credentials, and overrides RD-7 project classifications (`restricted`, `company_host`).
   - `work_floor_read` is a Personal owner-bearer read **exempt from company rollout and entitlement gating** while Unit 2 is installed (§20 Amendment R4-2).
   - Header `Atum-Work-Floor: 1` negotiates structured `409 fresh_acceptance_required` with `minimumAcceptanceEpoch`.
3. **Read Assertion (`atum-company-work+jwt`, §6.1):**
   - `POST /api/matrix/v1/companies/{companyId}/work/assertion` carries a P-256 P1363 signature over `"atum.company-work.v1\0MintRequest\0" + canonicalJson(body)`.
   - JWT header: `{ alg: "EdDSA", typ: "atum-company-work+jwt", kid }`. `space: "company"`, `purpose: "read"`, `sub: <memberRef>` (principal never appears in tokens), `aud: "atum-company-work:<host.id>"`, lifetime `1..60` seconds.
   - **Company expiry rule:** Reject at `now >= exp` with zero clock skew, evaluated on Platform time (from host sync `serverTime`); `iat` accepted at most 30 s ahead; nothing served if last host sync is > 90 s old.
4. **Canonical Action Bytes & Single-Use Tickets (`P0-3`, §6.2–§6.3):**
   - Exact bytes: `"atum.company-work.v1\0<Kind>\0" + canonicalJson(payload)` with lexicographical ASCII key order, zero whitespace, and strictly ASCII identifiers, integers, enums, digests, and `null`.
   - `exp === iat + 120`. `client.keyPurpose` is `"identity"` for `Reply`, `Deny`, `Stop` (and reserved `Answer`), and `"approval"` for reserved `AllowOnce`.
   - `AllowOnce` and `Answer` are **reserved / not enabled** (`403 kind_not_enabled`).
   - Commit point is serialized online redemption (`company_work_ticket_redeem`) carrying a fresh host proof.
5. **Host Proof (`P0-3`, §6.4):**
   - Every privileged host operation (`company_work_host_statement_set`, `company_work_host_sync`, `company_work_ticket_redeem`, `company_work_ticket_settle`, `company_work_run_open`, `company_work_run_close`) carries a P-256 P1363 signature over `"atum.company-work.v1\0HostOp\0" + canonicalJson({ op, deviceServiceId, enrollmentEpoch, designation: { id, epoch }, linkEpoch, bodySha256, nonce, iat })`.
6. **Roles & Effective Authority (§5.1–§5.3):**
   - Owner/admin on project → `approve`; member on project → `member_authority` (`read`, `reply` default, or `approve`).
   - `approve` is stored and **inert = `reply` in v1** until Gate `G-ACP` opens.
   - Owner/admin off-project gets `no_project` for reads/mutations. `AllowOnce` and `Answer` are host-only for all callers.
7. **Sealing vs Erasure & Unresolved Custody (§9.3–§9.6, §20 R4-1):**
   - `erase_authorized_at` is a one-way mark; once set, the home can never be resumed (`409 erase_authorized`).
   - Only a confirmed **erase** receipt releases custody (`custodyReleased: true`), discharges earlier superseded/historical obligations for that home (`R4-1`), clears B1, and permits removing `~/.atum/cw/custody.json`.
   - A confirmed **seal** receipt NEVER discharges custody (`custodyReleased: false`, `dischargedTransitions: []`).
   - Cleanup operations (`company_work_cleanup_claim`, `company_work_cleanup_receipt`, `company_work_cleanup_status`) are exempt from the rollout flag and work when the company is closed.
8. **Capability Profile (§10.4):**
   - `GET /api/matrix/v1/company-capabilities` with header `Atum-Company-Work: 1` returns `{ schemaVersion: 1, companies: { "<companyId>": { contract: "atum.company-work/1", entitled, enabled, allowOnce: false } } }`.
   - `Atum-Company-Work` + `Atum-Company-Invites` together is `400`.
9. **RD-7 Boundary Refusals (`B4`, §3):**
   - Two dedicated fixtures (`fixtures/boundary/b4-rd7-refuses-company-host.accept.json` and `fixtures/boundary/b4-rd7-refuses-claimed-project.accept.json`) freeze Personal RD-7 door and classification refusal of a company host (`C1`: `restricted`/`company_host`, `403 host_restricted`, `404 not_available`) and a claimed project (`C3`: `company`/`company_claim`, `404 not_available`).

## 2. Validation and signing

Use Ajv 2020 in strict mode with `ajv.addKeyword({ keyword: "x-atum-invariants", validate: evaluateCompanyWorkSchemaInvariants })`. Register the keyword before compilation. The portable pack checks wire structure and its declared invariants. The published schemas and Zod mirror also bind the body digest, ticket, attribution, timestamps and UTF-8 lengths. Structural validation never authenticates a caller. Verify the signature, trust the key only through the appropriate registry, check fresh Platform time and perform online redemption before dispatch.

- `bodySha256` hashes the UTF-8 canonical JSON of the complete operation body with only `hostProof` omitted. The statement and sync link epochs must agree with the proof. The HostStatement environment signature covers the SHA-256 digest of the domain-separated statement bytes.
- The ticket's confirmation key ID hashes the P-256 SPKI DER. The Door matches the action digest and all authority bindings to the decoded company ticket. The reply digest covers exactly the delivered UTF-8 bytes without normalization.
- Only a project member can receive the host card including `projectName`. Spend is restricted to owners and admins. Erased actors have a null reference.

## 3. Verification

```bash
pnpm verify:company-work-contract
```
