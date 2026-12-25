import AtumChat
import Foundation

/// PENDING-COPY: the one Drive line the pinned export does not carry. Every
/// desktop Drive word this table used to hold (search, view modes, preview
/// states, groups and kinds) matched the pin byte for byte after the wave 4
/// catch-up repin (desktop `1675822c`), so `DriveCopy` reads those from the
/// pin. See `docs/plans/w4-ui-a-work-connections.md`.
enum DrivePendingCopy {
    /// Phone-only (`src.matrix.mobile-copy.mobilePhoneCopy.drive.searchFolderOnly`,
    /// proposed): the phone searches the open folder's listing, never its
    /// subfolders. ja, zh and zh-Hant were written here and need copy review.
    static let searchFolderOnly: [String: String] = AtumCopyTable.load(
        named: "DrivePendingCopy", bundle: AtumCopyTable.resourceBundle
    ).entries["searchFolderOnly"] ?? [:]
}
