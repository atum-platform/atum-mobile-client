# `atum.calls/1`: human-to-human MatrixRTC calls

- **Status:** frozen, 2026-12-10. An amendment is a new version directory beside this one.
- **Requirement:** `REQ-CALLS-VIDEO-MATRIX-RTC-01`, Phase 1 slice `P2`.
- **Sources:** the locked plan *Human-to-Human Voice & Video Calls*, Rev 3 (2026-12-08), §3.2, §3.4,
  §3.5, §3.7 and the `P2` row of §4; and its *Phase 1 Architecture Addendum — `F-11` + `F-10` + `F-3`*,
  Rev 3 (2026-12-10), §3.1, §3.3, §3.4 and §4. Where the two differ, the addendum is binding.
- **Providers:** the Synapse module `deploy/chat/atum_invite_guard.py` (call branch), the admission
  engine `deploy/chat/rtc_admission.py`, and the internal hop `deploy/chat/rtc_gate.py` with its signer.
- **Consumers:** Atum Desktop (`D1`–`D4`) and Atum iOS (`M1`, `M2`).

This pack is the contract a client is built against. It adds no Matrix event type: every event
below is one `matrix-js-sdk 42.4.0` already writes. `contract.json` carries the same facts as data
(event types, limits, actions, reason codes, routes, test vectors) and the wire shapes with
fixtures. `deploy/chat/test_rtc_calls_spec.py` holds the provider to it: a limit, action, reason
code or route that changes in the provider without a new version of this pack fails that test.

The server is the authority for everything in §2–§11. Clients evaluate the same rules only to
decide which controls to show.

## 1. Event types

| Purpose | Type | Kind | Rule |
|---|---|---|---|
| Call membership | `org.matrix.msc3401.call.member` | State, one key per device | The only membership type. Gated by §3–§7 |
| Membership aliases | `m.call.member`, `m.rtc.member` | Any | Refused outright, `unsupported_type`. They are not gated, so the membership type has no ungated alias |
| Ring | `org.matrix.msc4075.rtc.notification` | Timeline | Plain rooms: §10. `notification_type` is `ring` in a direct chat and `notification` in a group |
| Decline | `org.matrix.msc4310.rtc.decline` | Timeline | Plain rooms: §10 |
| Calls on or off | `m.room.power_levels`, key `events["org.matrix.msc3401.call.member"]` | State | Written for calls only through §8 |

Sticky membership (`org.matrix.msc4143.rtc.member`, MSC4354) is not part of this version. A
homeserver that serves this contract keeps `msc4354_enabled` off, so no sticky event exists.

## 2. The two rules

**A call room is never required to be encrypted.** New human direct and group rooms stay plain.
Starting a call never adds `m.room.encryption` to a room and never changes history visibility.
Timeline encryption is not part of either rule below: plain rooms (the default) and encrypted
rooms are both eligible. Call media is always end-to-end encrypted (§12).

**Base conditions, shared by both rules.**

1. The room is an ordinary human room: it has no room type and is not an assistant or app-group room.
2. Every joined or invited member is human, and the bot registry state is known. The registry is
   the `@agent-` and `@app-` prefixes, the company-bots file and the owners file.
3. Every member is a local account.
4. While the cohort gate is on, every joined member is in the server-side call cohort.

**Enablement rule: may calls be turned on in this room?** The base conditions hold, and the
requester has joined and holds the power level needed to send `m.room.power_levels`. Nothing else
is required. A new DM with one joined human and one pending invitation passes.

**Call-start rule: may a call run in this room now?** The base conditions hold, and:

5. At least two humans have joined. An invitation that has not been accepted does not count.
6. Calls are already on: the room's power levels carry an explicit entry for
   `org.matrix.msc3401.call.member`, and every joined human's level is at least that entry.

The call-start rule never turns calls on. The enablement rule never needs a second member or an
existing entry.

Calls are turned on at exactly two moments, both by a member who passes the enablement rule: by
the creator's client immediately after `createRoom` returns, and later through the explicit
"Turn on calls" action. Both are one call to §8. Calls are never turned on by a call attempt, by a
level-0 member, or automatically in an existing room.

## 3. Admission: one decision, five actions

One function, `rtc_admit(user, device, room, action)`, decides. It runs in the module for every
call-membership event and in the gate for every token request and for the 5-second maintenance
loop. It is evaluated live on every request; an allow is never cached.

| Action | What it is | State-key ownership (§4) | Call-start rule | Capacity (§6) | Session-start budget (§7) |
|---|---|---|---|---|---|
| `join` | A non-empty membership on a state key that holds no live membership | Required | Required | **Checked: fewer than 12 live** | Charged if the user has no other live membership in the room |
| `refresh` | A non-empty membership on a state key that already holds a live one | Required | Required | Not checked | Not charged |
| `leave` | An empty membership, sent directly or as a delayed event | Required | Not evaluated | Not checked | Not charged |
| `token` | A token request (§11) | The requested user is the authenticated user, and that user and device hold a live membership | Required | Not checked | Not charged |
| `maintain` | The 5-second loop, once per connected participant | The participant's user and device hold a live membership | Required | Not checked | Not charged |

A membership is **live** when it is non-empty, unexpired, on its sender's own state key, and its
sender is joined to the room. Expiry is `expires_ts` when present, otherwise `created_ts` (or the
event's `origin_server_ts`) plus `expires`, which defaults to 14 400 000 ms. A membership whose
sender is not joined does not count and is ignored everywhere. A membership that was in the room
while calls were off is never live again (§9).

- Capacity is charged once, when a device takes a new slot. A full call of 12 keeps all 12; only a
  thirteenth `join` gets `call_full`.
- A client asks for a token only after its membership send has returned an event ID.
- The module never refuses a `leave` on the sender's own state key, in any room state: an
  ineligible room, an unknown state, the kill switch. Matrix's own power levels still apply to it,
  and can refuse it (§9).

### 3.1 Reason codes

Every refusal carries one stable code. On a membership, ring or power-levels event and on §8 the
body is `{"errcode", "error"}` with the code in `error`. On the token route the gate sends
`{"errcode", "reason", "error"}`. **Clients read `reason ?? error`.**

| Code | HTTP | Applies to | Case |
|---|---|---|---|
| `not_owner` | 403 | `join`, `refresh`, `leave` | The state key is not the sender's own, on any membership event including an empty one; or the content's `device_id` is not the key's device |
| `not_joined` | 403 | All but `leave` | Requester is invited but has not joined, or is not a member |
| `not_human` | 403 | All but `leave` | Requester is a bot or agent, even if joined |
| `mixed_room` | 403 | All but `leave` | A human in a room that fails base condition 1, 2 or 3 |
| `calls_not_enabled` | 403 | All but `leave` | A joined member is outside the cohort, or the kill switch is on |
| `no_peer` | 403 | All but `leave` | Fewer than two joined humans |
| `calls_off` | 403 | All but `leave` | No explicit power-level entry, or a joined human is below it |
| `call_full` | 403 | `join` | The call already has 12 live device memberships or reservations |
| `no_membership` | 403 | `token`, `maintain`, ring | No live membership for this user and device |
| `identity_mismatch` | 403 | `token` | The requested identity is not the authenticated user or device, or the signed token does not match |
| `registry_unknown` | 503 | `join`, `token` | An authority input cannot be read (§3.2) |
| `unsupported_type` | 403 | `m.call.member`, `m.rtc.member` | §1 |
| `rate_limited` | 429 | `join` | §7. `errcode` is `M_LIMIT_EXCEEDED` |
| `insufficient_power` | 403 | §8 | The requester may not send `m.room.power_levels` |
| `calls_restricted` | 403 | §8 | An explicit entry above 0 already exists |
| `conflict` | 409 | §8, `m.room.power_levels`; `join` (§9) | Retryable. `errcode` is `M_CONFLICT` |
| `invalid_room` | 400 | §8 | The room ID is not a valid Matrix room ID |

The ownership check runs before every other check, on an empty event too. The remaining checks
run in this order: kill switch, unknown state, requester, room, peer, power levels, membership,
cohort, capacity. A token request without a live membership in a room with a non-cohort member
therefore gets `no_membership`, not `calls_not_enabled`.

### 3.2 Unknown state

The authority inputs are the bot registry files, the cohort file, and Synapse's room facts as
seen by the gate. A successful read is authoritative at once, including an empty cohort file,
which means nobody. A failed read is an unknown state. One rule holds on every surface:
**nothing new is admitted and nothing running is torn down.**

| Surface | While unknown |
|---|---|
| `join`, `token` | Refused: 503 `registry_unknown`; the token route adds `Retry-After: 5` |
| `refresh`, `maintain`, ring and decline from an admitted session | Allowed |
| `leave` | Allowed |

Removals continue on facts that are positively known. After 900 continuous seconds the unknown
state is treated as ineligibility and every affected room is terminated.

## 4. State-key ownership: writes, leaves and delayed leaves

Nobody, and no room admin, may write or clear another user's membership.

- The key must equal `<prefix><sender>_<device>_m.call`. `<prefix>` is `_`, or empty when the room
  version matches `org.matrix.msc3757` or `org.matrix.msc3779`. The other prefix form is refused.
- `<device>` is the non-empty text between that exact beginning and that exact ending. The key is
  never parsed by splitting on `_`; user and device IDs contain underscores. On a non-empty event
  `<device>` must equal the content's `device_id`.
- The check applies to a write, to an empty leave, and to a delayed leave both when it is
  scheduled and when it is sent. Each failure is `not_owner`.
- An admin removes a person from a call by removing them from the room.

`contract.json` → `state_key.vectors` pins the encoding.

## 5. Limits

| Limit | Value |
|---|---|
| Live device memberships per call | 12 |
| Slot reservation lifetime | 30 s |
| Session starts per sender | 6 per 60 s |
| "Turn on calls" compare-and-swap memory per room | 10 s |
| "Turn on calls" attempts per request | 3 |
| LiveKit token lifetime | 600 s or less |
| Unknown-state ceiling | 900 s |
| Internal HMAC timestamp skew | 60 s |
| Membership `expires` default | 14 400 000 ms |
| Ring `lifetime` | 30 000 ms; receivers cap it at 30 s |
| Delayed-event maximum delay, and events per user | 30 s, 8 |
| Token route: `no_membership` retries | 3 over 2 s |
| Token route: `Retry-After` cap, and attempts | 5 s, 3 |
| Media-key deadline per remote device | 15 s |
| Held inbound keys | 32 |

## 6. Slot reservations

Synapse creates events for one room concurrently, so the module keeps an in-process reservation
table and the participant cap is exact.

- In the callback, with no suspension between the read and the write, the module counts the live
  state keys in the prior state together with the unexpired reservations for the room. A `join` is
  admitted only if that count is under 12, and it reserves its state key in the same step.
- A reservation stands in for a membership that the prior state does not show yet. It is counted
  once together with its own live membership, so in a state that shows the key live it adds
  nothing: it never holds a second slot, and it never holds a slot for a membership that has gone.
- A reservation ends at the first of:
  - **its key leaves.** The room state holds an event on that key that is newer than the one the
    join was admitted on and is not a live membership: a leave, a delayed leave, or server
    cleanup. The slot is free on the next request. There is no wait. The same holds when the
    key's owner is no longer joined to the room.
  - **calls go off in the room** (§9). Nothing is admitted then, so no reservation stands.
  - **30 seconds** after it was made, whatever happened. An admitted join that never persists
    therefore holds its slot for at most 30 seconds.
- Admitting a leave ends nothing. Only the leave in the room state does, because an admitted event
  can still fail to persist.
- A reservation is not dropped the moment its membership is first seen live, and this is why the
  cap is exact. Synapse can evaluate a later event against a prior state from before that
  membership. Until its 30 seconds end, the reservation keeps that one key counted in such a state.
- A client that receives `call_full` may retry as soon as a participant has left.
- This is exact only while Synapse is one process. Call configuration is never rendered together
  with worker configuration.

## 7. Session-start budget

A session start is a sender's transition from no live membership to a live one in a room. The
module allows six per sender per rolling minute, across all rooms; the seventh `join` is refused
with 429 `rate_limited`. A `refresh`, and a `join` from a second device of a user who already
holds a live membership or reservation in that room, are not starts and are not charged. A `join`
after the user's own leave is a new start and is charged: a reservation that has ended suppresses
nothing. This is the server-visible ring budget: every valid ring needs one admitted session start.

## 8. The "turn on calls" resource

`POST {homeserver}/_synapse/client/atum/rtc/v1/enable`, `Authorization: Bearer <the caller's own
Matrix access token>`, body `{"room_id": "<room>"}`. Atum clients never write
`m.room.power_levels` for calls themselves.

The module, for the calling user:

1. Checks the enablement rule (§2). On failure it refuses with the reason code and writes nothing.
2. Reads the room's current `m.room.power_levels` event: its event ID (the base) and its content.
3. If the content already has an entry for `org.matrix.msc3401.call.member`, writes nothing. An
   entry of 0 or below returns `already_on`. An entry above 0 is a moderator's restriction: it
   returns `calls_restricted` and the entry stands.
4. Otherwise builds the new content: the current content with exactly one key added,
   `events["org.matrix.msc3401.call.member"] = 0`. No other key changes.
5. Sends that event **as the calling user**, so Matrix's own auth rules still apply and the room
   history shows who turned calls on.

**The write is conditional.** For 10 seconds the module remembers, per room, the base of the last
power-levels event it admitted and whether that event was a "turn on calls" write.

- A "turn on calls" write is admitted only if all three hold: the power-levels event in the prior
  state is the base the module read; no other power-levels event has been admitted against that
  base; and the new content equals the prior content plus exactly the one key.
- If it is refused, the module starts again from step 2 with fresh state, at most three times,
  then returns a retryable `conflict`.
- While an admitted "turn on calls" write is not yet persisted, any other power-levels event
  against the same base is refused with a retryable `conflict`.

In either order a moderator's change is never silently overwritten.

| Status | Body | Meaning |
|---|---|---|
| 200 | `{"status": "enabled", "room_id", "event_id"}` | The one-key event was written |
| 200 | `{"status": "already_on", "room_id"}` | Nothing was written |
| 401 | Matrix `M_MISSING_TOKEN` / `M_UNKNOWN_TOKEN` | No valid access token |
| 400 | `invalid_room` | |
| 403 | `not_joined`, `not_human`, `mixed_room`, `calls_not_enabled`, `insufficient_power`, `calls_restricted` | Nothing was written |
| 409 | `conflict` | Retryable |
| 503 | `registry_unknown` | Retryable |

## 9. Server cleanup and the internal resource

**Who may clear a membership that is not theirs: nobody.** There is no privileged sender and no
exemption in the module.

- When the server has to clear memberships (room-wide termination, kill switch), the module sends
  the empty membership **as the state key's own user**. It is an ordinary event from that user:
  the ownership check of §4 and Matrix's own auth rules both apply to it, as to any leave.
- A membership whose owner is no longer joined cannot be rewritten by anyone. It is inert and expires.
- The gate requests cleanup over the internal resource. It holds no Matrix credential, and the
  request cannot name a sender.

**Power levels can refuse the cleanup.** A moderator who removes the
`org.matrix.msc3401.call.member` entry, or raises it above a member's level, turns calls off (§2).
Removing the entry makes the type fall back to the room's `state_default` (50 unless the room
set another), so it blocks every owner whose level is below that, as raising the entry does.
From then on Matrix lets that member send no state event of the type, an empty one included. The
member's own leave gets Matrix's 403, and so does the module's cleanup on that member's behalf.
There is no other path. `cleanup` lists each such membership in `failed` with `permanent: true`,
and sets `permanent_only: true` when every failure is of that kind; the gate then stops retrying.
Members who still hold the level, the moderator for one, are cleared as usual.

**A membership that could not be cleared** stays in the room state until its owner may send again
or it expires. It is handled the same way by the module and by the gate, which reads the module:

1. While calls are off it changes nothing. Every action but `leave` is refused with `calls_off`,
   the SFU room is gone, and clients show no call because the call-start rule fails.
2. It is **never live again.** The module records every membership it sees in a room while calls
   are off there. Once calls are back on, a recorded membership is ignored by every decision: it
   takes no slot, gets no token, may not ring, and is not a base for a `refresh`. Its owner's next
   membership on that key is a `join` and a new session start. Nothing is resumed.
3. It is cleared, as its own user, as soon as power levels allow: by the "turn on calls" resource
   before it answers, and otherwise by the module's next read of the room for the gate
   (`room_facts` or `cleanup`), which every token request makes. Its owner's own leave works again
   at the same moment.
   The module clears a key only while that key still holds the exact recorded event and no join
   has been admitted on it. A member who has already rejoined is never touched. For the instant
   one key's clear is in flight, a `join` on that same key gets a retryable 409 `conflict`.
4. The record lives in the module's process. If Synapse restarts after a moderator lowered the
   entry by hand and before the module read the room again, that membership counts as live until
   its owner leaves, the next cleanup, or its `expires`. The resource has no such gap: it records
   and clears in the one request.

**The internal resource.** `POST {homeserver}/_synapse/client/atum/rtc/v1/internal`, body
`{"action": "room_facts" | "cleanup", "room_id"}`, with two headers:

- `X-Atum-Rtc-Timestamp`: Unix seconds, within 60 s of the module's clock.
- `X-Atum-Rtc-Signature`: lowercase hex `HMAC-SHA256(secret, "atum.rtc.internal/v1\n" + timestamp
  + "\n" + METHOD + "\n" + path + "\n" || SHA-256(body))`. The secret is a 0600 file shared by the
  module and the gate only.

The path is tunnelled, so the resource rejects any request without a valid signature with 401
`invalid_hmac`, before it reads the action. A signed request with a body it cannot use gets 400
`invalid_json` or `invalid_request`. `cleanup` answers 200 when every live membership was cleared
and 502 with the per-membership failures otherwise. `contract.json` →
`internal_hmac.vector` pins the signature bytes.

## 10. The plain-room ring rule

In an encrypted room Synapse cannot read a ring, so this rule works only in plain rooms. It is
extra, not the authority: every process that can present a ring validates it first.

- A ring (`org.matrix.msc4075.rtc.notification`) is refused with `no_membership` unless its sender
  holds a live membership in that room, or a reservation for a join the room state does not show
  yet. Once the sender's leave is in the room state the reservation has ended (§6), and a ring is
  refused.
- A ring or a decline (`org.matrix.msc4310.rtc.decline`) is refused with the room's reason code
  when the sender or the room fails the call-start rule. A joined human may decline without
  holding a membership.
- In an unknown state a ring from an already admitted session, and a decline, are not refused for
  lack of knowledge.

## 11. The token endpoint (`F-3`)

Recorded verbatim from addendum §4. **PLAT** is `atum-platform/deploy/chat/` at `a4633a66`, which is
unchanged at this pack's commit. "§3.4" is this pack's §3; "§3.9" is the desktop allowlist of the
plan.

| | |
|---|---|
| **Request** | `POST {homeserver}/_synapse/client/atum/rtc/v1/get_token`, `Authorization: Bearer <the device's own Matrix access token>`, `Content-Type: application/json` |
| **Body** | `{"room_id": "<room>", "slot_id": "m.call#ROOM", "member": {"id": "<MXID>:<deviceID>", "claimed_device_id": "<deviceID>"}}`. Never `user_id` |
| **200** | `{"url": "<SFU wss URL>", "jwt": "<LiveKit token>"}` |
| **Identity mode** | `direct`: JWT `sub` = `MXID:deviceID` for the device Synapse authenticated; LiveKit room = Matrix `room_id` |

**Error bodies come in two shapes; clients read `reason ?? error`.** The gate and signer send
`{"errcode", "reason", "error"}`. The Synapse module raises a plain `SynapseError`, which is
`{"errcode": "M_FORBIDDEN", "error": "device_unverified"}` with **no `reason`** (PLAT
`atum_invite_guard.py:225`, `:1146-1152`).

| Status | Code (in `reason` or `error`) | Client handling |
|---|---|---|
| 403 | `device_unverified` | Terminal, never retried: a configuration fault. Sources: the module (no device on the access token, or no app service), and the MSC4512 proxy routes, which stay mounted and always answer this in `direct` mode (PLAT `rtc_gate.py:14-22`, `:224-225`). Atum clients never call those routes |
| 403 | `identity_mismatch`, and the §3.4 admission reasons | Terminal; shown as the mapped state |
| 403 | `no_membership` | Retried three times over two seconds (unchanged) |
| 503 | `registry_unknown`, `signer_unavailable` (`Retry-After: 5`, PLAT `rtc_gate.py:243-244`) and **`synapse_unavailable`** (the signer sets `Retry-After`, PLAT `rtc_signer.py:198-202`, but the gate forwards signer errors with no headers, `rtc_gate.py:245-246`) | Wait `Retry-After`, capped at 5 s; **5 s when the header is absent**. At most three attempts, then "You can't join this call" |
| 429 | `M_LIMIT_EXCEEDED` (the module rate-limits, PLAT `atum_invite_guard.py:1153`) | Same bounded backoff |

- The module authenticates with `get_user_by_req` and forwards the authenticated device as
  `X-Matrix-Device-Id` (PLAT `atum_invite_guard.py:1146-1158`). A body device ID is only compared
  to it (PLAT `rtc_signer.py:188-192`, `rtc_admission.py:164`).
- Client checks before publishing, unchanged: `sub` equals its own `MXID:deviceID` and the
  session's `rtcBackendIdentity`; `video.room` equals the room ID; `url` is on the compiled
  allowlist (§3.9) and is a transport from `rtc_transports`.
- The request is made only after the membership send returned an event ID. Desktop makes it from
  the SDK window; the path is on the homeserver origin, so no CSP changes (T9).
- `M1` uses the same route with the Rust SDK session's access token.

Three notes on that table. A 429 is recognised by its status and `errcode`: Synapse's rate-limit
body is `{"errcode": "M_LIMIT_EXCEEDED", "error": "Too Many Requests"}`, with `retry_after_ms`
when known. Any code a client does not know is terminal. In `direct` mode the server requires
`slot_id` to be a non-empty string and does not otherwise read it; clients send exactly
`m.call#ROOM`.

## 12. Client conformance: media keys (`C-F11`)

Call media is end-to-end encrypted in every room where a call runs. Each participant has its own
frame key. Keys travel only as Olm-encrypted to-device messages. If keys cannot be exchanged the
call fails closed; it never falls back to unencrypted media. The server changes nothing for these
rules. It only guarantees the fact they rest on, proven by `F11-8` (§13): in a plain room a peer's
new device appears in `device_lists.changed` and in `/keys/query`, also when the homeserver sets
`msc4263_limit_key_queries_to_users_who_share_rooms`.

**`C-F11`.** A device sends a media key only to a recipient device that is present in its local
crypto store. A device that is not present gets no key and is retried when the store changes.
There is no plaintext path and no unencrypted-media path.

**Client states.** Every Atum client reports these four, with these meanings:

| State | When | Behaviour |
|---|---|---|
| `contract_broken` | The client cannot track a call peer in its crypto layer: a required SDK member is missing, or tracking had no effect | The call is refused before any membership is written. Chat is unaffected |
| `keys_unavailable` | The peer is tracked but its device map is empty: no `/keys/query` for that user has succeeded yet | No key to that device; pending; retried when the store or the memberships change. If every other joined human is in this state before joining, the call is refused before any membership is written |
| `key_target_unknown` | The peer's device map is non-empty but lacks the target device | No key to that device; pending; retried the same way |
| `sender_device_unknown` | A key arrived from a device that holds a live membership but is not yet in the store | The key is held, never installed, until the store has the device and the identity keys match |

`keys_unavailable` and `key_target_unknown` are handled identically; the two names exist for
diagnosis. A device still unready, or whose key is still held, 15 seconds after its live
membership was first seen is shown as failed, and its entries stay so a later store change can
heal it. A key whose store identity key differs from the sender's is refused at once
(`identity_key_mismatch`). At most 32 keys are held.

**Key echo.** Identical on every Atum client:

> The first time the adapter hands the SDK a key from peer device X for X's current membership (so the key passed every §3.8 check), it re-sends to X, once, the newest ledger payload addressed to X.

"§3.8" is the authenticated-key rule of the plan: a key is installed only when the Olm decryption
result names a sending user and device that hold a live membership in the room, the payload's
`claimed_device_id` equals that device, and the sender's Curve25519 key is the one the crypto
store holds for it.

- The echo goes through the normal send path: device exclusion, live membership, readiness, Olm.
  It adds no event type and no field, and never widens the recipient set.
- One echo per peer membership instance (user, device, membership `created_ts`). The echo always
  carries the newest payload for that device.
- A peer client that does not implement the echo gets no recovery and ends at the 15-second
  deadline, fail closed.

## 13. Conformance

| What | Where |
|---|---|
| This pack's shapes, fixtures and pin | `pnpm verify:calls-contract` (both pack checkers) |
| The provider matches this pack | `deploy/chat/test_rtc_calls_spec.py` |
| Admission, ownership, reservations, budget, "turn on calls", cleanup, the HMAC resource, ring rule | `deploy/chat/test_rtc_admission.py`, `deploy/chat/test_rtc_guard.py`; real Synapse: `tests/rtc-seam/run_seam.py` `T4`, `T5`, `T6`, `T10`, `P2` |
| A committed leave frees the slot at once; cleanup refused by power levels, and the same room after calls come back | `deploy/chat/test_rtc_guard.py`; real Synapse: `run_seam.py` `T5.2`, `P2.6`, `P2.7` |
| `F11-8`: a new device in a plain DM reaches `device_lists.changed` and `/keys/query`, with `msc4263` set | `tests/rtc-seam/run_seam.py` `F11-8` |
| The token route | `tests/rtc-seam/run_seam.py` `T12` |

This pack describes source behaviour. It does not claim that calls are enabled anywhere: they are
off in production until the Synapse upgrade (`PU`), the backend wiring (`P1`) and the cohort.
