import Foundation

// REQ-CONTACT-MANAGEMENT-01 Slice 3B: words for Team Space People & roles.
//
// PENDING-COPY: the Neon five-locale lock of 13 Dec 2026
// (`copy-company-people-roles-v1-20261213.md`), every value verbatim. Each key
// is the shared export key (`src.matrix.company-people-roles.copy.copies.*`).
// The app asks the design export first (`lookup`), so the re-pin of
// `copy-contract.json` (Desktop's `packages/mobile-design-exports` update)
// replaces a value with no view change. The pending tables keep the lock's
// named placeholders (`{name}`, `{channel}`, `{count}`, `{shown}`, `{total}`);
// the export takes the same values positionally, in `Key.parameters` order.
//
// Team Space only: nothing here names Personal Contacts, guests or the device
// address book.

/// Words for Team Space People & roles (the directory, a person's details and
/// the owner/admin editor).
public enum CompanyPeopleRolesPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        case title
        case subtitle
        case roleOwner
        case roleAdmin
        case roleMember
        case channelLeadBadge
        case leadsChannel
        case leadsChannelsCount
        case leadsChannelsCountOne
        case reportsToLine
        case noTitleSet
        case noManagerSet
        case searchPlaceholder
        case filterAll
        case filterAdmins
        case filterChannelLeads
        case count
        case countOne
        case filteredCount
        case refreshAction
        case editRoleDetailsAction
        case editAction
        case youBadge
        case editorTitle
        case membershipRoleLabel
        case membershipRoleReadOnlyNote
        case descriptiveOnlyHint
        case titleLabel
        case titlePlaceholder
        case titleHelper
        case reportsToLabel
        case reportsToPickerTitle
        case reportsToPickerSearchPlaceholder
        case reportsToNoneOption
        case reportsToHelper
        case reportsToSelectAction
        case reportsToChangeAction
        case saveAction
        case savingAction
        case cancelAction
        case clearFieldAction
        case removeManagerAction
        case staleBanner
        case loading
        case loadFailedTitle
        case loadFailedBody
        case retryAction
        case searchEmptyTitle
        case searchEmptyBody
        case filterEmptyTitle
        case filterEmptyBody
        case emptyTitle
        case emptyBody
        case readOnlyHint
        case featureUnavailableTitle
        case featureUnavailableBody
        case deniedTitle
        case deniedBody
        case errorTitleTooLong
        case errorInvalidCharacters
        case errorNoChanges
        case errorSelfReporting
        case errorInvalidManager
        case errorMemberNotFound
        case errorDenied
        case errorConflictUpdated
        case conflictKeepMyChangesAction
        case conflictUseLatestAction
        case errorRateLimited
        case errorUnavailable
        case errorReauth
        case errorSaveFailed

        public var exportKey: String { "src.matrix.company-people-roles.copy.copies." + rawValue }

        /// The named placeholders this phrase takes, in the export's argument order.
        public var parameters: [String] {
            switch self {
            case .leadsChannel: ["channel"]
            case .leadsChannelsCount, .count: ["count"]
            case .reportsToLine: ["name"]
            case .filteredCount: ["shown", "total"]
            default: []
            }
        }
    }

    /// The design export's answer for a key with its arguments (positional, in
    /// `Key.parameters` order), or nil when the export does not have the key yet.
    public typealias Lookup = (_ key: Key, _ arguments: [String]) -> String?

    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    /// The value in `locale` (English for a locale without a table), from the
    /// export when it has the key. Named placeholders are filled from
    /// `arguments` in one pass, so an argument that itself looks like a
    /// placeholder (a person called "{count}") is never expanded again.
    public static func text(_ key: Key, locale: String, arguments: [String: String] = [:],
                            lookup: Lookup? = nil) -> String {
        let ordered = key.parameters.map { arguments[$0] ?? "" }
        if let lookup, let exported = lookup(key, ordered) { return exported }
        let template = tables[normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
        return interpolate(template, arguments)
    }

    /// "1 person" or "{count} people".
    public static func countText(_ count: Int, locale: String, lookup: Lookup? = nil) -> String {
        if count == 1 { return text(.countOne, locale: locale, lookup: lookup) }
        return text(.count, locale: locale, arguments: ["count": String(count)], lookup: lookup)
    }

    /// "Showing {shown} of {total}".
    public static func filteredCountText(shown: Int, total: Int, locale: String, lookup: Lookup? = nil) -> String {
        text(.filteredCount, locale: locale,
             arguments: ["shown": String(shown), "total": String(total)], lookup: lookup)
    }

    /// "Leads 1 channel" or "Leads {count} channels".
    public static func leadsCountText(_ count: Int, locale: String, lookup: Lookup? = nil) -> String {
        if count == 1 { return text(.leadsChannelsCountOne, locale: locale, lookup: lookup) }
        return text(.leadsChannelsCount, locale: locale, arguments: ["count": String(count)], lookup: lookup)
    }

    /// en, vi, ja, zh or zh-Hant from any spelling of the app language.
    public static func normalized(_ locale: String) -> String {
        let code = locale.lowercased().replacingOccurrences(of: "_", with: "-")
        if code.hasPrefix("zh-hant") || code.hasPrefix("zh-tw") || code.hasPrefix("zh-hk")
            || code.hasPrefix("zh-mo") {
            return "zh-Hant"
        }
        return String(code.prefix(2))
    }

    /// One left-to-right pass over `template`: `{word}` with a value in
    /// `arguments` becomes that value; anything else stays as written.
    static func interpolate(_ template: String, _ arguments: [String: String]) -> String {
        guard !arguments.isEmpty, template.contains("{") else { return template }
        var output = ""
        var rest = template[...]
        while let open = rest.firstIndex(of: "{") {
            output += rest[..<open]
            let afterOpen = rest.index(after: open)
            if let close = rest[afterOpen...].firstIndex(of: "}"),
               let value = arguments[String(rest[afterOpen..<close])] {
                output += value
                rest = rest[rest.index(after: close)...]
            } else {
                output += "{"
                rest = rest[afterOpen...]
            }
        }
        output += rest
        return output
    }

    // BEGIN GENERATED TABLES (copy-company-people-roles-v1-20261213.md, verbatim)
    static let tables: [String: [Key: String]] = [
        "en": [
            .title: "People & roles",
            .subtitle: "See everyone’s role, title, and reporting line in this Team Space.",
            .roleOwner: "Owner",
            .roleAdmin: "Admin",
            .roleMember: "Member",
            .channelLeadBadge: "Channel lead",
            .leadsChannel: "Leads {channel}",
            .leadsChannelsCount: "Leads {count} channels",
            .leadsChannelsCountOne: "Leads 1 channel",
            .reportsToLine: "Reports to {name}",
            .noTitleSet: "No title set",
            .noManagerSet: "No manager set",
            .searchPlaceholder: "Search people, titles, or roles",
            .filterAll: "All",
            .filterAdmins: "Owners & admins",
            .filterChannelLeads: "Channel leads",
            .count: "{count} people",
            .countOne: "1 person",
            .filteredCount: "Showing {shown} of {total}",
            .refreshAction: "Refresh",
            .editRoleDetailsAction: "Edit role details",
            .editAction: "Edit",
            .youBadge: "You",
            .editorTitle: "Edit role details",
            .membershipRoleLabel: "Team Space role",
            .membershipRoleReadOnlyNote: "Managed separately in Team Space permissions.",
            .descriptiveOnlyHint: "Job title and reporting line are visible to everyone in this Team Space to show who does what. They do not change admin, channel, or bot permissions.",
            .titleLabel: "Job title",
            .titlePlaceholder: "e.g. Head of Design, Operations Manager",
            .titleHelper: "Up to 160 characters. Leave blank to clear.",
            .reportsToLabel: "Reports to",
            .reportsToPickerTitle: "Choose manager",
            .reportsToPickerSearchPlaceholder: "Search Team Space members",
            .reportsToNoneOption: "No manager",
            .reportsToHelper: "Pick another member in this Team Space. Descriptive only.",
            .reportsToSelectAction: "Choose manager",
            .reportsToChangeAction: "Change manager",
            .saveAction: "Save",
            .savingAction: "Saving…",
            .cancelAction: "Cancel",
            .clearFieldAction: "Clear",
            .removeManagerAction: "Remove manager",
            .staleBanner: "Showing people & roles from earlier. Couldn’t refresh right now.",
            .loading: "Loading people & roles…",
            .loadFailedTitle: "Couldn’t load people & roles",
            .loadFailedBody: "Check your connection and try again.",
            .retryAction: "Try again",
            .searchEmptyTitle: "No matching people",
            .searchEmptyBody: "Try another name, title, or role.",
            .filterEmptyTitle: "No people in this filter",
            .filterEmptyBody: "Try switching filters or clearing your search.",
            .emptyTitle: "No members yet",
            .emptyBody: "People who join this Team Space will appear here with their roles and channel leads.",
            .readOnlyHint: "Only Team Space owners and admins can edit job titles and reporting lines.",
            .featureUnavailableTitle: "People & roles isn’t available yet",
            .featureUnavailableBody: "This directory isn’t turned on for your Team Space right now.",
            .deniedTitle: "You don’t have access to this Team Space",
            .deniedBody: "Ask a Team Space owner or admin if you think this is a mistake.",
            .errorTitleTooLong: "Job title must be 160 characters or fewer.",
            .errorInvalidCharacters: "Remove unsupported special or formatting characters and try again.",
            .errorNoChanges: "Make a change before saving.",
            .errorSelfReporting: "A person can’t report to themselves. Choose another member.",
            .errorInvalidManager: "This manager is no longer an active member of this Team Space. Choose someone else or remove the manager.",
            .errorMemberNotFound: "This person is no longer in this Team Space.",
            .errorDenied: "Only Team Space owners and admins can edit role details.",
            .errorConflictUpdated: "These role details were updated on another device. We loaded the latest version.",
            .conflictKeepMyChangesAction: "Keep my changes",
            .conflictUseLatestAction: "Use latest",
            .errorRateLimited: "Too many changes right now. Please wait a moment and try again.",
            .errorUnavailable: "Couldn’t reach People & roles right now. Please try again.",
            .errorReauth: "Sign in again to view or update People & roles.",
            .errorSaveFailed: "Couldn’t save role details right now. Please try again.",
        ],
        "vi": [
            .title: "Thành viên & vai trò",
            .subtitle: "Xem vai trò, chức danh và quản lý trực tiếp của mọi người trong Không gian nhóm này.",
            .roleOwner: "Chủ sở hữu",
            .roleAdmin: "Quản trị viên",
            .roleMember: "Thành viên",
            .channelLeadBadge: "Phụ trách kênh",
            .leadsChannel: "Phụ trách {channel}",
            .leadsChannelsCount: "Phụ trách {count} kênh",
            .leadsChannelsCountOne: "Phụ trách 1 kênh",
            .reportsToLine: "Báo cáo cho {name}",
            .noTitleSet: "Chưa đặt chức danh",
            .noManagerSet: "Chưa chọn quản lý",
            .searchPlaceholder: "Tìm thành viên, chức danh hoặc vai trò",
            .filterAll: "Tất cả",
            .filterAdmins: "Chủ sở hữu & quản trị",
            .filterChannelLeads: "Phụ trách kênh",
            .count: "{count} thành viên",
            .countOne: "1 thành viên",
            .filteredCount: "Hiển thị {shown}/{total}",
            .refreshAction: "Làm mới",
            .editRoleDetailsAction: "Sửa thông tin vai trò",
            .editAction: "Chỉnh sửa",
            .youBadge: "Bạn",
            .editorTitle: "Sửa thông tin vai trò",
            .membershipRoleLabel: "Vai trò trong Không gian nhóm",
            .membershipRoleReadOnlyNote: "Được quản lý riêng trong phần quyền của Không gian nhóm.",
            .descriptiveOnlyHint: "Chức danh và quản lý trực tiếp hiển thị với mọi người trong Không gian nhóm này để biết ai phụ trách việc gì, và không thay đổi quyền quản trị, kênh hay bot.",
            .titleLabel: "Chức danh",
            .titlePlaceholder: "VD: Trưởng bộ phận Thiết kế, Quản lý Vận hành",
            .titleHelper: "Tối đa 160 ký tự. Để trống để xóa.",
            .reportsToLabel: "Báo cáo cho",
            .reportsToPickerTitle: "Chọn quản lý",
            .reportsToPickerSearchPlaceholder: "Tìm thành viên trong Không gian nhóm",
            .reportsToNoneOption: "Không có quản lý",
            .reportsToHelper: "Chọn một thành viên khác trong Không gian nhóm này. Chỉ mang tính mô tả.",
            .reportsToSelectAction: "Chọn quản lý",
            .reportsToChangeAction: "Đổi quản lý",
            .saveAction: "Lưu",
            .savingAction: "Đang lưu…",
            .cancelAction: "Hủy",
            .clearFieldAction: "Xóa",
            .removeManagerAction: "Gỡ quản lý",
            .staleBanner: "Đang hiển thị thành viên & vai trò đã tải trước đó. Hiện chưa thể làm mới.",
            .loading: "Đang tải thành viên & vai trò…",
            .loadFailedTitle: "Không thể tải thành viên & vai trò",
            .loadFailedBody: "Hãy kiểm tra kết nối rồi thử lại.",
            .retryAction: "Thử lại",
            .searchEmptyTitle: "Không tìm thấy thành viên phù hợp",
            .searchEmptyBody: "Hãy thử tên, chức danh hoặc vai trò khác.",
            .filterEmptyTitle: "Không có thành viên trong mục này",
            .filterEmptyBody: "Hãy thử đổi bộ lọc hoặc xóa từ khóa tìm kiếm.",
            .emptyTitle: "Chưa có thành viên nào",
            .emptyBody: "Những người tham gia Không gian nhóm này sẽ xuất hiện tại đây cùng vai trò và kênh họ phụ trách.",
            .readOnlyHint: "Chỉ chủ sở hữu và quản trị viên Không gian nhóm mới có thể sửa chức danh và quản lý trực tiếp.",
            .featureUnavailableTitle: "Thành viên & vai trò hiện chưa khả dụng",
            .featureUnavailableBody: "Danh mục này hiện chưa được bật cho Không gian nhóm của bạn.",
            .deniedTitle: "Bạn không có quyền truy cập Không gian nhóm này",
            .deniedBody: "Hãy hỏi chủ sở hữu hoặc quản trị viên Không gian nhóm nếu bạn nghĩ đây là nhầm lẫn.",
            .errorTitleTooLong: "Chức danh tối đa 160 ký tự.",
            .errorInvalidCharacters: "Hãy xóa các ký tự đặc biệt hoặc định dạng không được hỗ trợ rồi thử lại.",
            .errorNoChanges: "Hãy thay đổi thông tin trước khi lưu.",
            .errorSelfReporting: "Một người không thể tự báo cáo cho chính mình. Hãy chọn thành viên khác.",
            .errorInvalidManager: "Quản lý này không còn là thành viên hoạt động trong Không gian nhóm. Hãy chọn người khác hoặc gỡ quản lý.",
            .errorMemberNotFound: "Người này không còn trong Không gian nhóm này.",
            .errorDenied: "Chỉ chủ sở hữu và quản trị viên Không gian nhóm mới có thể sửa thông tin vai trò.",
            .errorConflictUpdated: "Thông tin vai trò này vừa được cập nhật trên thiết bị khác. Chúng tôi đã tải bản mới nhất.",
            .conflictKeepMyChangesAction: "Giữ thay đổi của tôi",
            .conflictUseLatestAction: "Dùng bản mới nhất",
            .errorRateLimited: "Bạn vừa thực hiện quá nhiều thay đổi. Vui lòng đợi một chút rồi thử lại.",
            .errorUnavailable: "Hiện không thể kết nối tới Thành viên & vai trò. Vui lòng thử lại.",
            .errorReauth: "Hãy đăng nhập lại để xem hoặc cập nhật Thành viên & vai trò.",
            .errorSaveFailed: "Hiện chưa thể lưu thông tin vai trò. Vui lòng thử lại.",
        ],
        "ja": [
            .title: "メンバーと役割",
            .subtitle: "このチームスペースの全員の役割、肩書き、上長を確認できます。",
            .roleOwner: "オーナー",
            .roleAdmin: "管理者",
            .roleMember: "メンバー",
            .channelLeadBadge: "チャンネルリード",
            .leadsChannel: "{channel} のリード",
            .leadsChannelsCount: "{count}件のチャンネルをリード",
            .leadsChannelsCountOne: "1件のチャンネルをリード",
            .reportsToLine: "上長：{name}",
            .noTitleSet: "肩書き未設定",
            .noManagerSet: "上長未設定",
            .searchPlaceholder: "名前、肩書き、役割で検索",
            .filterAll: "すべて",
            .filterAdmins: "オーナーと管理者",
            .filterChannelLeads: "チャンネルリード",
            .count: "{count}人のメンバー",
            .countOne: "1人のメンバー",
            .filteredCount: "{total}人中 {shown}人を表示",
            .refreshAction: "更新",
            .editRoleDetailsAction: "役割の詳細を編集",
            .editAction: "編集",
            .youBadge: "あなた",
            .editorTitle: "役割の詳細を編集",
            .membershipRoleLabel: "チームスペースの役割",
            .membershipRoleReadOnlyNote: "チームスペースの権限設定で別途管理されます。",
            .descriptiveOnlyHint: "肩書きと上長はこのチームスペースの全員に表示され、担当を分かりやすくします。管理者・チャンネル・ボットの権限は変わりません。",
            .titleLabel: "肩書き",
            .titlePlaceholder: "例：デザイン責任者、オペレーションマネージャー",
            .titleHelper: "160文字以内。空欄にするとクリアされます。",
            .reportsToLabel: "上長",
            .reportsToPickerTitle: "上長を選択",
            .reportsToPickerSearchPlaceholder: "チームスペースのメンバーを検索",
            .reportsToNoneOption: "設定なし",
            .reportsToHelper: "このチームスペース内の別のメンバーを選択します。説明用のみです。",
            .reportsToSelectAction: "上長を選択",
            .reportsToChangeAction: "上長を変更",
            .saveAction: "保存",
            .savingAction: "保存中…",
            .cancelAction: "キャンセル",
            .clearFieldAction: "クリア",
            .removeManagerAction: "上長を解除",
            .staleBanner: "以前読み込んだメンバーと役割を表示しています。現在更新できません。",
            .loading: "メンバーと役割を読み込み中…",
            .loadFailedTitle: "メンバーと役割を読み込めませんでした",
            .loadFailedBody: "接続を確認してもう一度お試しください。",
            .retryAction: "再試行",
            .searchEmptyTitle: "一致するメンバーがいません",
            .searchEmptyBody: "別の名前、肩書き、または役割をお試しください。",
            .filterEmptyTitle: "該当するメンバーはいません",
            .filterEmptyBody: "フィルターを切り替えるか、検索条件をクリアしてください。",
            .emptyTitle: "メンバーはまだいません",
            .emptyBody: "このチームスペースに参加したメンバーが、役割や担当チャンネルとともにここに表示されます。",
            .readOnlyHint: "肩書きと上長を編集できるのはチームスペースのオーナーと管理者のみです。",
            .featureUnavailableTitle: "メンバーと役割はまだ利用できません",
            .featureUnavailableBody: "このディレクトリは現在、お使いのチームスペースでは有効になっていません。",
            .deniedTitle: "このチームスペースにアクセスできません",
            .deniedBody: "誤りと思われる場合は、チームスペースのオーナーまたは管理者に確認してください。",
            .errorTitleTooLong: "肩書きは160文字以内で入力してください。",
            .errorInvalidCharacters: "サポートされていない特殊文字や書式文字を削除してやり直してください。",
            .errorNoChanges: "保存する前に内容を変更してください。",
            .errorSelfReporting: "自分自身を上長に設定することはできません。別のメンバーを選択してください。",
            .errorInvalidManager: "選択された上長は現在このチームスペースのメンバーではありません。別の人を選ぶか、上長を解除してください。",
            .errorMemberNotFound: "このメンバーはすでにこのチームスペースにいません。",
            .errorDenied: "役割の詳細を編集できるのはチームスペースのオーナーと管理者のみです。",
            .errorConflictUpdated: "この役割の詳細は別のデバイスで更新されました。最新の内容を読み込みました。",
            .conflictKeepMyChangesAction: "自分の変更を残す",
            .conflictUseLatestAction: "最新を使う",
            .errorRateLimited: "短時間に操作が多すぎます。少し待ってからもう一度お試しください。",
            .errorUnavailable: "現在メンバーと役割に接続できません。もう一度お試しください。",
            .errorReauth: "メンバーと役割を表示または更新するには、再度サインインしてください。",
            .errorSaveFailed: "現在役割の詳細を保存できません。もう一度お試しください。",
        ],
        "zh": [
            .title: "成员与角色",
            .subtitle: "查看本团队空间中每个人的角色、职位和汇报对象。",
            .roleOwner: "所有者",
            .roleAdmin: "管理员",
            .roleMember: "成员",
            .channelLeadBadge: "频道负责人",
            .leadsChannel: "负责 {channel}",
            .leadsChannelsCount: "负责 {count} 个频道",
            .leadsChannelsCountOne: "负责 1 个频道",
            .reportsToLine: "向 {name} 汇报",
            .noTitleSet: "未设置职位",
            .noManagerSet: "未设置汇报对象",
            .searchPlaceholder: "搜索成员、职位或角色",
            .filterAll: "全部",
            .filterAdmins: "所有者与管理员",
            .filterChannelLeads: "频道负责人",
            .count: "{count} 位成员",
            .countOne: "1 位成员",
            .filteredCount: "显示 {shown}/{total} 位",
            .refreshAction: "刷新",
            .editRoleDetailsAction: "编辑职务详情",
            .editAction: "编辑",
            .youBadge: "你",
            .editorTitle: "编辑职务详情",
            .membershipRoleLabel: "团队空间角色",
            .membershipRoleReadOnlyNote: "在团队空间权限设置中单独管理。",
            .descriptiveOnlyHint: "职位和汇报对象对本团队空间的所有成员可见，仅用于说明职责分工，不会更改管理员、频道或机器人权限。",
            .titleLabel: "职位",
            .titlePlaceholder: "例如：设计负责人、运营经理",
            .titleHelper: "最多 160 个字符。留空即可清除。",
            .reportsToLabel: "汇报对象",
            .reportsToPickerTitle: "选择汇报对象",
            .reportsToPickerSearchPlaceholder: "搜索团队空间成员",
            .reportsToNoneOption: "无汇报对象",
            .reportsToHelper: "选择本团队空间中的另一位成员，仅用于说明关系。",
            .reportsToSelectAction: "选择汇报对象",
            .reportsToChangeAction: "更改汇报对象",
            .saveAction: "保存",
            .savingAction: "正在保存…",
            .cancelAction: "取消",
            .clearFieldAction: "清除",
            .removeManagerAction: "移除汇报对象",
            .staleBanner: "当前显示的是之前加载的成员与角色，暂时无法刷新。",
            .loading: "正在加载成员与角色…",
            .loadFailedTitle: "无法加载成员与角色",
            .loadFailedBody: "请检查网络后重试。",
            .retryAction: "重试",
            .searchEmptyTitle: "没有匹配的成员",
            .searchEmptyBody: "试试其他姓名、职位或角色。",
            .filterEmptyTitle: "此筛选条件下暂无成员",
            .filterEmptyBody: "试试切换筛选条件或清除搜索内容。",
            .emptyTitle: "还没有成员",
            .emptyBody: "加入此团队空间的成员将显示在这里，并展示其角色与负责的频道。",
            .readOnlyHint: "只有团队空间所有者和管理员可以编辑职位和汇报对象。",
            .featureUnavailableTitle: "成员与角色暂不可用",
            .featureUnavailableBody: "你的团队空间当前尚未开启此目录。",
            .deniedTitle: "你无权访问此团队空间",
            .deniedBody: "如果你认为这是误操作，请联系团队空间所有者或管理员。",
            .errorTitleTooLong: "职位不能超过 160 个字符。",
            .errorInvalidCharacters: "请删除不支持的特殊字符或格式字符后重试。",
            .errorNoChanges: "请先修改内容再保存。",
            .errorSelfReporting: "不能将成员设为自己的汇报对象，请选择其他成员。",
            .errorInvalidManager: "该汇报对象已不是本团队空间的成员，请选择其他人或移除汇报对象。",
            .errorMemberNotFound: "该成员已不在此团队空间中。",
            .errorDenied: "只有团队空间所有者和管理员可以编辑职务详情。",
            .errorConflictUpdated: "该成员的职务详情已在其他设备上更新，已为你加载最新版本。",
            .conflictKeepMyChangesAction: "保留我的更改",
            .conflictUseLatestAction: "使用最新内容",
            .errorRateLimited: "操作过于频繁，请稍后再试。",
            .errorUnavailable: "暂时无法连接成员与角色服务，请重试。",
            .errorReauth: "请重新登录以查看或更新成员与角色。",
            .errorSaveFailed: "暂时无法保存职务详情，请重试。",
        ],
        "zh-Hant": [
            .title: "成員與角色",
            .subtitle: "查看本團隊空間中每個人的角色、職稱與直屬主管。",
            .roleOwner: "擁有者",
            .roleAdmin: "管理員",
            .roleMember: "成員",
            .channelLeadBadge: "頻道負責人",
            .leadsChannel: "負責 {channel}",
            .leadsChannelsCount: "負責 {count} 個頻道",
            .leadsChannelsCountOne: "負責 1 個頻道",
            .reportsToLine: "向 {name} 彙報",
            .noTitleSet: "未設定職稱",
            .noManagerSet: "未設定主管",
            .searchPlaceholder: "搜尋成員、職稱或角色",
            .filterAll: "全部",
            .filterAdmins: "擁有者與管理員",
            .filterChannelLeads: "頻道負責人",
            .count: "{count} 位成員",
            .countOne: "1 位成員",
            .filteredCount: "顯示 {shown}/{total} 位",
            .refreshAction: "重新整理",
            .editRoleDetailsAction: "編輯職務詳情",
            .editAction: "編輯",
            .youBadge: "你",
            .editorTitle: "編輯職務詳情",
            .membershipRoleLabel: "團隊空間角色",
            .membershipRoleReadOnlyNote: "在團隊空間權限設定中單獨管理。",
            .descriptiveOnlyHint: "職稱與直屬主管對本團隊空間的所有成員可見，僅用於說明職責分工，不會變更管理員、頻道或機器人權限。",
            .titleLabel: "職稱",
            .titlePlaceholder: "例如：設計負責人、營運經理",
            .titleHelper: "最多 160 個字元。留空即可清除。",
            .reportsToLabel: "直屬主管",
            .reportsToPickerTitle: "選擇主管",
            .reportsToPickerSearchPlaceholder: "搜尋團隊空間成員",
            .reportsToNoneOption: "無主管",
            .reportsToHelper: "選擇本團隊空間中的另一位成員，僅用於說明關係。",
            .reportsToSelectAction: "選擇主管",
            .reportsToChangeAction: "變更主管",
            .saveAction: "儲存",
            .savingAction: "正在儲存…",
            .cancelAction: "取消",
            .clearFieldAction: "清除",
            .removeManagerAction: "移除主管",
            .staleBanner: "目前顯示的是先前載入的成員與角色，暫時無法重新整理。",
            .loading: "正在載入成員與角色…",
            .loadFailedTitle: "無法載入成員與角色",
            .loadFailedBody: "請檢查網路後再試一次。",
            .retryAction: "重試",
            .searchEmptyTitle: "沒有相符的成員",
            .searchEmptyBody: "試試其他姓名、職稱或角色。",
            .filterEmptyTitle: "此篩選條件下尚無成員",
            .filterEmptyBody: "試試切換篩選條件或清除搜尋內容。",
            .emptyTitle: "還沒有成員",
            .emptyBody: "加入此團隊空間的成員將顯示在這裡，並展示其角色與負責的頻道。",
            .readOnlyHint: "只有團隊空間擁有者與管理員可以編輯職稱與直屬主管。",
            .featureUnavailableTitle: "成員與角色暫時無法使用",
            .featureUnavailableBody: "你的團隊空間目前尚未開啟此目錄。",
            .deniedTitle: "你無權存取此團隊空間",
            .deniedBody: "如果你認為這是誤操作，請聯絡團隊空間擁有者或管理員。",
            .errorTitleTooLong: "職稱不能超過 160 個字元。",
            .errorInvalidCharacters: "請刪除不支援的特殊字元或格式字元後再試一次。",
            .errorNoChanges: "請先修改內容再儲存。",
            .errorSelfReporting: "無法將成員設為自己的直屬主管，請選擇其他成員。",
            .errorInvalidManager: "此主管已非本團隊空間的成員，請選擇其他人或移除主管。",
            .errorMemberNotFound: "此成員已不在此團隊空間中。",
            .errorDenied: "只有團隊空間擁有者與管理員可以編輯職務詳情。",
            .errorConflictUpdated: "此成員的職務詳情已在其他裝置上更新，已為你載入最新版本。",
            .conflictKeepMyChangesAction: "保留我的變更",
            .conflictUseLatestAction: "使用最新內容",
            .errorRateLimited: "操作過於頻繁，請稍後再試。",
            .errorUnavailable: "暫時無法連線至成員與角色服務，請重試。",
            .errorReauth: "請重新登入以檢視或更新成員與角色。",
            .errorSaveFailed: "暫時無法儲存職務詳情，請重試。",
        ],
    ]
    // END GENERATED TABLES
}
