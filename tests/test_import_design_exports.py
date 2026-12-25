"""Exercise committed Git artifacts and real filesystem replacement, no network."""
import importlib.machinery
import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/import-design-exports"
loader = importlib.machinery.SourceFileLoader("importer", str(SCRIPT))
spec = importlib.util.spec_from_loader(loader.name, loader)
importer = importlib.util.module_from_spec(spec)
loader.exec_module(importer)


def exports():
    files = {path: b"{}\n" for path in importer.REQUIRED}
    files["ATTRIBUTION.md"] = b"Test assets; no third-party content.\n"
    files["fixtures/phone.json"] = b'{"schemaVersion":1}\n'
    files["marks/eclipse.json"] = importer.json_bytes({"viewBox": [0, 0, 64, 64], "svg": "<svg/>"})
    files["Localizable.xcstrings"] = importer.json_bytes({
        "sourceLanguage": "vi", "version": "1.0", "strings": {
            "phone.trust": {"localizations": {
                locale: {"stringUnit": {"state": "translated", "value": "Test"}}
                for locale in importer.LOCALES
            }}
        }
    })
    return remanifest(files)


EMPTY_POLICY = {"schemaVersion": 1, "dropFiles": [], "dropKeyPrefixes": [], "dropKeys": [], "dropNamespaces": [],
                "keepKeys": [], "renameKeys": {}, "overrides": {}, "dropJsonEntries": {}}


def policy(**fields):
    return importer.load_policy(importer.json_bytes({**EMPTY_POLICY, **fields}))


def unit(text):
    return {"localizations": {locale: {"stringUnit": {"state": "translated", "value": text}}
                              for locale in importer.LOCALES}}


def copy_exports():
    """A synthetic export that carries copy for every kind of policy entry."""
    files = exports()
    keys = {
        "phone.trust": "Test", "desktop.keep.buy": "Buy", "desktop.keep.bank": "Bank",
        "desktop.drop.one": "One", "space.unused.a": "A", "space.unused.b.c": "C",
        "space.unusedToo": "Kept: shares a prefix but not the namespace",
        "device.oldTitle": "Old title", "device.reviewBody": "Before",
        "count.items": "%d", "count.items.n=1": "one",
    }
    files["Localizable.xcstrings"] = importer.json_bytes({
        "sourceLanguage": "vi", "version": "1.0", "strings": {key: unit(text) for key, text in keys.items()}})
    branch = next(key for key in keys if key.startswith("count.items."))
    files["copy-contract.json"] = importer.json_bytes({
        "schemaVersion": 1,
        "parameters": {key: [] for key in keys},
        "exactValues": {"count.items": {"argumentIndex": 1, "key": branch, "value": 1, "alternatives": []}},
        "arrayLengths": {locale: {"desktop.drop.one": 2, "device.oldTitle": 1} for locale in importer.LOCALES},
    })
    files["phone-copy-map.json"] = importer.json_bytes({"schemaVersion": 1, "mapping": {
        "proposal.1": "device.oldTitle", "proposal.2": "desktop.drop.one", "proposal.3": "phone.trust"}})
    files["glyphs.json"] = importer.json_bytes({"schemaVersion": 1, "aliases": {"Drop": "x", "Keep": "y"}})
    return remanifest(files)


SHIP = dict(
    dropKeyPrefixes=["desktop.keep."], dropKeys=["desktop.drop.one"], dropNamespaces=["space.unused"],
    keepKeys=["desktop.keep.buy"], renameKeys={"device.oldTitle": "device.newTitle"},
    overrides={"device.reviewBody": {locale: f"After ({locale})" for locale in sorted(importer.LOCALES)}},
    dropJsonEntries={"glyphs.json": ["Drop"]},
)


def remanifest(files, schema=1):
    files["manifest.json"] = importer.json_bytes({
        "schemaVersion": schema, "developmentLanguage": "vi",
        "locales": sorted(importer.LOCALES),
        "files": {path: importer.digest(data) for path, data in files.items() if path != "manifest.json"}
    })
    return files


class ImportDesignTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.mobile = self.root / "mobile"
        self.mobile.mkdir()
        self.repo = self.root / "desktop"
        self.repo.mkdir()
        self.git("init", "--quiet")
        hooks = self.root / "empty-hooks"
        hooks.mkdir()
        self.git("config", "core.hooksPath", str(hooks))
        self.git("config", "commit.gpgsign", "false")
        self.git("config", "user.name", "Atum fixture")
        self.git("config", "user.email", "fixture@atum.invalid")
        self.git("remote", "add", "origin", "https://github.com/atum-platform/atum-desktop.git")
        self.write_policy(EMPTY_POLICY)

    def write_policy(self, value):
        path = self.mobile / importer.POLICY
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(importer.json_bytes(value))

    def git(self, *args):
        return subprocess.check_output(["git", "-C", str(self.repo), *args]).decode().strip()

    def commit(self, files):
        folder = self.repo / importer.PREFIX
        folder.mkdir(parents=True, exist_ok=True)
        for path, data in files.items():
            target = folder / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
        self.git("add", ".")
        self.git("commit", "--quiet", "-m", "Disposable generated export fixture")
        return self.git("rev-parse", "HEAD")

    def test_import_reads_requested_commit_not_working_tree_and_verifies_offline(self):
        files = exports()
        revision = self.commit(files)
        (self.repo / importer.PREFIX / "colors.json").write_bytes(b"uncommitted corruption")
        loaded = importer.read_export(self.repo, revision)
        self.assertEqual(loaded, files)
        importer.install(self.mobile, loaded, revision)
        pin = importer.verify(self.mobile)
        self.assertEqual(pin["revision"], revision)
        self.assertEqual(pin["manifestSha256"], importer.digest(files["manifest.json"]))

    def test_bad_hash_and_new_schema_preserve_previous_pin(self):
        original = exports()
        revision = self.commit(original)
        importer.install(self.mobile, original, revision)
        old_pin = (self.mobile / "atum-design.lock").read_bytes()
        bad = dict(original)
        bad["colors.json"] = b"tampered"
        with self.assertRaisesRegex(importer.ImportFailure, "Hash mismatch"):
            importer.install(self.mobile, bad, "b" * 40)
        with self.assertRaisesRegex(importer.ImportFailure, "Unsupported"):
            importer.install(self.mobile, remanifest(dict(original), 999), "b" * 40)
        self.assertEqual((self.mobile / "atum-design.lock").read_bytes(), old_pin)
        self.assertEqual(importer.verify(self.mobile)["revision"], revision)

    def test_compiled_mark_source_follows_the_export(self):
        files = exports()
        importer.install(self.mobile, files, "a" * 40)
        mark = self.mobile / importer.ECLIPSE_ASSET
        self.assertEqual(mark.read_bytes(), b"<svg/>")
        mark.write_bytes(b"stale")
        with self.assertRaisesRegex(importer.ImportFailure, "Eclipse image asset"):
            importer.verify(self.mobile)

    def test_kit_tokens_are_required(self):
        files = exports()
        del files["atum-kit-tokens.json"]
        remanifest(files)
        with self.assertRaisesRegex(importer.ImportFailure, "Incomplete design-export manifest"):
            importer.validate(files)

    def test_interrupted_install_restores_resources_pin_and_mark(self):
        original = exports()
        revision = self.commit(original)
        importer.install(self.mobile, original, revision)
        changed = dict(original)
        changed["colors.json"] = b'{"changed":true}\n'
        changed["marks/eclipse.json"] = importer.json_bytes({"viewBox": [0, 0, 64, 64], "svg": "<svg><g/></svg>"})
        remanifest(changed)
        real_replace = importer.os.replace
        for filename in ["lock", "eclipse.svg"]:
            with self.subTest(filename=filename):
                def interrupted(source, target):
                    if Path(source).name == filename:
                        raise OSError("Injected write interruption")
                    return real_replace(source, target)
                with patch.object(importer.os, "replace", interrupted):
                    with self.assertRaises(OSError):
                        importer.install(self.mobile, changed, "b" * 40)
                self.assertEqual(importer.verify(self.mobile)["revision"], revision)
                self.assertEqual((self.mobile / "ios/Vendor/AtumDesign/colors.json").read_bytes(), original["colors.json"])
                self.assertEqual((self.mobile / importer.ECLIPSE_ASSET).read_bytes(), b"<svg/>")

    def test_unsafe_paths_unlisted_files_symlinks_and_wrong_origin_are_refused(self):
        for path in ("../escape", "/absolute", "marks/../../escape", "marks\\escape", ".git/config"):
            with self.subTest(path=path), self.assertRaises(importer.ImportFailure):
                importer.safe_path(path)
        files = exports()
        revision = self.commit(files)
        files["unlisted.json"] = b"{}"
        with self.assertRaisesRegex(importer.ImportFailure, "Unlisted"):
            importer.validate(files)
        self.git("remote", "set-url", "origin", "https://github.com/another/fork.git")
        with self.assertRaisesRegex(importer.ImportFailure, "canonical"):
            importer.read_export(self.repo, revision)
        self.git("remote", "set-url", "origin", "https://github.com/atum-platform/atum-desktop.git")
        (self.repo / importer.PREFIX / "link").symlink_to("colors.json")
        self.git("add", ".")
        self.git("commit", "--quiet", "-m", "Symlink fixture")
        with self.assertRaisesRegex(importer.ImportFailure, "archive entry"):
            importer.read_export(self.repo, self.git("rev-parse", "HEAD"))

    def test_missing_locale_and_duplicate_json_key_are_rejected(self):
        files = exports()
        catalog = importer.parse_json(files["Localizable.xcstrings"])
        del catalog["strings"]["phone.trust"]["localizations"]["ja"]
        files["Localizable.xcstrings"] = importer.json_bytes(catalog)
        remanifest(files)
        with self.assertRaisesRegex(importer.ImportFailure, "five locales"):
            importer.validate(files)
        for schema in (True, "1", None):
            with self.subTest(schema=schema), self.assertRaisesRegex(importer.ImportFailure, "Unsupported"):
                importer.validate(remanifest(exports(), schema))
        with self.assertRaisesRegex(importer.ImportFailure, "Duplicate"):
            importer.parse_json(b'{"schemaVersion":1,"schemaVersion":2}')

    @unittest.skipUnless(hasattr(os, "mkfifo"), "Requires a POSIX filesystem")
    def test_offline_verification_rejects_non_regular_extra_entries(self):
        files = exports()
        revision = self.commit(files)
        importer.install(self.mobile, files, revision)
        os.mkfifo(self.mobile / "ios/Vendor/AtumDesign/unlisted.pipe")
        with self.assertRaisesRegex(importer.ImportFailure, "regular files"):
            importer.verify(self.mobile)

    def test_public_https_and_ssh_origins_are_accepted_private_donor_is_rejected(self):
        revision = self.commit(exports())
        for origin in ("https://github.com/atum-platform/atum-desktop.git",
                       "https://github.com/atum-platform/atum-desktop",
                       "git@github.com:atum-platform/atum-desktop.git"):
            with self.subTest(origin=origin):
                self.git("remote", "set-url", "origin", origin)
                self.assertEqual(importer.read_export(self.repo, revision), exports())
        self.git("remote", "set-url", "origin", "https://github.com/atum-platform/atum-app.git")
        with self.assertRaisesRegex(importer.ImportFailure, "canonical"):
            importer.read_export(self.repo, revision)


class ShipPolicyTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.mobile = Path(self.temporary.name)
        self.write_policy({**EMPTY_POLICY, **SHIP})

    def write_policy(self, value):
        path = self.mobile / importer.POLICY
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(importer.json_bytes(value))

    def test_policy_drops_renames_overrides_and_is_idempotent(self):
        shipped = importer.apply_ship_policy(copy_exports(), policy(**SHIP), fresh=True)
        strings = importer.parse_json(shipped["Localizable.xcstrings"])["strings"]
        self.assertEqual(sorted(strings), ["count.items", "count.items.n=1", "desktop.keep.buy",
                                           "device.newTitle", "device.reviewBody", "phone.trust",
                                           "space.unusedToo"])
        self.assertEqual(strings["device.reviewBody"]["localizations"]["ja"]["stringUnit"]["value"], "After (ja)")
        contract = importer.parse_json(shipped["copy-contract.json"])
        self.assertEqual(set(contract["parameters"]), set(strings))
        self.assertEqual(contract["arrayLengths"]["en"], {"device.newTitle": 1})
        self.assertEqual(importer.parse_json(shipped["phone-copy-map.json"])["mapping"],
                         {"proposal.1": "device.newTitle", "proposal.3": "phone.trust"})
        self.assertEqual(importer.parse_json(shipped["glyphs.json"])["aliases"], {"Keep": "y"})
        importer.validate(shipped)
        self.assertEqual(importer.apply_ship_policy(shipped, policy(**SHIP)), shipped)

    def test_install_writes_pristine_and_filtered_hashes_and_verify_checks_the_policy(self):
        files = copy_exports()
        importer.install(self.mobile, files, "a" * 40)
        pin = importer.verify(self.mobile)
        self.assertEqual(pin["exportManifestSha256"], importer.digest(files["manifest.json"]))
        self.assertNotEqual(pin["manifestSha256"], pin["exportManifestSha256"])
        self.assertEqual(pin["shipPolicySha256"], importer.digest((self.mobile / importer.POLICY).read_bytes()))
        # A policy edit without re-applying it is caught offline.
        self.write_policy({**EMPTY_POLICY, **SHIP, "dropKeys": ["desktop.drop.one", "phone.trust"]})
        with self.assertRaisesRegex(importer.ImportFailure, "changed since"):
            importer.verify(self.mobile)
        importer.apply_committed_policy(self.mobile)
        pin = importer.verify(self.mobile)
        strings = importer.parse_json((self.mobile / "ios/Vendor/AtumDesign/Localizable.xcstrings").read_bytes())["strings"]
        self.assertNotIn("phone.trust", strings)
        self.assertEqual(pin["exportManifestSha256"], importer.digest(files["manifest.json"]))

    def test_apply_mode_on_a_pre_policy_pin_records_the_pristine_manifest(self):
        files = copy_exports()
        self.write_policy(EMPTY_POLICY)
        importer.install(self.mobile, files, "a" * 40)
        lock = self.mobile / "atum-design.lock"
        lock.write_bytes(importer.json_bytes({"schemaVersion": 1, "repository": importer.REPOSITORY,
                                              "revision": "a" * 40,
                                              "manifestSha256": importer.digest(files["manifest.json"])}))
        with self.assertRaisesRegex(importer.ImportFailure, "exportManifestSha256"):
            importer.verify(self.mobile)
        self.write_policy({**EMPTY_POLICY, **SHIP})
        importer.apply_committed_policy(self.mobile)
        self.assertEqual(importer.verify(self.mobile)["exportManifestSha256"], importer.digest(files["manifest.json"]))

    def test_hand_edited_vendor_fails_idempotence(self):
        importer.install(self.mobile, copy_exports(), "a" * 40)
        vendor = self.mobile / "ios/Vendor/AtumDesign"
        catalog = importer.parse_json((vendor / "Localizable.xcstrings").read_bytes())
        catalog["strings"]["device.oldTitle"] = unit("Back again")
        catalog["strings"]["device.newTitle"]["localizations"]["en"]["stringUnit"]["value"] = "x"
        (vendor / "Localizable.xcstrings").write_bytes(importer.json_bytes(catalog))
        contract = importer.parse_json((vendor / "copy-contract.json").read_bytes())
        contract["parameters"]["device.oldTitle"] = []
        (vendor / "copy-contract.json").write_bytes(importer.json_bytes(contract))
        manifest = importer.parse_json((vendor / "manifest.json").read_bytes())
        for name in ("Localizable.xcstrings", "copy-contract.json"):
            manifest["files"][name] = importer.digest((vendor / name).read_bytes())
        (vendor / "manifest.json").write_bytes(importer.json_bytes(manifest))
        lock = importer.parse_json((self.mobile / "atum-design.lock").read_bytes())
        lock["manifestSha256"] = importer.digest((vendor / "manifest.json").read_bytes())
        (self.mobile / "atum-design.lock").write_bytes(importer.json_bytes(lock))
        with self.assertRaisesRegex(importer.ImportFailure, "rename target already exists"):
            importer.verify(self.mobile)

    def test_stale_policy_entries_fail_a_fresh_import(self):
        for field, value in (("dropKeys", ["desktop.drop.one", "gone.key"]),
                             ("dropKeyPrefixes", ["desktop.keep.", "gone."]),
                             ("dropNamespaces", ["gone", "space.unused"]),
                             ("renameKeys", {"device.oldTitle": "device.newTitle", "gone.key": "gone.new"})):
            with self.subTest(field=field), self.assertRaisesRegex(importer.ImportFailure, "match nothing"):
                importer.apply_ship_policy(copy_exports(), policy(**{**SHIP, field: value}), fresh=True)
        with self.assertRaisesRegex(importer.ImportFailure, "matches nothing in glyphs.json"):
            importer.apply_ship_policy(copy_exports(), policy(**{**SHIP, "dropJsonEntries": {"glyphs.json": ["Gone"]}}), fresh=True)
        # Already-filtered vendor folders are re-checked without the staleness rule.
        shipped = importer.apply_ship_policy(copy_exports(), policy(**SHIP), fresh=True)
        self.assertEqual(importer.apply_ship_policy(shipped, policy(**SHIP)), shipped)

    def test_an_override_the_export_already_carries_must_be_deleted(self):
        same = {locale: "Before" for locale in sorted(importer.LOCALES)}
        with self.assertRaisesRegex(importer.ImportFailure, "already the export's text"):
            importer.apply_ship_policy(copy_exports(), policy(**{**SHIP, "overrides": {"device.reviewBody": same}}), fresh=True)

    def test_keep_keys_rename_collisions_and_split_composed_keys_fail_closed(self):
        with self.assertRaisesRegex(importer.ImportFailure, "keepKeys entry is also dropped"):
            policy(**{**SHIP, "dropKeys": ["desktop.drop.one", "desktop.keep.buy"]})
        with self.assertRaisesRegex(importer.ImportFailure, "keepKeys entry is missing"):
            importer.apply_ship_policy(copy_exports(), policy(**{**SHIP, "keepKeys": ["desktop.keep.gone"]}), fresh=True)
        with self.assertRaisesRegex(importer.ImportFailure, "rename target already exists"):
            importer.apply_ship_policy(copy_exports(), policy(**{**SHIP, "renameKeys": {"device.oldTitle": "phone.trust"}}))
        with self.assertRaisesRegex(importer.ImportFailure, "splits a composed copy key"):
            importer.apply_ship_policy(copy_exports(), policy(**{**SHIP, "dropKeys": ["count.items.n=1", "desktop.drop.one"]}))

    def test_policy_file_must_be_canonical_complete_and_well_formed(self):
        good = importer.json_bytes({**EMPTY_POLICY, **SHIP})
        importer.load_policy(good)
        with self.assertRaisesRegex(importer.ImportFailure, "canonical"):
            importer.load_policy(good.replace(b"\n", b"\r\n"))
        for bad in ({**EMPTY_POLICY, "schemaVersion": 2},
                    {key: value for key, value in EMPTY_POLICY.items() if key != "overrides"},
                    {**EMPTY_POLICY, "dropKeys": ["b", "a"]},
                    {**EMPTY_POLICY, "dropKeyPrefixes": ["no.trailing.dot"]},
                    {**EMPTY_POLICY, "dropNamespaces": ["trailing.dot."]},
                    {**EMPTY_POLICY, "overrides": {"k": {"en": "only English"}}},
                    {**EMPTY_POLICY, "renameKeys": {"a": "b", "b": "c"}},
                    {**EMPTY_POLICY, "dropJsonEntries": {"manifest.json": ["files"]}},
                    {**EMPTY_POLICY, "dropJsonEntries": {"Localizable.xcstrings": ["strings"]}}):
            with self.subTest(bad=bad), self.assertRaises(importer.ImportFailure):
                importer.load_policy(importer.json_bytes(bad))

    def test_install_requires_the_policy_file(self):
        (self.mobile / importer.POLICY).unlink()
        with self.assertRaisesRegex(importer.ImportFailure, "ship policy is required"):
            importer.install(self.mobile, copy_exports(), "a" * 40)

    def test_drop_files_removes_non_runtime_exports_and_verifies_compiled_eclipse_mark(self):
        dropped = ["ATTRIBUTION.md", "colors.json", "fixtures/phone.json", "marks/eclipse.json", "phone-copy-map.json"]
        self.write_policy({**EMPTY_POLICY, **SHIP, "dropFiles": dropped})
        files = copy_exports()
        importer.install(self.mobile, files, "a" * 40)
        pin = importer.verify(self.mobile)
        self.assertEqual(pin["eclipseSvgSha256"], importer.digest(b"<svg/>"))
        vendor = self.mobile / "ios/Vendor/AtumDesign"
        for rel in dropped:
            self.assertFalse((vendor / rel).exists(), rel)
        self.assertTrue((vendor / "marks/atom.json").is_file())
        # Tampering the compiled eclipse mark still fails offline verify even without marks/eclipse.json.
        (self.mobile / importer.ECLIPSE_ASSET).write_bytes(b"<svg>tampered</svg>")
        with self.assertRaisesRegex(importer.ImportFailure, "Eclipse image asset"):
            importer.verify(self.mobile)
        # Required runtime files cannot be dropped.
        for forbidden in ("manifest.json", "Localizable.xcstrings", "copy-contract.json",
                          "atum-kit-tokens.json", "marks/atom.json"):
            with self.subTest(forbidden=forbidden), self.assertRaisesRegex(importer.ImportFailure, "cannot drop required"):
                policy(dropFiles=[forbidden])
        # Stale dropFiles fail fresh import.
        with self.assertRaisesRegex(importer.ImportFailure, "match nothing"):
            importer.apply_ship_policy(copy_exports(), policy(dropFiles=["nonexistent.json"]), fresh=True)
