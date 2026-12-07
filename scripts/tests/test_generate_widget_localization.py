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
        key: [{"kind": kind} for kind in signature] for key, signature in kinds.items()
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


def count_plural(arg_num, one, other):
    return {
        "stringUnit": {"state": "translated", "value": "%#@count@"},
        "substitutions": {"count": {
            "argNum": arg_num,
            "formatSpecifier": "lld",
            "variations": {"plural": {
                category: {"stringUnit": {"state": "translated", "value": value}}
                for category, value in (("one", one), ("other", other))
            }},
        }},
    }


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
            keys = {key: ("number",)}
            write_export(path, {key: translations(variants)}, keys)
            result = json.loads(GENERATOR["generate_catalog"](path, keys, {}))
        units = result["strings"][key]["localizations"]
        for original, native in GENERATOR["LOCALES"].items():
            with self.subTest(locale=native):
                pattern = units[native]["stringUnit"]["value"]
                self.assertEqual(pattern, variants[original])
                for count in (0, 1, 2):
                    self.assertIn(str(count), pattern.replace("%1$lld", str(count)))

    def test_preserves_exported_plural_substitutions_and_all_five_locales(self):
        cases = {
            "unreadCount": count_plural(1, "1 unread", "%1$lld unread"),
            "a11yChatsUnread": count_plural(1, "Chats, 1 unread", "Chats, %1$lld unread"),
            "a11yNamedUnread": count_plural(2, "%1$@, 1 unread", "%1$@, %2$lld unread"),
        }
        keys = {GENERATOR["PREFIX"] + suffix: GENERATOR["NEW_KEYS"][suffix] for suffix in cases}
        strings = {}
        for key in keys:
            english = cases[key.removeprefix(GENERATOR["PREFIX"])]
            other = english["substitutions"]["count"]["variations"]["plural"]["other"]["stringUnit"]["value"]
            strings[key] = translations(dict.fromkeys(GENERATOR["LOCALES"], other))
            strings[key]["localizations"]["en"] = english
        named_key = GENERATOR["PREFIX"] + "a11yNamedUnread"
        strings[named_key]["localizations"]["ja"]["stringUnit"]["value"] = "未読 %2$lld 件、%1$@"
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            write_export(path, strings, keys)
            result = json.loads(GENERATOR["generate_catalog"](path, keys, {}))
        for key in keys:
            with self.subTest(key=key):
                self.assertEqual(result["strings"][key]["localizations"], {
                    native: strings[key]["localizations"][original]
                    for original, native in GENERATOR["LOCALES"].items()
                })

    def test_rejects_wrong_plural_argument_and_incorrect_variant_format(self):
        key = GENERATOR["PREFIX"] + "a11yNamedUnread"
        keys = {key: ("string", "number")}
        localizations = translations(dict.fromkeys(GENERATOR["LOCALES"], "%1$@, %2$lld unread"))
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            for english, error in (
                (count_plural(1, "%1$@, 1 unread", "%1$@, %2$lld unread"), "plural argument"),
                (count_plural(2, "%2$@, 1 unread", "%1$@, %2$lld unread"), "plural one: incorrect format specifier"),
                (count_plural(2, "%1$@, 1 unread", "%1$@ unread"), "plural other: incorrect format specifier"),
            ):
                with self.subTest(error=error):
                    localizations["localizations"]["en"] = english
                    write_export(path, {key: localizations}, keys)
                    with self.assertRaisesRegex(ValueError, error):
                        GENERATOR["generate_catalog"](path, keys, {})

    def test_rejects_format_and_parameter_drift(self):
        key = GENERATOR["PREFIX"] + "unreadCount"
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            invalid = dict.fromkeys(GENERATOR["LOCALES"], "%@ unread")
            keys = {key: ("number",)}
            write_export(path, {key: translations(invalid)}, keys)
            with self.assertRaisesRegex(ValueError, "format specifier"):
                GENERATOR["generate_catalog"](path, keys, {})
            write_export(path, {key: translations(invalid)}, {key: ("string",)})
            with self.assertRaisesRegex(ValueError, "parameter contract"):
                GENERATOR["generate_catalog"](path, keys, {})

    def test_incomplete_new_pin_fails_with_placeholders_available(self):
        key = GENERATOR["PREFIX"] + "askAtum"
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            write_export(path, {}, {})
            with self.assertRaises(KeyError):
                GENERATOR["generate_catalog"](path, {key: ()}, {key: ("Ask Atum", "Hỏi Atum")})
