import importlib.util
import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts/generate-info-plist-localization.py"
SPEC = importlib.util.spec_from_file_location("info_plist_localization", SCRIPT)
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(MODULE)


class InfoPlistLocalizationTests(unittest.TestCase):
    def test_generated_catalog_is_exact_projection_of_export(self):
        source = json.loads(MODULE.SOURCE.read_text())
        generated = json.loads(MODULE.OUTPUT.read_text())
        self.assertEqual(generated, MODULE.projected_catalog(source))
        self.assertEqual(
            set(generated["strings"][MODULE.PLIST_KEY]["localizations"]),
            {"en", "vi", "ja", "zh", "zh-Hant"},
        )

    def test_retired_speech_permission_is_ignored_even_in_older_exports(self):
        source = {
            "sourceLanguage": "vi",
            "strings": {
                MODULE.COPY_KEY: {"localizations": {}},
                "src.matrix.mobile-copy.mobilePhoneCopy.speechRecognitionUsage": {"localizations": {}},
                MODULE.MICROPHONE_COPY_KEY: {"localizations": {"vi": {}}},
            },
        }
        projected = MODULE.projected_catalog(source)
        self.assertEqual(
            set(projected["strings"]),
            # Face ID is always projected (export key or the pending table).
            {MODULE.PLIST_KEY, "NSMicrophoneUsageDescription", "NSFaceIDUsageDescription"},
        )

    def test_microphone_prompt_covers_voice_notes_in_every_locale(self):
        generated = json.loads(MODULE.OUTPUT.read_text())
        source = json.loads(MODULE.SOURCE.read_text())
        key = MODULE.MICROPHONE_COPY_KEY
        self.assertEqual(generated["strings"]["NSMicrophoneUsageDescription"], source["strings"][key])
        values = {locale: unit["stringUnit"]["value"]
                  for locale, unit in generated["strings"]["NSMicrophoneUsageDescription"]["localizations"].items()}
        self.assertEqual(set(values), {"en", "vi", "ja", "zh", "zh-Hant"})
        self.assertIn("voice notes", values["en"])
        plist = (ROOT / "ios/App/Info.plist").read_text()
        self.assertIn(f"<key>NSMicrophoneUsageDescription</key>\n\t<string>{values['vi']}</string>", plist)
        self.assertIn(f"NSMicrophoneUsageDescription: {values['vi']}", (ROOT / "ios/project.yml").read_text())

    def test_recording_only_permissions(self):
        for path in ("ios/App/Info.plist", "ios/project.yml"):
            with self.subTest(path=path):
                text = (ROOT / path).read_text()
                self.assertIn("NSMicrophoneUsageDescription", text)
                self.assertNotIn("NSSpeechRecognitionUsageDescription", text)


if __name__ == "__main__":
    unittest.main()
