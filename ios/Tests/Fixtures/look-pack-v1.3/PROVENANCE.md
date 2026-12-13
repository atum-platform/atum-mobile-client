# Look Pack v1.3 integrated app controls fixtures

Copied without modification from `atum-platform` branch
`feat/app-panel-appearance`, directory `spec/look-pack/v1.3/` (the
coordinator verified every hash in `PINNED-SHA256` before the copy).

- `README.md` is the platform's v1.3 rendering contract, pinned with the
  fixtures.
- `fixtures/*.published.json` are the cached published packs that
  `navigation.json` names; `fallback.json` substitutes each preference into
  the decoded no-art input. Null expected means the legacy rules.

Do not edit these copies; replace them only from a newer pinned platform
commit and update `PINNED-SHA256` with it.
