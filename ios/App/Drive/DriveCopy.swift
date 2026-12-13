import Foundation
import AtumDrive
import AtumNativeAPI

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

    // MARK: RD-9 Drive `+`, uploads and the scanner

    // Reused pinned words (copy lock §0).
    var newFolder: String { design.text("desktop.atum.workspace.filesNewFolder") }
    var photosAndVideos: String { design.text("src.matrix.person-info-copy.copy.media") }
    var createAction: String { design.text("desktop.atum.workspace.capability.operationCreate") }
    var creating: String { design.text("src.matrix.roster-create-copy.copies.creating") }
    var uploading: String { text("sync.uploading") }
    /// The compact Retry on a failed upload row (`desktop.common.retry`);
    /// `retry` is the alert and banner "Try again".
    var retryShort: String { design.text("desktop.common.retry") }

    /// PENDING-COPY: the 43 locked `mobile-drive-create` keys. The pinned
    /// export wins once it carries a key; until then the locked 5-locale
    /// table (`DriveCreatePendingCopy`) answers, byte for byte.
    func create(_ key: DriveCreatePendingCopy.Key, _ replacements: [String: String] = [:]) -> String {
        if !key.placeholders.isEmpty, design.copy.contains(key.exportKey) {
            // The export names its parameters positionally (`%@` / `%d`).
            return design.text(key.exportKey, words: key.placeholders.map { replacements[$0] ?? "" })
        }
        return DriveCreatePendingCopy.text(
            key,
            locale: design.locale,
            exportLookup: { design.copy.contains($0) ? design.text($0) : nil },
            replacements: replacements
        )
    }

    /// A byte count as Files and Settings write it ("2.4 MB"), in the app's language.
    func bytes(_ count: Int64) -> String {
        max(0, count).formatted(.byteCount(style: .file).locale(Locale(identifier: design.locale)))
    }

    /// "1.2 MB of 4.8 MB".
    func byteProgress(sent: Int64, total: Int64) -> String {
        create(.uploadByteProgress, ["sent": bytes(sent), "total": bytes(total)])
    }

    /// A failed upload row's heading: "Drive is full" for a full Drive,
    /// "Waiting for connection" while offline, else "Upload failed".
    func uploadFailureHeading(_ failure: DriveWriteFailure) -> String {
        switch failure {
        case .storageFull: serverQuota
        case .offline: create(.uploadPausedOffline)
        default: create(.uploadFailed)
        }
    }

    /// Every write failure in plain words; never the raw error.
    func writeFailure(_ failure: DriveWriteFailure, isUpload: Bool) -> String {
        // A create with no connection says so (the locked Drive network
        // line), not the generic "Couldn't create this item".
        if failure == .offline, !isUpload { return offline }
        let key = DriveCreatePendingCopy.key(for: failure, isUpload: isUpload)
        if case let .fileTooLarge(limit?) = failure {
            return create(key, ["limit": bytes(limit)])
        }
        return create(key)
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
