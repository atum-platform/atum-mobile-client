import Foundation

// MARK: Display and tap policy (App Store 3.1.1 / 3.1.3(b))

extension BotAPIRichMessage {
    public enum Availability: Equatable, Hashable, Sendable {
        case enabled, disabled, hidden
    }

    public struct DisplayContext: Equatable, Sendable {
        public var purchaseRouteID: String?
        public var acceptsReplies: Bool
        public var knowsApp: Bool

        public init(purchaseRouteID: String?, acceptsReplies: Bool, knowsApp: Bool = true) {
            self.purchaseRouteID = purchaseRouteID
            self.acceptsReplies = acceptsReplies
            self.knowsApp = knowsApp
        }
    }

    public struct VisibleButton: Equatable, Hashable, Sendable {
        public var button: Button
        public var isEnabled: Bool
        public init(button: Button, isEnabled: Bool) { self.button = button; self.isEnabled = isEnabled }
    }

    public static func opens(_ url: URL) -> Bool {
        guard case .openInApp = LinkPolicy.decision(for: url) else { return false }
        return LinkPolicy.appContentDecision(for: url) == .allow
    }

    public static func opens(_ target: RouteTarget, purchaseRouteID: String?) -> Bool {
        !LinkPolicy.holdsAppRoute(target.routeID, purchaseRouteID: purchaseRouteID) && opens(target.fallbackURL)
    }

    public static func availability(of button: Button, in context: DisplayContext) -> Availability {
        switch button {
        case let .url(_, url): opens(url) ? .enabled : .hidden
        case let .route(_, target): context.knowsApp && opens(target, purchaseRouteID: context.purchaseRouteID) ? .enabled : .hidden
        case .reply: context.acceptsReplies ? .enabled : .disabled
        }
    }

    public static func visible(_ buttons: [Button], in context: DisplayContext) -> [VisibleButton] {
        buttons.compactMap { button in
            switch availability(of: button, in: context) {
            case .enabled: VisibleButton(button: button, isEnabled: true)
            case .disabled: VisibleButton(button: button, isEnabled: false)
            case .hidden: nil
            }
        }
    }

    public func visibleKeyboard(in context: DisplayContext) -> [[VisibleButton]] {
        keyboard.map { Self.visible($0, in: context) }.filter { !$0.isEmpty }
    }

    public static func visibleAction(of card: Card, in context: DisplayContext) -> Action? {
        switch card.action {
        case let .url(url)?: opens(url) ? card.action : nil
        case let .route(target)?: context.knowsApp && opens(target, purchaseRouteID: context.purchaseRouteID) ? card.action : nil
        case nil: nil
        }
    }

    public static func launchURL(_ signedLaunchURL: URL, startParam: String?) -> URL? {
        guard let startParam else { return signedLaunchURL }
        let absolute = signedLaunchURL.absoluteString
        guard isStartParam(startParam), signedLaunchURL.scheme?.lowercased() == "https",
              signedLaunchURL.fragment == nil, !absolute.contains("#") else { return nil }
        return URL(string: absolute + "#" + startParamFragmentKey + "=" + startParam)
    }

    public static func isConfirmedOneToOneBotRoom(kind: RoomKind, ownUserID: String,
                                                  expectedBotUserID: String?,
                                                  confirmedMemberUserIDs: Set<String>?,
                                                  isThread: Bool = false) -> Bool {
        guard kind == .appBot, !isThread, !ownUserID.isEmpty,
              let expectedBotUserID, !expectedBotUserID.isEmpty, expectedBotUserID != ownUserID,
              let members = confirmedMemberUserIDs else { return false }
        return members.subtracting([ownUserID]) == [expectedBotUserID]
    }

    public static func replyRowID(in rows: [ChatRow], kind: RoomKind, ownUserID: String,
                                  expectedBotUserID: String?, confirmedMemberUserIDs: Set<String>?,
                                  isThread: Bool = false) -> String? {
        guard isConfirmedOneToOneBotRoom(kind: kind, ownUserID: ownUserID,
                                         expectedBotUserID: expectedBotUserID,
                                         confirmedMemberUserIDs: confirmedMemberUserIDs,
                                         isThread: isThread),
              let expectedBotUserID,
              let newest = rows.last(where: { !$0.item.isOwn && $0.item.eventID != nil && !$0.item.isRedacted }),
              newest.item.sender == expectedBotUserID,
              newest.item.botAPI?.rich != nil else { return nil }
        return newest.id
    }

    public var previewURL: URL? {
        guard case let .url(url) = linkPreview, Self.opens(url) else { return nil }
        return LinkPolicy.firstPreviewURL(in: url.absoluteString)
    }
}
