# `atum.work-phone/1` — RD-7 Work on iPhone (read, approve, reply)

- **Contract ID:** `atum.work-phone/1` (frozen v1; Rev 3 Final + Astra R3 implementation notes).
- **Related packs:** `atum.mobile-native-api/1.6` (`spec/mobile-native-api/v1.6`), `atum.work-route/1.7` (`spec/work-route/v1.7`).
- **Mirror:** `packages/protocol/src/work-phone.ts` (`@atum/protocol/work-phone`).
- **Scope:** Personal-mode Work on the signed-in owner's own Macs. Company Work and Team Space Work are out of scope (`space` is strictly `"personal"`; `company_work` is absent). Stop, push notifications, badge counts, new-thread creation, session-wide/always-allow approvals, and ACP elicitation answers (`D-8`) are out of scope in v1.

## 1. Core Invariants

1. **Five-part view revision (`processEpoch`, `settingsGen`, `scopeGen`, `chainDigest`, `rev`)**:
   - Every door read response carries an opaque `view` token (`v1:<processEpoch>:<settingsGen>:<scopeGen>:<rev>:<chainDigest>`). The phone treats `view` strictly as an opaque equality key in its per-view memory cache (maximum age 90 seconds per view; unrelated traffic never renews a view).
   - Every cursor (`list`, `history`, `events`) embeds the full 5-part `view` object and is HMAC-SHA256 authenticated with a per-process random door key.
   - `rev` is a process-monotonic visibility transition counter that advances on any committed eligibility-field change (including lineage ancestors, inherited fork sources, and project membership) and never on ordinary message/run activity. Hide-then-restore yields a higher `rev` even when `chainDigest` returns to its previous value, retiring prior cursors (`409 cursor_stale`) and in-flight responses (`409 view_changed`).
   - **No conditional list requests:** `ifView` on `GET /threads` and `unchanged` on list responses are forbidden. Every list refresh recomputes the first page and counts afresh and retires later pages.
2. **Blocking pending summary (`Row.pending` and `Row.pendingCount`)**:
   - A thread's state is `needs_you` if and only if `pendingCount >= 1` and `pending` holds the oldest blocking pending request (using Work's native `responseCapability.type IS NOT 'message'` predicate).
   - Asynchronous or recovery-downgraded requests never set `needs_you` and carry `remote.answer = false` (`review_on_mac`).
   - State precedence: `needs_you` > `running` > `failed` > `idle`.
3. **Exact approval evidence (3 proven command callbacks only)**:
   - `allow_once` is permitted ONLY when canonical byte-exact evidence is present from one of the three proven command callbacks:
     1. Codex modern command approval (`kind` absent or `"command"`, non-empty string `command`, no `networkApprovalContext`).
     2. Codex legacy exec command approval (non-empty `string[]` argv).
     3. Claude `bash` tool approval (non-empty string `command`, input keys strictly within `{ command, description, timeout, run_in_background }`).
   - Canonical JSON has fixed key order and no whitespace: `{"v":1,"request":...,"provider":...,"form":...,"line":...,"argv":...,"cwd":...,"timeoutMs":...,"background":...,"reason":...}`. Strings are never trimmed, joined, re-quoted, or Unicode-normalized.
   - All other callbacks carry `evidence: null` and are Deny-only (`remote.allow = false`, `remote.deny = true` when granted, `reason = "review_on_mac"`).
4. **Approval decisions, challenge lifecycle, and user presence**:
   - `POST /threads/{id}/requests/{requestId}/challenge` issues 32 random bytes (base64url) bound to one phone and one pending request, returning the request's `evidenceSha256` or `null` and a 120 s `expiresAt`.
   - Challenge states: `live` (initial) → `consumed` | `expired` | `voided` (all three terminal).
   - `allow_once` requires non-null matching `evidenceSha256` and an **approval-key** P-256 P1363 signature backed by `.privateKeyUsage` + `.userPresence` (**biometrics or device passcode** — nothing in this contract requires Face ID specifically).
   - `deny` (with or without evidence, including `cause: "prompt_cancelled"` on the same live challenge) uses the **identity key** P-256 P1363 signature.
5. **Action-record recovery & native receipt semantics (Astra R3 note #1)**:
   - Step 1a preserves native receipt status: a **rejected** native receipt returns the corresponding refusal (e.g. `409 already_resolved` with `resolver: "elsewhere"`) and is **never** credited to this phone as a resolution (`resolver: "this_phone"` is forbidden on rejected receipts).
   - When an **accepted** native receipt exists (the operation committed and MUST NOT be repeated), but its stored events have aged out before step 3 finalized the detailed outcome, the door returns `{ "outcome": "unknown", "committed": true, "reason": "events_pruned" }`. This outcome is explicitly distinct from delivery uncertainty (`delivery: "pending"` on initial acknowledgement or `delivery: "unknown"` on a settled request item).
6. **Non-steering replies & lossless index-based question answers (`D-8`, `A-9`)**:
   - Replies always dispatch through Work's existing explicit `queue` mode (no extra send mode; no `model`/`runtimeMode`/`attachments` accepted from the phone), deriving `started` vs `queued` from the command's own `run.created` event.
   - Question answers use a closed map of question ID to strictly one of `{ "selected": [idx, ...] }` (unique indices in tap order), `{ "custom": "<text>" }` (when `allowCustom` is true), or `{ "skipped": true }` (only when `required: false` and `options` is empty). Mixed `{ selected, custom }` is rejected (`400 invalid_answer`).
   - Only adapter-marked `phoneAnswerable` live requests (Claude `AskUserQuestion`, live Codex `request_user_input`) are answerable; all ACP elicitation forms (`D-8`) and recovery-downgraded requests stay Mac-only (`409 answer_unsupported`).
7. **Pairing code (`uint32 mod 1,000,000`)**:
   - `d = SHA-256("atum.work-phone.v1\0PairingCode\0" || phoneIdentitySpki || phoneApprovalSpki || macIdentitySpki || uuid16(deviceServiceId) || uint32BE(enrollmentEpoch))`
   - Displayed as fixed-width 6 decimal digits, zero-padded on the left: `String(uint32BE(d[0..4]) % 1_000_000).padStart(6, "0")`.
8. **Separate credential class (`atum-work-phone+jwt`)**:
   - Platform mints short-lived (<= 60 s, 30 s clock tolerance) EdDSA assertions with `typ: "atum-work-phone+jwt"`, `space: "personal"`, single-Mac `aud: "atum-work-phone:<deviceServiceId>"`, bound to `sub`, `purpose`, `mac.{id,epoch,route}`, `env`, `phone.{id,epoch}`, `cnf.jkt`, `grant_gen`, `cls_gen`, and `jti`.
   - Connect assertions (`atum-relay-assertion+jwt`), native sessions, Connect credentials, `orchestration:read` pairing tokens, and agent grants are all rejected by the phone door; Connect regression vectors remain untouched.

## 2. Signed-Bytes Domains

Every P-256 P1363 signature covers exact UTF-8 bytes:

```
"atum.work-phone.v1\0<Domain>\0" + sortedKeyJson(payload)
```

Domains: `RegisterPhone`, `MintRequest`, `HostStatement`, `ProjectAttestation`, `Reply`, `Answer`, `Decision`.
`HostStatement` additionally carries `environmentSig`: the environment Ed25519 key's signature over `SHA-256(signedBytes)`.

## 3. Refusal Codes

- **Platform (`/api/matrix/v1/work/phone/*`):** `capability_off` (403), `contract_unsupported` (426), `phone_unknown` (404), `phone_revoked` (403), `bad_signature` (400), `host_unknown` (404), `host_revoked` (403), `host_restricted` (403), `host_unavailable` (503), `not_paired` (403), `rate_limited` (429), `unavailable` (503).
- **Door (`/atum/phone/v1/*`):** `not_available` (404), `cursor_stale` (409), `view_changed` (409), `visibility_unavailable` (503), `grant_revoked` (403), `purpose_denied` (403), `bad_signature` (400), `invalid_answer` (400), `answer_unsupported` (409), `challenge_expired` (410), `evidence_changed` (409), `evidence_required` (409), `already_resolved` (409, carries `{ decision, resolver }`), `idempotency_conflict` (409), `body_too_large` (413), `contract_unsupported` (426), `unavailable` (503).

## 4. Verification

```bash
pnpm verify:work-phone-contract
```
