import Foundation

// MARK: Display and tap policy (App Store 3.1.1 / 3.1.3(b))

extension BotAPIRichMessage {
    /// What the chat draws for one typed button.
    public enum Availability: Equatable, Hashable, Sendable {
        case enabled
        /// Drawn, but a tap does nothing (an older message's reply button).
        case disabled
        /// Never drawn: a held purchase page or route, or a refused link.
        case hidden
    }

    public struct DisplayContext: Equatable, Sendable {
        /// The catalog app's purchase route, held on iOS with every commerce
        /// route (`LinkPolicy.holdsAppRoute`).
        public var purchaseRouteID: String?
        /// Reply buttons send only from the newest bot message in the exact
        /// one-to-one catalog-bot chat (`replyRowID`).
        public var acceptsReplies: Bool
        /// The message's sender is the chat's own catalog app, so its routes
        /// (and that app's purchase route) are known. Without it no route
        /// button or route action is drawn.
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

        public init(button: Button, isEnabled: Bool) {
            self.button = button
            self.isEnabled = isEnabled
        }
    }

    /// Whether a bot-supplied web page may open: an ordinary `https` page
    /// (`LinkPolicy.decision`), and, because these messages only ever come
    /// from a catalog app's bot, no checkout, pricing or billing path either
    /// (`LinkPolicy.appContentDecision`). A held page draws no button, so no
    /// purchase destination outside Apple IAP is ever offered.
    public static func opens(_ url: URL) -> Bool {
        guard case .openInApp = LinkPolicy.decision(for: url) else { return false }
        return LinkPolicy.appContentDecision(for: url) == .allow
    }

    /// A route opens only when it is no commerce or purchase route, and its
    /// fallback page could open too.
    public static func opens(_ target: RouteTarget, purchaseRouteID: String?) -> Bool {
        !LinkPolicy.holdsAppRoute(target.routeID, purchaseRouteID: purchaseRouteID) && opens(target.fallbackURL)
    }

    public static func availability(of button: Button, in context: DisplayContext) -> Availability {
        switch button {
        case let .url(_, url):
            opens(url) ? .enabled : .hidden
        case let .route(_, target):
            context.knowsApp && opens(target, purchaseRouteID: context.purchaseRouteID) ? .enabled : .hidden
        case .reply:
            context.acceptsReplies ? .enabled : .disabled
        }
    }

    /// The buttons to draw, in order, without the hidden ones.
    public static func visible(_ buttons: [Button], in context: DisplayContext) -> [VisibleButton] {
        buttons.compactMap { button in
            switch availability(of: button, in: context) {
            case .enabled: VisibleButton(button: button, isEnabled: true)
            case .disabled: VisibleButton(button: button, isEnabled: false)
            case .hidden: nil
            }
        }
    }

    /// The keyboard rows to draw; a row whose every button is hidden goes.
    public func visibleKeyboard(in context: DisplayContext) -> [[VisibleButton]] {
        keyboard.map { Self.visible($0, in: context) }.filter { !$0.isEmpty }
    }

    /// A card's tap target, or nil when the card is not tappable.
    public static func visibleAction(of card: Card, in context: DisplayContext) -> Action? {
        switch card.action {
        case let .url(url)?: opens(url) ? card.action : nil
        case let .route(target)?:
            context.knowsApp && opens(target, purchaseRouteID: context.purchaseRouteID) ? card.action : nil
        case nil: nil
        }
    }

    /// The signed launch page for a route button (`atum.app-launch`), with
    /// the button's `start_param` appended by the client as a fragment
    /// after the launch response was validated. A fragment never reaches a
    /// server and the signed query is untouched; the parameter is never put
    /// on the fallback page or any other origin. Nil when the launch URL is
    /// not a fragment-free `https` URL or the parameter is malformed.
    public static func launchURL(_ signedLaunchURL: URL, startParam: String?) -> URL? {
        guard let startParam else { return signedLaunchURL }
        let absolute = signedLaunchURL.absoluteString
        guard isStartParam(startParam), signedLaunchURL.scheme?.lowercased() == "https",
              signedLaunchURL.fragment == nil, !absolute.contains("#") else { return nil }
        return URL(string: absolute + "#" + startParamFragmentKey + "=" + startParam)
    }

    /// Confirmed one-to-one membership with the exact catalog bot. Fails closed
    /// while membership is unknown (`confirmedMemberUserIDs == nil`), in a
    /// thread, or whenever any third member is present so reply buttons can
    /// never post into a group room.
    public static func isConfirmedOneToOneBotRoom(kind: RoomKind,
                                                  ownUserID: String,
                                                  expectedBotUserID: String?,
                                                  confirmedMemberUserIDs: Set<String>?,
                                                  isThread: Bool = false) -> Bool {
        guard kind == .appBot, !isThread,
              !ownUserID.isEmpty,
              let expectedBotUserID, !expectedBotUserID.isEmpty,
              expectedBotUserID != ownUserID,
              let members = confirmedMemberUserIDs else { return false }
        let others = members.subtracting([ownUserID])
        return others == [expectedBotUserID]
    }

    /// The row whose reply buttons send: the newest incoming event in a
    /// confirmed one-to-one catalog-bot chat, when it is a rich Bot API message
    /// from that exact bot. Any later bot message (rich or not) retires the
    /// earlier replies.
    public static func replyRowID(in rows: [ChatRow],
                                  kind: RoomKind,
                                  ownUserID: String,
                                  expectedBotUserID: String?,
                                  confirmedMemberUserIDs: Set<String>?,
                                  isThread: Bool = false) -> String? {
        guard isConfirmedOneToOneBotRoom(kind: kind,
                                         ownUserID: ownUserID,
                                         expectedBotUserID: expectedBotUserID,
                                         confirmedMemberUserIDs: confirmedMemberUserIDs,
                                         isThread: isThread),
              let expectedBotUserID,
              let newest = rows.last(where: { !$0.item.isOwn && $0.item.eventID != nil && !$0.item.isRedacted }),
              newest.item.sender == expectedBotUserID,
              newest.item.botAPI?.rich != nil else { return nil }
        return newest.id
    }

    /// The page a `link_preview: {mode: "url"}` asks to preview, when it may
    /// leave the device as a homeserver preview (`LinkPolicy.firstPreviewURL`)
    /// and could open. Nil for `off`, which is also the default.
    public var previewURL: URL? {
        guard case let .url(url) = linkPreview, Self.opens(url) else { return nil }
        return LinkPolicy.firstPreviewURL(in: url.absoluteString)
    }
}
