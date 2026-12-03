"""Generate CompanyBoardPendingCopy.swift from the desktop board copy table, verbatim.

Usage:
  python3 scripts/generate-board-iphone-copy.py \
      <atum-desktop>/apps/desktop/shared/matrix-company-board-copy.ts \
      ios/App/Company ios/Vendor/AtumDesign/Localizable.xcstrings \
      ios/App/Company/CompanyBoardPendingCopy.swift

Keys the pinned design export or another pending table already has are skipped,
so the phone reads one value per key.
"""
import json
import pathlib
import re
import sys

src = pathlib.Path(sys.argv[1]).read_text()
company_dir = pathlib.Path(sys.argv[2])
export = json.loads(pathlib.Path(sys.argv[3]).read_text())["strings"]
out = pathlib.Path(sys.argv[4])

PREFIX = "shared.matrix-company-board-copy.copy."
LOCALES = [("en", "en"), ("vi", "vi"), ("ja", "ja"), ("zh", "zh"), ("'zh-hant'", "zh-Hant")]
WANTED = """suggested toDo inProgress blocked done status owner unassigned dueDate overdue description
checklist attachments activity activityEmpty activityLoading activityAdded activityUpdated discussion
openDiscussion boardChanged retry checking emptyBoard emptyMyTasks accept taskDetails close changedByChief
changedByMember priority priorityLow priorityNormal priorityHigh priorityUrgent boardStale moveTask""".split()

existing = set(k for k in export if k.startswith(PREFIX))
for f in company_dir.glob("*PendingCopy.swift"):
    if f.name == out.name:
        continue
    existing.update(re.findall(r'"(' + re.escape(PREFIX) + r'[A-Za-z_.]+)"', f.read_text()))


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
    return lit[1:-1].replace("\\" + q, q).replace("\\n", "\n")


def value(table: str, key: str):
    m = re.search(r"(?m)^\s*" + re.escape(key) + r":\s*(.+?)(?:,\s*$|\s*$)", table)
    if not m:
        return None
    raw = m.group(1).strip().rstrip(",")
    if raw[0] in "'\"" and raw[-1] == raw[0]:
        return unquote(raw)
    return None


tables = {}
missing = []
for ts_locale, swift_locale in LOCALES:
    table = block("\n  " + ts_locale + ": {", src)
    for key in WANTED:
        v = value(table, key)
        if v is None:
            missing.append((swift_locale, key))
        else:
            tables.setdefault(PREFIX + key, {})[swift_locale] = v


def swift_string(s: str) -> str:
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


lines = [
    "// GENERATED from atum-desktop `apps/desktop/shared/matrix-company-board-copy.ts` (desktop copy",
    "// table, verbatim) by `scripts/generate-board-iphone-copy.py`. PENDING-COPY: none of these keys is in",
    "// the pinned design export yet (docs/implementation/board-iphone-min.md). `CompanyBoardCopy` reads the",
    "// export first, so the next repin replaces a value with no wording change. Never hand-edit a value.",
    "",
    "enum CompanyBoardPendingCopy {",
    "    static let tables: [String: [String: String]] = [",
]
emitted = []
for key in sorted(tables):
    if key in existing or "en" not in tables[key]:
        continue
    emitted.append(key)
    lines.append("        " + swift_string(key) + ": [")
    for _, swift_locale in LOCALES:
        if swift_locale in tables[key]:
            lines.append("            " + swift_string(swift_locale) + ": " + swift_string(tables[key][swift_locale]) + ",")
    lines.append("        ],")
lines += ["    ]", "}", ""]
out.write_text("\n".join(lines))
print("emitted", len(emitted), "skipped (already present)", len([k for k in tables if k in existing]))
print("missing", sorted(set(missing)))
