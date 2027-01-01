"""Every copy key the phone names must be in the pinned export.

`LiveDesign.text` stops the app on a key the pin does not carry, and `AtumCopy.text`
needs the key in both `Localizable.xcstrings` and the `copy-contract.json`
parameters. Swift tests only reach the enums they list; this reads every key literal
in the shipped Swift sources and the app's externalized copy tables.
A literal ending in "." is a prefix completed at run time; it cannot be checked here
and stays the job of its own Swift test or `copy.contains` guard.
"""

from pathlib import Path
import json
import re
import unicodedata
import unittest


ROOT = Path(__file__).resolve().parents[1]
VENDOR = ROOT / "ios/Vendor/AtumDesign"
SOURCES = [ROOT / "ios/App", ROOT / "ios/Sources", ROOT / "ios/Notifications"]
KEY = re.compile(r'"((?:desktop|src|shared)\.[A-Za-z0-9_.\-=]+)"')
WORK_COPY = "src.matrix.mobile-copy.mobileScreensCopy.work."
ATTENTION_COPY = "src.matrix.attention-copy.copies."
RETIRED_KEYS = (
    WORK_COPY + "planRow",
    WORK_COPY + "consent",
    "src.matrix.app-bots.panel.panelCopy",
    "shared.matrix-company-copy.copy.channelOpenFailed",
    ATTENTION_COPY + "items.disk_critical",
    ATTENTION_COPY + "items.disk_low",
    ATTENTION_COPY + "snooze",
)
# Catch suffixes used by copy wrappers and the attention policy's raw values.
RETIRED_REFERENCE = re.compile(
    rf"\b(?:{'|'.join(map(re.escape, RETIRED_KEYS))}|channelOpenFailed|disk_critical|disk_low)\b"
)

# Keys the pin does not carry yet. Each is read only after `design.copy.contains`
# says it is there, with a fallback or nothing shown. Remove an entry once the key
# lands in the pin; add one only if its reader already guards it or gains a guard.
PENDING = {
    "src.matrix.model-picker-copy.COPY.taglineEveryday",
    "src.matrix.model-picker-copy.COPY.taglineHard",
    "src.matrix.model-picker-copy.COPY.options",
    "src.matrix.model-picker-copy.COPY.provider",
    "src.matrix.model-picker-copy.COPY.allProviders",
    "src.matrix.model-picker-copy.COPY.unavailable",
    "src.matrix.model-picker-copy.COPY.modelLoading",
    "src.matrix.model-picker-copy.COPY.modelCount.one",
    "src.matrix.model-picker-copy.COPY.modelCount.other",

    # Recovery sign-out timeout
    "src.matrix.mobile-copy.mobilePhoneCopy.recoverySignOutWait",
    "src.matrix.mobile-copy.mobilePhoneCopy.recoverySignOutWaiting",

    # Sign-out exits (AUTH-FX2, #126): phone approval cleanup and keep-recovery sign-out
    "src.matrix.mobile-copy.mobilePhoneCopy.phoneApprovalSignOutBlocked",
    "src.matrix.mobile-copy.mobilePhoneCopy.signOutKeepingRecovery",
    "src.matrix.mobile-copy.mobilePhoneCopy.signOutKeepingRecoveryBody",

    # Team Space Activity, Drafts, pinned messages, and saved messages
    "src.matrix.team-space.activity-copy.copy.all",
    "src.matrix.team-space.activity-copy.copy.emptyAllBody",
    "src.matrix.team-space.activity-copy.copy.emptyAllTitle",
    "src.matrix.team-space.activity-copy.copy.emptyMentionsBody",
    "src.matrix.team-space.activity-copy.copy.emptyMentionsTitle",
    "src.matrix.team-space.activity-copy.copy.failed",
    "src.matrix.team-space.activity-copy.copy.filterLabel",
    "src.matrix.team-space.activity-copy.copy.loadMore",
    "src.matrix.team-space.activity-copy.copy.mention",
    "src.matrix.team-space.activity-copy.copy.mentions",
    "src.matrix.team-space.activity-copy.copy.open",
    "src.matrix.team-space.activity-copy.copy.someone",
    "src.matrix.team-space.activity-copy.copy.threadReply",
    "src.matrix.team-space.activity-copy.copy.title",
    "src.matrix.team-space.activity-copy.copy.unread",
    "src.matrix.team-space.pinned-copy.copy.noPinnedMessages",
    "src.matrix.team-space.pinned-copy.copy.pinnedMessageCount.one",
    "src.matrix.team-space.pinned-copy.copy.pinnedMessageCount.other",
    "src.matrix.team-space.pinned-copy.copy.pinnedMessageUnavailable",
    "src.matrix.team-space.pinned-copy.copy.pinnedMessages",
    "src.matrix.team-space.saved-messages-copy.copy.emptyBody",
    "src.matrix.team-space.saved-messages-copy.copy.emptyTitle",
    "src.matrix.team-space.saved-messages-copy.copy.failed",
    "src.matrix.team-space.saved-messages-copy.copy.title",
    "src.matrix.team-space.saved-messages-copy.copy.unavailable",
    "src.matrix.team-space.saved-messages-copy.copy.unavailableBody",
    "src.matrix.team-space.saved-messages-copy.copy.you",
    "shared.matrix-company-copy.copy.searchLoadMore",

    # Company and room threads
    "src.matrix.team-space.company-threads-copy.copy.actionFailed",
    "src.matrix.team-space.company-threads-copy.copy.emptyFollowingBody",
    "src.matrix.team-space.company-threads-copy.copy.emptyFollowingTitle",
    "src.matrix.team-space.company-threads-copy.copy.emptyRecentBody",
    "src.matrix.team-space.company-threads-copy.copy.emptyRecentTitle",
    "src.matrix.team-space.company-threads-copy.copy.emptyUnreadBody",
    "src.matrix.team-space.company-threads-copy.copy.emptyUnreadTitle",
    "src.matrix.team-space.company-threads-copy.copy.filterLabel",
    "src.matrix.team-space.company-threads-copy.copy.follow",
    "src.matrix.team-space.company-threads-copy.copy.following",
    "src.matrix.team-space.company-threads-copy.copy.lastReply",
    "src.matrix.team-space.company-threads-copy.copy.loadMore",
    "src.matrix.team-space.company-threads-copy.copy.markRead",
    "src.matrix.team-space.company-threads-copy.copy.noPreview",
    "src.matrix.team-space.company-threads-copy.copy.open",
    "src.matrix.team-space.company-threads-copy.copy.recent",
    "src.matrix.team-space.company-threads-copy.copy.replies.one",
    "src.matrix.team-space.company-threads-copy.copy.replies.other",
    "src.matrix.team-space.company-threads-copy.copy.title",
    "src.matrix.team-space.company-threads-copy.copy.unfollow",
    "src.matrix.team-space.company-threads-copy.copy.unread",
    "src.matrix.thread-copy.copy.lastReply",
    "src.matrix.thread-copy.copy.reply",
    "src.matrix.thread-copy.copy.thread",
    "src.matrix.thread-copy.copy.threadOptions",

    # Drive folder search
    "src.matrix.mobile-copy.mobilePhoneCopy.drive.searchFolderOnly",

    # Relay honesty: desktop `workRelayCopy` unavailable states, not in the export yet
    "src.matrix.mobile-copy.mobileScreensCopy.relay.greyed.unavailable",
    "src.matrix.mobile-copy.mobileScreensCopy.relay.chipGreyed.unavailable",
    # Desktop #223: a Mac that did not answer in time, not in the export yet
    "src.matrix.mobile-copy.mobileScreensCopy.relay.fallbackWhy.mac_slow",

    # Team Space wave 1 (iPhone): desktop `matrix-team-space-copy` words, generated verbatim
    "shared.matrix-team-space-copy.copy.addPeople",
    "shared.matrix-team-space-copy.copy.addPeopleEmpty",
    "shared.matrix-team-space-copy.copy.addPersonAction",
    "shared.matrix-team-space-copy.copy.addingPeople",
    "shared.matrix-team-space-copy.copy.archiveChannel",
    "shared.matrix-team-space-copy.copy.archiveChannelBody",
    "shared.matrix-team-space-copy.copy.archiveChannelConfirm",
    "shared.matrix-team-space-copy.copy.archiveChannelTitle",
    "shared.matrix-team-space-copy.copy.archivedBanner",
    "shared.matrix-team-space-copy.copy.archivedTag",
    "shared.matrix-team-space-copy.copy.browseFilterArchived",
    "shared.matrix-team-space-copy.copy.browseFilterPublic",
    "shared.matrix-team-space-copy.copy.browseRoomsNotReady",
    "shared.matrix-team-space-copy.copy.cancelChannelInvite",
    "shared.matrix-team-space-copy.copy.channelAddsFailed",
    "shared.matrix-team-space-copy.copy.channelMembersMenu",
    "shared.matrix-team-space-copy.copy.channelOwnerTag",
    "shared.matrix-team-space-copy.copy.channelPeopleSearch",
    "shared.matrix-team-space-copy.copy.channelPurposeLabel",
    "shared.matrix-team-space-copy.copy.channelPurposeOptional",
    "shared.matrix-team-space-copy.copy.channelPurposePlaceholder",
    "shared.matrix-team-space-copy.copy.channelPurposeTooLong",
    "shared.matrix-team-space-copy.copy.channelVisibilityLabel",
    "shared.matrix-team-space-copy.copy.detailsPrivateLine",
    "shared.matrix-team-space-copy.copy.detailsPublicLine",
    "shared.matrix-team-space-copy.copy.detailsVisibilityFixed",
    "shared.matrix-team-space-copy.copy.editChannel",
    "shared.matrix-team-space-copy.copy.inviteSheet.byEmail",
    "shared.matrix-team-space-copy.copy.inviteSheet.emailInvited",
    "shared.matrix-team-space-copy.copy.inviteSheet.emailNotSent",
    "shared.matrix-team-space-copy.copy.inviteSheet.emailRow",
    "shared.matrix-team-space-copy.copy.memberListHidden",
    "shared.matrix-team-space-copy.copy.memberPending",
    "shared.matrix-team-space-copy.copy.membersLoadFailed",
    "shared.matrix-team-space-copy.copy.personInvited",
    "shared.matrix-team-space-copy.copy.personRemoved",
    "shared.matrix-team-space-copy.copy.publicChannel",
    "shared.matrix-team-space-copy.copy.refusal.admission_generation_conflict",
    "shared.matrix-team-space-copy.copy.refusal.channel_archived",
    "shared.matrix-team-space-copy.copy.refusal.channel_creation_restricted",
    "shared.matrix-team-space-copy.copy.refusal.channel_name_conflict",
    "shared.matrix-team-space-copy.copy.refusal.channel_not_admitted",
    "shared.matrix-team-space-copy.copy.refusal.channel_unavailable",
    "shared.matrix-team-space-copy.copy.refusal.default_channel_protected",
    "shared.matrix-team-space-copy.copy.refusal.email_invite_capacity",
    "shared.matrix-team-space-copy.copy.refusal.email_invite_denied",
    "shared.matrix-team-space-copy.copy.refusal.email_invite_limited",
    "shared.matrix-team-space-copy.copy.removeFromChannel",
    "shared.matrix-team-space-copy.copy.restoreChannel",
    "shared.matrix-team-space-copy.copy.saveChanges",
    "shared.matrix-team-space-copy.copy.savingChanges",
    "shared.matrix-team-space-copy.copy.visibilityPrivate",
    "shared.matrix-team-space-copy.copy.visibilityPrivateHint",
    "shared.matrix-team-space-copy.copy.visibilityPublic",
    "shared.matrix-team-space-copy.copy.visibilityPublicHint",
}

# These fallback tables declare their keys separately from their guarded readers.
PENDING_TABLE_READERS = {
    ROOT / "ios/Sources/AtumChat/Resources/TeamSpacePendingCopy.json": (
        ROOT / "ios/App/Company/TeamSpaceCopy.swift",
        "TeamSpacePendingCopy.tables[",
    ),
    ROOT / "ios/Sources/AtumChat/Resources/TeamSpaceThreadsPendingCopy.json": (
        ROOT / "ios/App/Company/CompanyThreadsCopy.swift",
        "TeamSpaceThreadsPendingCopy.tables[",
    ),
    ROOT / "ios/Sources/AtumChat/Resources/TeamSpaceWave1PendingCopy.json": (
        ROOT / "ios/App/Company/TeamSpaceCopy.swift",
        "TeamSpaceWave1PendingCopy.tables[",
    ),
    ROOT / "ios/Sources/AtumChat/Resources/PhoneModelPickerPendingCopy.json": (
        ROOT / "ios/App/Chat/Views/PhoneModelPickerCopy.swift",
        "PhoneModelPickerPendingCopy.text(",
    ),
}


def pin_key_sets():
    strings = json.loads((VENDOR / "Localizable.xcstrings").read_text())["strings"]
    parameters = json.loads((VENDOR / "copy-contract.json").read_text())["parameters"]
    return strings.keys(), parameters.keys()


def pinned_keys():
    strings, parameters = pin_key_sets()
    return strings & parameters


# These tables used to be Swift literals. Keep the pin and both retirement
# checks on their keys and values, including tables with suffix-only keys.
APP_COPY_TABLES = [
    *PENDING_TABLE_READERS,
    *(ROOT / "ios/Sources/AtumChat/Resources" / f"{name}.json" for name in (
        "CapturePendingCopy", "CaptureOverlayExtraCopy", "CompanyPendingCopy",
        "CompanyPendingCopyExtras", "ConversationPendingCopy", "ConversationPendingCopyExtras",
        "DrivePendingCopy", "TeamSpaceWave1Round2Copy",
    )),
]


def copy_sources(directories):
    for directory in directories:
        for path in sorted(directory.rglob("*.swift")):
            yield path
    yield from APP_COPY_TABLES


def source_text(path):
    text = path.read_text(encoding="utf-8")
    if path in APP_COPY_TABLES:
        return json.dumps(json.loads(text), ensure_ascii=False, indent=2)
    return text


def key_literals():
    for path in copy_sources(SOURCES):
        for number, line in enumerate(source_text(path).splitlines(), 1):
            for match in KEY.finditer(line):
                yield match.group(1), path, number


def missing(pinned, literals):
    """Literals that would stop the app: neither pinned, a root of pinned keys
    (`root + ".consent"`), nor a guarded pending key. Prefixes ending in "." are skipped."""
    found = []
    for key, path, number in literals:
        if key.endswith("."):
            continue
        if key in pinned or key in PENDING or any(k.startswith(key + ".") for k in pinned):
            continue
        found.append(f"{path.relative_to(ROOT)}:{number}: {key}")
    return found


class CopyKeysInPinTests(unittest.TestCase):
    def test_retired_model_display_labels_stay_out_of_phone_sources_and_fixtures(self):
        # Keep the exact hyphenated wire identifiers available to the decoders.
        retired = re.compile(r"\b(?:nguyet thuc|nhat thuc|binh minh|thai cuc)\b", re.IGNORECASE)
        paths = list(copy_sources(SOURCES))
        paths += list((ROOT / "ios/Tests/Fixtures").rglob("*.json"))
        paths += [VENDOR / "Localizable.xcstrings"]
        for path in paths:
            decomposed = unicodedata.normalize("NFD", source_text(path))
            plain = "".join(c for c in decomposed if not unicodedata.combining(c))
            self.assertIsNone(retired.search(plain), str(path.relative_to(ROOT)))

    def test_catalog_matches_the_copy_pin(self):
        pin = json.loads((ROOT / "atum-design.lock").read_text())
        strings, _ = pin_key_sets()
        self.assertEqual(pin["revision"], "440970551813de51baf55db87f710ce2454645ee")
        # The pristine export, then the vendored folder: that export minus scripts/design-ship-policy.json.
        self.assertEqual(pin["exportManifestSha256"], "624269e59dcad679bfe60e3271716bb792b3b6e1298a0ac8de30f2d93c725f0b")
        self.assertEqual(pin["manifestSha256"], "3c4d3c70878aac6ce794e2bc51a524529884a694baa5fa5a2a3f318e35acc870")
        # 4,690 exported - 74 (T1) - 642 (T2: 40 namespaces) - 1,396 (Wave 2A: 94 dead namespaces + unused keys, keeping Work graft pinned keys) = 2,578.
        self.assertEqual(len(strings), 2578)

    def test_work_graft_pinned_copy_keys_survive_ship_policy(self):
        """Brownfield Work graft (`WorkT3NativeGraftView`) lives off-main until G1; keep its pinned keys."""
        graft_keys = (
            "src.matrix.launch-copy.copies.reconnect",
            "src.matrix.sign-in-copy.copies.signOutPendingTitle",
            "src.matrix.mobile-copy.mobileChatCopy.linkHeld",
        )
        pinned = pinned_keys()
        policy = json.loads((ROOT / "scripts/design-ship-policy.json").read_text())
        for key in graft_keys:
            with self.subTest(key=key):
                self.assertIn(key, pinned)
                self.assertIn(key, policy["keepKeys"])
                self.assertNotIn(key, policy["dropKeys"])

    def test_no_phone_source_test_or_fixture_names_a_dropped_namespace(self):
        """T2 is safe only while nothing on the phone names those namespaces."""
        policy = json.loads((ROOT / "scripts/design-ship-policy.json").read_text())
        self.assertEqual(len(policy["dropNamespaces"]), 134)
        roots = [*SOURCES, ROOT / "ios/Tests", ROOT / "ios/AppTests", ROOT / "ios/NotificationsTests",
                 ROOT / "ios/UITests", ROOT / "ios/Share", ROOT / "ios/Widgets", ROOT / "ios/Shared"]
        paths = [p for root in roots for p in root.rglob("*") if p.suffix in {".swift", ".json"}]
        paths += [p for p in (VENDOR / "phone-copy-map.json", VENDOR / "fixtures/phone.json") if p.is_file()]
        found = []
        for path in paths:
            text = path.read_text(errors="replace")
            for namespace in policy["dropNamespaces"]:
                if namespace + "." in text or f'"{namespace}"' in text:
                    found.append(f"{path.relative_to(ROOT)}: {namespace}")
        self.assertEqual(found, [])

    def test_every_copy_key_in_the_app_is_in_the_pinned_export(self):
        literals = list(key_literals())
        self.assertGreater(len(literals), 100, "found too few copy keys; is the pattern stale?")
        self.assertEqual(missing(pinned_keys(), literals), [],
                         "copy keys missing from ios/Vendor/AtumDesign; add them to the atum-desktop "
                         "export and re-pin, or fix the key")

    def test_pending_keys_are_read_behind_a_contains_guard(self):
        files = {}
        for key, path, _ in key_literals():
            if key in PENDING:
                files.setdefault(key, set()).add(path)
        self.assertEqual(set(files), PENDING, "a PENDING key is no longer named in the app")
        for key, paths in files.items():
            for path in paths:
                entry = PENDING_TABLE_READERS.get(path)
                reader = entry[0] if entry else path
                source = reader.read_text()
                if entry:
                    self.assertIn(entry[1], source,
                                  f"{reader.relative_to(ROOT)} no longer uses {path.name}")
                self.assertIn("copy.contains(", source,
                              f"{key} is pending but {reader.relative_to(ROOT)} never checks the pin")

    def test_connections_plan_choice_branches_are_pinned(self):
        pinned = pinned_keys()
        prefix = "src.matrix.mobile-copy.mobileScreensCopy.connections."
        for formatter in ("sheet.title", "sheet.line", "progress.signingIn",
                          "progress.done", "progress.failed", "picker.use"):
            for plan in ("claude", "antigravity", "codex"):
                key = f"{prefix}{formatter}.plan={plan}"
                with self.subTest(key=key):
                    self.assertIn(key, pinned)

    def test_retired_copy_is_absent_from_the_pin(self):
        strings, parameters = pin_key_sets()
        retired = sorted(
            key for key in strings | parameters
            if any(key == root or key.startswith(root + ".") for root in RETIRED_KEYS)
        )
        self.assertEqual(retired, [], "retired copy is still exported")

    def test_the_phone_does_not_reference_retired_copy(self):
        directories = [*SOURCES, ROOT / "ios/Tests", ROOT / "ios/AppTests",
                       ROOT / "ios/NotificationsTests", ROOT / "ios/UITests"]
        references = [
            f"{path.relative_to(ROOT)}:{number}: {match.group()}"
            for path in copy_sources(directories)
            for number, line in enumerate(source_text(path).splitlines(), 1)
            for match in RETIRED_REFERENCE.finditer(line)
        ]
        self.assertEqual(references, [], "retired copy is unavailable in the desktop export")

    def test_a_missing_key_is_reported(self):
        pinned = {"src.matrix.group-picker-copy.copies.block.full"}
        path = ROOT / "ios/App/Home/HomeScreen.swift"
        self.assertEqual(
            missing(pinned, [("src.matrix.group-picker-copy.copies.full", path, 1)]),
            ["ios/App/Home/HomeScreen.swift:1: src.matrix.group-picker-copy.copies.full"],
        )
        self.assertEqual(
            missing(pinned, [("src.matrix.group-picker-copy.copies.block.full", path, 1),
                             ("src.matrix.group-picker-copy.copies.", path, 2),
                             ("src.matrix.group-picker-copy.copies.block", path, 3),
                             ("src.matrix.unexported-copy.", path, 4)]),
            [],
        )


if __name__ == "__main__":
    unittest.main()
