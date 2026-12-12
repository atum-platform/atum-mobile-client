#!/usr/bin/env python3
"""Scan a built AtumMobile bundle for App Review 2.5.19 terms before upload (REQ-ASC-2519).

  verify-app-review-bundle.py <AtumMobile.ipa | .xcarchive | AtumMobile.app> [--json out.json]
      [--baseline scripts/app-review-bundle-baseline.json] [--repo <checkout at the built commit>]
  verify-app-review-bundle.py <bundle> --write-baseline
      record the watch-list counts as the reviewed baseline (review the diff, then commit it)

Run it on the exact `.ipa` that will be uploaded; it is the upload gate. It
fails when:

- a hard-banned term (gift, payout, bank transfer, QR checkout labels, another
  app's onboarding, the `ph.gift` symbol, ...) appears anywhere outside the
  licence-attribution allowlist, in our code or resources;
- a watch-list term (recipient, wallet, checkout, ...) or a payment-page host
  appears more often than the committed baseline allows, per area;
- the expected app, extensions and resource bundles are not all present;
- the bundled String Catalog does not match the repository's vendored one
  (key count, no ship-policy key, manifest hash equal to atum-design.lock).

Third-party frameworks (`Frameworks/*`) are reported in their own section
against their own baseline, so an SDK update that brings a term is visible
without being mixed into our findings. Mach-O files are read with `strings -a`
plus a UTF-16LE pass; `.car` catalogues with `assetutil --info`; property
lists and `.strings` with `plutil`. Removal is the fix, never obfuscation.
"""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import unicodedata
import zipfile

ROOT = Path(__file__).resolve().parents[1]
BASELINE = ROOT / "scripts/app-review-bundle-baseline.json"
APP = "AtumMobile.app"
EXPECTED_BUNDLES = [
    APP,
    f"{APP}/PlugIns/AtumNotifications.appex",
    f"{APP}/PlugIns/AtumShare.appex",
    f"{APP}/PlugIns/AtumWidgets.appex",
    f"{APP}/AtumDesign_AtumDesign.bundle",
    f"{APP}/AtumDesign_AtumDrive.bundle",
]
CATALOG = f"{APP}/AtumDesign_AtumDesign.bundle/AtumDesign/Localizable.xcstrings"
MANIFEST = f"{APP}/AtumDesign_AtumDesign.bundle/AtumDesign/manifest.json"

HARD_BANNED = [
    "gift", "quà tặng", "ギフト", "礼物", "禮物", "payout", "khoản chi trả", "bank transfer",
    "chuyển khoản", "payment qr", "vietqr", "payos", "checkout page", "transfer note",
    "earn protons", "element x", "seller_payout", "save qr", "qr expires", "open checkout page",
    "account holder", "account number", "reward claims", "scan to download", "get element x", "ph.gift",
]
MAIN_EXECUTABLE = f"{APP}/AtumMobile"
# Our four executables (bundle path, expected CFBundleExecutable). Each
# extension statically links AtumChat, so each one carries
# LinkPolicy.purchaseHosts in plain text: a denylist that keeps third-party
# payment pages from opening (App Review 3.1.1).
OUR_EXECUTABLE_BUNDLES = (
    (APP, "AtumMobile"),
    (f"{APP}/PlugIns/AtumNotifications.appex", "AtumNotifications"),
    (f"{APP}/PlugIns/AtumShare.appex", "AtumShare"),
    (f"{APP}/PlugIns/AtumWidgets.appex", "AtumWidgets"),
)
OUR_EXECUTABLES = tuple(f"{bundle}/{name}" for bundle, name in OUR_EXECUTABLE_BUNDLES)
EXECUTABLE_ALLOW_TERMS = frozenset({"payos", "vietqr"})
# Licence attribution names the upstream Matrix client; it is not a feature.
LICENCE_ALLOW = frozenset({
    (f"{APP}/NOTICE", "element x"),
    (f"{APP}/ThirdPartyLicences.json", "element x"),
    (f"{APP}/PlugIns/AtumNotifications.appex/ElementX-NSE.md", "element x"),
})
ALLOW = {(executable, term) for executable in OUR_EXECUTABLES for term in EXECUTABLE_ALLOW_TERMS} | set(LICENCE_ALLOW)
WATCH = ["recipient", "wallet", "checkout", "reward", "withdraw", "seller", "coin",
         "payos.vn", "vietqr.io", "vietqr.net", "stripe.com", "stripe.network", "paypal.com", "paypal.me",
         "paddle.com", "lemonsqueezy.com", "momo.vn", "zalopay.vn", "vnpay.vn", "vnpayment.vn"]
PAYMENT_HOSTS = WATCH[7:]
# REQ-APPLE-INTEGRATIONS-01 Wave 3 (audit F4 §3.3, plan §7.2 P1-5): an app
# that links EventKit or Contacts needs these purpose strings in the shipped
# Info.plist even while the feature is off. Archives from before S4m (v1.0.12
# and earlier) link neither and declare none, so the rule does not apply to
# them. Linking is read from the executables' bytes (the dylib load-command
# paths), so it cannot be skipped by dropping the keys from an S4u archive.
APPLE_PURPOSE_KEYS = ("NSCalendarsFullAccessUsageDescription", "NSRemindersFullAccessUsageDescription",
                      "NSContactsUsageDescription")
APPLE_SOURCE_FRAMEWORKS = (b"/System/Library/Frameworks/EventKit.framework/",
                           b"/System/Library/Frameworks/Contacts.framework/",
                           b"/System/Library/Frameworks/ContactsUI.framework/")
PLIST_SUFFIXES = {".plist", ".strings", ".stringsdict", ".loctable"}
MACHO_MAGIC = {b"\xfe\xed\xfa\xce", b"\xce\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xcf\xfa\xed\xfe",
               b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"}


class Failure(Exception):
    pass


def fold(text):
    return unicodedata.normalize("NFC", text).casefold()


def run(*command):
    result = subprocess.run(command, capture_output=True)
    if result.returncode:
        raise Failure(f"{command[0]} failed on {command[-1]}")
    return result.stdout


def locate_app(path, workdir):
    """The `AtumMobile.app` directory inside an `.ipa`, `.xcarchive` or as given."""
    if path.is_file() and path.suffix == ".ipa":
        with zipfile.ZipFile(path) as archive:
            for member in archive.infolist():
                name = Path(member.filename)
                if name.is_absolute() or ".." in name.parts:
                    raise Failure("Unsafe path in the IPA")
            archive.extractall(workdir)
        found = list(workdir.glob(f"Payload/{APP}"))
    elif path.suffix == ".xcarchive":
        found = list(path.glob(f"Products/Applications/{APP}"))
    else:
        found = [path] if path.name == APP and path.is_dir() else []
    if len(found) != 1:
        raise Failure(f"Expected exactly one {APP}")
    return found[0]


def texts_for(path):
    """Readable text views of one bundled file."""
    data = path.read_bytes()
    if data[:4] in MACHO_MAGIC:
        texts = [run("strings", "-a", str(path)).decode("utf-8", "replace")]
        # UTF-16LE literals (Swift stores some non-ASCII strings this way).
        texts.append(" ".join(m.decode("utf-16-le", "replace") for m in re.findall(rb"(?:[\x20-\x7e]\x00){4,}", data)))
        texts.append(data.decode("utf-8", "replace"))  # raw UTF-8 for non-ASCII literals
        return texts
    if path.suffix == ".car":
        return [run("assetutil", "--info", str(path)).decode("utf-8", "replace")]
    if path.suffix in PLIST_SUFFIXES:
        xml_bytes = run("plutil", "-convert", "xml1", "-o", "-", str(path))
        try:
            value = plistlib.loads(xml_bytes)
        except Exception as error:
            raise Failure(f"could not decode {path.name}: {error}") from error
        return [json.dumps(value, ensure_ascii=False, default=str)]
    text = data.decode("utf-8", "replace")
    if path.suffix in {".json", ".xcstrings"}:
        try:
            text += "\n" + json.dumps(json.loads(data), ensure_ascii=False)
        except ValueError:
            pass
    return [text]


def area(relative):
    return "frameworks" if "/Frameworks/" in f"/{relative}" else "ours"


def validated_executables(app):
    """Subset of OUR_EXECUTABLES confirmed as Mach-O binaries declared by each bundle's Info.plist."""
    base = app.parent
    valid = set()
    for bundle_rel, expected_name in OUR_EXECUTABLE_BUNDLES:
        bundle_dir = base / bundle_rel
        info_plist = bundle_dir / "Info.plist"
        executable = bundle_dir / expected_name
        if not info_plist.is_file() or info_plist.is_symlink():
            continue
        if not executable.is_file() or executable.is_symlink():
            continue
        try:
            with info_plist.open("rb") as handle:
                plist = plistlib.load(handle)
        except Exception:
            continue
        if plist.get("CFBundleExecutable") != expected_name:
            continue
        with executable.open("rb") as handle:
            magic = handle.read(4)
        if magic in MACHO_MAGIC:
            valid.add(f"{bundle_rel}/{expected_name}")
    return valid


def scan(app, executables=None):
    """Hard-banned hits and watch counts per area, per file."""
    hard, watch = [], {"ours": {}, "frameworks": {}}
    base = app.parent
    valid_executables = validated_executables(app) if executables is None else set(executables)
    for path in sorted(p for p in app.rglob("*") if p.is_file() and not p.is_symlink()):
        relative = path.relative_to(base).as_posix()
        if "/_CodeSignature/" in f"/{relative}" or path.name == "embedded.mobileprovision":
            continue
        folded = fold("\n".join(texts_for(path)))
        for term in HARD_BANNED:
            allowed = ((relative, term) in LICENCE_ALLOW
                       or (relative in valid_executables and term in EXECUTABLE_ALLOW_TERMS))
            if fold(term) in folded and not allowed:
                hard.append({"area": area(relative), "file": relative, "term": term})
        for term in WATCH:
            count = folded.count(term)
            if count:
                bucket = watch[area(relative)].setdefault(term, {})
                bucket[relative] = bucket.get(relative, 0) + count
    return hard, watch


def compare(watch, baseline, executables=()):
    failures, notes = [], []
    if not baseline.get("established"):
        return ["the watch-list baseline is not established yet: run --write-baseline on this build, "
                "review the counts, commit scripts/app-review-bundle-baseline.json, and run again"], []
    for section in ("ours", "frameworks"):
        allowed = baseline.get(section, {})
        for term, files in sorted(watch[section].items()):
            total = sum(files.values())
            limit = allowed.get(term, 0)
            if total > limit:
                failures.append(f"{section}: '{term}' x{total} exceeds the baseline x{limit}: {sorted(files)[:5]}")
        for term, limit in sorted(allowed.items()):
            total = sum(watch[section].get(term, {}).values())
            if total < limit:
                notes.append(f"{section}: '{term}' x{total} is under the baseline x{limit}; refresh the baseline")
    allowed_executables = set(executables)
    for host in PAYMENT_HOSTS:
        outside = sorted(f for section in ("ours", "frameworks")
                         for f in watch[section].get(host, {}) if f not in allowed_executables)
        if outside:
            failures.append(f"payment host '{host}' outside our validated executables: {outside[:5]}")
    return failures, notes


def catalog_proof(app, repo):
    failures = []
    built_catalog = app.parent / CATALOG
    built_manifest = app.parent / MANIFEST
    if not built_catalog.is_file() or not built_manifest.is_file():
        return ["String Catalog or manifest missing from AtumDesign_AtumDesign.bundle"]
    built = json.loads(built_catalog.read_bytes())["strings"]
    vendor = json.loads((repo / "ios/Vendor/AtumDesign/Localizable.xcstrings").read_bytes())["strings"]
    if set(built) != set(vendor):
        failures.append(f"bundled catalog has {len(built)} keys; the repository has {len(vendor)}")
    built_manifest_bytes = built_manifest.read_bytes()
    lock = json.loads((repo / "atum-design.lock").read_bytes())
    if hashlib.sha256(built_manifest_bytes).hexdigest() != lock.get("manifestSha256"):
        failures.append("bundled manifest.json does not match atum-design.lock")
    manifest = json.loads(built_manifest_bytes)
    manifest_files = manifest.get("files")
    if not isinstance(manifest_files, dict) or not manifest_files:
        failures.append("bundled manifest.json is missing its files hash map")
    else:
        for required in ("Localizable.xcstrings", "copy-contract.json"):
            if required not in manifest_files:
                failures.append(f"bundled manifest.json is missing required entry {required}")
        bundle_root = built_manifest.parent
        for rel_path, expected_sha in sorted(manifest_files.items()):
            rel = Path(rel_path)
            if rel.is_absolute() or ".." in rel.parts:
                failures.append(f"unsafe path in bundled manifest.json: {rel_path}")
                continue
            bundled_file = bundle_root / rel
            if not bundled_file.is_file():
                failures.append(f"bundled manifest entry missing: {rel_path}")
            elif hashlib.sha256(bundled_file.read_bytes()).hexdigest() != expected_sha:
                failures.append(f"bundled {rel_path} does not match manifest.json sha256")
    policy = json.loads((repo / "scripts/design-ship-policy.json").read_bytes())
    keep = set(policy["keepKeys"])
    shipped_policy_keys = sorted(
        key for key in built if key not in keep and (
            key in policy["dropKeys"] or key in policy["renameKeys"]
            or any(key.startswith(p) for p in policy["dropKeyPrefixes"])
            or any(key == ns or key.startswith(ns + ".") for ns in policy["dropNamespaces"])))
    if shipped_policy_keys:
        failures.append(f"ship-policy keys in the bundle: {shipped_policy_keys[:5]}")
    return failures


def links_apple_sources(app):
    """Whether any Mach-O binary in the app bundle (app, extensions, or embedded
    frameworks) links EventKit, Contacts, or ContactsUI (S4m and later)."""
    for path in sorted(app.rglob("*")):
        if path.is_symlink() or not path.is_file():
            continue
        with path.open("rb") as handle:
            head = handle.read(4)
        if head not in MACHO_MAGIC:
            continue
        raw = path.read_bytes()
        if any(framework in raw for framework in APPLE_SOURCE_FRAMEWORKS):
            return True
    return False


def purpose_strings(app):
    """(required, failures): the three Apple purpose strings are required once the
    app links EventKit or Contacts, or declares any one of them; then each must
    be present and non-empty."""
    with (app / "Info.plist").open("rb") as handle:
        plist = plistlib.load(handle)
    required = links_apple_sources(app) or any(key in plist for key in APPLE_PURPOSE_KEYS)
    if not required:
        return False, []
    return True, [f"Info.plist purpose string missing or empty: {key}" for key in APPLE_PURPOSE_KEYS
                  if not isinstance(plist.get(key), str) or not plist[key].strip()]


def info(app):
    with (app / "Info.plist").open("rb") as handle:
        plist = plistlib.load(handle)
    return plist.get("CFBundleShortVersionString"), plist.get("CFBundleVersion")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("bundle", type=Path)
    parser.add_argument("--json", type=Path)
    parser.add_argument("--baseline", type=Path, default=BASELINE)
    parser.add_argument("--repo", type=Path, default=ROOT)
    parser.add_argument("--write-baseline", action="store_true")
    args = parser.parse_args()
    for tool in ("strings", "assetutil", "plutil"):
        if shutil.which(tool) is None:
            raise Failure(f"{tool} is required (run on macOS with Xcode command line tools)")
    baseline = json.loads(args.baseline.read_bytes())
    with tempfile.TemporaryDirectory(prefix="app-review-bundle-") as temporary:
        app = locate_app(args.bundle.resolve(), Path(temporary))
        missing = [b for b in EXPECTED_BUNDLES if not (app.parent / b).is_dir()]
        executables = validated_executables(app)
        hard, watch = scan(app, executables)
        if args.write_baseline:
            framework_hits = [{"file": h["file"], "term": h["term"]} for h in hard if h["area"] == "frameworks"]
            recorded = {"schemaVersion": 1, "established": True, "comment": baseline.get("comment", ""),
                        "ours": {t: sum(f.values()) for t, f in sorted(watch["ours"].items())},
                        "frameworks": {t: sum(f.values()) for t, f in sorted(watch["frameworks"].items())},
                        "frameworksHardBanned": sorted(framework_hits, key=lambda h: (h["file"], h["term"]))}
            args.baseline.write_text(json.dumps(recorded, ensure_ascii=False, indent=2, sort_keys=True) + "\n")
            print(f"Wrote {args.baseline}; review the counts before committing it")
            baseline = json.loads(args.baseline.read_bytes())
        failures, notes = compare(watch, baseline, executables)
        failures += [f"missing bundle: {b}" for b in missing]
        failures += [f"hard-banned '{h['term']}' in {h['file']}" for h in hard if h["area"] == "ours"]
        framework_hard = [h for h in hard if h["area"] == "frameworks"]
        allowed_framework = {(h["file"], h["term"]) for h in baseline.get("frameworksHardBanned", [])}
        failures += [f"third-party hard-banned '{h['term']}' in {h['file']} (not in the reviewed baseline)"
                     for h in framework_hard if (h["file"], h["term"]) not in allowed_framework]
        failures += catalog_proof(app, args.repo.resolve())
        purpose_required, purpose = purpose_strings(app)
        failures += purpose
        version, build = info(app)
    digest = hashlib.sha256(args.bundle.read_bytes()).hexdigest() if args.bundle.is_file() else None
    report = {"bundle": args.bundle.name, "sha256": digest, "version": version, "build": build,
              "missingBundles": missing, "hardBanned": hard, "watch": watch,
              "failures": failures, "notes": notes, "pass": not failures}
    if args.json:
        args.json.write_text(json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n")
    print(f"{args.bundle.name}  version {version} ({build})  sha256 {digest or '-'}")
    print(f"{'check':<44} result")
    print(f"{'expected bundles (6)':<44} {'PASS' if not missing else 'FAIL ' + ', '.join(missing)}")
    purpose_result = ("FAIL" if purpose else "PASS") if purpose_required else "n/a (no EventKit or Contacts)"
    print(f"{'Apple purpose strings (3)':<44} {purpose_result}")
    ours = [h for h in hard if h["area"] == "ours"]
    print(f"{'hard-banned terms, our code and resources':<44} {len(ours)}")
    print(f"{'hard-banned terms, third-party frameworks':<44} {len(framework_hard)}")
    for section in ("ours", "frameworks"):
        counts = ", ".join(f"{t} x{sum(f.values())}" for t, f in sorted(watch[section].items())) or "none"
        print(f"{'watch list, ' + section:<44} {counts}")
    for note in notes:
        print(f"note: {note}")
    for failure in failures:
        print(f"FAIL: {failure}")
    print("PASS" if not failures else "FAIL")
    return 0 if not failures else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (Failure, OSError, ValueError, zipfile.BadZipFile) as error:
        sys.exit(f"App Review bundle check failed: {error}")
