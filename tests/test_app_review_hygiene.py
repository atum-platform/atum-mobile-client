"""App Review 2.5.19 hygiene guard (REQ-ASC-2519-REJECT-01). Standard library only.

The 1.0 build was rejected for "hidden features": the app bundled desktop copy
(gift, bank transfer and QR checkout, payout, another app's onboarding) and a few
code values the phone never used. They were removed, never obfuscated. These
rules keep them out of the shipped sources and resources:

1. Hard-banned terms in shipped resources (catalogs, notices, licences).
2. Hard-banned tokens in shipped Swift (Release-compiled sources only).
3. Store vocabulary: no "recipient" in the Store screens or copy-key names.
4. Payment-page hosts live only in LinkPolicy, as the reviewed denylist.
5. The design ship policy is applied and no shipped Swift composes a dropped key.
6. No `gift` Phosphor symbol in any asset catalogue or the generated map.
7. Every copy override is complete and present in the vendored catalog.
8. Self-test: each rule reports a synthetic violation.

The built `.ipa` is checked separately by `scripts/verify-app-review-bundle.py`.
"""

from fnmatch import fnmatch
import importlib.util
from pathlib import Path
import json
import re
import shutil
import sys
import tempfile
import unicodedata
import unittest


ROOT = Path(__file__).resolve().parents[1]
VENDOR = ROOT / "ios/Vendor/AtumDesign"
POLICY = ROOT / "scripts/design-ship-policy.json"
LINK_POLICY = "ios/Sources/AtumChat/LinkPolicy.swift"
LOCALES = {"en", "vi", "ja", "zh", "zh-Hant"}

RESOURCE_ROOTS = [
    "ios/Vendor/AtumDesign", "ios/Sources/AtumChat/Resources",
    "ios/Sources/AtumNativeAPI/Resources", "ios/Sources/AtumDrive/Resources",
    "ios/App/PushLocalizations",
    "ios/App/InfoPlist.xcstrings", "ios/Widgets/WidgetLocalizable.xcstrings",
    "ios/Share/ShareLocalizable.xcstrings", "ios/Shared/AtumIntents/CaptureLocalizable.xcstrings",
    "ios/App/Resources", "ios/Vendor/Notices",
]
RESOURCE_TERMS = [
    "gift", "quà tặng", "ギフト", "礼物", "禮物", "payout", "khoản chi trả", "bank transfer",
    "chuyển khoản", "payment qr", "vietqr", "payos", "checkout page", "transfer note",
    "earn protons", "element x",
]
# Licence attribution names the upstream project; it is not a feature.
RESOURCE_ALLOW = {
    ("ios/App/Resources/NOTICE", "element x"),
    ("ios/App/Resources/ThirdPartyLicences.json", "element x"),
    ("ios/Vendor/Notices/ElementX-NSE.md", "element x"),
}

SWIFT_ROOTS = ["ios/App", "ios/Sources", "ios/Notifications", "ios/Share", "ios/Widgets", "ios/Shared"]
# Anywhere in the file, comments included (the acceptance grep is this strict).
SWIFT_TERMS = ["gift", "payout", "seller_payout"]
# In code only: comments credit the Matrix client or explain the LinkPolicy denylist.
SWIFT_CODE_TERMS = ["element x", "bank transfer", "payment qr"]

PAYMENT_TERMS = ["payos", "vietqr", "stripe", "paypal", "paddle", "lemonsqueezy", "momo.vn", "zalopay", "vnpay"]
REVIEWED_PURCHASE_HOSTS = {
    "payos.vn", "vietqr.io", "vietqr.net",
    "checkout.stripe.com", "buy.stripe.com", "billing.stripe.com", "invoice.stripe.com",
    "js.stripe.com", "m.stripe.network",
    "paypal.com", "paypal.me",
    "checkout.paddle.com", "buy.paddle.com", "lemonsqueezy.com",
    "momo.vn", "zalopay.vn", "vnpay.vn", "vnpayment.vn",
}

KEY_LITERAL = re.compile(r'"((?:desktop|src|shared)\.[A-Za-z0-9_.\-=]*)"')
STRING_LITERAL = re.compile(r'"([^"\\\n]*)"')


def fold(text):
    return unicodedata.normalize("NFC", text).casefold()


def read_text(path):
    data = path.read_bytes()
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        return None  # Fonts and images: the IPA check scans their bytes.
    if path.suffix in {".json", ".xcstrings"}:
        # Unescape \\u sequences so non-Latin terms are seen.
        text += "\n" + json.dumps(json.loads(text), ensure_ascii=False)
    return text


def files_under(root, relatives):
    for relative in relatives:
        path = root / relative
        candidates = [path] if path.is_file() else sorted(p for p in path.rglob("*") if p.is_file())
        for candidate in candidates:
            yield candidate.relative_to(root).as_posix(), candidate


def resource_texts(root=ROOT):
    texts = {}
    for relative, path in files_under(root, RESOURCE_ROOTS):
        text = read_text(path)
        if text is not None:
            texts[relative] = text
    return texts


def release_excludes(root=ROOT):
    """`EXCLUDED_SOURCE_FILE_NAMES` of the app's Release configuration."""
    text = (root / "ios/project.yml").read_text()
    block = text.split("EXCLUDED_SOURCE_FILE_NAMES:", 1)[1]
    names = []
    for line in block.splitlines()[1:]:
        match = re.fullmatch(r"\s*-\s*(\S+)\s*", line)
        if not match:
            break
        if not match.group(1).startswith("$("):
            names.append(match.group(1))
    return names


def is_shipped_swift(relative, excludes):
    parts = relative.split("/")
    if "AtumPrototype" in parts or "Debug" in parts or "Scripted" in parts:
        return False
    return not any(fnmatch(parts[-1], pattern) for pattern in excludes + ["Scripted*.swift"])


def shipped_swift(root=ROOT):
    excludes = release_excludes(root)
    return {relative: path.read_text() for relative, path in files_under(root, SWIFT_ROOTS)
            if relative.endswith(".swift") and is_shipped_swift(relative, excludes)}


def strip_comments(source):
    """Swift source without `//` and (nested) `/* */` comments; string literals kept."""
    out, i, n = [], 0, len(source)
    while i < n:
        if source.startswith('"""', i):
            end = source.find('"""', i + 3)
            end = n if end < 0 else end + 3
            out.append(source[i:end]); i = end
        elif source[i] == '"':
            j = i + 1
            while j < n and source[j] not in '"\n':
                j += 2 if source[j] == "\\" else 1
            out.append(source[i:j + 1]); i = j + 1
        elif source.startswith("//", i):
            end = source.find("\n", i)
            i = n if end < 0 else end
        elif source.startswith("/*", i):
            depth, j = 1, i + 2
            while j < n and depth:
                if source.startswith("/*", j):
                    depth, j = depth + 1, j + 2
                elif source.startswith("*/", j):
                    depth, j = depth - 1, j + 2
                else:
                    j += 1
            out.append(" "); i = j
        else:
            out.append(source[i]); i += 1
    return "".join(out)


# MARK: Rules. Each returns a sorted list of violations; empty means clean.

def rule_resource_terms(texts):
    hits = []
    for relative, text in texts.items():
        folded = fold(text)
        for term in RESOURCE_TERMS:
            if fold(term) in folded and (relative, term) not in RESOURCE_ALLOW:
                hits.append(f"{relative}: {term}")
    return sorted(hits)


def rule_swift_terms(sources):
    hits = []
    for relative, text in sources.items():
        folded, code = fold(text), fold(strip_comments(text))
        hits += [f"{relative}: {term}" for term in SWIFT_TERMS if term in folded]
        hits += [f"{relative}: {term}" for term in SWIFT_CODE_TERMS if term in code]
    return sorted(hits)


def rule_store_vocabulary(store_sources, copy_keys):
    hits = [f"{relative}: recipient" for relative, text in store_sources.items() if "recipient" in fold(text)]
    hits += [f"copy key: {key}" for key in copy_keys if "storerecipient" in key.casefold()]
    return sorted(hits)


def purchase_hosts(link_policy):
    block = link_policy.split("public static let purchaseHosts: Set<String> = [", 1)[1].split("]", 1)[0]
    return set(STRING_LITERAL.findall(strip_comments(block)))


def rule_payment_hosts(sources):
    hits = [f"{relative}: {term}" for relative, text in sources.items() if relative != LINK_POLICY
            for term in PAYMENT_TERMS if term in fold(text)]
    if LINK_POLICY not in sources:
        hits.append(f"{LINK_POLICY}: missing")
    elif purchase_hosts(sources[LINK_POLICY]) != REVIEWED_PURCHASE_HOSTS:
        hits.append(f"{LINK_POLICY}: purchaseHosts differs from the reviewed set; update this test with the review")
    return sorted(hits)


def _prefixes(key):
    parts = key.split(".")
    return [".".join(parts[:i]) + "." for i in range(1, len(parts))]


def rule_policy(policy, vendor_keys, sources):
    """No policy-matched key is pinned; no shipped Swift can compose one."""
    keep = set(policy["keepKeys"])
    renamed = set(policy["renameKeys"])

    def dropped(key):
        if key in keep:
            return False
        return (key in policy["dropKeys"] or key in renamed
                or any(key.startswith(p) for p in policy["dropKeyPrefixes"])
                or any(key == ns or key.startswith(ns + ".") for ns in policy["dropNamespaces"]))

    hits = [f"pinned: {key}" for key in sorted(vendor_keys) if dropped(key)]
    literals = {relative: set(STRING_LITERAL.findall(strip_comments(text))) for relative, text in sources.items()}
    for relative, found in literals.items():
        for literal in sorted(found):
            if literal in keep or not KEY_LITERAL.fullmatch(f'"{literal}"'):
                continue
            if literal.endswith("."):
                # A builder prefix inside dropped copy.
                inside = dropped(literal.rstrip(".")) or any(literal.startswith(p) for p in policy["dropKeyPrefixes"])
            else:
                inside = dropped(literal)
            if inside:
                hits.append(f"{relative}: names dropped copy {literal}")
    # Composed keys: a file that builds keys from a parent prefix must not name the rest of a dropped key.
    roots = [(key, False) for key in sorted(set(policy["dropKeys"]) | renamed)]
    roots += [(prefix.rstrip("."), True) for prefix in policy["dropKeyPrefixes"]]
    roots += [(namespace, True) for namespace in policy["dropNamespaces"]]
    for key, is_area in roots:
        for prefix in _prefixes(key):
            rest = key[len(prefix):]
            for relative, found in literals.items():
                if prefix not in found:
                    continue
                if is_area:
                    bad = sorted(l for l in found if (l == rest or l.startswith(rest + ".")) and prefix + l not in keep)
                else:
                    bad = [rest] if rest in found else []
                hits += [f"{relative}: composes dropped copy {prefix}{b}" for b in bad]
    return sorted(set(hits))


def rule_assets(symbolset_names, phosphor_swift):
    hits = [f"asset: {name}" for name in symbolset_names if name.startswith("ph.gift")]
    if '"gift"' in phosphor_swift or "ph.gift" in phosphor_swift:
        hits.append("PhosphorSymbols.swift: gift")
    return sorted(hits)


def rule_overrides(policy, strings):
    hits = []
    for key, values in policy["overrides"].items():
        if set(values) != LOCALES:
            hits.append(f"override {key}: needs all five locales")
            continue
        entry = strings.get(key)
        if entry is None:
            hits.append(f"override {key}: not in the vendored catalog")
            continue
        for locale, text in sorted(values.items()):
            actual = entry["localizations"].get(locale, {}).get("stringUnit", {}).get("value")
            if actual != text:
                hits.append(f"override {key} ({locale}): vendored text differs; run --apply-ship-policy")
    return sorted(hits)


def vendor_strings():
    return json.loads((VENDOR / "Localizable.xcstrings").read_text())["strings"]


def vendor_copy_keys():
    contract = json.loads((VENDOR / "copy-contract.json").read_text())
    phone_map = VENDOR / "phone-copy-map.json"
    phone = json.loads(phone_map.read_text())["mapping"] if phone_map.is_file() else {}
    return set(vendor_strings()) | set(contract["parameters"]) | set(phone.values())


class AppReviewHygieneTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.sources = shipped_swift()
        cls.policy = json.loads(POLICY.read_text())

    def test_the_shipped_swift_set_is_the_release_set(self):
        self.assertGreater(len(self.sources), 300, "too few shipped Swift files; is the walk stale?")
        self.assertIn("StoreScriptedCommerce.swift", release_excludes())
        for relative in self.sources:
            self.assertNotIn("/Debug/", relative)
            self.assertFalse(Path(relative).name.startswith("Scripted"), relative)

    def test_rule1_no_hard_banned_terms_in_shipped_resources(self):
        texts = resource_texts()
        self.assertIn("ios/Vendor/AtumDesign/Localizable.xcstrings", texts)
        self.assertEqual(rule_resource_terms(texts), [])

    def test_rule2_no_hard_banned_tokens_in_shipped_swift(self):
        self.assertEqual(rule_swift_terms(self.sources), [])

    def test_rule3_store_says_assistant_not_recipient(self):
        store = {r: t for r, t in self.sources.items() if r.startswith("ios/App/Store/")}
        self.assertGreater(len(store), 5)
        self.assertEqual(rule_store_vocabulary(store, vendor_copy_keys()), [])

    def test_rule4_payment_hosts_stay_in_link_policy(self):
        self.assertEqual(rule_payment_hosts(self.sources), [])

    def test_rule5_ship_policy_is_applied_and_nothing_composes_dropped_copy(self):
        self.assertEqual(rule_policy(self.policy, vendor_copy_keys(), self.sources), [])

    def test_rule6_no_gift_symbol(self):
        names = [p.name for p in (ROOT / "ios").rglob("*.symbolset")]
        self.assertGreater(len(names), 200)
        swift = (ROOT / "ios/App/DesignSystem/PhosphorSymbols.swift").read_text()
        self.assertEqual(rule_assets(names, swift), [])

    def test_rule7_overrides_are_complete_and_applied(self):
        self.assertTrue(self.policy["overrides"], "no override left; delete this rule's fixture with it")
        self.assertEqual(rule_overrides(self.policy, vendor_strings()), [])


class AppReviewHygieneSelfTests(unittest.TestCase):
    """Rule 8: a regex or walk typo must not let the guard pass silently."""

    POLICY = {"dropKeyPrefixes": ["desktop.atum.protons.checkout."], "dropKeys": ["a.b.deadKey"],
              "dropNamespaces": ["src.matrix.unused-copy"], "keepKeys": ["desktop.atum.protons.checkout.buy"],
              "renameKeys": {"a.b.oldName": "a.b.newName"}, "overrides": {}}

    def test_resource_terms(self):
        self.assertEqual(rule_resource_terms({"x.json": "Send a GIFT"}), ["x.json: gift"])
        self.assertEqual(rule_resource_terms({"x.json": "Quà Tặng"}), ["x.json: quà tặng"])
        self.assertEqual(rule_resource_terms({"x.json": "取得禮物"}), ["x.json: 禮物"])
        self.assertEqual(rule_resource_terms({"ios/App/Resources/NOTICE": "Element X"}), [])
        self.assertEqual(rule_resource_terms({"ios/App/Resources/Other": "Element X"}), ["ios/App/Resources/Other: element x"])

    def test_swift_terms_and_comment_stripping(self):
        self.assertEqual(rule_swift_terms({"a.swift": "case gift"}), ["a.swift: gift"])
        self.assertEqual(rule_swift_terms({"a.swift": "// Payout pending"}), ["a.swift: payout"])
        self.assertEqual(rule_swift_terms({"a.swift": 'let x = "Bank transfer"'}), ["a.swift: bank transfer"])
        self.assertEqual(rule_swift_terms({"a.swift": 'let x = "Payment QR"'}), ["a.swift: payment qr"])
        self.assertEqual(rule_swift_terms({"a.swift": "/// as Element X does\nlet x = 1"}), [])
        self.assertEqual(rule_swift_terms({"a.swift": 'let x = "Get Element X" // ok'}), ["a.swift: element x"])
        self.assertEqual(strip_comments('let u = "https://a" /* x /* y */ z */ // c\n'), 'let u = "https://a"   \n')
        self.assertFalse(is_shipped_swift("ios/App/Debug/X.swift", []))
        self.assertFalse(is_shipped_swift("ios/Sources/AtumChat/Scripted/ScriptedChats.swift", []))
        self.assertFalse(is_shipped_swift("ios/App/Store/StoreScriptedCommerce.swift", ["StoreScriptedCommerce.swift"]))
        self.assertFalse(is_shipped_swift("ios/Sources/AtumPrototype/Catalog.swift", []))
        self.assertTrue(is_shipped_swift("ios/App/Store/StoreItemSheet.swift", ["Scripted*.swift"]))

    def test_store_vocabulary(self):
        self.assertEqual(rule_store_vocabulary({"s.swift": "let recipientRow = 1"}, set()), ["s.swift: recipient"])
        self.assertEqual(rule_store_vocabulary({}, {"d.storeRecipientTitle"}), ["copy key: d.storeRecipientTitle"])

    def test_payment_hosts(self):
        link = 'public static let purchaseHosts: Set<String> = [\n' + ", ".join(
            f'"{host}"' for host in sorted(REVIEWED_PURCHASE_HOSTS)) + "\n]"
        self.assertEqual(rule_payment_hosts({LINK_POLICY: link}), [])
        self.assertEqual(rule_payment_hosts({LINK_POLICY: link, "b.swift": 'let u = "https://paypal.com"'}),
                         ["b.swift: paypal"])
        smaller = link.replace('"vnpay.vn", ', "")
        self.assertEqual(len(rule_payment_hosts({LINK_POLICY: smaller})), 1)

    def test_policy(self):
        self.assertEqual(rule_policy(self.POLICY, {"a.b.deadKey", "a.b.newName"}, {}), ["pinned: a.b.deadKey"])
        self.assertEqual(rule_policy(self.POLICY, {"src.matrix.unused-copy.x"}, {}), ["pinned: src.matrix.unused-copy.x"])
        self.assertEqual(rule_policy(self.POLICY, {"desktop.atum.protons.checkout.buy"}, {}), [])
        composed = {"v.swift": 'let p = "a.b."\nlet k = p + "deadKey"'}
        self.assertEqual(rule_policy(self.POLICY, set(), composed), ["v.swift: composes dropped copy a.b.deadKey"])
        renamed = {"v.swift": 'let p = "a.b."\nlet k = p + "oldName"'}
        self.assertEqual(rule_policy(self.POLICY, set(), renamed), ["v.swift: composes dropped copy a.b.oldName"])
        prefix = {"w.swift": 'let p = "desktop.atum.protons."\nlet k = p + "checkout.qr"'}
        self.assertEqual(rule_policy(self.POLICY, set(), prefix),
                         ["w.swift: composes dropped copy desktop.atum.protons.checkout.qr"])
        kept = {"w.swift": 'let p = "desktop.atum.protons."\nlet k = p + "checkout.buy"'}
        self.assertEqual(rule_policy(self.POLICY, set(), kept), [])
        direct = {"x.swift": 'Text(copy("src.matrix.unused-copy.title"))'}
        self.assertEqual(rule_policy(self.POLICY, set(), direct),
                         ["x.swift: names dropped copy src.matrix.unused-copy.title"])
        builder = {"y.swift": 'let p = "desktop.atum.protons.checkout."'}
        self.assertEqual(rule_policy(self.POLICY, set(), builder),
                         ["y.swift: names dropped copy desktop.atum.protons.checkout."])
        namespace = {"z.swift": 'let p = "src.matrix."\nlet k = p + "unused-copy.title"'}
        self.assertEqual(rule_policy(self.POLICY, set(), namespace),
                         ["z.swift: composes dropped copy src.matrix.unused-copy.title"])

    def test_assets(self):
        self.assertEqual(rule_assets(["ph.gift.symbolset", "ph.check.symbolset"], ""), ["asset: ph.gift.symbolset"])
        self.assertEqual(rule_assets([], '        "gift",'), ["PhosphorSymbols.swift: gift"])

    def test_overrides(self):
        unit = {"localizations": {l: {"stringUnit": {"value": "New"}} for l in LOCALES}}
        policy = {"overrides": {"k": {l: "New" for l in LOCALES}}}
        self.assertEqual(rule_overrides(policy, {"k": unit}), [])
        self.assertEqual(rule_overrides(policy, {}), ["override k: not in the vendored catalog"])
        stale = {"localizations": {**unit["localizations"], "ja": {"stringUnit": {"value": "Old"}}}}
        self.assertEqual(rule_overrides(policy, {"k": stale}),
                         ["override k (ja): vendored text differs; run --apply-ship-policy"])
        self.assertEqual(rule_overrides({"overrides": {"k": {"en": "x"}}}, {"k": unit}),
                         ["override k: needs all five locales"])


def load_bundle_verifier():
    spec = importlib.util.spec_from_file_location(
        "verify_app_review_bundle", ROOT / "scripts/verify-app-review-bundle.py"
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class AppReviewBundleVerifierSelfTests(unittest.TestCase):
    """Self-tests for `scripts/verify-app-review-bundle.py` decoding & manifest checks."""

    @classmethod
    def setUpClass(cls):
        cls.verifier = load_bundle_verifier()

    def test_spm_copy_bundles_add_no_app_review_hits(self):
        with tempfile.TemporaryDirectory(prefix="app-review-copy-") as tmp:
            app = Path(tmp) / "AtumMobile.app"
            for bundle, _ in self.verifier.OUR_EXECUTABLE_BUNDLES:
                for target in ("AtumChat", "AtumNativeAPI"):
                    resources = ROOT / "ios/Sources" / target / "Resources"
                    self.assertTrue(any(resources.glob("*.json")))
                    shutil.copytree(resources, Path(tmp) / bundle / f"AtumDesign_{target}.bundle")
            self.assertEqual(self.verifier.scan(app), ([], {"ours": {}, "frameworks": {}}))

    @unittest.skipUnless(sys.platform == "darwin" and shutil.which("plutil"), "plutil requires macOS")
    def test_utf16_openstep_strings_file_is_scanned_and_corrupt_fails_closed(self):
        with tempfile.TemporaryDirectory(prefix="app-review-strings-") as tmp:
            app = Path(tmp) / "AtumMobile.app"
            app.mkdir()
            utf16_strings = app / "Localizable.strings"
            utf16_strings.write_bytes('"cta.title" = "Send a Gift";\n'.encode("utf-16"))
            hard, _ = self.verifier.scan(app)
            self.assertIn(
                {"area": "ours", "file": "AtumMobile.app/Localizable.strings", "term": "gift"},
                hard,
            )
            corrupt = app / "Corrupt.strings"
            corrupt.write_bytes(b"\xff\xfenot valid openstep strings without semicolon")
            with self.assertRaises(self.verifier.Failure):
                self.verifier.texts_for(corrupt)

    def test_catalog_proof_rejects_in_place_copy_tamper(self):
        with tempfile.TemporaryDirectory(prefix="app-review-catalog-") as tmp:
            app = Path(tmp) / "AtumMobile.app"
            bundle_design = app / "AtumDesign_AtumDesign.bundle" / "AtumDesign"
            shutil.copytree(VENDOR, bundle_design)
            # Unmodified copy of vendored AtumDesign passes catalog_proof.
            self.assertEqual(self.verifier.catalog_proof(app, ROOT), [])
            # Mutate a localized value while keeping the key set and manifest.json intact.
            catalog_path = bundle_design / "Localizable.xcstrings"
            catalog = json.loads(catalog_path.read_text())
            entry = catalog["strings"]["src.matrix.mobile-device-copy.mobileDeviceCopy.storeReviewBody"]
            entry["localizations"]["en"]["stringUnit"]["value"] = "Tampered copy text"
            catalog_path.write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + "\n")
            failures = self.verifier.catalog_proof(app, ROOT)
            self.assertTrue(
                any("Localizable.xcstrings" in msg and "sha256" in msg for msg in failures),
                f"expected Localizable.xcstrings sha256 failure, got: {failures}",
            )


if __name__ == "__main__":
    unittest.main()
