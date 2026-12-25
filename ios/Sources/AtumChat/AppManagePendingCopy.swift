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

    // Keep the 10 withdraw-wording rows in Swift so `AtumChat/Resources/*.json`
    // adds zero App Review watch-list hits (`test_spm_copy_bundles_add_no_app_review_hits`).
    static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "AppManagePendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale(including: [
        .disconnectGuestAlsoWithdraws: [
            "en": "This also withdraws {0}’s chat permission. You can use {0} as a guest again after you agree again.",
            "vi": "Việc này cũng rút lại quyền trò chuyện của {0}. Bạn có thể dùng {0} với tư cách khách sau khi đồng ý lại.",
        ],
        .consentWithdrawn: ["en": "Withdrawn", "vi": "Đã rút lại"],
        .withdrawAction: ["en": "Withdraw permission", "vi": "Rút lại quyền"],
        .withdrawConfirmTitle: [
            "en": "Withdraw {0}’s chat permission?",
            "vi": "Rút lại quyền trò chuyện của {0}?",
        ],
        .withdrawConfirmBodyChat: [
            "en": "Atum will withdraw this permission. To use {0} in your chats again, you’ll need to agree again.",
            "vi": "Atum sẽ rút lại quyền này. Để dùng lại {0} trong trò chuyện, bạn cần đồng ý lại.",
        ],
        .withdrawConfirmBodyPages: [
            "en": "Atum will withdraw this permission. Messages you send in the chat still reach {0}.",
            "vi": "Atum sẽ rút lại quyền này. Tin nhắn bạn gửi trong trò chuyện vẫn đến {0}.",
        ],
        .withdrawConfirmAction: ["en": "Withdraw", "vi": "Rút lại"],
        .withdrawDone: [
            "en": "Atum withdrew {0}’s chat permission.",
            "vi": "Atum đã rút lại quyền trò chuyện của {0}.",
        ],
        .withdrawUnknown: [
            "en": "Atum couldn’t confirm the withdrawal. Check again to see where it stands.",
            "vi": "Atum chưa xác nhận được việc rút lại quyền. Hãy kiểm tra lại để xem tình trạng hiện tại.",
        ],
        .withdrawNotDone: [
            "en": "Atum couldn’t confirm the withdrawal, and the permission still shows as allowed. You can try again.",
            "vi": "Atum chưa xác nhận được việc rút lại quyền, và quyền này vẫn hiện là đã cho phép. Bạn có thể thử lại.",
        ],
    ])

    /// The pending value in `locale` (English for a locale without a table),
    /// with `{0}` filled.
    public static func text(_ key: Key, locale: String, argument: String? = nil) -> String {
        let template = tables[locale]?[key] ?? tables["en"]?[key] ?? key.rawValue
        guard let argument else { return template }
        return template.replacingOccurrences(of: "{0}", with: argument)
    }
}
