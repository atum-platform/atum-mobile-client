# REQ-ASC-2519-REJECT-01 Slice A: remove what iOS does not use

Branch `fix/v1012-asc-2519-slice-a`, base `main` (`bf958951`). Builder: Claude Opus
5.5 (Slice A of the 2.5.19 remediation plan). Local commits only; no push, PR,
CI, `xcodebuild`, signing or upload.

## Why

App Review rejected AtumMobile 1.0 (the 4 Dec 2026 build) on 9 Dec 2026 under
Guideline 2.5.19 ("hidden, dormant, or undocumented features ... such as through
code obfuscation"). The bundle carried the full desktop design export, including
copy no iPhone screen reaches (Store "Gift", bank-transfer and QR checkout labels,
a payout deletion blocker, desktop rewards, company funding, another Matrix
client's onboarding), plus a `gift` grant source, a `seller_payout_pending`
blocker case and the `ph.gift` symbol in the binary. The fix is removal, never
obfuscation: no string is hashed or encoded anywhere, and
`LinkPolicy.purchaseHosts` stays in plain text (it is the 3.1.1 denylist).

## What changed

Commit A1 (mandatory):

- **Ship policy.** `scripts/design-ship-policy.json` (new, canonical sorted JSON):
  T1 = 74 keys (four prefixes and eight keys; `desktop.atum.protons.checkout.buy`
  kept), the four `storeRecipient*` keys renamed to `storeAssistantChoice*`, a
  five-locale override of `storeReviewBody` (Neon-locked copy), and the `Gift`
  entry of `glyphs.json`.
- **Importer.** `scripts/import-design-exports` gained a pure, idempotent
  `apply_ship_policy(files, policy, fresh)`, applied on every install and by a new
  offline `--apply-ship-policy` mode. A fresh import fails closed on a stale policy
  entry, an override the export already carries, a rename onto a live key, a
  composed key split across the boundary, or a missing `keepKeys` entry.
  `atum-design.lock` now records `exportManifestSha256` (pristine producer
  manifest, still `193b3c38…`), `manifestSha256` (filtered) and `shipPolicySha256`;
  `--verify` checks all three plus idempotence. The vendored catalog went from
  4,468 to 4,394 keys. `DESIGN-PROVENANCE.md` states the folder is the export
  minus the policy.
- **Grant source and deletion blockers.** `StoreGrantSource` is a tolerant type
  (`purchase`, `compensation`, `promo`, `other`): a bounded `[a-z][a-z_]*` token,
  `visit` refused; the server's existing rollout grant and any future source decode
  as `.other`, stay owned and are never cancellable. `DeletionBlockerCode` is a
  validated `RawRepresentable` token, so an old server's payout code still decodes;
  the live flow shows it as the generic blocked state (the dedicated case, its copy
  key and its sheet arm are gone).
- **Store vocabulary.** "recipient" became "assistant choice" in
  `StoreCommercePresentation.swift`, `StoreItemSheet.swift` (symbols and
  accessibility identifiers `store.detail.assistantStatus`, `store.assistant.<id>`,
  `store.review.assistant`), the scripted Store host's launch argument, AppTests and
  `StoreCommerceUITests`. The `StoreBetaGate` comment now states the entitlement
  rule (entitled accounts, including App Review's, see everything; others get no
  placeholder shelf), so Slice B does not need that file.
- **Icons.** `phosphor-map.json` gained `"exclude": ["gift"]`; the generator skips
  excluded names (assets, Swift map and future Kit refreshes) and refuses a name
  that is both mapped and excluded. `ph.gift.symbolset` is deleted (inside
  `Assets.xcassets`, so no `project.pbxproj` edit), 298 symbols remain. The dead
  `wallet` and `coin` app-panel aliases are gone (`shop` stays).
- **LinkPolicy.** Header comment only: packs are sold through Apple IAP, payment
  pages never open. `purchaseHosts` is unchanged.
- **Native catalog.** The approved source (`docs/design/screen-catalog.json`) is
  not in the public repository, so `generate-native-catalog.py` could not
  regenerate from it. It now applies the ship policy in `generate()` and has an
  `--apply-ship-policy` mode that projects the committed catalog; `--check` uses
  that projection when the source is absent. The `blocked-payout` state is gone
  and the four renamed keys follow.
- **Guards.** `tests/test_app_review_hygiene.py` (stdlib, 8 rules with self-tests)
  runs in both `public-client.yml` jobs. `scripts/verify-app-review-bundle.py`
  scans the exported `.ipa` (Mach-O strings plus UTF-16LE, `.car` names, plists,
  everything else as text) for hard-banned terms, watch-list counts against
  `scripts/app-review-bundle-baseline.json`, the six expected bundles, and the
  catalog proof. The baseline is deliberately `established: false`: the first run
  on the 1.0.12 release candidate fails until `--write-baseline` records counts the
  coordinator reviews and commits.

Commit A2 (separable): T2, the 40 desktop-only namespaces (642 keys) that nothing
in shipped Swift, tests, prototype fixtures, scripts, `phone-copy-map.json` or
`fixtures/phone.json` names, recomputed from the plan's rule (including a
parent-prefix plus enum-case-name check for composed keys). Revert A2 alone to
undo T2.

## Decisions and deviations

- **Store contract fixture `v11-source-unknown.json`.** The frozen
  `atum.store/1.1` pack marks an unknown grant source as a reject. The plan
  requires a tolerant reader that never names the rollout value, so the phone now
  accepts it as an owned, non-cancellable `.other`. The pinned fixture is not
  edited; `StoreCommerceContractTests` lists it as the one tolerant deviation.
  Platform should record this client behaviour in the store contract.
- **Hard-banned terms in the binary.** The bundle verifier allows `payos` and
  `vietqr` in the main executable only (LinkPolicy's denylist), and `element x` in
  the three licence-attribution files. In shipped Swift, `gift` and `payout` are
  banned everywhere including comments (matching the acceptance grep); `element x`
  is checked in code only, because comments credit Element X's behaviour and do
  not reach the binary.
- **Phosphor subset.** `gift` was also removed from the vendored
  `phosphor-icons.json` (not shipped), so the subset matches what a refresh with the
  exclusion would write.

## Verification (A1)

| Check | Result |
| --- | --- |
| `python3 scripts/import-design-exports --verify` | PASS (`1675822c…`, filtered manifest `91a90d58…`, export `193b3c38…`) |
| `python3 -m unittest tests.test_import_design_exports tests.test_copy_keys_in_pin tests.test_phosphor_symbols tests.test_native_catalog tests.test_app_review_hygiene` | PASS, 50 tests |
| `python3 -m unittest tests.test_ios_project_sources` | PASS, 8 tests |
| `python3 scripts/generate-phosphor-symbols.py --check` | PASS, 298 symbols |
| `python3 scripts/generate-native-catalog.py --check` | PASS (projection; approved source absent) |
| `python3 scripts/design_lint.py` | PASS |
| `swiftc -parse -swift-version 6` on all 17 modified Swift files | PASS |
| `swift test --package-path ios -j 2` | PASS, 2,917 tests (AtumDesignTests 1,595, AtumChatTests 1,234, AtumDriveTests 51, AtumVoiceNoteTests 21, AtumTelemetryTests 16), 0 failures |
| `grep -rniE 'gift\|payout'` over shipped Swift (minus AtumPrototype, Debug, Scripted*) | 0 hits |
| Guard teeth: rule 5 against `origin/main`'s catalog and Swift | flags all 78 policy entries and the 5 composing call sites |
| `scripts/verify-app-review-bundle.py` on a synthetic `.app` | flags an unestablished baseline, a planted `gift`, a manifest mismatch; passes once the baseline is written |
| `xcodebuild` (AppTests, UITests, Release build) | Not run (coordinator, hosted CI). AppTests and UITests edits are renames and count updates only. |

## Follow-ups

- Platform: P-5 (confirm `seller_payout_pending` is no longer emitted) and record
  the tolerant grant-source reading in the store contract.
- Desktop: U-1 (reword `storeReviewBody`, rename `storeRecipient*`) and U-2 (stop
  exporting what the phone drops); each shrinks the policy at the next re-pin.
- Coordinator, Mac mini: run `scripts/verify-app-review-bundle.py --write-baseline`
  on the release-candidate `.ipa`, review and commit the baseline, then rerun it as
  the upload gate.
- Deferred (plan X-3, X-4): the ~1,430 unreferenced keys inside partly used
  namespaces; the inert `fixtures/` folder in the AtumDesign bundle.

## Verification (A2)

T2 adds the 40 namespaces to `dropNamespaces`; `--apply-ship-policy` took the
catalog from 4,394 to 3,752 keys (filtered manifest `990c3095…`, export still
`193b3c38…`). A fresh `apply_ship_policy(..., fresh=True)` over `origin/main`'s
pristine vendor folder reproduces the on-disk folder byte for byte, so a re-import
from the producer revision gives the same result and no policy entry is stale.
`tests/test_copy_keys_in_pin.py` gained a check that no phone source, test or
fixture names a dropped namespace.

| Check | Result |
| --- | --- |
| `python3 scripts/import-design-exports --verify` | PASS (`990c3095…`) |
| The five Python test modules (A1 set) | PASS, 51 tests |
| `tests.test_ios_project_sources`, `generate-phosphor-symbols.py --check`, `generate-native-catalog.py --check`, `design_lint.py` | PASS |
| `swift test --package-path ios -j 2` | PASS, 2,917 tests, 0 failures |
