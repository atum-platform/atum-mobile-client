// GENERATED from atum-desktop origin/main 583ae946 (desktop copy tables, verbatim) by the TS-6b threads worker:
// apps/desktop/src/matrix/team-space/company-threads-copy.ts and the thread-copy.ts values the design
// export does not carry yet. PENDING-COPY: none of these keys is in the pinned export; `CompanyThreadsCopy`
// reads the export first, so the next repin replaces a value with no wording change. Templates use {0}
// for the desktop function's argument. Values live in `TeamSpaceThreadsPendingCopy.json`; never hand-edit.

import AtumChat

enum TeamSpaceThreadsPendingCopy {
    static let tables: [String: [String: String]] = AtumCopyTable.load(
        named: "TeamSpaceThreadsPendingCopy", bundle: AtumCopyTable.resourceBundle
    ).entries
}
