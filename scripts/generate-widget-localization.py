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
PRE_WAVE5A_MANIFESTS = {
    "3c4d3c70878aac6ce794e2bc51a524529884a694baa5fa5a2a3f318e35acc870",  # 44097055 pin (Wave 2A trimmed + Work graft keepKeys; lacks wave5a capture/widget copy)
    "8d69444574890aef6668c959516213e805bb8de35e4ed704142f0138289aff0b",  # 44097055 pin (Wave 2A trimmed; lacks wave5a capture/widget copy)
    "a4f343cf4bd5e76ddafafc715982008cb23ad1d54dd5866ed82da1bd44e86fdf",  # 44097055 pin (lacks wave5a capture/widget copy)
    "990c3095e5830b11eb2a35e896122d3fce611e8d59b281d118a719f7dd5940da",  # prior pin lacks capture copy
    "a97df6927098ff8b40cd040b1fc7dd2e513a63536c5cb134d0166e175e3d9780",  # r17
    "193b3c38c7f31af0b7084141215c2d67b23ebb3ea36d813a372bc4036fcb644d",  # reconciliation base
}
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
    "chatsDescription": (), "chatDisplayName": (), "chatDescription": (),
    "chooseChat": (), "allCaughtUp": (), "updatedAt": ("string",),
    "unreadCount": ("number",), "askAtum": (), "a11yChatsUnread": ("number",),
    "a11yChatUnread": (), "a11yNamedUnread": ("string", "number"),
}
KEYS = dict.fromkeys(REUSED, ()) | {PREFIX + key: kinds for key, kinds in NEW_KEYS.items()}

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
    "a11yNamedUnread": ("%1$@, %2$lld unread", "%1$@, %2$lld chưa đọc"),
}
FORMAT = {"number": "lld", "string": "@"}
FORMAT_TOKEN = re.compile(r"%(?:([1-9][0-9]*)\$)?(lld|@)|%")
PLURAL_CATEGORIES = {"zero", "one", "two", "few", "many", "other"}


def translated_value(localization, context):
    unit = localization["stringUnit"]
    value = unit["value"]
    if unit["state"] != "translated" or not value.strip():
        raise ValueError(f"{context}: missing translation")
    return value


def validate_format(value, kinds, context, optional_arg=None):
    tokens = FORMAT_TOKEN.findall(value)
    if all(not position for position, _ in tokens):
        tokens = [(str(index), specifier) for index, (_, specifier) in enumerate(tokens, 1)]
    expected = [(str(index), FORMAT[kind]) for index, kind in enumerate(kinds, 1)]
    if optional_arg is not None and len(tokens) == len(expected) - 1:
        del expected[optional_arg - 1]
    if sorted(tokens) != sorted(expected):
        raise ValueError(f"{context}: incorrect format specifier")


def validate_translation(localization, kinds, context):
    value = translated_value(localization, context)
    if "variations" in localization:
        raise ValueError(f"{context}: expected variations inside a substitution")
    if "substitutions" not in localization:
        validate_format(value, kinds, context)
        return

    # The export uses one numeric substitution for the entire plural message.
    substitutions = localization["substitutions"]
    selector = re.fullmatch(r"%#@(\w+)@", value)
    if not selector or set(substitutions) != {selector[1]}:
        raise ValueError(f"{context}: incorrect plural substitution")
    substitution = substitutions[selector[1]]
    arg_num = substitution.get("argNum")
    if (
        type(arg_num) is not int
        or not 1 <= arg_num <= len(kinds)
        or kinds[arg_num - 1] != "number"
        or substitution.get("formatSpecifier") != FORMAT["number"]
    ):
        raise ValueError(f"{context}: incorrect plural argument")

    variations = substitution.get("variations", {})
    plurals = variations.get("plural", {})
    if set(variations) != {"plural"} or "other" not in plurals or not plurals.keys() <= PLURAL_CATEGORIES:
        raise ValueError(f"{context}: incorrect plural variations")
    for category, variant in plurals.items():
        variant_context = f"{context} plural {category}"
        if set(variant) != {"stringUnit"}:
            raise ValueError(f"{variant_context}: expected a single string unit")
        count_placeholder = None if category == "other" else arg_num
        validate_format(translated_value(variant, variant_context), kinds, variant_context, count_placeholder)


def generate_catalog(vendor, keys, placeholders, output_key=lambda key: key):
    manifest_data = (vendor / "manifest.json").read_bytes()
    is_pre_wave = hashlib.sha256(manifest_data).hexdigest() in PRE_WAVE5A_MANIFESTS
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
    for key, kinds in sorted(keys.items()):
        if is_pre_wave and key not in catalog["strings"] and key in placeholders:
            source = "Temporary pre-import copy"
            localizations = {
                locale: {"stringUnit": {"state": "translated", "value": value}}
                for locale, value in zip(("en", "vi"), placeholders[key], strict=True)
            }
        else:
            source = "Generated from pinned phone copy"
            if tuple(parameter["kind"] for parameter in parameters[key]) != kinds:
                raise ValueError(f"{key}: incorrect parameter contract")
            localizations = {
                native: catalog["strings"][key]["localizations"][original]
                for original, native in LOCALES.items()
            }
        for locale, localization in localizations.items():
            validate_translation(localization, kinds, f"{key} ({locale})")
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
