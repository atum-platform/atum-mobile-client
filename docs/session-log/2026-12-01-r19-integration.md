# R19 integration, 2026-12-01

The integration starts at R18 `ff57d0b8`. Its one-row headers, full-screen
search, Team Space beta gate, AI consent and first Element X gestures are
the baseline for the lanes below.

## Merge sequence

1. `feat/w4-turn-state` (`d07289a2`).
 Applies the interim, status, Company binding and scheduled Stop rules. No conflicts.
2. `feat/w4-data-parity` (`40485a31`). Adds the dispatch fence, roster redaction lookback and wallet projection. No conflicts.
3. `feat/w4-d-repin-wave4-catchup` (`b814ad50`). Imports the Wave 4 copy and switches the app panel to pinned strings. No conflicts.
4. `feat/read1-one-read-signal` (`deb69f79`). Keeps reader avatars as the read indicator and removes the duplicate checkmarks. No conflicts.
5. `feat/small1-ux-decisions` (`ad70f797`). Hides unavailable models, puts Team Space on a one-row header, and updates unread and search interactions. No conflicts.
6. `fix/ui-shards-by-class` (`5735e9dc`). Selects hosted UI tests by class and adds bounded package-resolution retries. No conflicts.
7. `feat/touch2-element-x` (`387cc461`, hosted run 46593043151). Adds swipe to reply, sender faces, an emoji picker and Reduce Motion handling. Git combined the gesture changes with READ1 in the message row.
8. `feat/w4-ui-a-work-connections` (`e6af3237`, hosted run 46593619818). Resolved the picker conflict by keeping SMALL1 filters and W4-UI-A subtitles. Real Work models whose Macs are off remain visible and cannot be staged. The catalog test covers the combined rule.
9. `feat/w4-ui-b-panel-hire-stop` (`af5a5e29`, hosted run 46593800351). Adds desk overflow, the updated bell list, hire copy, persona About and Stop hints. No conflicts.
10. `feat/rel-shots-capture` (`8fe4506a`, hosted run 46595354128). Adds scripted App Store captures. Git combined the local-only capture class with class-based UI sharding and preserved the existing hosted consent selectors.
