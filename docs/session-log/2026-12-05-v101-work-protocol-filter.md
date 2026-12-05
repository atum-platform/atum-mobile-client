# WORK-BOUNDARY-P1

December 5, 2026. Atum Mobile v1.0.1 defensive filter for leaked `cowork-learning` Matrix events. The implementation starts at `c2cb0830` on the desktop parity branch. The release still awaits assembly and iOS runtime verification.

## Adopt & Reuse inventory

The following ranges refer to the starting revision.

- `ios/Sources/AtumChat/SubscriptionFallback.swift:60–91` parses original Matrix message metadata from the wrapped `content` object and validates it independently of display text.
- `ios/Sources/AtumChat/ClearedWorkingLine.swift:3–15` consumes raw event JSON and keeps the event visible when the protocol signal is absent or invalid.
- `ios/App/Chat/SDK/ItemMapper.swift:94–174,214–265,310–324` supplies row kind and security classification and selects original JSON for edited fallback notices.
- `ios/Sources/AtumChat/Projection.swift:206–231,338–353` removes `.roomState` rows before removing empty day dividers.
- `ios/Sources/AtumChat/RowPreview.swift:72–143` matches the latest summary to cached candidates and walks back across suppressed rows.
- `ios/App/LiveMatrixSession.swift:2208–2225,2317–2415` maps SDK latest-event values and takes the initial live timeline snapshot from the existing cache.

## Behavior and verification

- `WorkProtocolFilter` uses the Matrix event envelope and classifies the dedicated learning type, a learning request intent, an answer with a non-null `learning` field, or a work answer whose entire body is U+2063. Normal questions, answers and plain text retain their presentation.
- The transcript maps learning events to `.roomState` with an empty body and no display metadata, reply or thread summary. The plaintext-in-encrypted-room flag still comes from the SDK shield policy. The roster uses the original JSON for edited events and walks backward within the cached snapshot. It checks custom learning messages, invisible receipts, and remote text summaries in direct or at-most-two-member rooms. Local sends retain their preview state. The preview keeps the SDK summary if it has no matching cached event.
- Package tests cover raw marker variants, visible-message boundaries, and roster walkback. The SDK fixture tests the mapper's edit handling in both directions. The local worker gate runs AtumChat tests, Swift parsing in default and Swift 6 modes, whitespace checks, and the trusted public preflight. App target execution belongs to the later iOS verification step.
