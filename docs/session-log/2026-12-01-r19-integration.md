# R19 integration, 2026-12-01

The integration starts at R18 `ff57d0b8`. Its one-row headers, full-screen
search, Team Space beta gate, AI consent and first Element X gestures are
the baseline for the lanes below.

## Merge sequence

1. `feat/w4-turn-state` (`d07289a2`). Applies the interim, status, Company
   binding and scheduled Stop rules.
2. `feat/w4-data-parity` (`40485a31`). Adds the dispatch fence, roster
   redaction lookback and wallet projection.
3. `feat/w4-d-repin-wave4-catchup` (`b814ad50`). Imports the Wave 4 copy and
   switches the app panel to pinned strings.
4. `feat/read1-one-read-signal` (`deb69f79`). Keeps reader avatars as the read
   indicator and removes the duplicate checkmarks.
5. `feat/small1-ux-decisions` (`ad70f797`). Hides unavailable models, puts Team
   Space on a one-row header, and updates unread and search interactions.
6. `fix/ui-shards-by-class` (`5735e9dc`). Selects hosted UI tests by class and
   adds bounded package-resolution retries.
7. `feat/touch2-element-x` (`387cc461`, hosted run 46593043151). Adds swipe to
   reply, sender faces, an emoji picker and Reduce Motion handling. Git
   combined the gesture changes with READ1 in the message row.
8. `feat/w4-ui-a-work-connections` (`e6af3237`, hosted run 46593619818).
   Resolved the picker conflict by keeping SMALL1 filters and W4-UI-A subtitles.
   Real Work models whose Macs are off remain visible and cannot be staged.
   The catalog test covers the combined rule.
9. `feat/w4-ui-b-panel-hire-stop` (`af5a5e29`, hosted run 46593800351). Adds
   desk overflow, the updated bell list, hire copy, persona About and Stop hints.
10. `feat/rel-shots-capture` (`8fe4506a`, hosted run 46595354128). Adds scripted
    App Store captures. Git combined the local-only capture class with
    class-based UI sharding and preserved the existing hosted consent selectors.

The model picker was the only merge conflict.

## Verification

- SwiftPM resolved the dependencies and `swift build --package-path ios -j 2`
  passed with a scratch directory on the build volume. The changed Swift files
  also passed parsing.
- `swift test --package-path ios -j 2` passed all 2,405 tests across five
  XCTest bundles, including the combined picker rule.
- The design pin, design lint, project source checks, `plutil`, public Megolm
  vectors, and native push, purchase and authentication fixture checks passed.
- The workflow's shard planner produced 43 selectors over four shards. It
  selected separate classes from the shared composer and menu file, kept the
  three hosted consent and status selectors, and excluded screenshot capture.
- Local free swap measured 1,164 MiB at app-build preflight, below the build
  Mac's 1,536 MiB threshold. The hosted lane covers the unsigned simulator
  build, the changed AppTests and focused picker package tests. Local
  verification used no UI tests or screenshot captures.
- The outbound push gate is
  `python3 scripts/public_guard.py --base origin/main --head HEAD`.
