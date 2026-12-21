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

    static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "CompanyWorkPendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale(including: [
        .threadDetailWithdrawnTitle: [
            "en": "Thread is no longer available",
            "vi": "Luồng không còn khả dụng",
            "ja": "このスレッドは利用できなくなりました",
            "zh": "会话已不可用",
            "zh-Hant": "工作串已無法使用",
        ],
        .threadDetailWithdrawnBody: [
            "en": "This thread was hidden, closed, or your access changed, so its contents were cleared from this screen.",
            "vi": "Luồng này đã bị ẩn, đóng lại hoặc quyền truy cập của bạn đã thay đổi nên nội dung đã được xóa khỏi màn hình này.",
            "ja": "このスレッドは非表示または終了になったか、アクセス権が変更されたため、画面から内容を消去しました。",
            "zh": "此会话已被隐藏、关闭，或你的访问权限已变更，因此已清除当前屏幕中的内容。",
            "zh-Hant": "此工作串已被隱藏、關閉，或你的存取權限已變更，因此已清除目前畫面中的內容。",
        ],
        .replyStatusWithdrawnTitle: [
            "en": "Withdrawn before start",
            "vi": "Đã rút lại trước khi chạy",
            "ja": "開始前に取り消されました",
            "zh": "启动前已撤回",
            "zh-Hant": "啟動前已撤回",
        ],
        .replyStatusWithdrawnBody: [
            "en": "This queued reply was cancelled before it started because access, funding, or host status changed.",
            "vi": "Câu trả lời xếp hàng này đã bị hủy trước khi chạy do quyền truy cập, nguồn chi hoặc trạng thái máy chủ thay đổi.",
            "ja": "権限、残高・上限、またはホストの状態が変わったため、このキュー待ちの返信は開始前に取り消されました。",
            "zh": "由于权限、资金或主机状态发生变化，这条排队中的回复在启动前已被取消。",
            "zh-Hant": "由於權限、資金或主機狀態發生變化，這則排隊中的回覆在啟動前已被取消。",
        ],
    ])
}
