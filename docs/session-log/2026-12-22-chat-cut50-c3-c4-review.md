# Native chat C3 and C4 review

REQ-CHAT-NATIVE-ELEMENTX-CUT-50-01. Local review of 27c78929 against C2 at 739617b1.

- Fixed Swift 6 isolation and Observation macro errors in the conversation store and model picker. The Google proposal host now accepts the store supplied by the environment.
- Keep neighbor updates for simple edits and appends. Reproject when hidden rows, duplicate identities, folded notices, interim replies, company state, typing, or changing event semantics can affect other rows. Keep a raw ID index to avoid an append uniqueness scan. Array copies, publication and transcript derivation can still scale with room size.
- Parse the visible item for a shared display ID on full updates. Republish when the parse revision changes and rebuild row order after handover or locally composed rows.
- Recheck consent for each attachment and reject decisions for a room context that changed while suspended. Restore only unsent media. Wait for edits on Back, recover refused edits, and show a retry as sending only after admission. Voice submission keeps its journal, reconciliation and encryption checks.
- Make metadata and fold controls wrap or stack at narrow widths. Move accessibility-size timestamps out of text and image overlays. Reject non-string bot captions and fallback text. Dynamic chip extensions remain additive. URL entries have no actionable payload and stay out of the strip and cache.
- Before commit, 26 focused package tests passed. Swift 6 compiler probes covered the store, projection pipeline, scripted picker, bubble metadata and folding with stand-ins for unavailable app dependencies. A focused executable verified duplicate display ID replacement and partial media refusal. The project passed lint and UUID checks.
- SwiftPM excludes the app and UI test targets. The full iOS build, real Matrix delivery, VoiceOver, and narrow-screen Dynamic Type checks remain for the simulator and device suites. This local review does not trigger CI.
