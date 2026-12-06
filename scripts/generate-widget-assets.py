#!/usr/bin/env python3
"""Project the effective phone palette and Phosphor symbols into Widgets."""

import argparse
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
VENDOR = ROOT / "ios/Vendor/AtumDesign"
PHOSPHOR = ROOT / "ios/App/Assets.xcassets/Phosphor"
OUTPUT = ROOT / "ios/Widgets/Assets.xcassets"
COLORS = {
    "WidgetCell": ("cell", "surface"),
    "WidgetInk": ("ink", "ink"),
    "WidgetOnInk": ("onInk", "on-ink"),
    "WidgetMuted": ("muted", "ink-3"),
    "WidgetDanger": ("danger", "danger"),
    "WidgetOnDanger": ("onDanger", None),
    "WidgetSeparator": ("ink", "ink"),
}
SYMBOLS = ("ph.chats-circle", "ph.chat-circle", "ph.microphone", "ph.check", "ph.clock")
INFO = {"author": "xcode", "version": 1}
COMPONENTS = ("red", "green", "blue", "alpha")


def json_bytes(value):
    return (json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode()


def resolve_color(kit, legacy, scheme, role, kit_role):
    # Keep the mapping in sync with AtumKitLegacyRoles and LiveDesign.color.
    if kit_role is not None and kit_role in kit[scheme]:
        return kit[scheme][kit_role], f"AtumKit.{kit_role}"
    return legacy[scheme][role], f"phone-design.{role}"


def generate(vendor=VENDOR, phosphor=PHOSPHOR, report=print):
    kit = json.loads((vendor / "atum-kit-tokens.json").read_bytes())
    legacy = json.loads((vendor / "phone-design.json").read_bytes())
    assets = {Path(folder, "Contents.json"): json_bytes({"info": INFO})
              for folder in ("", "WidgetColors", "Phosphor")}
    for name, (role, kit_role) in COLORS.items():
        variants = []
        for scheme in ("light", "dark"):
            color, source = resolve_color(kit, legacy, scheme, role, kit_role)
            report(f"{name} {scheme}: {source}")
            components = {key: color[key] for key in COMPONENTS}
            if name == "WidgetSeparator":
                components["alpha"] = 0.08 if scheme == "light" else 0.12
            if not all(0 <= value <= 1 for value in components.values()):
                raise ValueError(f"{name} {scheme}: invalid sRGB components")
            variant = {"idiom": "universal", "color": {
                "color-space": "srgb",
                "components": {key: f"{value:.6f}" for key, value in components.items()},
            }}
            if scheme == "dark":
                variant["appearances"] = [{"appearance": "luminosity", "value": "dark"}]
            variants.append(variant)
        assets[Path("WidgetColors", name + ".colorset", "Contents.json")] = json_bytes(
            {"info": INFO, "colors": variants}
        )
    # The source contains hand-curated symbol metadata. Copy each member verbatim.
    for name in SYMBOLS:
        symbol = phosphor / (name + ".symbolset")
        contents = json.loads((symbol / "Contents.json").read_bytes())
        if not contents["symbols"]:
            raise ValueError(f"{symbol}: missing symbol")
        for entry in contents["symbols"]:
            if not (symbol / entry["filename"]).is_file():
                raise ValueError(f"{symbol}: missing {entry['filename']}")
        for file in symbol.rglob("*"):
            if file.is_file():
                assets[Path("Phosphor") / file.relative_to(phosphor)] = file.read_bytes()
    return assets


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    assets = generate()
    if args.check:
        actual = {file.relative_to(OUTPUT) for file in OUTPUT.rglob("*") if file.is_file()}
        changed = sorted(path for path in actual | assets.keys()
                         if path not in actual or path not in assets or (OUTPUT / path).read_bytes() != assets[path])
        if changed:
            raise SystemExit("Widget asset drift:\n" + "\n".join(str(path) for path in changed))
        print(f"PASS · {len(COLORS)} colors and {len(SYMBOLS)} symbols")
        return
    for relative, data in assets.items():
        path = OUTPUT / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)


if __name__ == "__main__":
    main()
