"""Check iOS project source registration and Release metadata."""

from pathlib import Path
import fnmatch
import importlib.util
import json
import plistlib
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios/App"
PROJECT = ROOT / "ios/AtumMobile.xcodeproj/project.pbxproj"


class IOSProjectSourcesTests(unittest.TestCase):
    @staticmethod
    def objects():
        return dict(re.findall(
            r"\t\t([0-9A-F]{24})(?: /\* [^\n]*? \*/)? = \{\n(.*?)\n\t\t\};",
            PROJECT.read_text(), re.S,
        ))

    def test_every_multiline_object_opens_with_its_isa(self):
        # Xcode refuses to load a project whose object has an entry before
        # its `isa` (a child reference spliced above `isa = PBXGroup;`), while
        # the regex checks below still pass. Portable stand-in for `plutil -lint`.
        broken = re.findall(
            r"^\t\t([0-9A-F]{24}(?: /\* [^\n]*? \*/)?) = \{\n(?!\t\t\tisa = )",
            PROJECT.read_text(), re.M,
        )
        self.assertEqual(broken, [], "project objects whose first entry is not `isa`")

    def test_extensions_link_extension_core_and_exclude_app_monoliths(self):
        objects = self.objects()
        project = PROJECT.read_text()
        product_refs = dict(re.findall(
            r"([0-9A-F]{24}) /\* ([^*\n]+) \*/ = \{isa = XCSwiftPackageProductDependency;[^\n]*?productName = ([^;\n]+);",
            project,
        ))
        # Match multiline XCSwiftPackageProductDependency blocks too.
        for obj_id, body in objects.items():
            if "isa = XCSwiftPackageProductDependency;" in body:
                match = re.search(r"productName = ([^;\n]+);", body)
                if match:
                    product_refs[obj_id] = match.group(1).strip('"')
        for target_name in ("AtumNotifications", "AtumShare", "AtumWidgets",
                            "AtumNotificationsTests", "AtumShareTests", "AtumWidgetsTests"):
            target = next(value for value in objects.values()
                          if "isa = PBXNativeTarget;" in value and f"name = {target_name};" in value)
            deps_match = re.search(r"packageProductDependencies = \((.*?)\);", target, re.S)
            self.assertIsNotNone(deps_match, target_name)
            dep_ids = re.findall(r"([0-9A-F]{24}) /\* .*? \*/,", deps_match.group(1))
            products = {product_refs[dep_id] for dep_id in dep_ids}
            self.assertIn("AtumExtensionCore", products, target_name)
            for forbidden in ("AtumNativeAPI", "AtumChat", "AtumDrive", "AtumVoiceNote",
                              "AtumRichText", "AtumTelemetry", "AtumDesign", "Sentry", "Textual"):
                self.assertNotIn(forbidden, products, f"{target_name} must not link {forbidden}")

    def test_every_app_swift_file_is_a_source_build_file(self):
        project = PROJECT.read_text()
        files = sorted(path for path in APP.rglob("*.swift") if path.is_file())
        self.assertTrue(files)
        missing = []
        for path in files:
            name = path.name
            reference = re.search(
                rf"\b[0-9A-F]{{24}} /\* {re.escape(name)} \*/ = \{{isa = PBXFileReference;",
                project,
            )
            build = re.search(
                rf"\b[0-9A-F]{{24}} /\* {re.escape(name)} in Sources \*/ = \{{isa = PBXBuildFile;",
                project,
            )
            membership = re.search(
                rf"\b[0-9A-F]{{24}} /\* {re.escape(name)} in Sources \*/,",
                project,
            )
            if not (reference and build and membership):
                missing.append(str(path.relative_to(ROOT)))
        self.assertEqual(missing, [], "App Swift files missing from generated Sources phase")

    def test_work_sources_belong_only_to_the_mobile_app(self):
        objects = self.objects()
        project = PROJECT.read_text()
        refs = dict(re.findall(
            r'([0-9A-F]{24}) /\* .*? \*/ = \{isa = PBXFileReference; [^\n]*?path = "?([^;"\n]+\.swift)"?;',
            project,
        ))
        builds = dict(re.findall(
            r"([0-9A-F]{24}) /\* .*? in Sources \*/ = \{isa = PBXBuildFile; fileRef = ([0-9A-F]{24})",
            project,
        ))
        work = next(group for group in objects.values() if "path = Work;" in group)
        work_ids = set(re.findall(r"([0-9A-F]{24}) /\* .*? \*/,", work))
        memberships = []
        for target in objects.values():
            if "isa = PBXNativeTarget;" not in target:
                continue
            name = re.search(r"\bname = ([^;]+);", target)[1]
            phase = re.search(r"([0-9A-F]{24}) /\* Sources \*/", target)[1]
            for build in re.findall(r"([0-9A-F]{24}) /\* .*? in Sources \*/,", objects[phase]):
                if builds.get(build) in work_ids:
                    memberships.append((name, refs[builds[build]]))
        self.assertCountEqual(memberships, [
            ("AtumMobile", path.name) for path in (APP / "Work").glob("*.swift")
        ])

    def test_company_work_sources_belong_only_to_the_mobile_app(self):
        objects = self.objects()
        project = PROJECT.read_text()
        refs = dict(re.findall(
            r'([0-9A-F]{24}) /\* .*? \*/ = \{isa = PBXFileReference; [^\n]*?path = "?([^;"\n]+\.swift)"?;',
            project,
        ))
        builds = dict(re.findall(
            r"([0-9A-F]{24}) /\* .*? in Sources \*/ = \{isa = PBXBuildFile; fileRef = ([0-9A-F]{24})",
            project,
        ))
        company_work = next(group for group in objects.values() if "path = CompanyWork;" in group)
        company_work_ids = set(re.findall(r"([0-9A-F]{24}) /\* .*? \*/,", company_work))
        memberships = []
        for target in objects.values():
            if "isa = PBXNativeTarget;" not in target:
                continue
            name = re.search(r"\bname = ([^;]+);", target)[1]
            phase = re.search(r"([0-9A-F]{24}) /\* Sources \*/", target)[1]
            for build in re.findall(r"([0-9A-F]{24}) /\* .*? in Sources \*/,", objects[phase]):
                if builds.get(build) in company_work_ids:
                    memberships.append((name, refs[builds[build]]))
        self.assertCountEqual(memberships, [
            ("AtumMobile", path.name) for path in (APP / "CompanyWork").glob("*.swift")
        ])

    def test_app_sources_resolve_under_their_actual_groups(self):
        # A file can be in Sources but resolve under Products or another
        # unrelated group. Follow the generated group paths from App.
        objects = self.objects()
        paths = dict(re.findall(
            r'([0-9A-F]{24}) /\* .*? \*/ = \{isa = PBXFileReference; [^\n]*?path = "?([^;"\n]+\.swift)"?;',
            PROJECT.read_text(),
        ))

        def sources(group, directory):
            for child in re.findall(r"([0-9A-F]{24}) /\* .*? \*/,", group):
                if child in paths:
                    yield directory / paths[child]
                elif "isa = PBXGroup;" in objects.get(child, ""):
                    nested = objects[child]
                    path = re.search(r'path = "?([^;"\n]+)"?;', nested)
                    yield from sources(nested, directory / (path[1] if path else ""))

        app = next(group for group in objects.values()
                   if "isa = PBXGroup;" in group and "path = App;" in group)
        expected = {file.relative_to(APP) for file in APP.rglob("*.swift") if file.is_file()}
        self.assertEqual(set(sources(app, Path())), expected)

    def test_new_founder_raven_view_is_in_the_committed_project(self):
        project = PROJECT.read_text()
        self.assertIn("FounderRavenAvatar.swift in Sources", project)
        self.assertIn("FounderRavenAvatar.swift */ = {isa = PBXFileReference;", project)

    def test_every_app_test_swift_file_is_in_the_app_test_sources_phase(self):
        objects = self.objects()
        target = next(value for value in objects.values()
                      if "isa = PBXNativeTarget;" in value and "name = AtumMobileTests;" in value)
        phase_id = re.search(r"([0-9A-F]{24}) /\* Sources \*/", target)[1]
        build_ids = set(re.findall(r"([0-9A-F]{24}) /\* .*? in Sources \*/,", objects[phase_id]))
        project = PROJECT.read_text()
        references = {reference_id for build_id, reference_id in re.findall(
            r"([0-9A-F]{24}) /\* .*? in Sources \*/ = \{isa = PBXBuildFile; fileRef = ([0-9A-F]{24})",
            project,
        ) if build_id in build_ids}
        group = next(value for value in objects.values() if "path = AppTests;" in value)
        group_ids = set(re.findall(r"([0-9A-F]{24}) /\* .*? \*/,", group))
        registered = {name.strip('"') for reference_id, name in re.findall(
            r'([0-9A-F]{24}) /\* .*? \*/ = \{isa = PBXFileReference; [^\n]*?path = ([^;\n]+\.swift"?);',
            project,
        ) if reference_id in references & group_ids}
        files = {path.name for path in ROOT.joinpath("ios/AppTests").glob("*.swift")}
        self.assertTrue(files)
        self.assertEqual(sorted(files - registered), [], "Swift files missing from AtumMobileTests Sources")

    def test_release_excludes_debug_hosts_and_has_no_scripted_flags(self):
        objects = self.objects()
        target = next(value for value in objects.values()
                      if "isa = PBXNativeTarget;" in value and "name = AtumMobile;" in value)
        config_id = re.search(r"buildConfigurationList = ([0-9A-F]{24})", target)[1]
        release_id = re.search(r"([0-9A-F]{24}) /\* Release \*/", objects[config_id])[1]
        release = objects[release_id]
        self.assertIn("SWIFT_ACTIVE_COMPILATION_CONDITIONS = ATUM_MATRIX_SDK_COMBINED_OAUTH;", release)
        self.assertNotIn("ATUM_IOS_COMBINED_SIGN_IN =", PROJECT.read_text())
        self.assertNotIn("ATUM_IOS_APPLE_SOURCES_INTERNAL =", PROJECT.read_text())
        app_info = plistlib.loads((APP / "Info.plist").read_bytes())
        self.assertEqual(app_info.get("AtumAppleSourcesInternal"), "$(ATUM_IOS_APPLE_SOURCES_INTERNAL)")
        excluded = re.search(r"EXCLUDED_SOURCE_FILE_NAMES = \((.*?)\);", release, re.S)[1]
        patterns = [line.strip().rstrip(',').strip('"') for line in excluded.splitlines()]
        for path in [*APP.joinpath("Debug").glob("*.swift"),
                     *APP.rglob("Scripted*.swift")]:
            self.assertTrue(any(fnmatch.fnmatch(path.name, pattern) for pattern in patterns), path)
        for config in objects.values():
            if "name = Release;" in config:
                flags = re.findall(r"(?:SWIFT_ACTIVE_COMPILATION_CONDITIONS|OTHER_SWIFT_FLAGS) = (.*?);",
                                   config, re.S)
                self.assertNotRegex(" ".join(flags), r"DEBUG|SCRIPTED|ATUM_DEMO_RELEASE")
        self.assertNotIn("ATUM_DEMO_RELEASE", (APP / "AtumMobileApp.swift").read_text())

    def test_notifications_release_excludes_scripted_sources(self):
        objects = self.objects()
        target = next(value for value in objects.values()
                      if "isa = PBXNativeTarget;" in value and "name = AtumNotifications;" in value)
        config_id = re.search(r"buildConfigurationList = ([0-9A-F]{24})", target)[1]
        release_id = re.search(r"([0-9A-F]{24}) /\* Release \*/", objects[config_id])[1]
        self.assertRegex(objects[release_id],
                         r'EXCLUDED_SOURCE_FILE_NAMES = \(\s*"\$\(inherited\)",\s*"Scripted\*\.swift",\s*\);')

    def test_widgets_release_excludes_widget_fixtures(self):
        objects = self.objects()
        target = next(value for value in objects.values()
                      if "isa = PBXNativeTarget;" in value and "name = AtumWidgets;" in value)
        config_id = re.search(r"buildConfigurationList = ([0-9A-F]{24})", target)[1]
        release_id = re.search(r"([0-9A-F]{24}) /\* Release \*/", objects[config_id])[1]
        self.assertRegex(objects[release_id],
                         r'EXCLUDED_SOURCE_FILE_NAMES = \(\s*"\$\(inherited\)",\s*"?WidgetFixtures\.swift"?,\s*\);')
        fixtures = (ROOT / "ios/Widgets/WidgetFixtures.swift").read_text().strip()
        self.assertTrue(fixtures.startswith("#if DEBUG\n"))
        self.assertTrue(fixtures.endswith("#endif"))

    def test_shared_scenarios_and_app_debug_sources_are_compile_time_debug_only(self):
        paths = [*APP.joinpath("Debug").glob("*.swift"),
                 *APP.rglob("Scripted*.swift"),
                 *ROOT.joinpath("ios/Sources/AtumChat/Scripted").glob("*.swift"),
                 ROOT / "ios/Sources/AtumChat/LaunchArguments.swift"]
        for path in paths:
            text = path.read_text().strip()
            self.assertTrue(text.startswith("#if DEBUG\n"), path)
            self.assertTrue(text.endswith("#endif"), path)
        spec = (ROOT / "ios/project.yml").read_text()
        app_spec = spec.split("  AtumMobile:\n", 1)[1].split("  AtumNotifications:\n", 1)[0]
        self.assertNotIn("AtumPrototype", app_spec)
        # The only fixtures the app target may list are Scripted*.swift files,
        # which Release excludes (EXCLUDED_SOURCE_FILE_NAMES) and which compile
        # their fixture code only under DEBUG.
        fixture_lines = [line for line in app_spec.splitlines() if "Fixtures" in line]
        for line in fixture_lines:
            self.assertRegex(line.strip(), r"^- path: [\w/]*/Scripted\w*\.swift$")
        scheme = (PROJECT.parent / "xcshareddata/xcschemes/AtumMobile.xcscheme").read_text()
        self.assertRegex(scheme, r'TestAction\s+buildConfiguration = "Debug"')

    def test_privacy_manifests_are_bundled_in_their_own_targets(self):
        objects = self.objects()
        for target_name, directory in [("AtumMobile", "App"), ("AtumNotifications", "Notifications"),
                                       ("AtumShare", "Share")]:
            target = next(value for value in objects.values()
                          if "isa = PBXNativeTarget;" in value and f"name = {target_name};" in value)
            phase_id = re.search(r"([0-9A-F]{24}) /\* Resources \*/", target)[1]
            # Each bundle must have one manifest, without duplicate basename resources.
            self.assertEqual(objects[phase_id].count("PrivacyInfo.xcprivacy in Resources"), 1)
            manifest = plistlib.loads((ROOT / f"ios/{directory}/PrivacyInfo.xcprivacy").read_bytes())
            self.assertFalse(manifest["NSPrivacyTracking"])
            self.assertEqual(manifest["NSPrivacyTrackingDomains"], [])
            types = {item["NSPrivacyCollectedDataType"].removeprefix("NSPrivacyCollectedDataType"): item
                     for item in manifest["NSPrivacyCollectedDataTypes"]}
            required = {"Name", "UserID", "DeviceID", "EmailsOrTextMessages", "PhotosorVideos", "OtherUserContent"}
            if target_name == "AtumMobile":
                # OtherDataTypes: Moon's intake (date of birth, birth time, birth city, gender), REL-B2/B5.
                # PerformanceData: Sentry app-hang reports (2026-12-10).
                # Contacts: the one picked phone number or email an assistant
                # looks up on this iPhone (REQ-APPLE-INTEGRATIONS-01 Wave 3, OD-4).
                required |= {"EmailAddress", "PurchaseHistory", "CustomerSupport", "CrashData",
                             "OtherDiagnosticData", "PerformanceData", "ProductInteraction", "AudioData",
                             "OtherDataTypes", "Contacts"}
            if target_name == "AtumNotifications":
                required.add("AudioData")
                self.assertEqual(types["AudioData"]["NSPrivacyCollectedDataTypePurposes"],
                                 ["NSPrivacyCollectedDataTypePurposeAppFunctionality"])
            if target_name == "AtumShare":
                # The shared text, links, photos, videos and files the extension stages for the app (REL-B5).
                required = {"EmailsOrTextMessages", "PhotosorVideos", "OtherUserContent"}
            self.assertEqual(set(types), required)
            for item in types.values():
                self.assertFalse(item["NSPrivacyCollectedDataTypeTracking"])
                self.assertTrue(item["NSPrivacyCollectedDataTypePurposes"])
            for name in required - {"CrashData", "OtherDiagnosticData", "PerformanceData"}:
                self.assertTrue(types[name]["NSPrivacyCollectedDataTypeLinked"], name)
            reasons = {item["NSPrivacyAccessedAPIType"].removeprefix("NSPrivacyAccessedAPICategory"):
                       set(item["NSPrivacyAccessedAPITypeReasons"])
                       for item in manifest["NSPrivacyAccessedAPITypes"]}
            expected = {"FileTimestamp": {"C617.1"}}
            if target_name == "AtumMobile":
                expected.update(UserDefaults={"CA92.1"}, SystemBootTime={"35F9.1"}, DiskSpace={"E174.1"},
                                FileTimestamp={"C617.1", "3B52.1"}, ActiveKeyboards={"54BD.1"})
            self.assertEqual(reasons, expected)

    def test_licences_screen_contains_complete_retained_legal_texts(self):
        spec = importlib.util.spec_from_file_location("ios_licences", ROOT / "scripts/generate-ios-licences.py")
        generator = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(generator)
        index = generator.OUTPUT.read_text()
        self.assertEqual(index, generator.render(), "Regenerate the bundled licence index")
        self.assertIn("ThirdPartyLicences.json in Resources", PROJECT.read_text())
        entries = json.loads(index)
        self.assertEqual(len(entries), len(generator.SOURCES))
        bodies = []
        for entry, (title, source) in zip(entries, generator.SOURCES):
            self.assertEqual(entry["title"], title)
            if entry["bundle"] == "design":
                self.assertEqual(source, "ios/Vendor/AtumDesign/" + entry["resource"])
                self.assertIn(entry["resource"], json.loads(
                    (ROOT / "ios/Vendor/AtumDesign/manifest.json").read_text())["files"])
            else:
                self.assertEqual(entry["resource"], Path(source).name)
                self.assertIn(entry["resource"] + " in Resources", PROJECT.read_text())
            bodies.append((ROOT / source).read_bytes().decode("utf-8"))
        text = "\n\n".join(bodies)
        # New licences in either inventory must not silently disappear from the screen.
        inventory = json.loads((ROOT / "THIRD-PARTY.json").read_text())
        paths = [*(ROOT / "LICENSES").glob("*"),
                 *(ROOT / path for path in inventory["notices"]
                   if Path(path).name == "LICENSE" or "-LICENSE.txt" in path)]
        for path in paths:
            self.assertIn(path.read_bytes().decode("utf-8"), text, str(path))
        for path in (APP / "Resources/ThirdPartyNotices").glob("*.txt"):
            self.assertIn(path.read_bytes().decode("utf-8"), text, str(path))
        self.assertNotIn((ROOT / "NOTICE").read_text(), text)
        pbx = PROJECT.read_text()
        self.assertIn("NOTICE in Resources", pbx)
        self.assertNotIn("rich-text-notices.json in Resources", pbx)
        screen = (APP / "Account/LegalScreens.swift").read_text()
        self.assertNotIn('forResource: "NOTICE"', screen)
        self.assertNotIn('AtumDesign.data(for: "ATTRIBUTION.md")', screen)


if __name__ == "__main__":
    unittest.main()
