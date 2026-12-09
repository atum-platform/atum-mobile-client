"""Verify the bundled curated Phosphor symbol collection and generator check."""

import json
import re
import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "ios/App/Assets.xcassets/Phosphor"
VENDOR = ROOT / "ios/Vendor/AtumKitIcons"
SWIFT = ROOT / "ios/App/DesignSystem/PhosphorSymbols.swift"
PANEL_PAGES = ROOT / "ios/App/Chat/Views/AppPanelPages.swift"


class PhosphorSymbolsTests(unittest.TestCase):
    def test_generator_check_passes(self):
        result = subprocess.run(
            [sys.executable, str(ROOT / "scripts/generate-phosphor-symbols.py"), "--check"],
            cwd=ROOT,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("298 symbols", result.stdout)

    def test_curated_light_and_mapped_fill_counts_match_disk(self):
        subset = json.loads((VENDOR / "phosphor-icons.json").read_text(encoding="utf-8"))
        excluded = set(json.loads((VENDOR / "phosphor-map.json").read_text(encoding="utf-8"))["exclude"])
        self.assertEqual(excluded, {"gift"})
        self.assertEqual(len(subset["light"]), 287)
        self.assertEqual(len(subset["fill"]), 11)

        symbolsets = {p.name for p in ASSETS.glob("*.symbolset")}
        self.assertEqual(len(symbolsets), 298)
        for name in excluded:
            self.assertNotIn(name, subset["light"])
            self.assertNotIn(f"ph.{name}.symbolset", symbolsets)
        for name in subset["light"]:
            self.assertIn(f"ph.{name}.symbolset", symbolsets)
        for name in subset["fill"]:
            self.assertIn(f"ph.{name}.fill.symbolset", symbolsets)

    def test_app_panel_glyph_alias_targets_are_curated_and_on_disk(self):
        swift_text = SWIFT.read_text(encoding="utf-8")
        curated_block = swift_text.split("static let curatedNames: Set<String> = [", 1)[1].split("]", 1)[0]
        curated_names = set(re.findall(r'"([a-z0-9-]+)"', curated_block))
        self.assertEqual(len(curated_names), 287)

        panel_text = PANEL_PAGES.read_text(encoding="utf-8")
        alias_block = panel_text.split("static let aliases: [String: String] = [", 1)[1].split("]", 1)[0]
        alias_pairs = re.findall(r'"([a-z0-9-]+)"\s*:\s*"([a-z0-9-]+)"', alias_block)
        self.assertEqual(len(alias_pairs), 22)
        for alias, target in alias_pairs:
            self.assertIn(target, curated_names, f"{alias} -> {target} missing from curatedNames")
            self.assertTrue((ASSETS / f"ph.{target}.symbolset" / f"ph.{target}.svg").is_file(), target)


if __name__ == "__main__":
    unittest.main()
