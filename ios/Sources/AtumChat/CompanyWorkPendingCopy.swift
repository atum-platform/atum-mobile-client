import Foundation

/// Team Space › Work on iPhone (`REQ-SPACE-WORK-SPLIT-01` Phase 2, Mobile `M1b`): the
/// Mobile subset of the five-locale copy lock of 14 Dec 2026
/// (`copy-space-work-split-phase2-v1-20261214.md`, Neon copywriting authority), keyed
/// `src.matrix.company-work-copy.copies.*` 1:1 with Desktop `D1-pane`.
///
/// PENDING-COPY: the pinned design export does not carry these keys yet. The app asks
/// the export first (`CompanyWorkCopyResolver`) and these answer only until the next
/// `export:mobile` pin carries them, with no wording change. Values are generated
/// verbatim from the lock (NFC, positional `%1$@` / `%1$lld` as `AtumCopy` takes them)
/// and `lockDigest` proves the table byte for byte.
///
/// Left out on purpose (Mobile `M1` scope, plan §13): host-Mac custody and host-mode
/// words, designate/resume/release/erase/declare-lost dialogs, Mac setup, owner/admin
/// spend, Work switch and member-authority controls, Stop run, and the diff body.
public enum CompanyWorkPendingCopy {
    /// A positional argument: `%N$@` takes `.text`, `%N$lld` takes `.number`.
    public enum Argument: Equatable, Sendable {
        case text(String)
        case number(Int64)

        /// The argument as the export's `words` form (a number in plain digits).
        public var word: String {
            switch self {
            case let .text(value): value
            case let .number(value): String(value)
            }
        }
    }

    public enum ArgumentKind: Equatable, Sendable {
        case text
        case number
    }

    public enum Key: String, CaseIterable, Sendable {
        case navTitle
        case paneTitle
        case paneSubtitle
        case refreshAction
        case refreshingLabel
        case retryAction
        case cancelAction
        case closeAction
        case confirmAction
        case doneAction
        case entryLoading
        case entryWorkOffTitle
        case entryWorkOffBody
        case entryNoHostTitle
        case entryNoHostBody
        case entryNoHostAdminBody
        case entryDeniedTitle
        case entryDeniedBody
        case entryErrorTitle
        case entryErrorBody
        case entryUpdateRequiredTitle
        case entryUpdateRequiredBody
        case projectHeaderLabel
        case projectBadge
        case projectOnProjectHint
        case projectNotMemberBadge
        case projectNotMemberTitle
        case projectNotMemberBody
        case projectNotMemberAdminNote
        case projectErrorTitle
        case projectErrorBody
        case hostCardSectionTitle
        case hostCardProjectLabel
        case hostCardLastSeenLabel
        case hostCardYourAccessLabel
        case hostCardAccessRead
        case hostCardAccessReply
        case hostCardAccessOwnerAdmin
        case hostCardTeammateDisclosure
        case hostStatusReady
        case hostCardReadyBody
        case hostStatusSuspendedWorkOff
        case hostCardSuspendedWorkOffBody
        case hostStatusSuspendedNeedsAdmin
        case hostCardSuspendedNeedsAdminBody
        case hostStatusReleased
        case hostCardReleasedBody
        case hostStatusEraseAuthorized
        case hostCardEraseAuthorizedBody
        case hostStatusLost
        case hostCardLostBody
        case hostStatusOffline
        case hostCardOfflineLastSeen
        case hostCardOfflineBody
        case hostStatusNeedsUpdate
        case hostCardNeedsUpdateBody
        case hostStatusUnavailable
        case hostCardUnavailableBody
        case threadListTitle
        case threadListLoading
        case threadListEmptyTitle
        case threadListEmptyBody
        case threadListLiveBadge
        case threadListRefreshing
        case threadListCountOne
        case threadListCountMany
        case threadListUnavailableTitle
        case threadListUnavailableBody
        case threadListOfflineTitle
        case threadListOfflineBody
        case threadListDeniedTitle
        case threadListDeniedBody
        case threadDetailLoading
        case threadDetailLiveBadge
        case threadDetailRefreshing
        case threadDetailReplacedTitle
        case threadDetailReplacedBody
        case threadDetailPartialBanner
        case threadDetailWithdrawnTitle
        case threadDetailWithdrawnBody
        case threadDetailOfflineTitle
        case threadDetailOfflineBody
        case threadDetailUnavailableTitle
        case threadDetailUnavailableBody
        case threadHeaderHostOriginHint
        case threadStatusRunning
        case threadStatusWaiting
        case threadStatusCompleted
        case threadStatusStopped
        case threadStatusFailed
        case threadWorkedFor
        case threadMobileViewExpiredBanner
        case diffSummaryFilesOne
        case diffSummaryFilesCount
        case diffDesktopOnlyNotice
        case actorYou
        case actorSentBy
        case actorRoleOwner
        case actorRoleAdmin
        case actorRoleMember
        case actorFormerMember
        case actorUnknownMember
        case actorRosterUnavailableHint
        case requestCardTitle
        case requestQuestionCardTitle
        case requestDenyAction
        case requestDenyingAction
        case requestDenyConfirmTitle
        case requestDenyConfirmBody
        case requestDenyConfirmAction
        case requestReviewOnHostBadge
        case requestReviewOnHostNote
        case requestQuestionHostOnlyNote
        case requestReadOnlyBadge
        case requestReadOnlyNote
        case requestStatusRecordedPending
        case requestStatusDelivered
        case requestStatusDeliveryFailed
        case requestStatusDeniedByYou
        case requestStatusDeniedByTeammate
        case requestStatusResolvedByTeammate
        case requestStatusResolvedAtHost
        case requestStatusResolverUnknown
        case requestStatusExpired
        case requestStatusCancelled
        case requestAlreadyResolvedNotice
        case requestOutcomeUnknownNotice
        case composerPlaceholder
        case composerReadOnlyPlaceholder
        case composerSendAction
        case composerSending
        case composerQueueHint
        case replyStatusStarted
        case replyStatusQueuedPosition
        case replyQueuedBadge
        case replyQueuedItemSubtitle
        case replyStatusWithdrawnTitle
        case replyStatusWithdrawnBody
        case replyErrorQueueFull
        case replyErrorFundingUnavailable
        case replyErrorDailyLimit
        case replyErrorPayerStopped
        case replyErrorAuthorityDenied
        case replyErrorFailedTextKept
        case errorRateLimited
        case errorNetworkOffline
        case errorUnavailableGeneric
        case errorActionUnavailable

        public var exportKey: String { CompanyWorkPendingCopy.exportPrefix + rawValue }

        /// The positional arguments, in order (lock §8 placeholder manifest).
        public var arguments: [ArgumentKind] {
            switch self {
            case .projectBadge, .projectOnProjectHint, .hostCardLastSeenLabel, .hostCardOfflineLastSeen, .threadWorkedFor, .actorSentBy, .requestStatusDeniedByTeammate, .requestStatusResolvedByTeammate:
                [.text]
            case .threadListCountMany, .diffSummaryFilesCount, .replyStatusQueuedPosition, .replyQueuedItemSubtitle:
                [.number]
            default: []
            }
        }
    }

    public static let exportPrefix = "src.matrix.company-work-copy.copies."
    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    /// FNV-1a 64 of the table (key, locale, value in `Key` then `locales` order).
    static let lockDigest: UInt64 = 0xcbe294c565db0a6f

    /// The value in `locale` (English for a locale without a table), its positional
    /// arguments filled in a single pass.
    public static func text(_ key: Key, locale: String, arguments: [Argument] = []) -> String {
        let template = tables[normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
        return format(template, arguments: arguments)
    }

    /// en, vi, ja, zh or zh-Hant from any spelling of the app language.
    public static func normalized(_ locale: String) -> String {
        let code = locale.lowercased().replacingOccurrences(of: "_", with: "-")
        if code.hasPrefix("zh-hant") || code.hasPrefix("zh-tw") || code.hasPrefix("zh-hk") { return "zh-Hant" }
        return String(code.prefix(2))
    }

    /// Single-pass positional formatting: the template is read once, left to right.
    /// `%N$@` and `%N$lld` take argument N; an argument's own text is copied as is and
    /// never scanned again. A token without an argument, or any other `%`, stays verbatim.
    public static func format(_ template: String, arguments: [Argument]) -> String {
        guard !arguments.isEmpty, template.contains("%") else { return template }
        let scalars = Array(template.unicodeScalars)
        var result = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            if scalars[index] == "%", case let (position, length)? = token(in: scalars, at: index),
               arguments.indices.contains(position - 1) {
                result.append(contentsOf: arguments[position - 1].word.unicodeScalars)
                index += length
                continue
            }
            result.append(scalars[index])
            index += 1
        }
        return String(result)
    }

    /// `%N$@` or `%N$lld` at `start`: the 1-based position and the token's length.
    private static func token(in scalars: [Unicode.Scalar], at start: Int) -> (Int, Int)? {
        var cursor = start + 1
        var position = 0
        while cursor < scalars.count, (48...57).contains(scalars[cursor].value), position < 100 {
            position = position * 10 + Int(scalars[cursor].value - 48)
            cursor += 1
        }
        guard position > 0, cursor < scalars.count, scalars[cursor] == "$" else { return nil }
        cursor += 1
        if cursor < scalars.count, scalars[cursor] == "@" { return (position, cursor + 1 - start) }
        let lld: [Unicode.Scalar] = ["l", "l", "d"]
        if cursor + 3 <= scalars.count, Array(scalars[cursor..<cursor + 3]) == lld {
            return (position, cursor + 3 - start)
        }
        return nil
    }

    static let tables: [String: [Key: String]] = [
        "en": [
            .navTitle: "Work",
            .paneTitle: "Company Work",
            .paneSubtitle: "Shared coding sessions running on your company Mac.",
            .refreshAction: "Refresh",
            .refreshingLabel: "Refreshing…",
            .retryAction: "Try again",
            .cancelAction: "Cancel",
            .closeAction: "Close",
            .confirmAction: "Confirm",
            .doneAction: "Done",
            .entryLoading: "Loading Company Work…",
            .entryWorkOffTitle: "Company Work is off",
            .entryWorkOffBody: "Shared coding sessions are currently turned off for this company. Ask an owner or admin to turn Company Work on.",
            .entryNoHostTitle: "No company Mac set up yet",
            .entryNoHostBody: "This company doesn’t have a designated company Mac for Work yet. An owner or admin can set one up on a dedicated company Mac.",
            .entryNoHostAdminBody: "Designate a dedicated macOS login account on a company-controlled Mac for one project so teammates can view and reply to sessions.",
            .entryDeniedTitle: "Access denied",
            .entryDeniedBody: "You don’t have access to Company Work in this Team Space. If you think this is a mistake, check your company membership with an owner or admin.",
            .entryErrorTitle: "Couldn’t load Company Work",
            .entryErrorBody: "Something went wrong while checking Company Work status. Check your connection and try again.",
            .entryUpdateRequiredTitle: "Update Atum to use Company Work",
            .entryUpdateRequiredBody: "Install the latest version of Atum to view and respond to shared company coding sessions.",
            .projectHeaderLabel: "Project",
            .projectBadge: "Project: %1$@",
            .projectOnProjectHint: "Showing shared threads for %1$@.",
            .projectNotMemberBadge: "Not on this project",
            .projectNotMemberTitle: "No Work project for you yet",
            .projectNotMemberBody: "You aren’t a member of the project running on this company Mac. Ask a company owner or admin to add you to the project to view its threads.",
            .projectNotMemberAdminNote: "Owners and admins also need to be added to the project before viewing its threads.",
            .projectErrorTitle: "Couldn’t load project access",
            .projectErrorBody: "We couldn’t verify which project you belong to right now. Check your connection and try again.",
            .hostCardSectionTitle: "Company Mac",
            .hostCardProjectLabel: "Project",
            .hostCardLastSeenLabel: "Last seen %1$@",
            .hostCardYourAccessLabel: "Your access",
            .hostCardAccessRead: "Read only",
            .hostCardAccessReply: "Read & reply",
            .hostCardAccessOwnerAdmin: "Owner or admin",
            .hostCardTeammateDisclosure: "The custodian and anyone with administrator access to this Mac can read this project’s files.",
            .hostStatusReady: "Ready",
            .hostCardReadyBody: "Connected and ready for project members.",
            .hostStatusSuspendedWorkOff: "Paused · Work off",
            .hostCardSuspendedWorkOffBody: "Company Work is turned off, so this host is paused and sealed. Turning Company Work back on resumes the same workspace.",
            .hostStatusSuspendedNeedsAdmin: "Paused · Needs owner or admin",
            .hostCardSuspendedNeedsAdminBody: "The previous custodian is no longer active on this host, so it is paused and sealed. An owner or admin on the project can sign in on that Mac account to resume it or authorize an erase.",
            .hostStatusReleased: "Released · Sealed",
            .hostCardReleasedBody: "This company Mac has been released and sealed. Teammates can’t access it until an owner or admin resumes this project on that Mac, or authorizes a permanent erase.",
            .hostStatusEraseAuthorized: "Erase authorized",
            .hostCardEraseAuthorizedBody: "Permanent erase has been authorized for this company Mac, so it can’t be resumed. Waiting for an owner or admin on that Mac account to finish erasing the workspace.",
            .hostStatusLost: "Declared lost · Unconfirmed",
            .hostCardLostBody: "This company Mac was permanently retired as lost and can’t be resumed. If it ever comes back online, it stays locked until erased. You can now designate a replacement company Mac.",
            .hostStatusOffline: "Offline",
            .hostCardOfflineLastSeen: "Offline · last seen %1$@",
            .hostCardOfflineBody: "The company Mac isn’t connected right now. Threads stay on the company Mac and aren’t stored on this device while it’s offline.",
            .hostStatusNeedsUpdate: "Needs Work update",
            .hostCardNeedsUpdateBody: "Atum on the company Mac needs an update before teammates can open shared threads.",
            .hostStatusUnavailable: "Unavailable",
            .hostCardUnavailableBody: "Couldn’t connect to the company Mac right now. Try refreshing in a moment.",
            .threadListTitle: "Threads",
            .threadListLoading: "Loading threads…",
            .threadListEmptyTitle: "No threads yet",
            .threadListEmptyBody: "Coding threads started on the company Mac for this project will appear here. New threads are started on the host Mac.",
            .threadListLiveBadge: "Live",
            .threadListRefreshing: "Updating threads…",
            .threadListCountOne: "1 thread",
            .threadListCountMany: "%1$lld threads",
            .threadListUnavailableTitle: "Threads are unavailable",
            .threadListUnavailableBody: "Couldn’t load threads from the company Mac right now. Try refreshing in a moment.",
            .threadListOfflineTitle: "Company Mac is offline",
            .threadListOfflineBody: "Threads aren’t shown while the company Mac is offline. They’ll appear again once it reconnects.",
            .threadListDeniedTitle: "You can’t view these threads",
            .threadListDeniedBody: "Your access to this project’s threads ended or changed. Check with a company owner or admin if you still need access.",
            .threadDetailLoading: "Loading thread…",
            .threadDetailLiveBadge: "Live",
            .threadDetailRefreshing: "Refreshing thread…",
            .threadDetailReplacedTitle: "Thread view refreshed",
            .threadDetailReplacedBody: "The connection or your access updated, so this thread was reloaded from the company Mac.",
            .threadDetailPartialBanner: "Showing recent activity. Some earlier items aren’t shown here.",
            .threadDetailWithdrawnTitle: "Thread is no longer available",
            .threadDetailWithdrawnBody: "This thread was hidden, closed, or your access changed, so its contents were cleared from this screen.",
            .threadDetailOfflineTitle: "Company Mac went offline",
            .threadDetailOfflineBody: "Live updates paused because the company Mac disconnected. Content stays on the host Mac until it’s back online.",
            .threadDetailUnavailableTitle: "Couldn’t load this thread",
            .threadDetailUnavailableBody: "The company Mac couldn’t be reached for this thread right now. Try refreshing in a moment.",
            .threadHeaderHostOriginHint: "New threads start on the company Mac.",
            .threadStatusRunning: "Running",
            .threadStatusWaiting: "Waiting",
            .threadStatusCompleted: "Completed",
            .threadStatusStopped: "Stopped",
            .threadStatusFailed: "Failed",
            .threadWorkedFor: "Worked for %1$@",
            .threadMobileViewExpiredBanner: "View cleared for freshness. Refresh to reload live status from the company Mac.",
            .diffSummaryFilesOne: "1 file changed",
            .diffSummaryFilesCount: "%1$lld files changed",
            .diffDesktopOnlyNotice: "Full code diffs are available on Desktop and on the company Mac.",
            .actorYou: "You",
            .actorSentBy: "Sent by %1$@",
            .actorRoleOwner: "Owner",
            .actorRoleAdmin: "Admin",
            .actorRoleMember: "Member",
            .actorFormerMember: "Former member",
            .actorUnknownMember: "Unknown member",
            .actorRosterUnavailableHint: "Member names couldn’t be loaded right now.",
            .requestCardTitle: "Action waiting for review",
            .requestQuestionCardTitle: "Question waiting on company Mac",
            .requestDenyAction: "Deny",
            .requestDenyingAction: "Denying…",
            .requestDenyConfirmTitle: "Deny this request?",
            .requestDenyConfirmBody: "Denying tells the session not to run this action. To approve it instead, review it directly on the company Mac.",
            .requestDenyConfirmAction: "Deny request",
            .requestReviewOnHostBadge: "Review on host",
            .requestReviewOnHostNote: "Approvals and forms are completed on the company Mac. You can deny this request here, or approve it on the host Mac.",
            .requestQuestionHostOnlyNote: "Questions and forms are answered directly on the company Mac.",
            .requestReadOnlyBadge: "Read only",
            .requestReadOnlyNote: "Your current access is read-only. A teammate with reply access can deny this request, or an operator can review it on the company Mac.",
            .requestStatusRecordedPending: "Deny recorded · waiting for company Mac",
            .requestStatusDelivered: "Delivered to company Mac",
            .requestStatusDeliveryFailed: "Couldn’t deliver your decision to the company Mac. Check host status and try again.",
            .requestStatusDeniedByYou: "Denied by you",
            .requestStatusDeniedByTeammate: "Denied by %1$@",
            .requestStatusResolvedByTeammate: "Resolved by %1$@",
            .requestStatusResolvedAtHost: "Resolved on the company Mac",
            .requestStatusResolverUnknown: "Resolved (person unknown)",
            .requestStatusExpired: "Expired",
            .requestStatusCancelled: "Cancelled",
            .requestAlreadyResolvedNotice: "This request was already resolved.",
            .requestOutcomeUnknownNotice: "Your decision was recorded, but the final result couldn’t be confirmed. Refresh to check the latest status.",
            .composerPlaceholder: "Reply to this thread…",
            .composerReadOnlyPlaceholder: "You have read-only access to this project",
            .composerSendAction: "Send",
            .composerSending: "Sending…",
            .composerQueueHint: "If a run is active, your reply queues for the next turn without interrupting it.",
            .replyStatusStarted: "Reply sent · run started",
            .replyStatusQueuedPosition: "Queued · position %1$lld",
            .replyQueuedBadge: "Queued",
            .replyQueuedItemSubtitle: "Waiting for the current run to finish · position %1$lld",
            .replyStatusWithdrawnTitle: "Withdrawn before start",
            .replyStatusWithdrawnBody: "This queued reply was cancelled before it started because access, funding, or host status changed.",
            .replyErrorQueueFull: "The reply queue is full (up to 8 queued replies per thread or 3 per person). Wait for a turn to finish and try again.",
            .replyErrorFundingUnavailable: "Couldn’t send your reply because company Work spending isn’t available right now. Ask an owner or admin to check company funding.",
            .replyErrorDailyLimit: "Couldn’t send your reply because today’s company Work spending limit has been reached.",
            .replyErrorPayerStopped: "Couldn’t send your reply because company spending is currently paused.",
            .replyErrorAuthorityDenied: "You don’t have permission to reply in this project right now.",
            .replyErrorFailedTextKept: "Couldn’t send your reply. Your text is still in the composer so you can try again.",
            .errorRateLimited: "Too many attempts right now. Wait a moment and try again.",
            .errorNetworkOffline: "You’re offline. Check your internet connection and try again.",
            .errorUnavailableGeneric: "Company Work is temporarily unavailable. Try again in a moment.",
            .errorActionUnavailable: "Couldn’t complete that action right now. Refresh and try again.",
        ],
        "vi": [
            .navTitle: "Work",
            .paneTitle: "Work công ty",
            .paneSubtitle: "Các phiên lập trình dùng chung chạy trên máy Mac công ty.",
            .refreshAction: "Làm mới",
            .refreshingLabel: "Đang làm mới…",
            .retryAction: "Thử lại",
            .cancelAction: "Hủy",
            .closeAction: "Đóng",
            .confirmAction: "Xác nhận",
            .doneAction: "Xong",
            .entryLoading: "Đang tải Work công ty…",
            .entryWorkOffTitle: "Work công ty đang tắt",
            .entryWorkOffBody: "Các phiên lập trình dùng chung hiện đang tắt cho công ty này. Hãy nhờ chủ sở hữu hoặc quản trị viên bật Work công ty.",
            .entryNoHostTitle: "Chưa thiết lập máy Mac công ty",
            .entryNoHostBody: "Công ty này chưa có máy Mac công ty nào được chỉ định cho Work. Chủ sở hữu hoặc quản trị viên có thể thiết lập trên một máy Mac công ty dùng riêng.",
            .entryNoHostAdminBody: "Chỉ định một tài khoản đăng nhập macOS dùng riêng trên máy Mac do công ty quản lý cho một dự án để đồng đội xem và trả lời các phiên làm việc.",
            .entryDeniedTitle: "Không có quyền truy cập",
            .entryDeniedBody: "Bạn không có quyền truy cập Work công ty trong Không gian nhóm này. Nếu cho rằng có nhầm lẫn, hãy kiểm tra tư cách thành viên công ty với chủ sở hữu hoặc quản trị viên.",
            .entryErrorTitle: "Không tải được Work công ty",
            .entryErrorBody: "Đã xảy ra sự cố khi kiểm tra trạng thái Work công ty. Kiểm tra kết nối rồi thử lại.",
            .entryUpdateRequiredTitle: "Cập nhật Atum để dùng Work công ty",
            .entryUpdateRequiredBody: "Cài đặt phiên bản Atum mới nhất để xem và phản hồi các phiên lập trình dùng chung của công ty.",
            .projectHeaderLabel: "Dự án",
            .projectBadge: "Dự án: %1$@",
            .projectOnProjectHint: "Đang hiển thị các luồng dùng chung cho %1$@.",
            .projectNotMemberBadge: "Không thuộc dự án này",
            .projectNotMemberTitle: "Chưa có dự án Work nào cho bạn",
            .projectNotMemberBody: "Bạn không phải thành viên của dự án đang chạy trên máy Mac công ty này. Hãy nhờ chủ sở hữu hoặc quản trị viên thêm bạn vào dự án để xem các luồng của dự án.",
            .projectNotMemberAdminNote: "Chủ sở hữu và quản trị viên cũng cần được thêm vào dự án trước khi xem các luồng của dự án.",
            .projectErrorTitle: "Không tải được quyền truy cập dự án",
            .projectErrorBody: "Hiện chưa xác minh được bạn thuộc dự án nào. Kiểm tra kết nối rồi thử lại.",
            .hostCardSectionTitle: "Máy Mac công ty",
            .hostCardProjectLabel: "Dự án",
            .hostCardLastSeenLabel: "Hoạt động lần cuối %1$@",
            .hostCardYourAccessLabel: "Quyền của bạn",
            .hostCardAccessRead: "Chỉ xem",
            .hostCardAccessReply: "Xem & trả lời",
            .hostCardAccessOwnerAdmin: "Chủ sở hữu hoặc quản trị viên",
            .hostCardTeammateDisclosure: "Người quản lý máy và bất kỳ ai có quyền quản trị trên máy Mac này đều có thể đọc tệp của dự án này.",
            .hostStatusReady: "Sẵn sàng",
            .hostCardReadyBody: "Đã kết nối và sẵn sàng cho thành viên dự án.",
            .hostStatusSuspendedWorkOff: "Tạm dừng · Work tắt",
            .hostCardSuspendedWorkOffBody: "Work công ty đang tắt nên máy chủ này tạm dừng và được niêm phong. Bật lại Work công ty sẽ tiếp tục đúng không gian làm việc này.",
            .hostStatusSuspendedNeedsAdmin: "Tạm dừng · Cần chủ sở hữu hoặc quản trị viên",
            .hostCardSuspendedNeedsAdminBody: "Người quản lý máy trước không còn hoạt động trên máy chủ này nên máy đã tạm dừng và được niêm phong. Chủ sở hữu hoặc quản trị viên trong dự án có thể đăng nhập vào tài khoản Mac đó để tiếp tục hoặc cho phép xóa dữ liệu.",
            .hostStatusReleased: "Đã ngắt chỉ định · Đã niêm phong",
            .hostCardReleasedBody: "Máy Mac công ty này đã được ngắt chỉ định và niêm phong. Đồng đội sẽ không thể truy cập cho đến khi chủ sở hữu hoặc quản trị viên tiếp tục dự án này trên máy Mac đó, hoặc cho phép xóa vĩnh viễn.",
            .hostStatusEraseAuthorized: "Đã cho phép xóa",
            .hostCardEraseAuthorizedBody: "Đã cho phép xóa vĩnh viễn cho máy Mac công ty này nên không thể tiếp tục lại. Đang chờ chủ sở hữu hoặc quản trị viên trên tài khoản Mac đó hoàn tất việc xóa không gian làm việc.",
            .hostStatusLost: "Đã báo mất · Chưa xác nhận xóa",
            .hostCardLostBody: "Máy Mac công ty này đã ngừng dùng vĩnh viễn do báo mất và không thể tiếp tục lại. Nếu máy trực tuyến trở lại, máy vẫn bị khóa cho đến khi được xóa dữ liệu. Giờ bạn có thể chỉ định máy Mac công ty thay thế.",
            .hostStatusOffline: "Ngoại tuyến",
            .hostCardOfflineLastSeen: "Ngoại tuyến · lần cuối %1$@",
            .hostCardOfflineBody: "Máy Mac công ty hiện chưa kết nối. Các luồng nằm trên máy Mac công ty và không được lưu trên thiết bị này khi máy ngoại tuyến.",
            .hostStatusNeedsUpdate: "Cần cập nhật Work",
            .hostCardNeedsUpdateBody: "Atum trên máy Mac công ty cần được cập nhật trước khi đồng đội có thể mở các luồng dùng chung.",
            .hostStatusUnavailable: "Không khả dụng",
            .hostCardUnavailableBody: "Hiện chưa kết nối được với máy Mac công ty. Hãy thử làm mới sau giây lát.",
            .threadListTitle: "Các luồng",
            .threadListLoading: "Đang tải các luồng…",
            .threadListEmptyTitle: "Chưa có luồng nào",
            .threadListEmptyBody: "Các luồng lập trình bắt đầu trên máy Mac công ty cho dự án này sẽ xuất hiện ở đây. Luồng mới được tạo trực tiếp trên máy Mac chủ.",
            .threadListLiveBadge: "Trực tiếp",
            .threadListRefreshing: "Đang cập nhật các luồng…",
            .threadListCountOne: "1 luồng",
            .threadListCountMany: "%1$lld luồng",
            .threadListUnavailableTitle: "Các luồng hiện không khả dụng",
            .threadListUnavailableBody: "Hiện chưa tải được các luồng từ máy Mac công ty. Hãy thử làm mới sau giây lát.",
            .threadListOfflineTitle: "Máy Mac công ty đang ngoại tuyến",
            .threadListOfflineBody: "Các luồng không hiển thị khi máy Mac công ty đang ngoại tuyến và sẽ hiện lại ngay khi máy kết nối lại.",
            .threadListDeniedTitle: "Bạn không thể xem các luồng này",
            .threadListDeniedBody: "Quyền truy cập các luồng của dự án này đã kết thúc hoặc thay đổi. Hãy kiểm tra với chủ sở hữu hoặc quản trị viên nếu bạn vẫn cần truy cập.",
            .threadDetailLoading: "Đang tải luồng…",
            .threadDetailLiveBadge: "Trực tiếp",
            .threadDetailRefreshing: "Đang làm mới luồng…",
            .threadDetailReplacedTitle: "Đã làm mới chế độ xem luồng",
            .threadDetailReplacedBody: "Kết nối hoặc quyền truy cập của bạn vừa cập nhật nên luồng này đã được tải lại từ máy Mac công ty.",
            .threadDetailPartialBanner: "Đang hiển thị hoạt động gần đây. Một số mục trước đó không hiển thị tại đây.",
            .threadDetailWithdrawnTitle: "Luồng không còn khả dụng",
            .threadDetailWithdrawnBody: "Luồng này đã bị ẩn, đóng lại hoặc quyền truy cập của bạn đã thay đổi nên nội dung đã được xóa khỏi màn hình này.",
            .threadDetailOfflineTitle: "Máy Mac công ty đã ngoại tuyến",
            .threadDetailOfflineBody: "Cập nhật trực tiếp tạm dừng do máy Mac công ty bị ngắt kết nối. Nội dung vẫn ở trên máy Mac chủ cho đến khi máy trực tuyến trở lại.",
            .threadDetailUnavailableTitle: "Không tải được luồng này",
            .threadDetailUnavailableBody: "Hiện chưa kết nối được tới máy Mac công ty cho luồng này. Hãy thử làm mới sau giây lát.",
            .threadHeaderHostOriginHint: "Luồng mới được bắt đầu trên máy Mac công ty.",
            .threadStatusRunning: "Đang chạy",
            .threadStatusWaiting: "Đang chờ",
            .threadStatusCompleted: "Đã xong",
            .threadStatusStopped: "Đã dừng",
            .threadStatusFailed: "Thất bại",
            .threadWorkedFor: "Đã làm trong %1$@",
            .threadMobileViewExpiredBanner: "Chế độ xem đã được làm trống để đảm bảo mới nhất. Làm mới để tải lại trạng thái trực tiếp từ máy Mac công ty.",
            .diffSummaryFilesOne: "1 tệp đã thay đổi",
            .diffSummaryFilesCount: "%1$lld tệp đã thay đổi",
            .diffDesktopOnlyNotice: "Bản xem thay đổi mã đầy đủ khả dụng trên Desktop và trên máy Mac công ty.",
            .actorYou: "Bạn",
            .actorSentBy: "Gửi bởi %1$@",
            .actorRoleOwner: "Chủ sở hữu",
            .actorRoleAdmin: "Quản trị viên",
            .actorRoleMember: "Thành viên",
            .actorFormerMember: "Cựu thành viên",
            .actorUnknownMember: "Thành viên chưa rõ",
            .actorRosterUnavailableHint: "Hiện chưa tải được tên các thành viên.",
            .requestCardTitle: "Thao tác đang chờ xem xét",
            .requestQuestionCardTitle: "Câu hỏi đang chờ trên máy Mac công ty",
            .requestDenyAction: "Từ chối",
            .requestDenyingAction: "Đang từ chối…",
            .requestDenyConfirmTitle: "Từ chối yêu cầu này?",
            .requestDenyConfirmBody: "Việc từ chối sẽ báo phiên làm việc không thực hiện thao tác này. Nếu muốn phê duyệt, hãy xem trực tiếp trên máy Mac công ty.",
            .requestDenyConfirmAction: "Từ chối yêu cầu",
            .requestReviewOnHostBadge: "Xem trên máy chủ",
            .requestReviewOnHostNote: "Phê duyệt và biểu mẫu được thực hiện trên máy Mac công ty. Bạn có thể từ chối yêu cầu này tại đây hoặc phê duyệt trên máy Mac chủ.",
            .requestQuestionHostOnlyNote: "Các câu hỏi và biểu mẫu được trả lời trực tiếp trên máy Mac công ty.",
            .requestReadOnlyBadge: "Chỉ xem",
            .requestReadOnlyNote: "Quyền hiện tại của bạn là chỉ xem. Đồng đội có quyền trả lời có thể từ chối yêu cầu này, hoặc người thao tác có thể xem trên máy Mac công ty.",
            .requestStatusRecordedPending: "Đã ghi nhận từ chối · đang chờ máy Mac công ty",
            .requestStatusDelivered: "Đã gửi tới máy Mac công ty",
            .requestStatusDeliveryFailed: "Không gửi được quyết định của bạn tới máy Mac công ty. Kiểm tra trạng thái máy chủ rồi thử lại.",
            .requestStatusDeniedByYou: "Bạn đã từ chối",
            .requestStatusDeniedByTeammate: "%1$@ đã từ chối",
            .requestStatusResolvedByTeammate: "%1$@ đã xử lý",
            .requestStatusResolvedAtHost: "Đã xử lý trên máy Mac công ty",
            .requestStatusResolverUnknown: "Đã xử lý (không rõ người thực hiện)",
            .requestStatusExpired: "Đã hết hạn",
            .requestStatusCancelled: "Đã hủy",
            .requestAlreadyResolvedNotice: "Yêu cầu này đã được xử lý trước đó.",
            .requestOutcomeUnknownNotice: "Quyết định của bạn đã được ghi nhận nhưng chưa xác nhận được kết quả cuối cùng. Hãy làm mới để kiểm tra trạng thái mới nhất.",
            .composerPlaceholder: "Trả lời luồng này…",
            .composerReadOnlyPlaceholder: "Bạn chỉ có quyền xem dự án này",
            .composerSendAction: "Gửi",
            .composerSending: "Đang gửi…",
            .composerQueueHint: "Nếu đang có lượt chạy, câu trả lời của bạn sẽ xếp hàng cho lượt tiếp theo mà không làm gián đoạn.",
            .replyStatusStarted: "Đã gửi trả lời · đã bắt đầu chạy",
            .replyStatusQueuedPosition: "Đang xếp hàng · vị trí %1$lld",
            .replyQueuedBadge: "Đang xếp hàng",
            .replyQueuedItemSubtitle: "Đang chờ lượt chạy hiện tại hoàn tất · vị trí %1$lld",
            .replyStatusWithdrawnTitle: "Đã rút lại trước khi chạy",
            .replyStatusWithdrawnBody: "Câu trả lời xếp hàng này đã bị hủy trước khi chạy do quyền truy cập, nguồn chi hoặc trạng thái máy chủ thay đổi.",
            .replyErrorQueueFull: "Hàng đợi trả lời đã đầy (tối đa 8 câu trả lời mỗi luồng hoặc 3 mỗi người). Hãy đợi một lượt chạy xong rồi thử lại.",
            .replyErrorFundingUnavailable: "Không gửi được câu trả lời vì nguồn chi Work công ty hiện không khả dụng. Hãy nhờ chủ sở hữu hoặc quản trị viên kiểm tra quỹ công ty.",
            .replyErrorDailyLimit: "Không gửi được câu trả lời vì hạn mức chi tiêu hằng ngày cho Work công ty hôm nay đã hết.",
            .replyErrorPayerStopped: "Không gửi được câu trả lời vì chi tiêu công ty hiện đang tạm dừng.",
            .replyErrorAuthorityDenied: "Bạn hiện không có quyền trả lời trong dự án này.",
            .replyErrorFailedTextKept: "Không gửi được câu trả lời. Nội dung của bạn vẫn còn trong ô soạn thảo để bạn thử gửi lại.",
            .errorRateLimited: "Có quá nhiều thao tác cùng lúc. Hãy đợi một lát rồi thử lại.",
            .errorNetworkOffline: "Bạn đang ngoại tuyến. Kiểm tra kết nối mạng rồi thử lại.",
            .errorUnavailableGeneric: "Work công ty tạm thời không khả dụng. Hãy thử lại sau giây lát.",
            .errorActionUnavailable: "Hiện chưa hoàn tất được thao tác này. Hãy làm mới rồi thử lại.",
        ],
        "ja": [
            .navTitle: "Work",
            .paneTitle: "会社用 Work",
            .paneSubtitle: "会社用 Mac で実行される共有コーディングセッションです。",
            .refreshAction: "更新",
            .refreshingLabel: "更新中…",
            .retryAction: "もう一度試す",
            .cancelAction: "キャンセル",
            .closeAction: "閉じる",
            .confirmAction: "確認",
            .doneAction: "完了",
            .entryLoading: "会社用 Work を読み込み中…",
            .entryWorkOffTitle: "会社用 Work はオフです",
            .entryWorkOffBody: "この会社では現在、共有コーディングセッションがオフになっています。オーナーまたは管理者に会社用 Work をオンにするよう依頼してください。",
            .entryNoHostTitle: "会社用 Mac がまだ設定されていません",
            .entryNoHostBody: "この会社にはまだ Work 用の会社用 Mac が指定されていません。オーナーまたは管理者が専用の会社用 Mac で設定できます。",
            .entryNoHostAdminBody: "会社管理の Mac にある専用 macOS ログインアカウントを 1 つのプロジェクト用に指定すると、メンバーがセッションを閲覧・返信できるようになります。",
            .entryDeniedTitle: "アクセスできません",
            .entryDeniedBody: "このチームスペースの会社用 Work へのアクセス権がありません。誤りと思われる場合は、オーナーまたは管理者に会社のメンバー設定をご確認ください。",
            .entryErrorTitle: "会社用 Work を読み込めませんでした",
            .entryErrorBody: "会社用 Work の状態確認中に問題が発生しました。接続を確認してもう一度お試しください。",
            .entryUpdateRequiredTitle: "会社用 Work を使うには Atum をアップデートしてください",
            .entryUpdateRequiredBody: "共有の会社用コーディングセッションを閲覧・応答するには、最新版の Atum をインストールしてください。",
            .projectHeaderLabel: "プロジェクト",
            .projectBadge: "プロジェクト：%1$@",
            .projectOnProjectHint: "%1$@ の共有スレッドを表示しています。",
            .projectNotMemberBadge: "このプロジェクトに未参加",
            .projectNotMemberTitle: "参加中の Work プロジェクトはありません",
            .projectNotMemberBody: "この会社用 Mac で実行中のプロジェクトに参加していません。スレッドを閲覧するには、会社のオーナーまたは管理者にプロジェクトへの追加を依頼してください。",
            .projectNotMemberAdminNote: "オーナーや管理者であっても、スレッドを閲覧するにはプロジェクトのメンバーになる必要があります。",
            .projectErrorTitle: "プロジェクトへのアクセスを確認できませんでした",
            .projectErrorBody: "現在、参加中のプロジェクトを確認できませんでした。接続を確認してもう一度お試しください。",
            .hostCardSectionTitle: "会社用 Mac",
            .hostCardProjectLabel: "プロジェクト",
            .hostCardLastSeenLabel: "最終確認：%1$@",
            .hostCardYourAccessLabel: "あなたの権限",
            .hostCardAccessRead: "閲覧のみ",
            .hostCardAccessReply: "閲覧と返信",
            .hostCardAccessOwnerAdmin: "オーナーまたは管理者",
            .hostCardTeammateDisclosure: "ホスト担当者およびこの Mac の管理者権限を持つ人は、このプロジェクトのファイルを閲覧できます。",
            .hostStatusReady: "準備完了",
            .hostCardReadyBody: "接続されており、プロジェクトメンバーが利用できます。",
            .hostStatusSuspendedWorkOff: "一時停止 · Work オフ",
            .hostCardSuspendedWorkOffBody: "会社用 Work がオフのため、このホストは一時停止して保護ロックされています。会社用 Work をオンに戻すと、同じワークスペースで再開されます。",
            .hostStatusSuspendedNeedsAdmin: "一時停止 · オーナーまたは管理者が必要",
            .hostCardSuspendedNeedsAdminBody: "以前のホスト担当者が利用できなくなったため、一時停止して保護ロックされています。プロジェクトに参加しているオーナーまたは管理者がその Mac アカウントにサインインすると、再開またはデータ消去の許可を行えます。",
            .hostStatusReleased: "解除済み · 保護ロック中",
            .hostCardReleasedBody: "この会社用 Mac は解除され、保護ロックされています。オーナーまたは管理者がその Mac でこのプロジェクトを再開するか、完全消去を許可するまでメンバーはアクセスできません。",
            .hostStatusEraseAuthorized: "消去を許可済み",
            .hostCardEraseAuthorizedBody: "この会社用 Mac の完全消去が許可されているため、再開はできません。その Mac アカウントでオーナーまたは管理者がワークスペースの消去を完了するのを待っています。",
            .hostStatusLost: "紛失として報告済み · 未確認",
            .hostCardLostBody: "この会社用 Mac は紛失として永久に無効化され、再開できません。再びオンラインになっても消去が完了するまでロックされたままです。代わりに新しい会社用 Mac を指定できます。",
            .hostStatusOffline: "オフライン",
            .hostCardOfflineLastSeen: "オフライン · 最終確認 %1$@",
            .hostCardOfflineBody: "会社用 Mac が現在接続されていません。スレッドは会社用 Mac にのみ保存され、オフライン中は端末に残りません。",
            .hostStatusNeedsUpdate: "Work のアップデートが必要",
            .hostCardNeedsUpdateBody: "メンバーが共有スレッドを開くには、会社用 Mac の Atum をアップデートする必要があります。",
            .hostStatusUnavailable: "利用不可",
            .hostCardUnavailableBody: "現在、会社用 Mac に接続できませんでした。しばらくしてから更新してください。",
            .threadListTitle: "スレッド",
            .threadListLoading: "スレッドを読み込み中…",
            .threadListEmptyTitle: "スレッドはまだありません",
            .threadListEmptyBody: "このプロジェクト用に会社用 Mac で開始されたコーディングスレッドがここに表示されます。新しいスレッドはホスト Mac で開始します。",
            .threadListLiveBadge: "ライブ",
            .threadListRefreshing: "スレッドを更新中…",
            .threadListCountOne: "1 件のスレッド",
            .threadListCountMany: "%1$lld 件のスレッド",
            .threadListUnavailableTitle: "スレッドを利用できません",
            .threadListUnavailableBody: "現在、会社用 Mac からスレッドを読み込めませんでした。しばらくしてから更新してください。",
            .threadListOfflineTitle: "会社用 Mac がオフラインです",
            .threadListOfflineBody: "会社用 Mac がオフラインの間はスレッドを表示できません。再接続すると再び表示されます。",
            .threadListDeniedTitle: "これらのスレッドは閲覧できません",
            .threadListDeniedBody: "このプロジェクトのスレッドへのアクセス権が終了または変更されました。引き続き必要な場合はオーナーまたは管理者にご確認ください。",
            .threadDetailLoading: "スレッドを読み込み中…",
            .threadDetailLiveBadge: "ライブ",
            .threadDetailRefreshing: "スレッドを更新中…",
            .threadDetailReplacedTitle: "スレッド表示を更新しました",
            .threadDetailReplacedBody: "接続または権限が更新されたため、このスレッドを会社用 Mac から再読み込みしました。",
            .threadDetailPartialBanner: "最近のアクティビティを表示しています。これ以前の項目の一部はここに表示されません。",
            .threadDetailWithdrawnTitle: "このスレッドは利用できなくなりました",
            .threadDetailWithdrawnBody: "このスレッドは非表示または終了になったか、アクセス権が変更されたため、画面から内容を消去しました。",
            .threadDetailOfflineTitle: "会社用 Mac がオフラインになりました",
            .threadDetailOfflineBody: "会社用 Mac の接続が切れたため、ライブ更新が一時停止されました。再接続するまで内容はホスト Mac に留まります。",
            .threadDetailUnavailableTitle: "このスレッドを読み込めませんでした",
            .threadDetailUnavailableBody: "現在、このスレッドについて会社用 Mac に接続できませんでした。しばらくしてから更新してください。",
            .threadHeaderHostOriginHint: "新しいスレッドは会社用 Mac で開始されます。",
            .threadStatusRunning: "実行中",
            .threadStatusWaiting: "待機中",
            .threadStatusCompleted: "完了",
            .threadStatusStopped: "停止",
            .threadStatusFailed: "失敗",
            .threadWorkedFor: "%1$@ 作業しました",
            .threadMobileViewExpiredBanner: "最新状態を保つため表示をクリアしました。会社用 Mac からライブ状態を再読み込みするには更新してください。",
            .diffSummaryFilesOne: "1 件のファイルを変更",
            .diffSummaryFilesCount: "%1$lld 件のファイルを変更",
            .diffDesktopOnlyNotice: "完全なコード差分は Desktop および会社用 Mac で確認できます。",
            .actorYou: "あなた",
            .actorSentBy: "送信者：%1$@",
            .actorRoleOwner: "オーナー",
            .actorRoleAdmin: "管理者",
            .actorRoleMember: "メンバー",
            .actorFormerMember: "元メンバー",
            .actorUnknownMember: "不明なメンバー",
            .actorRosterUnavailableHint: "現在、メンバー名を読み込めませんでした。",
            .requestCardTitle: "確認待ちの操作",
            .requestQuestionCardTitle: "会社用 Mac で回答待ちの質問",
            .requestDenyAction: "拒否",
            .requestDenyingAction: "拒否しています…",
            .requestDenyConfirmTitle: "このリクエストを拒否しますか？",
            .requestDenyConfirmBody: "拒否すると、この操作を実行しないようセッションに伝えられます。承認する場合は、会社用 Mac で直接確認してください。",
            .requestDenyConfirmAction: "リクエストを拒否",
            .requestReviewOnHostBadge: "ホストで確認",
            .requestReviewOnHostNote: "承認やフォーム入力は会社用 Mac で行います。ここではこのリクエストを拒否でき、承認はホスト Mac 上で行えます。",
            .requestQuestionHostOnlyNote: "質問やフォームへの回答は会社用 Mac で直接行います。",
            .requestReadOnlyBadge: "閲覧のみ",
            .requestReadOnlyNote: "現在の権限は閲覧のみです。返信権限のあるメンバーがこのリクエストを拒否するか、会社用 Mac で確認できます。",
            .requestStatusRecordedPending: "拒否を記録しました · 会社用 Mac の応答待ち",
            .requestStatusDelivered: "会社用 Mac に送信済み",
            .requestStatusDeliveryFailed: "会社用 Mac に判断を送信できませんでした。ホストの状態を確認してもう一度お試しください。",
            .requestStatusDeniedByYou: "あなたが拒否しました",
            .requestStatusDeniedByTeammate: "%1$@ が拒否しました",
            .requestStatusResolvedByTeammate: "%1$@ が対応しました",
            .requestStatusResolvedAtHost: "会社用 Mac で対応済み",
            .requestStatusResolverUnknown: "対応済み（対応者不明）",
            .requestStatusExpired: "期限切れ",
            .requestStatusCancelled: "キャンセル済み",
            .requestAlreadyResolvedNotice: "このリクエストはすでに処理されています。",
            .requestOutcomeUnknownNotice: "判断は記録されましたが、最終結果を確認できませんでした。最新状態を確認するには更新してください。",
            .composerPlaceholder: "このスレッドに返信…",
            .composerReadOnlyPlaceholder: "このプロジェクトは閲覧のみです",
            .composerSendAction: "送信",
            .composerSending: "送信中…",
            .composerQueueHint: "実行中の処理がある場合、返信は中断せず次のターン用にキューへ入ります。",
            .replyStatusStarted: "返信を送信しました · 実行を開始",
            .replyStatusQueuedPosition: "キュー待ち · %1$lld 番目",
            .replyQueuedBadge: "キュー待ち",
            .replyQueuedItemSubtitle: "現在の実行が完了するのを待っています · %1$lld 番目",
            .replyStatusWithdrawnTitle: "開始前に取り消されました",
            .replyStatusWithdrawnBody: "権限、残高・上限、またはホストの状態が変わったため、このキュー待ちの返信は開始前に取り消されました。",
            .replyErrorQueueFull: "返信キューが上限に達しています（スレッドあたり最大 8 件、1 人あたり最大 3 件）。現在のターンが終わってからもう一度お試しください。",
            .replyErrorFundingUnavailable: "現在、会社用 Work の利用枠が使えないため返信を送信できませんでした。オーナーまたは管理者に会社ウォレットをご確認ください。",
            .replyErrorDailyLimit: "本日の会社用 Work の利用上限に達したため、返信を送信できませんでした。",
            .replyErrorPayerStopped: "会社の支払いが一時停止されているため、返信を送信できませんでした。",
            .replyErrorAuthorityDenied: "現在このプロジェクトに返信する権限がありません。",
            .replyErrorFailedTextKept: "返信を送信できませんでした。入力した内容はそのまま残っているため、もう一度お試しください。",
            .errorRateLimited: "操作が多すぎます。少し待ってからもう一度お試しください。",
            .errorNetworkOffline: "オフラインです。インターネット接続を確認してもう一度お試しください。",
            .errorUnavailableGeneric: "会社用 Work は一時的に利用できません。しばらくしてからもう一度お試しください。",
            .errorActionUnavailable: "現在この操作を完了できませんでした。更新してからもう一度お試しください。",
        ],
        "zh": [
            .navTitle: "Work",
            .paneTitle: "公司 Work",
            .paneSubtitle: "运行在公司 Mac 上的共享编程会话。",
            .refreshAction: "刷新",
            .refreshingLabel: "正在刷新…",
            .retryAction: "重试",
            .cancelAction: "取消",
            .closeAction: "关闭",
            .confirmAction: "确认",
            .doneAction: "完成",
            .entryLoading: "正在加载公司 Work…",
            .entryWorkOffTitle: "公司 Work 已关闭",
            .entryWorkOffBody: "此公司当前已关闭共享编程会话。请联系所有者或管理员开启公司 Work。",
            .entryNoHostTitle: "尚未设置公司 Mac",
            .entryNoHostBody: "此公司尚未指定用于 Work 的公司 Mac。所有者或管理员可在专用公司 Mac 上完成设置。",
            .entryNoHostAdminBody: "在公司管理的 Mac 上为一个项目指定专用 macOS 登录账号，团队成员即可查看并回复会话。",
            .entryDeniedTitle: "无权访问",
            .entryDeniedBody: "你无权访问此团队空间中的公司 Work。如有疑问，请联系所有者或管理员确认你的公司成员资格。",
            .entryErrorTitle: "无法加载公司 Work",
            .entryErrorBody: "检查公司 Work 状态时出现问题。请检查网络连接后重试。",
            .entryUpdateRequiredTitle: "更新 Atum 以使用公司 Work",
            .entryUpdateRequiredBody: "安装最新版 Atum，即可查看并回应公司共享编程会话。",
            .projectHeaderLabel: "项目",
            .projectBadge: "项目：%1$@",
            .projectOnProjectHint: "正在显示 %1$@ 的共享会话。",
            .projectNotMemberBadge: "不在此项目中",
            .projectNotMemberTitle: "暂无分配给你的 Work 项目",
            .projectNotMemberBody: "你尚未加入此公司 Mac 上运行的项目。请联系公司所有者或管理员将你添加到项目中，即可查看其会话。",
            .projectNotMemberAdminNote: "所有者和管理员同样需要先加入该项目，才能查看其中的会话。",
            .projectErrorTitle: "无法加载项目访问权限",
            .projectErrorBody: "暂时无法确认你所属的项目。请检查网络连接后重试。",
            .hostCardSectionTitle: "公司 Mac",
            .hostCardProjectLabel: "项目",
            .hostCardLastSeenLabel: "上次在线：%1$@",
            .hostCardYourAccessLabel: "你的权限",
            .hostCardAccessRead: "仅查看",
            .hostCardAccessReply: "查看和回复",
            .hostCardAccessOwnerAdmin: "所有者或管理员",
            .hostCardTeammateDisclosure: "主机负责人以及拥有此 Mac 管理员权限的人都可以读取此项目的文件。",
            .hostStatusReady: "就绪",
            .hostCardReadyBody: "已连接，可供项目成员使用。",
            .hostStatusSuspendedWorkOff: "已暂停 · Work 已关闭",
            .hostCardSuspendedWorkOffBody: "公司 Work 已关闭，此主机已暂停并封存。重新开启公司 Work 后将恢复同一工作区。",
            .hostStatusSuspendedNeedsAdmin: "已暂停 · 需要所有者或管理员",
            .hostCardSuspendedNeedsAdminBody: "原主机负责人已不再活跃，因此主机已暂停并封存。项目内的所有者或管理员可登录该 Mac 账号以恢复主机或授权清除。",
            .hostStatusReleased: "已解除 · 已封存",
            .hostCardReleasedBody: "这台公司 Mac 已解除并封存。在所有者或管理员于该 Mac 上恢复此项目或授权永久清除之前，成员无法访问。",
            .hostStatusEraseAuthorized: "已授权清除",
            .hostCardEraseAuthorizedBody: "已为此公司 Mac 授权永久清除，无法再恢复。正在等待所有者或管理员在该 Mac 账号上完成工作区清除。",
            .hostStatusLost: "已声明丢失 · 未确认",
            .hostCardLostBody: "这台公司 Mac 已因丢失被永久停用，无法恢复。即使它日后重新上线，也会保持锁定直到完成清除。你现在可以为项目指定一台新的公司 Mac。",
            .hostStatusOffline: "离线",
            .hostCardOfflineLastSeen: "离线 · 上次在线 %1$@",
            .hostCardOfflineBody: "公司 Mac 当前未连接。会话保存在公司 Mac 上，离线期间不会留存在此设备上。",
            .hostStatusNeedsUpdate: "需要更新 Work",
            .hostCardNeedsUpdateBody: "公司 Mac 上的 Atum 需要更新后，团队成员才能打开共享会话。",
            .hostStatusUnavailable: "不可用",
            .hostCardUnavailableBody: "暂时无法连接到公司 Mac。请稍后刷新重试。",
            .threadListTitle: "会话",
            .threadListLoading: "正在加载会话…",
            .threadListEmptyTitle: "暂无会话",
            .threadListEmptyBody: "在公司 Mac 上为此项目启动的编程会话会显示在这里。新会话需在主机 Mac 上发起。",
            .threadListLiveBadge: "实时",
            .threadListRefreshing: "正在更新会话…",
            .threadListCountOne: "1 个会话",
            .threadListCountMany: "%1$lld 个会话",
            .threadListUnavailableTitle: "会话暂时不可用",
            .threadListUnavailableBody: "暂时无法从公司 Mac 加载会话。请稍后刷新重试。",
            .threadListOfflineTitle: "公司 Mac 已离线",
            .threadListOfflineBody: "公司 Mac 离线时不显示会话。重新连接后将再次显示。",
            .threadListDeniedTitle: "无法查看这些会话",
            .threadListDeniedBody: "你对此项目会话的访问权限已结束或变更。如仍需访问，请联系公司所有者或管理员。",
            .threadDetailLoading: "正在加载会话…",
            .threadDetailLiveBadge: "实时",
            .threadDetailRefreshing: "正在刷新会话…",
            .threadDetailReplacedTitle: "会话视图已更新",
            .threadDetailReplacedBody: "连接或你的权限已更新，因此已从公司 Mac 重新加载此会话。",
            .threadDetailPartialBanner: "正在显示近期动态，部分更早的记录未在此展示。",
            .threadDetailWithdrawnTitle: "会话已不可用",
            .threadDetailWithdrawnBody: "此会话已被隐藏、关闭，或你的访问权限已变更，因此已清除当前屏幕中的内容。",
            .threadDetailOfflineTitle: "公司 Mac 已离线",
            .threadDetailOfflineBody: "由于公司 Mac 已断开连接，实时更新已暂停。内容保留在主机 Mac 上，待其重新上线后可继续查看。",
            .threadDetailUnavailableTitle: "无法加载此会话",
            .threadDetailUnavailableBody: "暂时无法从公司 Mac 获取此会话。请稍后刷新重试。",
            .threadHeaderHostOriginHint: "新会话在公司 Mac 上发起。",
            .threadStatusRunning: "运行中",
            .threadStatusWaiting: "等待中",
            .threadStatusCompleted: "已完成",
            .threadStatusStopped: "已停止",
            .threadStatusFailed: "失败",
            .threadWorkedFor: "已处理 %1$@",
            .threadMobileViewExpiredBanner: "为保持内容最新，已清除此视图。请刷新以从公司 Mac 重新加载实时状态。",
            .diffSummaryFilesOne: "更改了 1 个文件",
            .diffSummaryFilesCount: "更改了 %1$lld 个文件",
            .diffDesktopOnlyNotice: "完整代码差异仅在桌面端和公司 Mac 上提供。",
            .actorYou: "你",
            .actorSentBy: "由 %1$@ 发送",
            .actorRoleOwner: "所有者",
            .actorRoleAdmin: "管理员",
            .actorRoleMember: "成员",
            .actorFormerMember: "前成员",
            .actorUnknownMember: "未知成员",
            .actorRosterUnavailableHint: "暂时无法加载成员姓名。",
            .requestCardTitle: "等待审核的操作",
            .requestQuestionCardTitle: "等待在公司 Mac 上回答的问题",
            .requestDenyAction: "拒绝",
            .requestDenyingAction: "正在拒绝…",
            .requestDenyConfirmTitle: "拒绝此请求？",
            .requestDenyConfirmBody: "拒绝后，会话将不会执行此操作。如需批准，请直接在公司 Mac 上审核。",
            .requestDenyConfirmAction: "拒绝请求",
            .requestReviewOnHostBadge: "请在主机上审核",
            .requestReviewOnHostNote: "批准和表单填写均在公司 Mac 上完成。你可以在此处拒绝此请求，或在主机 Mac 上批准。",
            .requestQuestionHostOnlyNote: "问题和表单需直接在公司 Mac 上回答。",
            .requestReadOnlyBadge: "仅查看",
            .requestReadOnlyNote: "你当前为仅查看权限。拥有回复权限的成员可以拒绝此请求，或由人员在公司 Mac 上处理。",
            .requestStatusRecordedPending: "已记录拒绝 · 等待公司 Mac 接收",
            .requestStatusDelivered: "已送达公司 Mac",
            .requestStatusDeliveryFailed: "无法将你的决定送达公司 Mac。请检查主机状态后重试。",
            .requestStatusDeniedByYou: "已由你拒绝",
            .requestStatusDeniedByTeammate: "已由 %1$@ 拒绝",
            .requestStatusResolvedByTeammate: "已由 %1$@ 处理",
            .requestStatusResolvedAtHost: "已在公司 Mac 上处理",
            .requestStatusResolverUnknown: "已处理（操作人未知）",
            .requestStatusExpired: "已过期",
            .requestStatusCancelled: "已取消",
            .requestAlreadyResolvedNotice: "此请求已被处理。",
            .requestOutcomeUnknownNotice: "你的决定已记录，但无法确认最终结果。请刷新以查看最新状态。",
            .composerPlaceholder: "回复此会话…",
            .composerReadOnlyPlaceholder: "你对此项目只有查看权限",
            .composerSendAction: "发送",
            .composerSending: "正在发送…",
            .composerQueueHint: "如果当前有运行中的任务，你的回复会排队等待下一轮处理，不会打断当前任务。",
            .replyStatusStarted: "回复已发送 · 已开始运行",
            .replyStatusQueuedPosition: "已排队 · 第 %1$lld 位",
            .replyQueuedBadge: "排队中",
            .replyQueuedItemSubtitle: "等待当前运行完成 · 第 %1$lld 位",
            .replyStatusWithdrawnTitle: "启动前已撤回",
            .replyStatusWithdrawnBody: "由于权限、资金或主机状态发生变化，这条排队中的回复在启动前已被取消。",
            .replyErrorQueueFull: "回复队列已满（每个会话最多排队 8 条，每人最多 3 条）。请等待一轮完成后重试。",
            .replyErrorFundingUnavailable: "由于公司 Work 资金当前不可用，无法发送回复。请联系所有者或管理员检查公司资金设置。",
            .replyErrorDailyLimit: "已达到今日公司 Work 的消费上限，无法发送回复。",
            .replyErrorPayerStopped: "公司消费当前已暂停，无法发送回复。",
            .replyErrorAuthorityDenied: "你当前没有权限在此项目中回复。",
            .replyErrorFailedTextKept: "无法发送你的回复。输入的内容仍保留在输入框中，你可以重试。",
            .errorRateLimited: "操作过于频繁，请稍后再试。",
            .errorNetworkOffline: "当前处于离线状态。请检查网络连接后重试。",
            .errorUnavailableGeneric: "公司 Work 暂时不可用，请稍后再试。",
            .errorActionUnavailable: "暂时无法完成此操作，请刷新后重试。",
        ],
        "zh-Hant": [
            .navTitle: "Work",
            .paneTitle: "公司 Work",
            .paneSubtitle: "在公司 Mac 上執行的共享程式開發工作階段。",
            .refreshAction: "重新整理",
            .refreshingLabel: "正在重新整理…",
            .retryAction: "再試一次",
            .cancelAction: "取消",
            .closeAction: "關閉",
            .confirmAction: "確認",
            .doneAction: "完成",
            .entryLoading: "正在載入公司 Work…",
            .entryWorkOffTitle: "公司 Work 已關閉",
            .entryWorkOffBody: "此公司目前已關閉共享程式開發工作階段。請聯絡擁有者或管理員開啟公司 Work。",
            .entryNoHostTitle: "尚未設定公司 Mac",
            .entryNoHostBody: "此公司尚未指定用於 Work 的公司 Mac。擁有者或管理員可在專用公司 Mac 上完成設定。",
            .entryNoHostAdminBody: "在公司管理的 Mac 上為一個專案指定專用 macOS 登入帳號，團隊成員即可檢視並回覆工作階段。",
            .entryDeniedTitle: "無法存取",
            .entryDeniedBody: "你沒有存取此團隊空間中公司 Work 的權限。如有疑問，請聯絡擁有者或管理員確認你的公司成員資格。",
            .entryErrorTitle: "無法載入公司 Work",
            .entryErrorBody: "檢查公司 Work 狀態時發生問題。請檢查網路連線後再試一次。",
            .entryUpdateRequiredTitle: "更新 Atum 以使用公司 Work",
            .entryUpdateRequiredBody: "安裝最新版 Atum，即可檢視並回應公司共享程式開發工作階段。",
            .projectHeaderLabel: "專案",
            .projectBadge: "專案：%1$@",
            .projectOnProjectHint: "正在顯示 %1$@ 的共享工作串。",
            .projectNotMemberBadge: "不在此專案中",
            .projectNotMemberTitle: "目前沒有指派給你的 Work 專案",
            .projectNotMemberBody: "你尚未加入此公司 Mac 上執行的專案。請聯絡公司擁有者或管理員將你加入專案，即可檢視其工作串。",
            .projectNotMemberAdminNote: "擁有者與管理員同樣需要先加入該專案，才能檢視其中的工作串。",
            .projectErrorTitle: "無法載入專案存取權限",
            .projectErrorBody: "暫時無法確認你所屬的專案。請檢查網路連線後再試一次。",
            .hostCardSectionTitle: "公司 Mac",
            .hostCardProjectLabel: "專案",
            .hostCardLastSeenLabel: "上次上線：%1$@",
            .hostCardYourAccessLabel: "你的權限",
            .hostCardAccessRead: "僅檢視",
            .hostCardAccessReply: "檢視與回覆",
            .hostCardAccessOwnerAdmin: "擁有者或管理員",
            .hostCardTeammateDisclosure: "主機負責人以及擁有此 Mac 管理員權限的人都可以讀取此專案的檔案。",
            .hostStatusReady: "就緒",
            .hostCardReadyBody: "已連線，可供專案成員使用。",
            .hostStatusSuspendedWorkOff: "已暫停 · Work 已關閉",
            .hostCardSuspendedWorkOffBody: "公司 Work 已關閉，此主機已暫停並封存。重新開啟公司 Work 後將恢復同一個工作區。",
            .hostStatusSuspendedNeedsAdmin: "已暫停 · 需要擁有者或管理員",
            .hostCardSuspendedNeedsAdminBody: "原主機負責人已不再活躍，因此主機已暫停並封存。專案內的擁有者或管理員可登入該 Mac 帳號以恢復主機或授權清除。",
            .hostStatusReleased: "已解除 · 已封存",
            .hostCardReleasedBody: "這台公司 Mac 已解除並封存。在擁有者或管理員於該 Mac 上恢復此專案或授權永久清除之前，成員無法存取。",
            .hostStatusEraseAuthorized: "已授權清除",
            .hostCardEraseAuthorizedBody: "已為此公司 Mac 授權永久清除，無法再恢復。正在等待擁有者或管理員在該 Mac 帳號上完成工作區清除。",
            .hostStatusLost: "已宣告遺失 · 未確認",
            .hostCardLostBody: "這台公司 Mac 已因遺失被永久停用，無法恢復。即使它日後重新上線，也會保持鎖定直到完成清除。你現在可以為專案指定一台新的公司 Mac。",
            .hostStatusOffline: "離線",
            .hostCardOfflineLastSeen: "離線 · 上次上線 %1$@",
            .hostCardOfflineBody: "公司 Mac 目前未連線。工作串儲存在公司 Mac 上，離線期間不會留存在此裝置上。",
            .hostStatusNeedsUpdate: "需要更新 Work",
            .hostCardNeedsUpdateBody: "公司 Mac 上的 Atum 需要更新後，團隊成員才能開啟共享工作串。",
            .hostStatusUnavailable: "無法使用",
            .hostCardUnavailableBody: "暫時無法連線到公司 Mac。請稍後重新整理再試。",
            .threadListTitle: "工作串",
            .threadListLoading: "正在載入工作串…",
            .threadListEmptyTitle: "目前沒有工作串",
            .threadListEmptyBody: "在公司 Mac 上為此專案啟動的程式開發工作串會顯示在這裡。新工作串需在主機 Mac 上發起。",
            .threadListLiveBadge: "即時",
            .threadListRefreshing: "正在更新工作串…",
            .threadListCountOne: "1 個工作串",
            .threadListCountMany: "%1$lld 個工作串",
            .threadListUnavailableTitle: "工作串暫時無法使用",
            .threadListUnavailableBody: "暫時無法從公司 Mac 載入工作串。請稍後重新整理再試。",
            .threadListOfflineTitle: "公司 Mac 已離線",
            .threadListOfflineBody: "公司 Mac 離線時不顯示工作串。重新連線後將再次顯示。",
            .threadListDeniedTitle: "無法檢視這些工作串",
            .threadListDeniedBody: "你對此專案工作串的存取權限已結束或變更。如仍需存取，請聯絡公司擁有者或管理員。",
            .threadDetailLoading: "正在載入工作串…",
            .threadDetailLiveBadge: "即時",
            .threadDetailRefreshing: "正在重新整理工作串…",
            .threadDetailReplacedTitle: "工作串檢視已更新",
            .threadDetailReplacedBody: "連線或你的權限已更新，因此已從公司 Mac 重新載入此工作串。",
            .threadDetailPartialBanner: "正在顯示近期動態，部分更早的紀錄未在此顯示。",
            .threadDetailWithdrawnTitle: "工作串已無法使用",
            .threadDetailWithdrawnBody: "此工作串已被隱藏、關閉，或你的存取權限已變更，因此已清除目前畫面中的內容。",
            .threadDetailOfflineTitle: "公司 Mac 已離線",
            .threadDetailOfflineBody: "由於公司 Mac 已中斷連線，即時更新已暫停。內容保留在主機 Mac 上，待其重新上線後可繼續檢視。",
            .threadDetailUnavailableTitle: "無法載入此工作串",
            .threadDetailUnavailableBody: "暫時無法從公司 Mac 取得此工作串。請稍後重新整理再試。",
            .threadHeaderHostOriginHint: "新工作串在公司 Mac 上發起。",
            .threadStatusRunning: "執行中",
            .threadStatusWaiting: "等待中",
            .threadStatusCompleted: "已完成",
            .threadStatusStopped: "已停止",
            .threadStatusFailed: "失敗",
            .threadWorkedFor: "已處理 %1$@",
            .threadMobileViewExpiredBanner: "為保持內容最新，已清除此檢視。請重新整理以從公司 Mac 重新載入即時狀態。",
            .diffSummaryFilesOne: "變更了 1 個檔案",
            .diffSummaryFilesCount: "變更了 %1$lld 個檔案",
            .diffDesktopOnlyNotice: "完整程式碼差異僅在桌面版與公司 Mac 上提供。",
            .actorYou: "你",
            .actorSentBy: "由 %1$@ 傳送",
            .actorRoleOwner: "擁有者",
            .actorRoleAdmin: "管理員",
            .actorRoleMember: "成員",
            .actorFormerMember: "前成員",
            .actorUnknownMember: "未知成員",
            .actorRosterUnavailableHint: "暫時無法載入成員姓名。",
            .requestCardTitle: "等待檢視的操作",
            .requestQuestionCardTitle: "等待在公司 Mac 上回答的問題",
            .requestDenyAction: "拒絕",
            .requestDenyingAction: "正在拒絕…",
            .requestDenyConfirmTitle: "拒絕此請求？",
            .requestDenyConfirmBody: "拒絕後，工作階段將不會執行此操作。如需核准，請直接在公司 Mac 上檢視。",
            .requestDenyConfirmAction: "拒絕請求",
            .requestReviewOnHostBadge: "請在主機上檢視",
            .requestReviewOnHostNote: "核准與表單填寫均在公司 Mac 上完成。你可以在此處拒絕此請求，或在主機 Mac 上核准。",
            .requestQuestionHostOnlyNote: "問題與表單需直接在公司 Mac 上回答。",
            .requestReadOnlyBadge: "僅檢視",
            .requestReadOnlyNote: "你目前為僅檢視權限。擁有回覆權限的成員可以拒絕此請求，或由人員在公司 Mac 上處理。",
            .requestStatusRecordedPending: "已記錄拒絕 · 等待公司 Mac 接收",
            .requestStatusDelivered: "已送達公司 Mac",
            .requestStatusDeliveryFailed: "無法將你的決定送達公司 Mac。請檢查主機狀態後再試一次。",
            .requestStatusDeniedByYou: "已由你拒絕",
            .requestStatusDeniedByTeammate: "已由 %1$@ 拒絕",
            .requestStatusResolvedByTeammate: "已由 %1$@ 處理",
            .requestStatusResolvedAtHost: "已在公司 Mac 上處理",
            .requestStatusResolverUnknown: "已處理（操作人未知）",
            .requestStatusExpired: "已過期",
            .requestStatusCancelled: "已取消",
            .requestAlreadyResolvedNotice: "此請求已被處理。",
            .requestOutcomeUnknownNotice: "你的決定已記錄，但無法確認最終結果。請重新整理以檢視最新狀態。",
            .composerPlaceholder: "回覆此工作串…",
            .composerReadOnlyPlaceholder: "你對此專案僅有檢視權限",
            .composerSendAction: "傳送",
            .composerSending: "正在傳送…",
            .composerQueueHint: "如果目前有執行中的任務，你的回覆會排隊等待下一輪處理，不會中斷目前任務。",
            .replyStatusStarted: "回覆已傳送 · 已開始執行",
            .replyStatusQueuedPosition: "已排隊 · 第 %1$lld 位",
            .replyQueuedBadge: "排隊中",
            .replyQueuedItemSubtitle: "等待目前執行完成 · 第 %1$lld 位",
            .replyStatusWithdrawnTitle: "啟動前已撤回",
            .replyStatusWithdrawnBody: "由於權限、資金或主機狀態發生變化，這則排隊中的回覆在啟動前已被取消。",
            .replyErrorQueueFull: "回覆佇列已滿（每個工作串最多排隊 8 則，每人最多 3 則）。請等待一輪完成後再試。",
            .replyErrorFundingUnavailable: "由於公司 Work 資金目前無法使用，無法傳送回覆。請聯絡擁有者或管理員檢查公司資金設定。",
            .replyErrorDailyLimit: "已達到今日公司 Work 的消費上限，無法傳送回覆。",
            .replyErrorPayerStopped: "公司消費目前已暫停，無法傳送回覆。",
            .replyErrorAuthorityDenied: "你目前沒有權限在此專案中回覆。",
            .replyErrorFailedTextKept: "無法傳送你的回覆。輸入的內容仍保留在輸入框中，你可以重試。",
            .errorRateLimited: "操作過於頻繁，請稍後再試。",
            .errorNetworkOffline: "目前處於離線狀態。請檢查網路連線後再試一次。",
            .errorUnavailableGeneric: "公司 Work 暫時無法使用，請稍後再試。",
            .errorActionUnavailable: "暫時無法完成此操作，請重新整理後再試。",
        ],
    ]
}
