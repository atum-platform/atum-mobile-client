import Foundation

enum WidgetCopy {
    static let chats = LocalizedStringResource("desktop.atum.roster.title", table: "WidgetLocalizable")
    static let unread = LocalizedStringResource("src.matrix.roster-create-copy.copies.filterUnread", table: "WidgetLocalizable")
    static let signIn = LocalizedStringResource("desktop.atum.roster.signIn", table: "WidgetLocalizable")
    static let signedOut = LocalizedStringResource("desktop.atum.account.signedOut", table: "WidgetLocalizable")
    static let atum = LocalizedStringResource("desktop.atum.roster.assistant", table: "WidgetLocalizable")
    static let noMessages = LocalizedStringResource("desktop.dm.noMessages", table: "WidgetLocalizable")
    static let chatsDescription = LocalizedStringResource("shared.matrix-phone-widget-copy.copy.chatsDescription", table: "WidgetLocalizable")
    static let chat = LocalizedStringResource("shared.matrix-phone-widget-copy.copy.chatDisplayName", table: "WidgetLocalizable")
    static let chatDescription = LocalizedStringResource("shared.matrix-phone-widget-copy.copy.chatDescription", table: "WidgetLocalizable")
    static let chooseChat = LocalizedStringResource("shared.matrix-phone-widget-copy.copy.chooseChat", table: "WidgetLocalizable")
    static let allCaughtUp = LocalizedStringResource("shared.matrix-phone-widget-copy.copy.allCaughtUp", table: "WidgetLocalizable")
    static let askAtum = LocalizedStringResource("shared.matrix-phone-widget-copy.copy.askAtum", table: "WidgetLocalizable")
    static let a11yChatUnread = LocalizedStringResource("shared.matrix-phone-widget-copy.copy.a11yChatUnread", table: "WidgetLocalizable")

    static func unreadCount(_ count: Int, locale: Locale = .current) -> String {
        String(localized: LocalizedStringResource(
            "shared.matrix-phone-widget-copy.copy.unreadCount", defaultValue: "\(count) unread",
            table: "WidgetLocalizable", locale: locale
        ))
    }

    static func a11yChatsUnread(_ count: Int, locale: Locale = .current) -> String {
        String(localized: LocalizedStringResource(
            "shared.matrix-phone-widget-copy.copy.a11yChatsUnread", defaultValue: "Chats, \(count) unread",
            table: "WidgetLocalizable", locale: locale
        ))
    }

    static func updatedAt(_ time: String, locale: Locale = .current) -> String {
        String(localized: LocalizedStringResource(
            "shared.matrix-phone-widget-copy.copy.updatedAt", defaultValue: "Updated \(time)",
            table: "WidgetLocalizable", locale: locale
        ))
    }
}
