import json
from pathlib import Path
import runpy
import tempfile
import unittest

GENERATOR = runpy.run_path(str(Path(__file__).resolve().parents[1] / "generate-widget-assets.py"))


class WidgetAssetsTests(unittest.TestCase):
    def test_catalog_has_effective_day_and_night_colors(self):
        vendor = GENERATOR["VENDOR"]
        kit = json.loads((vendor / "atum-kit-tokens.json").read_bytes())
        legacy = json.loads((vendor / "phone-design.json").read_bytes())
        assets = GENERATOR["generate"](report=lambda _: None)
        expected = {
            "WidgetCell": (kit, "surface"),
            "WidgetInk": (kit, "ink"),
            "WidgetOnInk": (kit, "on-ink"),
            "WidgetMuted": (kit, "ink-3"),
            "WidgetDanger": (kit, "danger"),
            "WidgetOnDanger": (legacy, "onDanger"),
            "WidgetSeparator": (kit, "ink"),
        }
        for name, (palette, role) in expected.items():
            with self.subTest(name=name):
                path = Path("WidgetColors", name + ".colorset", "Contents.json")
                light, dark = json.loads(assets[path])["colors"]
                self.assertNotIn("appearances", light)
                self.assertEqual(dark["appearances"], [{"appearance": "luminosity", "value": "dark"}])
                for index, variant in enumerate((light, dark)):
                    scheme = ("light", "dark")[index]
                    expected_color = palette[scheme][role].copy()
                    if name == "WidgetSeparator":
                        expected_color["alpha"] = (0.08, 0.12)[index]
                    self.assertEqual(variant["color"]["color-space"], "srgb")
                    for channel, value in variant["color"]["components"].items():
                        self.assertAlmostEqual(float(value), expected_color[channel], places=6)

    def test_missing_kit_role_falls_back_by_scheme(self):
        color, source = GENERATOR["resolve_color"](
            {"dark": {}}, {"dark": {"cell": {"alpha": 1}}}, "dark", "cell", "surface"
        )
        self.assertEqual(color, {"alpha": 1})
        self.assertEqual(source, "phone-design.cell")

    def test_requested_symbols_are_byte_identical(self):
        assets = GENERATOR["generate"](report=lambda _: None)
        source = GENERATOR["PHOSPHOR"]
        for name in ("ph.chats-circle", "ph.chat-circle", "ph.microphone", "ph.check", "ph.clock"):
            symbol = Path(name + ".symbolset")
            members = {p.relative_to(source): p.read_bytes() for p in (source / symbol).iterdir()}
            self.assertIn(symbol / "Contents.json", members)
            for path, data in members.items():
                self.assertEqual(assets[Path("Phosphor") / path], data)

    def test_missing_symbol_fails(self):
        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaises(FileNotFoundError):
                GENERATOR["generate"](phosphor=Path(directory), report=lambda _: None)
