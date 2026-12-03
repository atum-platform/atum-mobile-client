"""Every copy key the phone names must be in the pinned export.

`LiveDesign.text` stops the app on a key the pin does not carry, and `AtumCopy.text`
needs the key in both `Localizable.xcstrings` and the `copy-contract.json`
parameters. Swift tests only reach the enums they list; this reads every key literal
in the shipped Swift sources, so a mistyped or not-yet-exported key fails CI.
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
    "src.matrix.mobile-device-copy.mobileDeviceCopy.dictationListening",
    "src.matrix.model-picker-copy.COPY.taglineEveryday",
    "src.matrix.model-picker-copy.COPY.taglineHard",
    "src.matrix.model-picker-copy.COPY.taglineFlagship",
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
    "src.matrix.team-space.drafts-copy.copy.emptyBody",
    "src.matrix.team-space.drafts-copy.copy.emptyTitle",
    "src.matrix.team-space.drafts-copy.copy.failed",
    "src.matrix.team-space.drafts-copy.copy.open",
    "src.matrix.team-space.drafts-copy.copy.roomDraft",
    "src.matrix.team-space.drafts-copy.copy.threadDraft",
    "src.matrix.team-space.drafts-copy.copy.title",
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

    # Company board (first iPhone slice): desktop's words, generated verbatim
    "shared.matrix-company-board-copy.copy.accept",
    "shared.matrix-company-board-copy.copy.activity",
    "shared.matrix-company-board-copy.copy.activityAdded",
    "shared.matrix-company-board-copy.copy.activityEmpty",
    "shared.matrix-company-board-copy.copy.activityLoading",
    "shared.matrix-company-board-copy.copy.activityUpdated",
    "shared.matrix-company-board-copy.copy.attachments",
    "shared.matrix-company-board-copy.copy.blocked",
    "shared.matrix-company-board-copy.copy.boardChanged",
    "shared.matrix-company-board-copy.copy.boardStale",
    "shared.matrix-company-board-copy.copy.changedByChief",
    "shared.matrix-company-board-copy.copy.changedByMember",
    "shared.matrix-company-board-copy.copy.checking",
    "shared.matrix-company-board-copy.copy.checklist",
    "shared.matrix-company-board-copy.copy.close",
    "shared.matrix-company-board-copy.copy.description",
    "shared.matrix-company-board-copy.copy.discussion",
    "shared.matrix-company-board-copy.copy.done",
    "shared.matrix-company-board-copy.copy.dueDate",
    "shared.matrix-company-board-copy.copy.emptyBoard",
    "shared.matrix-company-board-copy.copy.emptyMyTasks",
    "shared.matrix-company-board-copy.copy.inProgress",
    "shared.matrix-company-board-copy.copy.moveTask",
    "shared.matrix-company-board-copy.copy.openDiscussion",
    "shared.matrix-company-board-copy.copy.overdue",
    "shared.matrix-company-board-copy.copy.owner",
    "shared.matrix-company-board-copy.copy.priority",
    "shared.matrix-company-board-copy.copy.priorityHigh",
    "shared.matrix-company-board-copy.copy.priorityLow",
    "shared.matrix-company-board-copy.copy.priorityNormal",
    "shared.matrix-company-board-copy.copy.priorityUrgent",
    "shared.matrix-company-board-copy.copy.retry",
    "shared.matrix-company-board-copy.copy.status",
    "shared.matrix-company-board-copy.copy.suggested",
    "shared.matrix-company-board-copy.copy.taskDetails",
    "shared.matrix-company-board-copy.copy.toDo",
    "shared.matrix-company-board-copy.copy.unassigned",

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

    # Mac choice (work-route/1.5, agent-turns/1.7): the model sheet's "Runs on"
    # section and the place icon's Automatic / asleep-fallback words, read
    # behind `design.copy.contains` with the phone's pending tables until the
    # desktop export carries them
    "src.matrix.model-picker-copy.COPY.runsOn",
    "src.matrix.model-picker-copy.COPY.runsOnAutomatic",
    "src.matrix.model-picker-copy.COPY.runsOnNow",
    "src.matrix.model-picker-copy.COPY.runsOnAsleep",
    "src.matrix.model-picker-copy.COPY.runsOnFallback",
    "src.matrix.agent-place-copy.COPY.macAutomatic",
    "src.matrix.agent-place-copy.COPY.cloudMacAsleep",
}

# These fallback tables declare their keys separately from their guarded readers.
PENDING_TABLE_READERS = {
    ROOT / "ios/App/Company/TeamSpacePendingCopy.swift": ROOT / "ios/App/Company/TeamSpaceCopy.swift",
    ROOT / "ios/App/Company/TeamSpaceThreadsPendingCopy.swift": ROOT / "ios/App/Company/CompanyThreadsCopy.swift",
    ROOT / "ios/App/Company/TeamSpaceWave1PendingCopy.swift": ROOT / "ios/App/Company/TeamSpaceCopy.swift",
    ROOT / "ios/App/Company/CompanyBoardPendingCopy.swift": ROOT / "ios/App/Company/CompanyBoardCopy.swift",
}


def pin_key_sets():
    strings = json.loads((VENDOR / "Localizable.xcstrings").read_text())["strings"]
    parameters = json.loads((VENDOR / "copy-contract.json").read_text())["parameters"]
    return strings.keys(), parameters.keys()


def pinned_keys():
    strings, parameters = pin_key_sets()
    return strings & parameters


def key_literals():
    for directory in SOURCES:
        for path in sorted(directory.rglob("*.swift")):
            for number, line in enumerate(path.read_text().splitlines(), 1):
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
        paths = [path for source in SOURCES for path in source.rglob("*.swift")]
        paths += list((ROOT / "ios/Tests/Fixtures").rglob("*.json"))
        paths += list((ROOT / "ios/Sources/AtumPrototype/Fixtures").rglob("*.json"))
        paths += [VENDOR / "Localizable.xcstrings"]
        for path in paths:
            decomposed = unicodedata.normalize("NFD", path.read_text(encoding="utf-8"))
            plain = "".join(c for c in decomposed if not unicodedata.combining(c))
            self.assertIsNone(retired.search(plain), str(path.relative_to(ROOT)))

    def test_catalog_matches_the_copy_pin(self):
        pin = json.loads((ROOT / "atum-design.lock").read_text())
        strings, _ = pin_key_sets()
        self.assertEqual(pin["revision"], "1675822c8ac22823c27d2e112b55fd9339e2fa60")
        self.assertEqual(pin["manifestSha256"], "193b3c38c7f31af0b7084141215c2d67b23ebb3ea36d813a372bc4036fcb644d")
        self.assertEqual(len(strings), 4468)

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
                reader = PENDING_TABLE_READERS.get(path, path)
                source = reader.read_text()
                if reader != path:
                    self.assertIn(f"{path.stem}.tables[", source,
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
            for directory in directories
            for path in sorted(directory.rglob("*.swift"))
            for number, line in enumerate(path.read_text().splitlines(), 1)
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
