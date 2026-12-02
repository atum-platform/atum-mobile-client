# Hosted UI shard time limit

Four shards still run on standard hosted macOS. The 120-minute job limit gives the longest shard 30 minutes of headroom without adding simulator builds or changing which tests are selected.

On recent successful full runs, shard 1 took 66m25s (run 46921478476), 72m29s (46880583749) and 62m57s (46880545382). On run 46921754338 reached its last suites before GitHub cancelled the test step at 90m14s. A sibling Board run finished shard 1 in 84m57s and reported one XCTest failure. The timeout change addresses the cancellation. The roster contrast and swipe assertions are fixed on the product PR branches.

Preflight uses the base-trusted public guard and actionlint. The coordinator must confirm the updated jobs complete on GitHub after merging this workflow into the product branches.
