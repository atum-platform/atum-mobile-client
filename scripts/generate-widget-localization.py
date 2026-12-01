#!/usr/bin/env python3
"""Project the WidgetKit copy from the pinned phone design export."""

import argparse
import hashlib
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
VENDOR = ROOT / "ios/Vendor/AtumDesign"
OUTPUT = ROOT / "ios/Widgets/WidgetLocalizable.xcstrings"
LOCALES = {"en": "en", "vi": "vi", "ja": "ja", "zh": "zh-Hans", "zh-Hant": "zh-Hant"}
PRE_WAVE5A_MANIFEST = "a97df6927098ff8b40cd040b1fc7dd2e513a63536c5cb134d0166e175e3d9780"
PREFIX = "shared.matrix-phone-widget-copy.copy."
REUSED = (
    "desktop.atum.roster.title",
    "src.matrix.roster-create-copy.copies.filterUnread",
    "desktop.atum.roster.signIn",
    "desktop.atum.account.signedOut",
    "desktop.atum.roster.assistant",
    "desktop.dm.noMessages",
)
NEW_KEYS = {
    "chatsDescription": None, "chatDisplayName": None, "chatDescription": None,
    "chooseChat": None, "allCaughtUp": None, "updatedAt": "string",
    "unreadCount": "number", "askAtum": None, "a11yChatsUnread": "number",
    "a11yChatUnread": None,
}
KEYS = dict.fromkeys(REUSED) | {PREFIX + key: kind for key, kind in NEW_KEYS.items()}

# Buildable placeholders on the current pin until the five-locale import lands.
PLACEHOLDERS = {
    "chatsDescription": ("See unread chats and open one with a tap.", "Xem các cuộc trò chuyện chưa đọc và mở bằng một chạm."),
    "chatDisplayName": ("Chat", "Trò chuyện"),
    "chatDescription": ("Keep one chat or assistant a tap away.", "Giữ một cuộc trò chuyện hoặc trợ lý trong tầm một chạm."),
    "chooseChat": ("Choose a chat", "Chọn cuộc trò chuyện"),
    "allCaughtUp": ("All caught up", "Đã đọc hết"),
    "updatedAt": ("Updated %1$@", "Cập nhật %1$@"),
    "unreadCount": ("%1$lld unread", "%1$lld chưa đọc"),
    "askAtum": ("Ask Atum", "Hỏi Atum"),
    "a11yChatsUnread": ("Chats, %1$lld unread", "Trò chuyện, %1$lld chưa đọc"),
    "a11yChatUnread": ("Chat, unread", "Trò chuyện, có tin chưa đọc"),
}
FORMAT = {"number": r"%(?:1\$)?lld", "string": r"%(?:1\$)?@"}


def generate_catalog(vendor, keys, placeholders, output_key=lambda key: key):
    manifest_data = (vendor / "manifest.json").read_bytes()
    is_pre_wave = hashlib.sha256(manifest_data).hexdigest() == PRE_WAVE5A_MANIFEST
    manifest = json.loads(manifest_data)
    if set(manifest["locales"]) != set(LOCALES):
        raise ValueError("Phone copy locale coverage differs")
    imported = {}
    for name in ("Localizable.xcstrings", "copy-contract.json"):
        data = (vendor / name).read_bytes()
        if hashlib.sha256(data).hexdigest() != manifest["files"][name]:
            raise ValueError(f"Imported copy digest differs: {name}")
        imported[name] = json.loads(data)

    catalog = imported["Localizable.xcstrings"]
    parameters = imported["copy-contract.json"]["parameters"]
    strings = {}
    for key, kind in sorted(keys.items()):
        if is_pre_wave and key not in catalog["strings"] and key in placeholders:
            source = "Temporary pre-import copy"
            localizations = {
                locale: {"stringUnit": {"state": "translated", "value": value}}
                for locale, value in zip(("en", "vi"), placeholders[key], strict=True)
            }
        else:
            source = "Generated from pinned phone copy"
            if [parameter["kind"] for parameter in parameters[key]] != ([kind] if kind else []):
                raise ValueError(f"{key}: incorrect parameter contract")
            localizations = {
                native: catalog["strings"][key]["localizations"][original]
                for original, native in LOCALES.items()
            }
        for locale, unit in localizations.items():
            value = unit["stringUnit"]["value"]
            if unit["stringUnit"]["state"] != "translated" or not value.strip():
                raise ValueError(f"{key} ({locale}): missing translation")
            tokens = re.findall(r"%(?:\d+\$)?(?:lld|@)|%", value)
            if (kind and (len(tokens) != 1 or not re.fullmatch(FORMAT[kind], tokens[0]))) or (not kind and tokens):
                raise ValueError(f"{key} ({locale}): incorrect format specifier")
            if "substitutions" in unit or "variations" in unit:
                raise ValueError(f"{key} ({locale}): expected a single string unit")
        strings[output_key(key)] = {"comment": f"{source}: {key}", "extractionState": "manual",
                                    "localizations": localizations}
    result = {"sourceLanguage": catalog["sourceLanguage"], "version": "1.0", "strings": strings}
    return (json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode()


def run_generator(description, output, generate):
    parser = argparse.ArgumentParser(description=description)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    data = generate()
    if args.check:
        if not output.is_file() or output.read_bytes() != data:
            raise SystemExit(f"Localization drift: {output.relative_to(ROOT)}")
        print(f"PASS · {output.relative_to(ROOT)}")
        return
    output.write_bytes(data)


def generate(vendor=VENDOR):
    return generate_catalog(vendor, KEYS, {PREFIX + key: values for key, values in PLACEHOLDERS.items()})


if __name__ == "__main__":
    run_generator(__doc__, OUTPUT, generate)
