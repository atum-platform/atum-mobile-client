# `atum.mobile-drive/2` — iPhone Drive Profile (`mobile-drive/1` Reads + `atum.drive-write/1` Writes)

This thin profile pack extends [`atum.mobile-drive/1`](../v1/README.md) without
altering any `/1` read route, account response (`POST /api/matrix/v1/drive/account`
remains `{state, serverUrl}`), OAuth client registration, listing, or download
behavior. `spec/mobile-drive/v1` stays frozen and byte-identical.

## 1. Composition

- **Reads:** identical to `atum.mobile-drive/1` (pinned `sha256: 935d5ae29c3ff1df425c2b785805cf7a66704c84f60a34984c671f4f969e2533`).
- **Writes:** [`atum.drive-write/1`](../../drive-write/v1/README.md) on the
  Drive ingress (`serverUrl`) under `/atum/drive-write/v1/` (pinned `sha256: 177b45eae86ad7e2e2d85901d14635d111028d763adcd86b1638900caad063a2`).

## 2. Four-Part Activation Gate (Countersigned §4.2 / §7)

For Drive, contract negotiation, space eligibility, and rollout entitlement come
from `GET {serverUrl}/atum/drive-write/v1/capability` rather than a new field on
the Shell account read. A `+` action for `kind` is active on the phone only when
all four conditions hold:

1. **Client compiled:** `kind` is implemented and enabled in this iPhone build.
2. **Contract negotiated:** capability returned HTTP `200` and `profiles` contains `"atum.mobile-drive/2"`.
3. **Personal space eligible:** `space.kind === "personal"` and `space.eligible === true`.
4. **Rollout & grant active:** `rollout === "on"` and `kind` is present in `grants`.

Anything missing, unknown, stale, or undecodable evaluates to **off**. The phone
re-reads capability when the `+` sheet opens and after any `403 rollout_withdrawn`.
Team Space remains strictly read-only (`teamSpace.grants` is always `[]`).

## 3. Compatibility with `v1.0.12`

Shipped `v1.0.12` clients only consume `atum.mobile-drive/1` reads and never
call `/atum/drive-write/v1/…`. Across `absent`, `off`, and `on` ingress modes,
every `atum.mobile-drive/1` route stays byte-identical.
