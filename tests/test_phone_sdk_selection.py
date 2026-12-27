"""The app source pins the exact reviewed phone SDK producer commit everywhere."""
import hashlib
import json
from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]
URL = "https://github.com/atum-platform/atum-matrix-rust-components-swift.git"
IDENTITY = "atum-matrix-rust-components-swift"
TAG = "26.12.17-atum.2"
REVISION = "a315f858275b9889e1f02caf2276921fbeddd601"
CHECKSUM = "3523cfc0555de6b4dc95703937a3aa9221d3280df23ce75dcc9a7ee5e8cbeeeb"
STOCK_URL = "matrix-org/matrix-rust-components-swift"
STOCK_REVISION = "55650a2320cc6e3264c1d5508a5094f8dd7e51a5"
PROJECT = ROOT / "ios/AtumMobile.xcodeproj"


class PhoneSDKSelectionTests(unittest.TestCase):
    def test_project_manifest_pins_the_reviewed_producer_by_revision(self):
        manifest = (ROOT / "ios/project.yml").read_text()
        self.assertIn(f"  MatrixRustSDK:\n    url: {URL}\n    revision: {REVISION}\n", manifest)
        self.assertNotIn(STOCK_URL, manifest)
        self.assertNotIn(STOCK_REVISION, manifest)

    def test_generated_project_has_one_matrix_reference_at_the_same_pin(self):
        pbx = (PROJECT / "project.pbxproj").read_text()
        references = re.findall(
            r'(\w{24}) /\* XCRemoteSwiftPackageReference "([^"]+)" \*/ = \{\n'
            r"\t\t\tisa = XCRemoteSwiftPackageReference;\n"
            r'\t\t\trepositoryURL = "([^"]+)";\n'
            r"\t\t\trequirement = \{\n\t\t\t\tkind = (\w+);\n\t\t\t\trevision = (\w+);",
            pbx,
        )
        matrix = [item for item in references if "matrix" in item[2]]
        self.assertEqual(len(matrix), 1)
        identifier, name, url, kind, revision = matrix[0]
        self.assertEqual((name, url, kind, revision), (IDENTITY, URL, "revision", REVISION))
        product = re.search(
            r"/\* MatrixRustSDK \*/ = \{\n\t\t\tisa = XCSwiftPackageProductDependency;\n"
            r"\t\t\tpackage = (\w{24}) ", pbx)
        self.assertEqual(product.group(1), identifier)
        self.assertNotIn(STOCK_URL, pbx)
        self.assertNotIn(STOCK_REVISION, pbx)

    def test_resolved_file_pins_the_same_revision_and_identity(self):
        resolved = json.loads((
            PROJECT / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
        ).read_text())
        matrix = [pin for pin in resolved["pins"] if "matrix" in pin["location"]]
        self.assertEqual(len(matrix), 1)
        self.assertEqual(matrix[0]["identity"], IDENTITY)
        self.assertEqual(matrix[0]["location"], URL)
        self.assertEqual(matrix[0]["state"], {"revision": REVISION})
        inventory = json.loads((ROOT / "THIRD-PARTY.json").read_text())
        app_locks = [lock for lock in inventory["swiftPackages"]
                     if any(pin["identity"] == IDENTITY for pin in lock["pins"])]
        self.assertEqual(app_locks, [resolved])

    def test_notices_name_the_selected_pin_and_the_bundled_license_matches(self):
        root = (ROOT / "NOTICE").read_bytes()
        self.assertFalse((ROOT / "ios/App/Resources/NOTICE").exists(),
                         "ios/App/Resources/NOTICE must stay deduplicated; bundle root ../NOTICE")
        self.assertIn("path: ../NOTICE", (ROOT / "ios/project.yml").read_text())
        pbx = (PROJECT / "project.pbxproj").read_text()
        self.assertIn("NOTICE in Resources", pbx)
        text = root.decode()
        pack = json.loads((ROOT / "sdk/phone-26.12.17/source.json").read_text())
        self.assertEqual(
            hashlib.sha256((ROOT / pack["patch"]).read_bytes()).hexdigest(),
            pack["patchSHA256"],
        )
        for value in (IDENTITY, TAG, REVISION, CHECKSUM, pack["upstreamRevision"],
                      pack["patchSHA256"],
                      "d51565fb3b513241b0157c9f21f6181e50dc1177",
                      "88380e0c24c68f7e691118cee6f8c9468ef0b451493b0ad0f6c11072f5bc4dbb",
                      "a8f8ba8f09da8d5421b7033d23c70545fb2b42f5c42ce155dcdb9957e04a515c",
                      pack["swiftDistribution"]["revision"]):
            self.assertIn(value, text)
        self.assertNotIn(STOCK_REVISION, text)
        license_bytes = (ROOT / "ios/App/Resources/MatrixRustSDK-LICENSE.txt").read_bytes()
        self.assertEqual(hashlib.sha256(license_bytes).hexdigest(), pack["licenseSHA256"])


    def test_founder_reconciliation_uses_the_selected_authoritative_fetch(self):
        runtime = (ROOT / "ios/App/MatrixLiveRuntime.swift").read_text()
        model = "\n".join(
            path.read_text()
            for path in sorted((ROOT / "ios/App").glob("LiveAppModel*.swift"))
        )
        self.assertIn("room.fetchGlobalAccountDataRaw(", runtime)
        self.assertIn("fetchFounderChatMarker(roomID: roomID)", model)

    def test_product_high_entropy_migration_stays_disabled(self):
        for path in (ROOT / "ios/App").rglob("*.swift"):
            self.assertNotIn(".highEntropyPassphrase", path.read_text(), str(path))


if __name__ == "__main__":
    unittest.main()
