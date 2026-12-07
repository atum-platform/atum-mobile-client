import Foundation
import AtumDrive

/// Drive reuses the pinned desktop vocabulary wherever it says the same thing.
/// Phone-only Stage A words are the exact committed atum-app export fragment;
/// the repository-wide design pin moves after that producer branch merges.
@MainActor
struct DriveCopy {
    private static let root = "src.matrix.drive-copy.matrixDriveCopy."
    private static let stageA = try! DriveStageACopy()
    private let design: LiveDesign

    init(design: LiveDesign) { self.design = design }

    private func text(_ suffix: String) -> String { design.text(Self.root + suffix) }
    private func exported(_ key: String) -> String {
        do { return try Self.stageA.text(key, locale: design.locale) }
        catch { preconditionFailure("Invalid exported Drive copy key: \(key)") }
    }

    var title: String { text("title") }
    var connect: String { text("turnOn") }
    var connectTitle: String { text("signIn.title") }
    var connectBody: String { exported("connectBody") }
    var signInAgain: String { text("signInAgain") }
    var signInProblem: String { text("problem.sign_in") }
    var empty: String { text("empty") }
    var refresh: String { text("refresh") }
    var refreshing: String { text("refreshing") }
    var retry: String { text("retry") }
    var stale: String { text("facts.stale") }
    var offline: String { text("problem.network") }
    var provisioning: String { text("problem.setting_up") }
    var denied: String { text("problem.not_allowed") }
    var failed: String { text("failed") }
    var keepOffline: String { exported("keepOffline") }
    var removeOffline: String { exported("removeOffline") }
    var keptOffline: String { exported("keptOffline") }
    var needsConnection: String { exported("needsConnection") }
    var lowDisk: String { exported("lowDisk") }
    var downloadFailed: String { exported("downloadFailed") }
    var changed: String { exported("changed") }
    var storageUnavailable: String { exported("storageUnavailable") }
    var serverQuota: String { text("facts.issues.drive_full.title") }
    var more: String { text("more") }
    var cancel: String { text("cancel") }
    var dismiss: String { design.text("src.matrix.chat-copy.copies.dismiss") }
    var unavailable: String { text("status.error") }
    var truncated: String { text("truncated") }
    var emptyRootTitle: String { text("emptyRoot.title") }
    /// The desktop's root body says to drop files into the Mac's Drive folder;
    /// the phone only reads Drive, so it says where the files will come from.
    var emptyRootBody: String { text("comingSoonHelp") }
    var upToDate: String { text("status.ready") }
    var recents: String { text("browser.recents") }

    // Finder arrangement (atum-desktop #43–#45) and the search, view and
    // preview words, all pinned since the wave 4 catch-up repin.
    var name: String { text("name") }
    var modified: String { text("modified") }
    var size: String { text("size") }
    var share: String { design.text("src.matrix.mobile-copy.mobileChatCopy.media.share") }
    /// A row's "•••" Open (the workspace file list's own verb, all five locales).
    var open: String { design.text("desktop.atum.workspace.filesOpen") }
    var close: String { design.text("desktop.common.close") }
    var search: String { text("search") }
    var searchScopeTitle: String { text("searchScope.title") }
    var searchEmpty: String { text("searchEmpty") }
    var driveName: String { text("browser.drive") }
    var viewMode: String { text("viewMode") }
    var listView: String { text("listView") }
    var gridView: String { text("gridView") }
    var groupTitle: String { text("groups.title") }
    var previewError: String { text("preview.error") }
    var previewLoading: String { text("preview.loading") }
    var previewUnavailable: String { text("preview.unavailable") }
    /// Phone-only: the phone searches the open folder's listing only.
    var searchFolderOnly: String {                              // PENDING-COPY:mobilePhoneCopy.drive.searchFolderOnly
        let key = "src.matrix.mobile-copy.mobilePhoneCopy.drive.searchFolderOnly"
        if design.copy.contains(key) { return design.text(key) }
        return DrivePendingCopy.searchFolderOnly[design.locale] ?? DrivePendingCopy.searchFolderOnly["en"]!
    }

    func sortLabel(_ key: DriveSortKey) -> String {
        switch key {
        case .name: name
        case .modified: modified
        case .size: size
        }
    }

    func groupChoice(_ group: DriveGroupBy) -> String {
        text("groups." + group.rawValue)
    }

    /// A group's title (`groups.kinds|dates|sizes`, or the month or year).
    func groupLabel(_ key: DriveGroupKey) -> String {
        switch key {
        case .all: ""
        case let .kind(family): text("groups.kinds." + family.rawValue)
        case let .size(band): text("groups.sizes." + band.rawValue)
        case let .period(period): text("groups.dates." + period.rawValue)
        case .month, .year: key.dateLabel(locale: Locale(identifier: design.locale)) ?? ""
        case .undated: text("groups.kinds.other")
        }
    }

    /// One item's kind, as desktop's gallery caption names it.
    func itemKind(_ family: DriveKindFamily) -> String {
        text("itemKinds." + family.rawValue)
    }

    /// "Up to date · 14:32", as the desktop's Drive status line.
    func upToDate(at: Date, now: Date = Date()) -> String {
        upToDate + " · " + DriveTimeFormat.syncTime(at, now: now, locale: Locale(identifier: design.locale))
    }

    func notice(_ notice: DriveNotice) -> String {
        switch notice {
        case .needsConnection: needsConnection
        case .downloadFailed: downloadFailed
        case .lowDisk: lowDisk
        case .serverQuota: serverQuota
        case .denied: denied
        case .changed: changed
        case .storageUnavailable: storageUnavailable
        }
    }
}
