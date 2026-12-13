"""Fixture-bundle tests for scripts/verify-app-review-bundle.py (the App Review upload gate)."""
import hashlib
import json
from pathlib import Path
import plistlib
import runpy
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]
SCRIPT = SCRIPTS / "verify-app-review-bundle.py"
VERIFIER = runpy.run_path(str(SCRIPT))
APP = VERIFIER["APP"]
OUR_EXECUTABLES = (
    f"{APP}/AtumMobile",
    f"{APP}/PlugIns/AtumNotifications.appex/AtumNotifications",
    f"{APP}/PlugIns/AtumShare.appex/AtumShare",
    f"{APP}/PlugIns/AtumWidgets.appex/AtumWidgets",
)
FRAMEWORK_BINARY = f"{APP}/Frameworks/MatrixRustSDK.framework/MatrixRustSDK"
# Minimal well-formed arm64 Mach-O header (no load commands), so `strings -a` accepts the file.
MACHO_HEADER = struct.pack("<IiiIIIII", 0xFEEDFACF, 0x0100000C, 0, 2, 0, 0, 0, 0)
PURCHASE_HOSTS = "LinkPolicy.purchaseHosts " + " ".join(VERIFIER["PAYMENT_HOSTS"])
CATALOG = {"sourceLanguage": "en", "strings": {"hello": {}}, "version": "1.0"}
APPLE_PURPOSE_KEYS = VERIFIER["APPLE_PURPOSE_KEYS"]
TOOLS = all(shutil.which(tool) for tool in ("strings", "assetutil", "plutil"))


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data if isinstance(data, bytes) else data.encode("utf-8"))


def macho(text):
    return MACHO_HEADER + b"\x00" + text.encode("utf-8") + b"\x00"


def build_fixture(root):
    """A clean AtumMobile.app (all four executables carry LinkPolicy.purchaseHosts) and a matching repo."""
    bundle, repo = root / "bundle", root / "repo"
    app = bundle / APP
    write(app / "Info.plist", plistlib.dumps({"CFBundleExecutable": "AtumMobile",
                                              "CFBundleShortVersionString": "1.0.12",
                                              "CFBundleVersion": "1"}))
    for bundle_rel, name in VERIFIER["OUR_EXECUTABLE_BUNDLES"]:
        if bundle_rel != APP:
            write(bundle / bundle_rel / "Info.plist", plistlib.dumps({"CFBundleExecutable": name}))
        write(bundle / bundle_rel / name, macho(PURCHASE_HOSTS))
    write(bundle / FRAMEWORK_BINARY, macho("matrix sdk"))
    design = app / "AtumDesign_AtumDesign.bundle/AtumDesign"
    catalog = json.dumps(CATALOG).encode()
    contract = b"{}"
    write(design / "Localizable.xcstrings", catalog)
    write(design / "copy-contract.json", contract)
    manifest = json.dumps({"files": {"Localizable.xcstrings": hashlib.sha256(catalog).hexdigest(),
                                     "copy-contract.json": hashlib.sha256(contract).hexdigest()}}).encode()
    write(design / "manifest.json", manifest)
    (app / "AtumDesign_AtumDrive.bundle").mkdir(parents=True)
    write(repo / "ios/Vendor/AtumDesign/Localizable.xcstrings", catalog)
    write(repo / "atum-design.lock", json.dumps({"manifestSha256": hashlib.sha256(manifest).hexdigest()}))
    write(repo / "scripts/design-ship-policy.json", json.dumps(
        {"keepKeys": [], "dropKeys": [], "renameKeys": {}, "dropKeyPrefixes": [], "dropNamespaces": []}))
    return bundle, app, repo


def baseline_for(app, framework_hard=(), overrides=None):
    """An established baseline equal to the fixture's own watch counts, plus overrides."""
    _, watch = VERIFIER["scan"](app)
    baseline = {"schemaVersion": 1, "established": True, "comment": "fixture",
                "ours": {t: sum(f.values()) for t, f in watch["ours"].items()},
                "frameworks": {t: sum(f.values()) for t, f in watch["frameworks"].items()},
                "frameworksHardBanned": [{"file": f, "term": t} for f, t in framework_hard]}
    for (section, term), count in (overrides or {}).items():
        baseline[section][term] = count
    return baseline


@unittest.skipUnless(sys.platform == "darwin" and TOOLS, "needs macOS strings, assetutil and plutil")
class VerifyAppReviewBundleTests(unittest.TestCase):
    def fixture(self):
        temporary = tempfile.TemporaryDirectory(prefix="verify-app-review-test-")
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        return (root, *build_fixture(root))

    def verify(self, root, app, repo, baseline):
        baseline_path, report_path = root / "baseline.json", root / "report.json"
        baseline_path.write_text(json.dumps(baseline))
        result = subprocess.run([sys.executable, str(SCRIPT), str(app), "--baseline", str(baseline_path),
                                 "--repo", str(repo), "--json", str(report_path)],
                                capture_output=True, text=True)
        self.assertTrue(report_path.is_file(), result.stdout + result.stderr)
        report = json.loads(report_path.read_bytes())
        self.assertEqual(result.returncode, 0 if report["pass"] else 1, result.stdout + result.stderr)
        return report

    def test_our_executables_and_allow_list(self):
        self.assertEqual(tuple(VERIFIER["OUR_EXECUTABLES"]), OUR_EXECUTABLES)
        expected = {(e, t) for e in OUR_EXECUTABLES for t in ("payos", "vietqr")} | {
            (f"{APP}/NOTICE", "element x"),
            (f"{APP}/ThirdPartyLicences.json", "element x"),
            (f"{APP}/PlugIns/AtumNotifications.appex/ElementX-NSE.md", "element x"),
        }
        self.assertEqual(VERIFIER["ALLOW"], expected)

    def test_payment_hosts_in_our_four_executables_pass_within_baseline(self):
        root, _, app, repo = self.fixture()
        report = self.verify(root, app, repo, baseline_for(app))
        self.assertTrue(report["pass"], report["failures"])
        self.assertEqual(report["hardBanned"], [])
        for host in ("payos.vn", "vietqr.io", "stripe.com"):
            with self.subTest(host=host):
                self.assertEqual(set(report["watch"]["ours"][host]), set(OUR_EXECUTABLES))

    def test_payment_hosts_outside_our_executables_fail(self):
        cases = [
            (f"{APP}/en.lproj/Localizable.strings", '"pay" = "Pay at payos.vn";', "payos.vn", "payos"),
            (f"{APP}/PlugIns/AtumShare.appex/vi.lproj/Localizable.strings",
             '"pay" = "vietqr.io";'.encode("utf-16"), "vietqr.io", "vietqr"),
            (f"{APP}/Payment.plist", plistlib.dumps({"url": "https://stripe.com/pay"}), "stripe.com", None),
            (f"{APP}/hosts.json", json.dumps({"host": "zalopay.vn"}), "zalopay.vn", None),
            (f"{APP}/Extra.bundle/Extra.xcstrings", json.dumps({"strings": {"momo.vn": {}}}), "momo.vn", None),
            (f"{APP}/PlugIns/AtumShare.appex/Helper", macho("paypal.com"), "paypal.com", None),
            (FRAMEWORK_BINARY, macho("checkout.stripe.network"), "stripe.network", None),
        ]
        for relative, data, host, banned in cases:
            with self.subTest(file=relative, host=host):
                root, bundle, app, repo = self.fixture()
                write(bundle / relative, data)
                report = self.verify(root, app, repo, baseline_for(app))
                self.assertFalse(report["pass"])
                self.assertTrue(any(f.startswith(f"payment host '{host}' outside our validated executables")
                                    and relative in f for f in report["failures"]), report["failures"])
                if banned:
                    self.assertIn(f"hard-banned '{banned}' in {relative}", report["failures"])

    def test_non_executable_or_renamed_executable_at_allowlisted_path_fails(self):
        share_dir = f"{APP}/PlugIns/AtumShare.appex"
        share_path = f"{share_dir}/AtumShare"
        # Case 1: CFBundleExecutable renamed to another binary and a plain-text resource sits at the old path.
        with self.subTest(case="renamed-cfbundleexecutable-plain-text"):
            root, bundle, app, repo = self.fixture()
            write(bundle / share_dir / "Info.plist", plistlib.dumps({"CFBundleExecutable": "RenamedShare"}))
            write(bundle / share_dir / "RenamedShare", macho("clean share binary"))
            write(bundle / share_path, "Pay at payos.vn")
            report = self.verify(root, app, repo, baseline_for(app))
            self.assertFalse(report["pass"])
            self.assertIn(f"hard-banned 'payos' in {share_path}", report["failures"])
            self.assertTrue(any(f.startswith("payment host 'payos.vn' outside our validated executables")
                                and share_path in f for f in report["failures"]), report["failures"])

        # Case 2: CFBundleExecutable still names AtumShare, but the file is plain text (not a Mach-O binary).
        with self.subTest(case="plain-text-at-cfbundleexecutable"):
            root, bundle, app, repo = self.fixture()
            write(bundle / share_path, "Pay at vietqr.io")
            report = self.verify(root, app, repo, baseline_for(app))
            self.assertFalse(report["pass"])
            self.assertIn(f"hard-banned 'vietqr' in {share_path}", report["failures"])
            self.assertTrue(any(f.startswith("payment host 'vietqr.io' outside our validated executables")
                                and share_path in f for f in report["failures"]), report["failures"])

        # Case 3: CFBundleExecutable renamed, even if the old path holds a Mach-O binary.
        with self.subTest(case="renamed-cfbundleexecutable-macho"):
            root, bundle, app, repo = self.fixture()
            write(bundle / share_dir / "Info.plist", plistlib.dumps({"CFBundleExecutable": "RenamedShare"}))
            write(bundle / share_dir / "RenamedShare", macho("clean share binary"))
            write(bundle / share_path, macho("payos.vn"))
            report = self.verify(root, app, repo, baseline_for(app))
            self.assertFalse(report["pass"])
            self.assertIn(f"hard-banned 'payos' in {share_path}", report["failures"])
            self.assertTrue(any(f.startswith("payment host 'payos.vn' outside our validated executables")
                                and share_path in f for f in report["failures"]), report["failures"])

    def test_utf16_strings_with_hard_banned_term_fails(self):
        root, bundle, app, repo = self.fixture()
        relative = f"{APP}/PlugIns/AtumWidgets.appex/en.lproj/Localizable.strings"
        write(bundle / relative, '"title" = "Gift";\n'.encode("utf-16"))
        report = self.verify(root, app, repo, baseline_for(app))
        self.assertFalse(report["pass"])
        self.assertIn(f"hard-banned 'gift' in {relative}", report["failures"])

    def test_watch_count_above_baseline_fails_and_below_passes_with_note(self):
        root, _, app, repo = self.fixture()
        stripe = baseline_for(app)["ours"]["stripe.com"]
        report = self.verify(root, app, repo, baseline_for(app, overrides={("ours", "stripe.com"): stripe - 1}))
        self.assertFalse(report["pass"])
        self.assertTrue(any(f.startswith(f"ours: 'stripe.com' x{stripe} exceeds the baseline x{stripe - 1}")
                            for f in report["failures"]), report["failures"])
        report = self.verify(root, app, repo, baseline_for(app, overrides={("ours", "stripe.com"): stripe + 1}))
        self.assertTrue(report["pass"], report["failures"])
        self.assertTrue(any("'stripe.com'" in n and "under the baseline" in n for n in report["notes"]))

    def test_unreviewed_third_party_hard_banned_term_fails(self):
        root, bundle, app, repo = self.fixture()
        write(bundle / FRAMEWORK_BINARY, macho("seller_payout"))
        report = self.verify(root, app, repo, baseline_for(app))
        self.assertFalse(report["pass"])
        self.assertIn(f"third-party hard-banned 'payout' in {FRAMEWORK_BINARY} (not in the reviewed baseline)",
                      report["failures"])
        reviewed = [(FRAMEWORK_BINARY, "payout"), (FRAMEWORK_BINARY, "seller_payout")]
        report = self.verify(root, app, repo, baseline_for(app, framework_hard=reviewed))
        self.assertTrue(report["pass"], report["failures"])

    def s4u_fixture(self, purpose_keys=APPLE_PURPOSE_KEYS):
        """An S4m/S4u-era app: the main executable links EventKit and Contacts."""
        root, _, app, repo = self.fixture()
        write(app / "AtumMobile", macho(PURCHASE_HOSTS + " /System/Library/Frameworks/EventKit.framework/EventKit"
                                        " /System/Library/Frameworks/Contacts.framework/Contacts"))
        plist = plistlib.loads((app / "Info.plist").read_bytes())
        plist.update({key: "Atum asks only when you ask." for key in purpose_keys})
        write(app / "Info.plist", plistlib.dumps(plist))
        return root, app, repo

    def test_legacy_1_0_12_without_apple_purpose_strings_passes(self):
        # v1.0.12 (d7ed43e5) links neither EventKit nor Contacts and declares none of the keys.
        root, _, app, repo = self.fixture()
        plist = plistlib.loads((app / "Info.plist").read_bytes())
        self.assertEqual(plist["CFBundleShortVersionString"], "1.0.12")
        self.assertFalse(any(key in plist for key in APPLE_PURPOSE_KEYS))
        report = self.verify(root, app, repo, baseline_for(app))
        self.assertTrue(report["pass"], report["failures"])

    def test_s4u_archive_with_all_apple_purpose_strings_passes(self):
        root, app, repo = self.s4u_fixture()
        report = self.verify(root, app, repo, baseline_for(app))
        self.assertTrue(report["pass"], report["failures"])

    def test_s4u_archive_missing_one_apple_purpose_string_fails(self):
        for missing in APPLE_PURPOSE_KEYS:
            with self.subTest(missing=missing):
                root, app, repo = self.s4u_fixture([k for k in APPLE_PURPOSE_KEYS if k != missing])
                report = self.verify(root, app, repo, baseline_for(app))
                self.assertFalse(report["pass"])
                self.assertEqual([f for f in report["failures"] if "purpose string" in f],
                                 [f"Info.plist purpose string missing or empty: {missing}"])

    def test_s4u_archive_without_any_apple_purpose_string_fails(self):
        # Dropping every key cannot bypass the rule: linking EventKit or Contacts requires them.
        root, app, repo = self.s4u_fixture(())
        report = self.verify(root, app, repo, baseline_for(app))
        self.assertFalse(report["pass"])
        self.assertEqual(len([f for f in report["failures"] if "purpose string" in f]), 3)

    def test_embedded_framework_linking_apple_sources_requires_purpose_strings(self):
        # An embedded framework linking EventKit, Contacts, or ContactsUI also requires all three keys.
        for framework in ("/System/Library/Frameworks/EventKit.framework/EventKit",
                          "/System/Library/Frameworks/Contacts.framework/Contacts",
                          "/System/Library/Frameworks/ContactsUI.framework/ContactsUI"):
            with self.subTest(framework=framework):
                root, _, app, repo = self.fixture()
                write(app / "Frameworks/AppleBridge.framework/AppleBridge", macho(framework))
                report = self.verify(root, app, repo, baseline_for(app))
                self.assertFalse(report["pass"])
                self.assertEqual(len([f for f in report["failures"] if "purpose string" in f]), 3)

    def test_missing_apple_purpose_string_fails(self):
        root, app, repo = self.s4u_fixture()
        plist = plistlib.loads((app / "Info.plist").read_bytes())
        plist["NSContactsUsageDescription"] = " "
        del plist["NSRemindersFullAccessUsageDescription"]
        write(app / "Info.plist", plistlib.dumps(plist))
        report = self.verify(root, app, repo, baseline_for(app))
        self.assertFalse(report["pass"])
        self.assertIn("Info.plist purpose string missing or empty: NSContactsUsageDescription", report["failures"])
        self.assertIn("Info.plist purpose string missing or empty: NSRemindersFullAccessUsageDescription",
                      report["failures"])
        self.assertNotIn("Info.plist purpose string missing or empty: NSCalendarsFullAccessUsageDescription",
                         report["failures"])

    def test_unestablished_baseline_fails(self):
        root, _, app, repo = self.fixture()
        baseline = baseline_for(app)
        baseline["established"] = False
        report = self.verify(root, app, repo, baseline)
        self.assertFalse(report["pass"])
        self.assertTrue(any("not established" in f for f in report["failures"]))


class CommittedBaselineTests(unittest.TestCase):
    def test_committed_baseline_is_established_and_well_formed(self):
        raw = (SCRIPTS / "app-review-bundle-baseline.json").read_text(encoding="utf-8")
        baseline = json.loads(raw)
        self.assertEqual(raw, json.dumps(baseline, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
                         "format must match --write-baseline output")
        self.assertEqual(set(baseline), {"comment", "established", "frameworks", "frameworksHardBanned",
                                         "ours", "schemaVersion"})
        self.assertIs(baseline["established"], True)
        self.assertEqual(baseline["schemaVersion"], 1)
        self.assertIsInstance(baseline["comment"], str)
        self.assertTrue(baseline["comment"].strip())
        watch, hosts = set(VERIFIER["WATCH"]), set(VERIFIER["PAYMENT_HOSTS"])
        for section in ("ours", "frameworks"):
            with self.subTest(section=section):
                counts = baseline[section]
                self.assertTrue(counts)
                self.assertLessEqual(set(counts), watch)
                for term, count in counts.items():
                    self.assertIs(type(count), int, term)
                    self.assertGreater(count, 0, term)
        # Payment hosts are only ours (LinkPolicy.purchaseHosts), each in all four executables.
        self.assertEqual(hosts & set(baseline["ours"]), hosts)
        self.assertEqual(hosts & set(baseline["frameworks"]), set())
        for host in hosts:
            self.assertEqual(baseline["ours"][host] % len(OUR_EXECUTABLES), 0, host)
        hard = baseline["frameworksHardBanned"]
        self.assertEqual(hard, sorted(hard, key=lambda h: (h["file"], h["term"])))
        for hit in hard:
            self.assertEqual(set(hit), {"file", "term"})
            self.assertTrue(hit["file"].startswith(f"{APP}/Frameworks/"), hit)
            self.assertIn(hit["term"], VERIFIER["HARD_BANNED"])
            self.assertNotIn(hit["term"], ("payos", "vietqr"))


if __name__ == "__main__":
    unittest.main()
