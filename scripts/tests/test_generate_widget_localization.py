import hashlib
import json
from pathlib import Path
import runpy
import tempfile
import unittest

GENERATOR = runpy.run_path(str(Path(__file__).resolve().parents[1] / "generate-widget-localization.py"))


def write_export(path, strings, kinds):
    catalog = {"sourceLanguage": "vi", "strings": strings}
    contract = {"parameters": {
        key: [{"kind": kind}] if kind else [] for key, kind in kinds.items()
    }}
    files = {}
    for name, document in (("Localizable.xcstrings", catalog), ("copy-contract.json", contract)):
        data = json.dumps(document, ensure_ascii=False).encode()
        (path / name).write_bytes(data)
        files[name] = hashlib.sha256(data).hexdigest()
    (path / "manifest.json").write_text(
        json.dumps({"locales": ["en", "vi", "ja", "zh", "zh-Hant"], "files": files})
    )


def translations(values):
    return {"localizations": {
        locale: {"stringUnit": {"state": "translated", "value": value}}
        for locale, value in values.items()
    }}


class WidgetLocalizationTests(unittest.TestCase):
    def test_reused_copy_matches_vendor_in_all_locales(self):
        output = json.loads(GENERATOR["generate"]())
        source = json.loads((GENERATOR["VENDOR"] / "Localizable.xcstrings").read_bytes())
        self.assertEqual(set(output["strings"]), set(GENERATOR["KEYS"]))
        for key in GENERATOR["REUSED"]:
            units = output["strings"][key]["localizations"]
            self.assertEqual(set(units), {"en", "vi", "ja", "zh-Hans", "zh-Hant"})
            self.assertEqual(units["zh-Hans"], source["strings"][key]["localizations"]["zh"])

    def test_unread_count_accepts_one_integer_in_every_locale(self):
        key = GENERATOR["PREFIX"] + "unreadCount"
        variants = {
            "en": "%1$lld unread", "vi": "%1$lld chưa đọc", "ja": "未読 %1$lld 件",
            "zh": "%1$lld 条未读", "zh-Hant": "%1$lld 則未讀",
        }
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            write_export(path, {key: translations(variants)}, {key: "number"})
            result = json.loads(GENERATOR["generate_catalog"](path, {key: "number"}, {}))
        units = result["strings"][key]["localizations"]
        for original, native in GENERATOR["LOCALES"].items():
            with self.subTest(locale=native):
                pattern = units[native]["stringUnit"]["value"]
                self.assertEqual(pattern, variants[original])
                for count in (0, 1, 2):
                    self.assertIn(str(count), pattern.replace("%1$lld", str(count)))

    def test_rejects_format_and_parameter_drift(self):
        key = GENERATOR["PREFIX"] + "unreadCount"
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            invalid = dict.fromkeys(GENERATOR["LOCALES"], "%@ unread")
            write_export(path, {key: translations(invalid)}, {key: "number"})
            with self.assertRaisesRegex(ValueError, "format specifier"):
                GENERATOR["generate_catalog"](path, {key: "number"}, {})
            write_export(path, {key: translations(invalid)}, {key: "string"})
            with self.assertRaisesRegex(ValueError, "parameter contract"):
                GENERATOR["generate_catalog"](path, {key: "number"}, {})

    def test_incomplete_new_pin_fails_with_placeholders_available(self):
        key = GENERATOR["PREFIX"] + "askAtum"
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            write_export(path, {}, {})
            with self.assertRaises(KeyError):
                GENERATOR["generate_catalog"](path, {key: None}, {key: ("Ask Atum", "Hỏi Atum")})
