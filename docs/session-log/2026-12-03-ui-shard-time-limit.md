# Hosted UI shard time limit

Four shards still run on standard hosted macOS. The 120-minute job limit gives the longest shard 30 minutes of headroom without adding simulator builds or changing which tests are selected.

On recent successful full runs, shard 1 took 66m25s (run 46921478476), 72m29s (46880583749) and 62m57s (46880545382). In run 46921754338, shard 1 reached its last suites before GitHub cancelled the test step. The 120-minute limit gives the shard time to report its XCTest results.

Shard 1 of run 47001062898 ran 102 tests and exited 65 with one assertion failure at `HomeShellUITests.swift:278` (`the sheet did not open on ai`). The result bundle's accessibility hierarchy identified the sheet and showed `company.settings.section.people` selected after AI was tapped. The Company overview now uses the existing item-based sheet API to pass the requested section alongside the presentation. The overview and company settings menu entries still use their existing default sections.

The hosted workflow runs on pull requests and manual dispatches. It has no runs on the `main` ref. Run 46921478476 on PR #131 tested the same Git tree later merged as `501145c3` and both Home tests passed. The roster audit also passed on #138. It found Luna's covered preview in #132 run 46921611504 and in run 46967397133 on the current main roster code. This branch includes the two-part covered-roster fix from `b25a74b4` and `047ddc9e`, so it can land before Board and Mac choice without a separate CI cycle.

Preflight uses the base-trusted public guard and actionlint. The coordinator must confirm the updated jobs complete on GitHub after merging this workflow into the product branches.
