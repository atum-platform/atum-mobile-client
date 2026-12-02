"""Generate TeamSpaceWave1PendingCopy.swift from the desktop copy table, verbatim.

Usage: python3 gen_copy.py <desktop matrix-team-space-copy.ts> <ios App/Company dir> <out.swift>
"""
import pathlib
import re
import sys

src = pathlib.Path(sys.argv[1]).read_text()
company_dir = pathlib.Path(sys.argv[2])
out = pathlib.Path(sys.argv[3])

PREFIX = "shared.matrix-team-space-copy.copy."
LOCALES = [("en", "en"), ("vi", "vi"), ("ja", "ja"), ("zh", "zh"), ("'zh-hant'", "zh-Hant")]

WANTED = """browseFilterPublic browseFilterArchived joinedBadge openChannelAction browseRoomsNotReady
joinChannel createChannelItem privateChannel publicChannel archivedTag createChannelTitle createChannelBody
channelNameLabel channelPurposeLabel channelTopicLabel channelVisibilityLabel visibilityPublic
visibilityPublicHint visibilityPrivate visibilityPrivateHint createChannelSubmit creatingChannel
channelNamePlaceholder channelNameRequired channelNameTooLong channelPurposeOptional channelPurposeTooLong
channelPurposePlaceholder channelPeopleSearch addingPeople channelAddsFailed
archivedBanner restoreChannel channelMembersMenu addPeople leaveChannel archiveChannel editChannel
leaveChannelTitle leaveChannelPublic leaveChannelPrivate leaveChannelConfirm archiveChannelTitle
archiveChannelBody archiveChannelConfirm detailsPublicLine detailsPrivateLine detailsVisibilityFixed
saveChanges savingChanges channelMembersTitle channelOwnerTag memberPending removeFromChannel
cancelChannelInvite memberListHidden membersLoadFailed addPeopleTitle addPeopleSearch addPeopleEmpty
addPersonAction personInvited personRemoved working noLongerAllowed""".split()
SHEET = ["emailRow", "emailInvited", "emailNotSent", "byEmail", "emailOff"]
REFUSALS = ["channel_unavailable", "channel_not_admitted", "channel_creation_restricted",
            "default_channel_protected", "channel_archived", "channel_name_conflict",
            "admission_generation_conflict", "email_invite_denied", "email_invite_capacity",
            "email_invite_limited"]

existing = set()
for f in company_dir.glob("*.swift"):
    existing.update(re.findall(r'"(shared\.matrix-team-space-copy\.copy\.[A-Za-z_.]+)"', f.read_text()))


def block(start_marker: str, text: str) -> str:
    i = text.index(start_marker)
    depth = 0
    j = text.index("{", i)
    for k in range(j, len(text)):
        if text[k] == "{":
            depth += 1
        elif text[k] == "}":
            depth -= 1
            if depth == 0:
                return text[j + 1:k]
    raise ValueError(start_marker)


def unquote(lit: str) -> str:
    q = lit[0]
    body = lit[1:-1]
    body = body.replace("\\" + q, q).replace("\\n", "\n")
    return body


def value(table: str, key: str):
    m = re.search(r"(?m)^\s*" + re.escape(key) + r":\s*(.+?)(?:,\s*$|\s*$)", table)
    if not m:
        return None
    raw = m.group(1).strip().rstrip(",")
    if raw[0] in "'\"" and raw[-1] == raw[0]:
        return unquote(raw)
    fn = re.match(r"^\(?([A-Za-z_, ]*)\)?\s*=>\s*`([^`]*)`$", raw)
    if fn:
        args = [a.strip() for a in fn.group(1).split(",") if a.strip()]
        body = fn.group(2)
        for index, name in enumerate(args):
            body = body.replace("${" + name + "}", "{" + str(index) + "}")
        if "${" in body:
            return None
        return body
    return None


tables = {}
skipped = []
for ts_locale, swift_locale in LOCALES:
    loc = block("\n  " + ts_locale + ": {", src)
    sheet = block("inviteSheet: {", loc)
    refusal = block("refusal: {", loc)
    main = loc.replace(sheet, "").replace(refusal, "")
    for key in WANTED:
        v = value(main, key)
        (tables.setdefault(PREFIX + key, {}).__setitem__(swift_locale, v) if v is not None
         else skipped.append((swift_locale, key)))
    for key in SHEET:
        v = value(sheet, key)
        (tables.setdefault(PREFIX + "inviteSheet." + key, {}).__setitem__(swift_locale, v) if v is not None
         else skipped.append((swift_locale, "inviteSheet." + key)))
    for key in REFUSALS:
        v = value(refusal, key)
        (tables.setdefault(PREFIX + "refusal." + key, {}).__setitem__(swift_locale, v) if v is not None
         else skipped.append((swift_locale, "refusal." + key)))


def swift_string(s: str) -> str:
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


lines = [
    "// GENERATED from atum-desktop (desktop copy table, verbatim) by the Team Space wave 1 phone worker:",
    "// `apps/desktop/shared/matrix-team-space-copy.ts`. PENDING-COPY: none of these keys is in the pinned",
    "// design export yet (listed in docs/implementation/team-space-w1-iphone.md). `TeamSpaceCopy` reads the",
    "// export first, so the next repin replaces a value with no wording change. Templates use {0}, {1} for the",
    "// desktop function's arguments. Never hand-edit a value; regenerate.",
    "",
    "enum TeamSpaceWave1PendingCopy {",
    "    static let tables: [String: [String: String]] = [",
]
emitted = []
for key in sorted(tables):
    if key in existing:
        continue
    row = tables[key]
    if "en" not in row:
        continue
    emitted.append(key)
    lines.append("        " + swift_string(key) + ": [")
    for _, swift_locale in LOCALES:
        if swift_locale in row:
            lines.append("            " + swift_string(swift_locale) + ": " + swift_string(row[swift_locale]) + ",")
    lines.append("        ],")
lines += ["    ]", "}", ""]
out.write_text("\n".join(lines))
print("emitted", len(emitted), "already present", len([k for k in tables if k in existing]))
print("skipped", sorted(set(k for _, k in skipped)))
