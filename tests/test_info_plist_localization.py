import importlib.util
import json
from pathlib import Path
import re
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

    def test_dictation_permission_strings_are_projected_once_exported(self):
        source = {
            "sourceLanguage": "vi",
            "strings": {
                MODULE.COPY_KEY: {"localizations": {}},
                MODULE.PENDING_COPY_KEYS["NSMicrophoneUsageDescription"]: {"localizations": {"vi": {}}},
            },
        }
        projected = MODULE.projected_catalog(source)
        self.assertEqual(
            set(projected["strings"]),
            # Face ID, the camera, and the three Apple sources are always
            # projected (export key or the pending table).
            {MODULE.PLIST_KEY, "NSMicrophoneUsageDescription", "NSFaceIDUsageDescription",
             "NSCameraUsageDescription", *MODULE.APPLE_PENDING},
        )

    def test_microphone_prompt_covers_voice_notes_in_every_locale(self):
        # Wave 4r (desktop c0db677f): the one mic prompt names dictation and
        # voice notes; the plist's base (vi) text is the export's vi value.
        generated = json.loads(MODULE.OUTPUT.read_text())
        source = json.loads(MODULE.SOURCE.read_text())
        key = MODULE.PENDING_COPY_KEYS["NSMicrophoneUsageDescription"]
        self.assertEqual(generated["strings"]["NSMicrophoneUsageDescription"], source["strings"][key])
        values = {locale: unit["stringUnit"]["value"]
                  for locale, unit in generated["strings"]["NSMicrophoneUsageDescription"]["localizations"].items()}
        self.assertEqual(set(values), {"en", "vi", "ja", "zh", "zh-Hant"})
        self.assertIn("voice notes", values["en"])
        plist = (ROOT / "ios/App/Info.plist").read_text()
        self.assertIn(f"<key>NSMicrophoneUsageDescription</key>\n\t<string>{values['vi']}</string>", plist)
        self.assertIn(f"NSMicrophoneUsageDescription: {values['vi']}", (ROOT / "ios/project.yml").read_text())

    def test_apple_sources_purpose_strings_are_the_locked_c0_copy(self):
        # REQ-APPLE-INTEGRATIONS-01 Wave 3: Neon's C0 section A, five locales,
        # the plist's base (vi) text equal to the projected vi value, and the
        # same table as AppleSourcesPendingCopy.purposeStrings.
        generated = json.loads(MODULE.OUTPUT.read_text())
        plist = (ROOT / "ios/App/Info.plist").read_text()
        project = (ROOT / "ios/project.yml").read_text()
        swift = (ROOT / "ios/Sources/AtumChat/AppleSourcesPendingCopy.swift").read_text()
        self.assertEqual(set(MODULE.APPLE_PENDING), {"NSCalendarsFullAccessUsageDescription",
                                                     "NSRemindersFullAccessUsageDescription",
                                                     "NSContactsUsageDescription"})
        self.assertEqual(len(generated["strings"]), 8)
        for plist_key, (copy_key, pending) in MODULE.APPLE_PENDING.items():
            self.assertTrue(copy_key.startswith("src.matrix.mobile-copy.mobilePhoneCopy."))
            values = {locale: unit["stringUnit"]["value"]
                      for locale, unit in generated["strings"][plist_key]["localizations"].items()}
            self.assertEqual(values, pending)
            self.assertEqual(set(values), {"en", "vi", "ja", "zh", "zh-Hant"})
            self.assertIn(f"<key>{plist_key}</key>\n\t<string>{values['vi']}</string>", plist)
            self.assertIn(f"{plist_key}: {values['vi']}", project)
            for value in values.values():
                self.assertIn(f'"{value}"', swift)

    def test_info_plist_declares_dictation_permissions(self):
        plist = (ROOT / "ios/App/Info.plist").read_text()
        for key in ("NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription"):
            self.assertIn(f"<key>{key}</key>", plist)

    def test_camera_prompt_is_the_locked_drive_scan_copy_in_every_locale(self):
        # RD-9: Scan document needs the camera. Five locales in the catalog,
        # the base (vi) text in Info.plist and project.yml, and the pending
        # table equal to the app's locked Swift table byte for byte.
        generated = json.loads(MODULE.OUTPUT.read_text())
        values = {locale: unit["stringUnit"]["value"]
                  for locale, unit in generated["strings"]["NSCameraUsageDescription"]["localizations"].items()}
        self.assertEqual(set(values), {"en", "vi", "ja", "zh", "zh-Hant"})
        source = json.loads(MODULE.SOURCE.read_text())
        if MODULE.CAMERA_COPY_KEY not in source["strings"]:
            self.assertEqual(values, MODULE.CAMERA_PENDING)
        swift = (ROOT / "ios/Sources/AtumNativeAPI/DriveCreatePendingCopy.swift").read_text()
        tables = re.findall(r'"(en|vi|ja|zh|zh-Hant)": \[(.*?)\n        \]', swift, re.S)
        swift_values = {locale: re.search(r'\.cameraUsage: "([^"]*)"', body)[1] for locale, body in tables}
        self.assertEqual(swift_values, MODULE.CAMERA_PENDING)
        plist = (ROOT / "ios/App/Info.plist").read_text()
        self.assertIn(f"<key>NSCameraUsageDescription</key>\n\t<string>{values['vi']}</string>", plist)
        self.assertIn(f"NSCameraUsageDescription: {values['vi']}", (ROOT / "ios/project.yml").read_text())


if __name__ == "__main__":
    unittest.main()
