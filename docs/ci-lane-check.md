# Hosted lane check

`.github/workflows/lane-check.yml` is the check a worker branch gets before it
joins a pull request. It replaces the Debug build and focused tests that lanes
used to run on the build Mac under the shared build lock. That local work
competed for one spinning external drive and slowed every lane behind it.
`atum-mobile-client` is public, so standard GitHub-hosted runners cost nothing
here.

## How a lane uses it

1. The worker commits locally. Workers never push.
2. The coordinator pushes the worker's commit to a `wip/<lane>` branch with no
   pull request. No other workflow runs on such a push: `public-client.yml`
   runs on pull requests and on `main`; `ui-tests.yml` and `public-guard.yml`
   run only on pull requests.
3. The coordinator dispatches the check from `main`, naming the branch:

   ```sh
   gh workflow run lane-check.yml --ref main \
     -f ref=wip/<lane> \
     -f app_tests="MatrixSecurityTests LocalSignOutTests" \
     -f swift_filter="CompanySearchServiceTests|LocalSignOutTests"
   ```

   - `app_tests`: space-separated `AtumMobileTests` classes, `all`, or empty
     to skip.
   - `swift_filter`: a `swift test --filter` regex, `all`, or empty to skip.

   The Debug build-for-testing always runs. The run summary records the exact
   commit it checked.
4. On a green run for that commit, the coordinator merges or pushes the lane
   into its pull request. The full PR checks then run once.
5. The coordinator deletes the `wip/<lane>` branch once it has been folded in.

Dispatch from `main` even for branches cut before this workflow existed: the
workflow file comes from `main`, and the branch under test comes from `ref`.

## What stays on the build Mac

- TestFlight archive and upload. These need the signing certificate and the
  App Store Connect key, which stay off GitHub.
- The `LOCAL_ONLY` UI classes and tests listed in `ui-tests.yml`, because they
  need the private simulator content-size runner (see `docs/ci-ui-tests.md`).
- A local reproduction, when a hosted failure needs one to diagnose.

## Limits

- Hosted macOS concurrency is shared with the pull-request checks. With several
  PRs in flight, a lane check can queue behind their shards.
- A failing run keeps its `.xcresult` for 3 days.
