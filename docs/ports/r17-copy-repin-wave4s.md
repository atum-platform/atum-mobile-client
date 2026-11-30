# R17 copy and pet export repin (wave 4s and ASR-C1)

On 2026-12-01, r17 integration imported atum-desktop PR #213's merge commit
`a43bea6062245d0a22bf27bd6183b23c10bc748f` from `origin/main`:

```sh
python3 scripts/import-design-exports a43bea6062245d0a22bf27bd6183b23c10bc748f --source "$HOME/projects/atum-desktop"
python3 scripts/import-design-exports --verify
```

The pinned manifest SHA-256 is
`a97df6927098ff8b40cd040b1fc7dd2e513a63536c5cb134d0166e175e3d9780`.
It lists 50 resources. The String Catalog grew from 4,387 to 4,427 keys.
Both counts and the digest come from the committed export bundled by the importer.

- Wave 4s supplies `pet-engine.json`, `pet-sprites.json`, four lossless WebP
  sprite sheets and the four Roam settings strings. The pet data and sheets
  match the provisional PET2 pin at desktop `6b3f800b` byte for byte.
- ASR-C1 adds phone copy for account deletion, Sign in with Apple, account
  linking and two-step sign-in. It also revises five existing deletion strings.
  This repin changes resources and the pin assertion. Phone UI continues to read
  the keys used by the integrated feature branches.
- Desktop PR #213 also drops the coming-soon app rows. The phone presentation
  change is handled by APPS-CS. That removal does not delete catalog keys.

Import, `--verify`, design lint, and the copy-pin, importer and Info.plist
localization suites exited 0 at the repin (20 unit tests). The microphone
permission projection from waves 4q and 4r still matches the export.
