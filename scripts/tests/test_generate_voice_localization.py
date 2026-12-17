import json
from pathlib import Path
import runpy
import tempfile
import unicodedata
import unittest

from test_generate_widget_localization import translations, write_export

GENERATOR = runpy.run_path(str(Path(__file__).resolve().parents[1] / "generate-voice-localization.py"))


class CaptureLocalizationTests(unittest.TestCase):
    def test_current_pin_has_all_intent_control_and_activity_keys(self):
        table = json.loads(GENERATOR["generate"]())["strings"]
        suffixes = {key.removeprefix("capture.") for key in table}
        self.assertEqual(suffixes, {
            "intent.title", "control.name", "la.recording", "la.tapToSend", "la.tapToSendUnlock",
            "la.stopSend", "la.saving", "la.sent", "la.sentDetail", "la.savedOnPhone",
            "la.originalAccountDetail", "la.sending", "la.sendingDetail", "la.needsAction", "la.needsActionDetail", "la.tooShort", "la.micBusy", "la.failed",
        })
        for entry in table.values():
            self.assertTrue({"en", "vi"} <= entry["localizations"].keys())
            self.assertNotIn("zh", entry["localizations"])

    def test_live_activity_status_copy_is_the_locked_copy(self):
        # REQ-VOICE-CAPTURE-VISUAL-STATUS-UX-01 (Neon, 2026-12-17): short status, no text wall.
        locked = {
            "capture.la.sending": ("Sending…", "Đang gửi…"),
            "capture.la.sendingDetail": ("Saved on iPhone", "Đã lưu trên iPhone"),
            "capture.la.needsAction": ("Couldn't send", "Chưa gửi được"),
            "capture.la.needsActionDetail": ("Tap to review", "Chạm để xem"),
        }
        generated = json.loads(GENERATOR["generate"]())["strings"]
        committed = json.loads(GENERATOR["OUTPUT"].read_text())["strings"]
        for table in (generated, committed):
            for key, (en, vi) in locked.items():
                localizations = table[key]["localizations"]
                self.assertEqual(localizations["en"]["stringUnit"]["value"], en, key)
                self.assertEqual(localizations["vi"]["stringUnit"]["value"], vi, key)
                self.assertTrue(unicodedata.is_normalized("NFC", vi), key)

    def test_import_replaces_stub_and_requires_every_locale(self):
        prefix = GENERATOR["PREFIX"]
        values = dict.fromkeys(("en", "vi", "ja", "zh", "zh-Hant"), "Fixture")
        keys = {prefix + suffix: () for suffix in GENERATOR["PLACEHOLDERS"]}
        strings = {key: translations(values) for key in keys}
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            write_export(path, strings, keys)
            table = json.loads(GENERATOR["generate"](path))["strings"]
            self.assertEqual(set(table["capture.la.stopSend"]["localizations"]),
                             {"en", "vi", "ja", "zh-Hans", "zh-Hant"})
            del strings[prefix + "intent.title"]["localizations"]["zh-Hant"]
            write_export(path, strings, keys)
            with self.assertRaises(KeyError):
                GENERATOR["generate"](path)

    def test_tampered_export_fails(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            write_export(path, {}, {})
            with (path / "Localizable.xcstrings").open("a") as handle:
                handle.write(" ")
            with self.assertRaisesRegex(ValueError, "digest differs"):
                GENERATOR["generate"](path)
