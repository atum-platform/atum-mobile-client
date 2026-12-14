# Voice transcript sidecar notice v1 (`atum.voice-transcript/1`)

Frozen data-only contract pack for **`REQ-VOICE-CAPTURE-STREAMLINE-01` Wave `V0`**
(`contract_id: "atum.voice-transcript"`, `version: 1`, `pack: "atum.voice-transcript/1"`).
Approved across Platform, Desktop (`matrix-js-sdk`), and Mobile (`matrix-rust-sdk@97a1589b`).

## 1. Matrix event envelope

A voice transcript sidecar is a Matrix timeline event targeting a main-timeline `m.audio`
message (either `org.matrix.msc3245.voice` or plain `m.audio`):

- `type`: `"m.room.message"` (timeline event only; `state_key` MUST NOT be present).
- `event_id`: canonical Matrix event ID (`$...`, 2..1024 printable ASCII chars).
- `origin_server_ts`: Matrix Unix epoch timestamp in milliseconds (`0 .. 2^53 - 1`).
- `content.msgtype`: `"m.notice"` (natively push-suppressed by `.m.rule.suppress_notices`,
  falls through to `Self::AddItem` in `matrix-rust-sdk@97a1589b`, and natively indexed by
  `matrix-js-sdk`).
- `content["m.relates_to"]`: strict closed object
  `{ "rel_type": "m.reference", "event_id": "$audio_event_id" }`.
  Must carry only `rel_type: "m.reference"` and `event_id` (no `m.replace`, `m.thread`,
  or `m.in_reply_to`).
- `content.body`: bounded plain fallback text for legacy `v1.0.12` clients
  (non-empty after trimming, `1..1000` Unicode code points).
- `content.format`, `content.formatted_body`, and `content["m.new_content"]` are FORBIDDEN.
- `content["io.atum.voice_transcript"]`: strict closed object (unknown keys MUST be rejected):
  - `v`: literal `1`.
  - `status`: `"ready" | "empty" | "failed"`.
  - `text`: optional string:
    - When `status === "ready"`: **REQUIRED**, non-empty (`text.trim().length >= 1`),
      **plain text ONLY** (never Markdown or HTML), and strictly bounded to **`32_000`
      Unicode code points** (`Array.from(text).length <= 32_000`, NOT UTF-16 `.length`).
    - When `status === "empty"` or `status === "failed"`: **`text` MUST BE OMITTED**.

## 2. Binding cross-client rules

1. **No-edit & deterministic tie-breaker:** Retries emit a fresh `m.reference` event
   (NEVER `m.replace` edits on a transcript notice). When multiple valid v1 transcript
   notices reference the same `$audio_event_id`, the winner is the one with the **highest
   `origin_server_ts`**, breaking ties by **`event_id` lexicographic descending**
   (standard UTF-8 / Unicode code point order — never locale-dependent collation).
   Malformed or unrecognized candidates (including future versions `v > 1`) are ignored
   during winner selection while remaining suppressed.
2. **Encrypted `m.reference` handling:** Producers include `m.relates_to` in the decrypted
   event content; consumers fold both the Matrix relations index and the loaded timeline /
   `originalJson` on decryption so transcripts resolve identically in E2EE and unencrypted rooms.
3. **Fail-closed suppression:** ANY event whose `content` is an object having own key
   `"io.atum.voice_transcript"` — even with an unknown future version (`v > 1`) or malformed
   payload, wrong `msgtype`, or invalid `m.relates_to` — MUST be suppressed from:
   - rendering as a standalone chat bubble,
   - room-list / `LatestEvent` previews (walk back to the prior visible message),
   - unread counters, and
   - agent turn-intake (`matrix-turn-intake`).
4. **Client display rules:**
   - `status === "ready"`: render `text` inline as literal plain text (never interpret
     Markdown or HTML) inside the referenced voice message bubble (authored by the user who
     sent the voice note, never as an assistant bubble).
   - `status === "empty"`: render nothing extra on the voice bubble.
   - `status === "failed"`: render a quiet localized muted caption (or nothing).
5. **Scope:** Main-timeline 1:1 and room voice messages (`m.relates_to` carries a single
   `rel_type: "m.reference"` targeting a main-timeline `m.audio` event).

## 3. Verification

```bash
python3 spec/_tools/contract_pack.py spec/voice-transcript/v1
node spec/_tools/contract_pack.mjs spec/voice-transcript/v1
pnpm --filter @atum/protocol test
```
