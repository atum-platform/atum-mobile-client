# App catalog v1.2 (About amendment) fixtures

Copied without modification from `atum-platform` `main` (pack last changed in
`7a6297b69`, atum-platform#1196; copied from `main@f94278348`), directory
`spec/app-catalog/v1.2/`. The pack digest in `PINNED-SHA256`
(`81c57c3d…683b`) was re-verified with `spec/_tools/contract_pack.py` on the
copy before it was committed here.

- `fixtures/public-urls.json` is the cross-language `AppPublicUrlSchema`
  vector file: iOS must accept every `accept` value
  (`AppOnboardingPolicy.validLegalURL`, `AppPublicURLParityTests`).
- `fixtures/wire/ios-catalog-about.json` is the real catalog bytes the iOS
  domain client received from the Matrix handler on a cloned database (Mac
  mini capture); `desktop-catalog-about.json` is the desktop capture. Both
  decode through `AppCatalogResponse` byte for byte.
- `fixtures/signed.*.response.json` are the platform's unit-level schema
  fixtures (partial descriptors); iOS reads only their About fields.

Do not edit these copies; replace them only from a newer pinned platform
commit and update `PINNED-SHA256` with it.
