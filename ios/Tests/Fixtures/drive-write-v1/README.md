# `atum.drive-write/1` — Drive `+` Write & Durable TUS Upload Receipts

This pack freezes the wire contract for Atum's create-only Drive write surface
under `/atum/drive-write/v1/` on the Drive ingress, implementing RD-9 Rev 3
plus Coordinator Final Adjudication §15 (Binding Amendments D & E).

Shell (`apps/shell`) and `spec/mobile-drive/v1` are untouched. Operation bytes
travel on a server-scoped transfer route (`/atum/drive-write/v1/operations/{key}/transfer`)
using native TUS 1.0.0 framing so the provider's transfer URL never leaves the
server and existing `/data/…` behavior stays byte-identical.

## 1. Surface & Rollout Modes

Dispatch sits on the protected human path of `services/drive-ingress`, after MAS
introspection and active personal-space admission (`activeFacts`), and before
ordinary route classification (`classify`).

| Route | Purpose |
|---|---|
| `GET /atum/drive-write/v1/capability` | 4-part activation gate facts, per-kind grants, template metadata, limits, quota |
| `POST /atum/drive-write/v1/operations` | Begin or idempotently replay an operation (`Atum-Operation-Key: <uuid>`) |
| `GET /atum/drive-write/v1/operations/{key}` | Settle against provider proof and read current operation state |
| `DELETE /atum/drive-write/v1/operations/{key}` | Cancel an `uploading` operation (refused once `finalizing`) |
| `PATCH`, `HEAD` `/atum/drive-write/v1/operations/{key}/transfer` | Scoped native TUS 1.0.0 transfer route |

### Three Modes

- **`absent`** (unwired / dark W1a): every `/atum/drive-write/…` path falls
  through to `classify` after admission and answers `403 route_not_allowed`.
- **`off`** (wired, rollout withdrawn or subject outside canary): `GET /capability`
  returns `200` with `rollout: "off"` and `grants: []`; `POST /operations` and
  `PATCH`/`HEAD /transfer` return `403 rollout_withdrawn`; `GET` and `DELETE`
  on `/operations/{key}` remain served so in-flight work can be settled or cancelled.
- **`on`** (wired and allowed): full contract active per enabled grant.

Refusals return JSON `{ "schemaVersion": 1, "error": "<code_id>", "reason": "<reason>" }`
with `cache-control: no-store` and `x-atum-drive-denial: <reason>`.

## 2. Four-Part Consumer Activation Gate

Mobile (`atum.mobile-drive/2`) activates a `+` write action only when all four
conditions hold:

1. Compiled & live in the client build.
2. `GET /atum/drive-write/v1/capability` returns `200` and `profiles` includes `"atum.mobile-drive/2"`.
3. `space.kind === "personal"` and `space.eligible === true`.
4. `rollout === "on"` and the specific write kind is present in `grants`.

Team Space is strictly read-only (`teamSpace: { grants: [] }`).

## 3. Frozen Templates & Limits

| Kind | Extension | Template Version | Exact Bytes | Length | SHA-1 |
|---|---|---|---|---|---|
| `document` | `.md` | `md-empty/1` | `0x0a` (`\n`) | 1 byte | `adc83b19e793491b1c6ea0fd8b46cd9f32e592fc` |
| `spreadsheet` | `.csv` | `csv-empty/1` | `0x0d 0x0a` (`\r\n`) | 2 bytes | `ba8ab5a0280b953aa97435ff8946cbcbb2755a27` |

Limits:
- `maxUploadBytes`: `1073741824` (1 GiB)
- `maxChunkBytes`: `16777216` (16 MiB)
- `maxNameBytes`: `255` UTF-8 bytes (NFC, no `/`, `\`, NUL, control chars, leading dot, trailing dot/space, Windows device names, or `workspace-rules.ts` excluded names)
- `maxLiveOperations`: `64` charged reservations per owner (unclaimed `opened` intents capped separately at `128`)
- `keep_both` suffix range: ` (2)` through ` (50)`

## 4. Receipts, Proof Separation, and States

- **No `relocated` state exists.** An item is created in the original authorized
  parent folder (verified by node ID and non-hidden ancestry inside the provider
  lock) or nothing is created.
- **No `etag` in `receipt`.** `receipt` is immutable historical evidence taken
  exclusively from the provider's publication proof (`{ id, parentIdAtCreation,
  size, checksum, publishedAt }`) or creation proof for folders (`{ id,
  parentIdAtCreation, createdAt }`).
- **`current`** reports live post-creation state (`{ present, inTrash, name,
  parentId, etag, size, sameContentAsReceipt }`) and may be `null`.
- **Two exclusive grounds for `failed` / `conflict`:**
  1. No finishing request was ever possible (row never reached `finalizing` / `dispatched`).
  2. An explicit refusal received directly by the ingress for the one finishing
     request it forwarded under the claim.
- Missing evidence after a finish was possible is **sealed `unknown`**, never
  `failed`. A sealed `unknown` operation holds no reservation, is never
  automatically retried, and can only ever transition forward to `committed` on
  positive proof.

## 5. Keyed Capacity Ledger (Binding Amendment D)

- `open` writes an uncharged intent (`opened`); `claim` is the single charged
  admission point.
- Every dispatch and every byte-forwarding step (including replay of an
  already-`reserved` key) MUST hold a live, keyed reservation in the ingress's
  combined `UploadLedger`. If missing, the startup fit-or-hold rule applies.
- On a timed-out or ambiguous SQL `claim`, the synchronous ledger hold is
  retained until either the committed claim is observed or the prior unclaimed
  `opened` row version is atomically invalidated in SQL. A plain negative read
  seeing `opened` never releases the hold.
- A losing same-key attempt never releases the winning attempt's hold.
