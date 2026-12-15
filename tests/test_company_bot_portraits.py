"""Bundled company bot preset portraits (pack 1) must match the canonical cross-surface set."""
import hashlib
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "ios/App/Assets.xcassets/CompanyBotPortraits"
PRESENTATION = ROOT / "ios/Sources/AtumChat/CompanyBotProfilePresentation.swift"

# Canonical pack: 1 SHA-256 digests shared with Desktop (`apps/desktop/public/company-bots/manifest.json`)
# so `parseInt(companyId[0..8], 16) mod 8` renders the identical illustrated portrait on both surfaces.
PACK_1_SHA256 = (
    ("company-bot-portrait-01", "ee4f0dd501ecf7db975108fbe765b1af51a37d502c6d4dc3a66df5e961a5d617"),
    ("company-bot-portrait-02", "d01306c9965537e9b12b03bdd2f74db3342ec6fda2e539e94f84605f8b4ea155"),
    ("company-bot-portrait-03", "6484003bffe994a9fceca0d4e76dbea8e60f757bc47eae6dc2b06c465c19d46a"),
    ("company-bot-portrait-04", "0f79dfd40072a1a520124fd20f5a087420f3d64c2fb7dbfa3746d2bf7c0f8c72"),
    ("company-bot-portrait-05", "da1b382707fdf2f8cec99579771bf20edac7e991b66e93ab19a4d21463c6f8eb"),
    ("company-bot-portrait-06", "46c7bebbe952ac0846ae1624013a8220650833ce8df6ace7d72ff0257f7e5a04"),
    ("company-bot-portrait-07", "1fa2f00af920c071630cd1f486325e14e201e1f08ba38fa757b755bc2d0581f8"),
    ("company-bot-portrait-08", "1013a5d6ebfb0ca1674450c92f2725566d8eaa7426847f4e090a8fa1427aa831"),
)


class CompanyBotPortraitsTests(unittest.TestCase):
    def test_group_catalog_exposes_flat_asset_names(self):
        group_contents = json.loads((CATALOG / "Contents.json").read_text())
        self.assertEqual(group_contents["properties"]["provides-namespace"], False)

    def test_all_eight_pack_1_portraits_are_bundled_and_match_swift_catalog(self):
        swift_source = PRESENTATION.read_text()
        referenced = re.findall(r'assetName:\s*"(company-bot-portrait-\d{2})"', swift_source)
        self.assertEqual(referenced, [name for name, _ in PACK_1_SHA256])

        for name, expected_sha in PACK_1_SHA256:
            imageset = CATALOG / f"{name}.imageset"
            contents = json.loads((imageset / "Contents.json").read_text())
            self.assertEqual(contents["properties"]["template-rendering-intent"], "original")
            self.assertEqual(len(contents["images"]), 1)
            entry = contents["images"][0]
            self.assertEqual(entry["idiom"], "universal")
            filename = entry["filename"]
            self.assertEqual(filename, f"{name}.png")

            data = (imageset / filename).read_bytes()
            self.assertEqual(data[:8], b"\x89PNG\r\n\x1a\n")
            self.assertEqual(data[12:16], b"IHDR")
            self.assertEqual(int.from_bytes(data[16:20], "big"), 512)
            self.assertEqual(int.from_bytes(data[20:24], "big"), 512)
            self.assertEqual(data[24], 8)
            self.assertEqual(data[25], 2, "preset portrait PNGs must be 8-bit RGB")
            self.assertEqual(hashlib.sha256(data).hexdigest(), expected_sha)


if __name__ == "__main__":
    unittest.main()
