# R17 voice-note copy repin (waves 4p and 4q)

2026-11-30. The iPhone pins atum-desktop `2ee373b73d191ec3cabcc2164211e1e6da533c0e`
(branch `feat/mobile-export-wave4q-refresh`, stacked on desktop PR #201), with
manifest SHA-256 `fad3f9507fe34a51065cdb454832df0cdb65aef80fc5af33cec5e923a9515e55`.
This follows the pin to `a0e27fd70c15ab741295288bc5b1e89d71e872bd`
(manifest `3c52af7932f3923bbcda294c176c3417bc5259a3d8777ebd3a2ae208adab94c0`).
Neither desktop branch is merged yet. **The coordinator re-pins to merged
desktop main at assembly** with the same importer.

`python3 scripts/import-design-exports 2ee373b73d191ec3cabcc2164211e1e6da533c0e --source ~/projects/atum-desktop`
updated `atum-design.lock`, the String Catalog, copy contract, copy inventory
and manifest. The catalog grows from 4,360 to 4,378 keys.

- Wave 4p adds the 18 `src.matrix.voice-note.copy.copies.*` keys from desktop
  `apps/desktop/src/matrix/voice-note/copy.ts`. They are an English fallback
  table: vi, ja, zh and zh-Hant read the English words, as desktop does.
  `transcribeWith` takes one required string (the provider's display name).
  `microphoneDeniedPhone` is the phone's own denied line ("Settings", not
  "System Settings").
- Wave 4q names every Thinking level in English in all locales
  (`COPY.efforts.*`: Off, Minimal, Low, Medium, High, Extra High, Max) and
  changes `COPY.shelfCostlyDetail` to "Uses more Protons than Atum’s own
  models." No rendered UI changed beyond those words.

Tests that pinned the old words were updated, never the UI:
`ios/Tests/AtumCopyTests.swift` (effort labels in five locales),
`ios/AppTests/PhoneModelPickerCopyTests.swift` (xhigh/minimal),
`ios/UITests/ChatInfoUITests.swift` (the vi Thinking segment now reads
Medium/High) and `tests/test_copy_keys_in_pin.py` (pin, manifest, key count).

## Verification

- `scripts/import-design-exports --verify` passed.
- `python3 -m unittest tests.test_copy_keys_in_pin tests.test_import_design_exports`: 16 tests OK.
