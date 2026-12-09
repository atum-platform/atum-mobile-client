# M-C6 (mobile half): delete unselected SDK patch packs

Branch `chore/v1012-mc6-delete-unselected-sdk-packs`, base `origin/main`
(`f97017b3`). Repo-only chore. No Swift, Xcode project or app binary change.

## Outcome

`sdk/` goes from 11 packs (18,066 lines) to 4 packs (4,587 lines, including a new 12-line retirement note in the `background-backup` README). Seven packs,
13,491 lines, are deleted. The lean plan's "8 packs / −16k to −17k" counted
`background-backup` as the 8th. It stays: the required public CI job reads it
(see below).

## Inventory

Searched the whole tree (`scripts/`, `tests/`, `scripts/tests/`, `.github/`,
`ios/`, `docs/`, `README*`, `NOTICE*`, `THIRD-PARTY.json`, `.gitattributes`)
for `sdk/<pack>`, the bare pack name, and dynamic `"sdk" / pack` path building.

| Pack | Files | Lines | Decision | Proof |
|---|---:|---:|---|---|
| `phone-26.10.15` | 4 | 681 | keep | `scripts/build-phone-matrix-sdk.py:24`, `scripts/prepare-matrix-sdk.py:18`, `tests/test_phone_sdk_source.py:22`, `tests/test_phone_sdk_founder_source.py:32` |
| `phone-26.10.15-founder` | 5 | 831 | keep | Its patch SHA `d7b68182…` is the RC3 phone patch named in `NOTICE`. `tests/test_phone_sdk_selection.py:65` (runs in `.github/workflows/public-client.yml:191`), `scripts/build-phone-matrix-sdk.py:30`, `tests/test_phone_sdk_founder_source.py:14` |
| `custody` | 4 | 1,399 | keep | `scripts/prepare-matrix-sdk.py:17`, `scripts/build-p2-sdk-candidate.py:61`, `tests/test_phone_sdk_source.py:27`, `tests/test_sdk_candidate_dispatch.py:27` |
| `background-backup` | 10 | 1,664 | keep | `scripts/public-megolm-fixture/verify.cjs:6` reads `baseline.patch` and `operation.patch`. The `client` job runs it at `.github/workflows/public-client.yml:24-28` |
| `lease-fence` | 5 | 1,550 | delete | Only refs: own `THIRD-PARTY.json` notice, and provenance text in `background-backup/{README.md,public-acceptance.json}` and `lease-binding/README.md` |
| `lease-binding` | 7 | 1,533 | delete | Same: only `THIRD-PARTY.json`, `background-backup/public-acceptance.json`, `live-lease/README.md` |
| `live-lease` | 8 | 1,726 | delete | Same: only `THIRD-PARTY.json`, `background-backup/public-acceptance.json` |
| `protected-tasks` | 5 | 657 | delete | Same: only `THIRD-PARTY.json`, `background-backup/public-acceptance.json` |
| `publication-cancellation` | 10 | 2,502 | delete | Only `THIRD-PARTY.json`, `.gitattributes:11`, `background-backup/source.json` `basePack`, `background-backup/public-acceptance.json` |
| `longpoll-ownership` | 4 | 2,617 | delete | No real-path reader. `tests/test_sdk_handoff_host.py`, `tests/test_sdk_longpoll_apple.py`, `tests/test_longpoll_device_authority.py` write synthetic copies under a temp `ROOT` and import private scripts absent from this tree (`scripts/sdk_handoff_host.py`, `scripts/sdk_longpoll_apple.py`, `scripts/probe-*.py`). `--unselected-longpoll-ownership` in `build-matrix-sdk-apple.py` and `build-p2-sdk-candidate.py` loads the same missing module. No CI job runs these |
| `operation-handoff` | 4 | 2,906 | delete | Same as `longpoll-ownership`: only synthetic temp-root fixtures in the two orphaned tests |

No consumer reads `public-acceptance.json`, `operation-source.json`,
`renewal-source.json` or any `basePack` field. `ios/project.yml` names no pack.
It pins the RC3 distribution by revision `b76612d8…` only. `docs/` names no
deleted pack.

## Changes

- `git rm -r` the seven packs.
- `THIRD-PARTY.json`: drop their seven `LICENSE` notice paths. Required, because
  `tests/test_ios_project_sources.py:188` reads every listed notice. All 11 pack
  licences were byte-identical Apache-2.0 (`0d542e0c…`), so the licences screen
  text is unchanged.
- `.gitattributes`: drop the stale `sdk/publication-cancellation/*.patch` rule.
- `sdk/background-backup/README.md`: record the retirement and the recovery
  commit. Its JSON manifests are left unchanged so their hashes still match.

No test asserts the exact pack list, so no test was edited.

## Verification (Air, no `xcodebuild`)

- `python3 -m unittest discover -s tests`: 102 run, 1 failure and 29 errors.
  The failing set matches the `origin/main` baseline exactly: missing private
  scripts, a missing `owner-time-zone` contract, and `test_app_icon`.
- Focused SDK tests (`test_phone_sdk_selection`, `test_phone_sdk_source`,
  `test_phone_sdk_founder_source`, `test_ios_project_sources`): all pass.
- `python3 -m unittest discover -s scripts/tests`: 13 OK.
  `scripts/test_public_guard.py`: 27 OK.
- `python3 scripts/design_lint.py`: OK. `python3 scripts/import-design-exports --verify`: OK.
- `npm ci --ignore-scripts && npm test` for `public-megolm-fixture` (scratch
  copy against this tree's `sdk/`): PASS, both vectors.
- `bash scripts/pre-push-public origin/main HEAD`: see the commit report.
- `git diff --check`: clean.

## Follow-ups (not in scope)

- The orphaned tests `tests/test_sdk_handoff_host.py`, `tests/test_sdk_longpoll_apple.py`
  and `tests/test_longpoll_device_authority.py`, and the dead
  `--unselected-longpoll-ownership` options, depend on private scripts that are
  not in this tree. They can be deleted in a later lean pass.
- `background-backup` could be retired together with the
  `public-megolm-fixture` CI step if the owner drops that test-vector check.
  That would save about 1.7k more lines.
