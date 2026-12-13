import Foundation

/// The standard Account, Settings and About sections' words (account-settings
/// plan §7, slices 1, 2 and 5). The values are the copywriting owner's LOCKED EN and VI
/// (lane L0, `account-settings-copy-l0.md`, 2026-12-13), verbatim; desktop
/// adopts the same lock in atum-desktop #360. PENDING-COPY only in where it
/// lives: until the pinned desktop export carries `manageCopy`, the phone reads
/// this table. Not here: `rowValue` (the system reads a row's label and value
/// together) and the Withdraw clean-up line (the phone's pages keep no stored
/// data, so there is no local clean-up to report). The app asks the pin first
/// (`design.copy.contains(exportKey)`), so the locked table replaces these
/// with no code change. ja, zh and zh-Hant read English, as on desktop.
/// Nothing here is hand-edited into `ios/Vendor/AtumDesign`.
///
/// `{0}` is the app's catalog name (or, for `disclosureVersion`, the
/// agreement's version). No value names an app.
public enum AppManagePendingCopy {
    /// Each key's desktop `ManageWords` path (export key
    /// `src.matrix.app-bots.panel-copy.manageCopy.<path>`); the plan §7 name is in the comment.
    public enum Key: String, CaseIterable, Sendable {
        case sectionAccount                              // appManage.section.account
        case sectionSettings                             // appManage.section.settings
        case unconfirmedValue                            // home row value while an outcome is unknown
        case accountRow = "account.row"                  // appManage.account.row
        case accountTitle = "account.title"              // appManage.account.title
        case explainAtumConnection = "account.explainAtumConnection" // .explain.atumConnection
        case explainAppOwnSignIn = "account.explainAppOwnSignIn"     // .explain.appOwnSignIn
        case stateConnected = "account.state.connected"
        case stateNotConnected = "account.state.notConnected"
        case stateNotConnectedBotApi = "account.state.notConnectedBotApi"
        case stateNotConnectedBotApiNote = "account.state.notConnectedBotApiNote"
        case stateGuest = "account.state.guest"
        case stateFinishing = "account.state.finishing"
        case stateNeedsAttention = "account.state.needsAttention"
        case stateDisconnected = "account.state.disconnected"
        case stateCleanupPending = "account.state.cleanupPending"         // provider receipt still on its way
        case stateCleanupUnconfirmed = "account.state.cleanupUnconfirmed" // provider receipt not confirmed
        case stateLoading = "account.state.loading"
        case stateCantCheck = "account.state.cantCheck"
        case staleNotice = "account.staleNotice"
        case retry = "account.retry"
        case checkAgain = "account.checkAgain"
        case disconnectAction = "account.disconnect.action"               // appManage.account.disconnect
        case disconnectConfirmTitle = "account.disconnect.confirmTitle"
        case disconnectConfirmBody = "account.disconnect.confirmBody"
        case disconnectKeepsAppAccount = "account.disconnect.keepsAppAccount"     // .confirmBody.keepsAppAccount
        case disconnectGuestAlsoWithdraws = "account.disconnect.guestAlsoWithdraws" // .confirmBody.guestAlsoWithdraws
        case disconnectBotApiStillKnown = "account.disconnect.botApiStillKnown"   // .confirmBody.botApiStillKnown
        case disconnectConfirmAction = "account.disconnect.confirmAction"
        case disconnectDone = "account.disconnect.done"
        case disconnectUnknown = "account.disconnect.unknown"
        case disconnectNotDone = "account.disconnect.notDone"
        case disconnectCleanupConfirmed = "account.disconnect.cleanupConfirmed"   // manage.disconnect.cleanup.confirmed
        case disconnectCleanupPending = "account.disconnect.cleanupPending"       // manage.disconnect.cleanup.pending
        case permissions = "settings.permissions"                                 // appManage.settings.permissions
        case permissionsTitle = "settings.permissionsTitle"                       // .permissions.title
        case consentLabel = "settings.consent.label"
        case consentAllowed = "settings.consent.state.allowed"
        case consentNotGiven = "settings.consent.state.notGiven"
        case consentWithdrawn = "settings.consent.state.withdrawn"
        case consentCantCheck = "settings.consent.state.cantCheck"
        case effectChat = "settings.consent.effect.chat"
        case effectPages = "settings.consent.effect.pages"
        case effectPagesMessagesStillSent = "settings.consent.effect.pagesMessagesStillSent"
        case effectGuest = "settings.consent.effect.guest"
        case disclosureVersion = "settings.consent.disclosureVersion"
        case withdrawAction = "settings.consent.withdraw.action"                  // .consent.withdraw
        case withdrawConfirmTitle = "settings.consent.withdraw.confirmTitle"
        case withdrawConfirmBodyChat = "settings.consent.withdraw.confirmBodyChat"   // .confirmBody.chat
        case withdrawConfirmBodyPages = "settings.consent.withdraw.confirmBodyPages" // .confirmBody.pages
        case withdrawConfirmAction = "settings.consent.withdraw.confirmAction"
        case withdrawDone = "settings.consent.withdraw.done"                      // manage.permission.withdrawn.neutral
        case withdrawUnknown = "settings.consent.withdraw.unknown"
        case withdrawNotDone = "settings.consent.withdraw.notDone"
        // Slice 2: the About section.
        case sectionAbout                                                         // appManage.section.about
        case aboutRow = "about.row"                                               // appManage.about.row
        case aboutTitle = "about.title"                                           // appManage.about.title
        case aboutDeveloper = "about.developer"                                   // appManage.about.developer
        case aboutWebsite = "about.website"                                       // appManage.about.website
        case aboutPrivacy = "about.privacy"                                       // appManage.about.privacy
        case aboutTerms = "about.terms"                                           // appManage.about.terms
        case aboutSupport = "about.support"                                       // appManage.about.support
        case aboutOpensInBrowser = "about.opensInBrowser"                         // appManage.about.opensInBrowser
        // Slice 5: Connect, Reconnect and Agree again where the flow is reachable.
        // (`appManage.account.connectInChat` is desktop's hand-off to the chat's
        // setup card; the phone opens its onboarding sheet directly.)
        case connect = "account.connect"                                          // appManage.account.connect
        case reconnect = "account.reconnect"                                      // appManage.account.reconnect
        case connectUnavailable = "account.connectUnavailable"                    // appManage.account.connectUnavailable
        case agreeAgain = "settings.consent.agreeAgain"                           // appManage.settings.consent.agreeAgain
        case agreeUnavailable = "settings.consent.agreeUnavailable"               // .consent.agreeUnavailable

        /// The export key the pin will carry.
        public var exportKey: String { AppManagePendingCopy.exportPrefix + rawValue }

        /// How many `{n}` arguments the value takes.
        public var argumentCount: Int {
            AppManagePendingCopy.tables["en"]?[self]?.contains("{0}") == true ? 1 : 0
        }
    }

    public static let exportPrefix = "src.matrix.app-bots.panel-copy.manageCopy."
    public static let locales = ["en", "vi"]

    static let tables: [String: [Key: String]] = [
        "en": [
            .sectionAccount: "Account",
            .sectionSettings: "Settings",
            .unconfirmedValue: "Couldn’t confirm",
            .accountRow: "Atum connection",
            .accountTitle: "Atum connection",
            .explainAtumConnection: "The Atum connection links your Atum account to your account in {0}.",
            .explainAppOwnSignIn: "Signing in or out of {0}, switching accounts and deleting your {0} account happen inside {0}. Atum doesn’t do these.",
            .stateConnected: "Connected",
            .stateNotConnected: "Not connected",
            .stateNotConnectedBotApi: "Not connected through Atum",
            .stateNotConnectedBotApiNote: "{0} may still recognise you through its own sign-in.",
            .stateGuest: "Using as guest",
            .stateFinishing: "Finishing setup",
            .stateNeedsAttention: "Needs attention",
            .stateDisconnected: "Disconnected",
            .stateCleanupPending: "Atum is still letting {0} know about the disconnect.",
            .stateCleanupUnconfirmed: "Atum couldn’t confirm that {0} was told about the disconnect.",
            .stateLoading: "Checking…",
            .stateCantCheck: "Can’t check right now",
            .staleNotice: "This may be out of date.",
            .retry: "Try again",
            .checkAgain: "Check again",
            .disconnectAction: "Disconnect",
            .disconnectConfirmTitle: "Disconnect {0}?",
            .disconnectConfirmBody: "Atum will end its connection to your {0} account and start closing the sessions Atum holds for it.",
            .disconnectKeepsAppAccount: "This doesn’t sign you out of {0} or delete your {0} account.",
            .disconnectGuestAlsoWithdraws: "This also withdraws {0}’s chat permission. You can use {0} as a guest again after you agree again.",
            .disconnectBotApiStillKnown: "{0} may still recognise you in the chat through its own sign-in.",
            .disconnectConfirmAction: "Disconnect",
            .disconnectDone: "Atum ended its connection to {0}.",
            .disconnectUnknown: "Atum couldn’t confirm the disconnect. Check again to see where it stands.",
            .disconnectNotDone: "Atum couldn’t confirm the disconnect, and {0} still shows as connected. You can try again.",
            .disconnectCleanupConfirmed: "Atum closed its sessions for {0}.",
            .disconnectCleanupPending: "Clean-up is still pending. Atum couldn’t confirm that all of its sessions for {0} are closed.",
            .permissions: "Permissions",
            .permissionsTitle: "Permissions",
            .consentLabel: "Chat permission",
            .consentAllowed: "Allowed",
            .consentNotGiven: "Not given yet",
            .consentWithdrawn: "Withdrawn",
            .consentCantCheck: "Can’t check right now",
            .effectChat: "{0} can reply to you in your chats in Atum.",
            .effectPages: "Atum can open {0}’s pages for you.",
            .effectPagesMessagesStillSent: "Messages you send in the chat reach {0} whether or not this is allowed.",
            .effectGuest: "It also lets you use {0} as a guest.",
            .disclosureVersion: "Agreement version {0}",
            .withdrawAction: "Withdraw permission",
            .withdrawConfirmTitle: "Withdraw {0}’s chat permission?",
            .withdrawConfirmBodyChat: "Atum will withdraw this permission. To use {0} in your chats again, you’ll need to agree again.",
            .withdrawConfirmBodyPages: "Atum will withdraw this permission. Messages you send in the chat still reach {0}.",
            .withdrawConfirmAction: "Withdraw",
            .withdrawDone: "Atum withdrew {0}’s chat permission.",
            .withdrawUnknown: "Atum couldn’t confirm the withdrawal. Check again to see where it stands.",
            .withdrawNotDone: "Atum couldn’t confirm the withdrawal, and the permission still shows as allowed. You can try again.",
            .sectionAbout: "About",
            .aboutRow: "About {0}",
            .aboutTitle: "About",
            .aboutDeveloper: "Developer",
            .aboutWebsite: "Website",
            .aboutPrivacy: "Privacy policy",
            .aboutTerms: "Terms",
            .aboutSupport: "Support",
            .aboutOpensInBrowser: "Opens in browser",
            .connect: "Connect",
            .reconnect: "Reconnect",
            .connectUnavailable: "You can’t connect {0} from here right now.",
            .agreeAgain: "Agree again",
            .agreeUnavailable: "You can’t allow {0}’s chat permission from here right now.",
        ],
        "vi": [
            .sectionAccount: "Tài khoản",
            .sectionSettings: "Cài đặt",
            .unconfirmedValue: "Chưa xác nhận được",
            .accountRow: "Kết nối Atum",
            .accountTitle: "Kết nối Atum",
            .explainAtumConnection: "Kết nối Atum liên kết tài khoản Atum với tài khoản của bạn trong {0}.",
            .explainAppOwnSignIn: "Việc đăng nhập, đăng xuất, đổi tài khoản và xóa tài khoản {0} được thực hiện trong {0}. Atum không làm những việc này.",
            .stateConnected: "Đã kết nối",
            .stateNotConnected: "Chưa kết nối",
            .stateNotConnectedBotApi: "Chưa kết nối qua Atum",
            .stateNotConnectedBotApiNote: "{0} vẫn có thể nhận ra bạn qua đăng nhập riêng của {0}.",
            .stateGuest: "Đang dùng với tư cách khách",
            .stateFinishing: "Đang hoàn tất thiết lập",
            .stateNeedsAttention: "Cần kiểm tra",
            .stateDisconnected: "Đã ngắt kết nối",
            .stateCleanupPending: "Atum vẫn đang báo cho {0} biết về việc ngắt kết nối.",
            .stateCleanupUnconfirmed: "Atum chưa xác nhận được rằng {0} đã nhận thông báo ngắt kết nối.",
            .stateLoading: "Đang kiểm tra…",
            .stateCantCheck: "Chưa kiểm tra được lúc này",
            .staleNotice: "Thông tin này có thể đã cũ.",
            .retry: "Thử lại",
            .checkAgain: "Kiểm tra lại",
            .disconnectAction: "Ngắt kết nối",
            .disconnectConfirmTitle: "Ngắt kết nối {0}?",
            .disconnectConfirmBody: "Atum sẽ kết thúc kết nối với tài khoản {0} của bạn và bắt đầu đóng các phiên Atum đang giữ cho tài khoản đó.",
            .disconnectKeepsAppAccount: "Việc này không đăng xuất bạn khỏi {0} và không xóa tài khoản {0} của bạn.",
            .disconnectGuestAlsoWithdraws: "Việc này cũng rút lại quyền trò chuyện của {0}. Bạn có thể dùng {0} với tư cách khách sau khi đồng ý lại.",
            .disconnectBotApiStillKnown: "{0} vẫn có thể nhận ra bạn trong trò chuyện qua đăng nhập riêng của {0}.",
            .disconnectConfirmAction: "Ngắt kết nối",
            .disconnectDone: "Atum đã ngắt kết nối với {0}.",
            .disconnectUnknown: "Atum chưa xác nhận được việc ngắt kết nối. Hãy kiểm tra lại để xem tình trạng hiện tại.",
            .disconnectNotDone: "Atum chưa xác nhận được việc ngắt kết nối, và {0} vẫn hiện là đã kết nối. Bạn có thể thử lại.",
            .disconnectCleanupConfirmed: "Atum đã đóng các phiên Atum giữ cho {0}.",
            .disconnectCleanupPending: "Việc dọn dẹp vẫn đang chờ. Atum chưa xác nhận được rằng mọi phiên Atum giữ cho {0} đều đã đóng.",
            .permissions: "Quyền",
            .permissionsTitle: "Quyền",
            .consentLabel: "Quyền trò chuyện",
            .consentAllowed: "Đã cho phép",
            .consentNotGiven: "Chưa cho phép",
            .consentWithdrawn: "Đã rút lại",
            .consentCantCheck: "Chưa kiểm tra được lúc này",
            .effectChat: "{0} có thể trả lời bạn trong các cuộc trò chuyện trên Atum.",
            .effectPages: "Atum có thể mở các trang của {0} cho bạn.",
            .effectPagesMessagesStillSent: "Tin nhắn bạn gửi trong trò chuyện vẫn đến {0}, dù quyền này có được cho phép hay không.",
            .effectGuest: "Quyền này cũng cho phép bạn dùng {0} với tư cách khách.",
            .disclosureVersion: "Phiên bản thỏa thuận {0}",
            .withdrawAction: "Rút lại quyền",
            .withdrawConfirmTitle: "Rút lại quyền trò chuyện của {0}?",
            .withdrawConfirmBodyChat: "Atum sẽ rút lại quyền này. Để dùng lại {0} trong trò chuyện, bạn cần đồng ý lại.",
            .withdrawConfirmBodyPages: "Atum sẽ rút lại quyền này. Tin nhắn bạn gửi trong trò chuyện vẫn đến {0}.",
            .withdrawConfirmAction: "Rút lại",
            .withdrawDone: "Atum đã rút lại quyền trò chuyện của {0}.",
            .withdrawUnknown: "Atum chưa xác nhận được việc rút lại quyền. Hãy kiểm tra lại để xem tình trạng hiện tại.",
            .withdrawNotDone: "Atum chưa xác nhận được việc rút lại quyền, và quyền này vẫn hiện là đã cho phép. Bạn có thể thử lại.",
            .sectionAbout: "Giới thiệu",
            .aboutRow: "Giới thiệu về {0}",
            .aboutTitle: "Giới thiệu",
            .aboutDeveloper: "Nhà phát triển",
            .aboutWebsite: "Trang web",
            .aboutPrivacy: "Chính sách quyền riêng tư",
            .aboutTerms: "Điều khoản",
            .aboutSupport: "Hỗ trợ",
            .aboutOpensInBrowser: "Mở trong trình duyệt",
            .connect: "Kết nối",
            .reconnect: "Kết nối lại",
            .connectUnavailable: "Hiện không thể kết nối {0} từ đây.",
            .agreeAgain: "Đồng ý lại",
            .agreeUnavailable: "Hiện không thể cho phép quyền trò chuyện của {0} từ đây.",
        ],
    ]

    /// The pending value in `locale` (English for a locale without a table),
    /// with `{0}` filled.
    public static func text(_ key: Key, locale: String, argument: String? = nil) -> String {
        let template = tables[locale]?[key] ?? tables["en"]?[key] ?? key.rawValue
        guard let argument else { return template }
        return template.replacingOccurrences(of: "{0}", with: argument)
    }
}
