import Foundation

/// Display-only newest-action-wins button policy for `io.atum.app_bot` notices.
public enum AppBotNoticeButtons {
    public struct Notice: Equatable, Hashable, Sendable {
        public var id: String
        public var message: AppBotMessage
        public init(id: String, message: AppBotMessage) { self.id = id; self.message = message }
    }

    public struct Context: Equatable, Sendable {
        public var currentRoomID: String?
        public var botIsSetUp: Bool
        public var purchaseRouteID: String?
        public var botRoomIDByApp: [String: String]

        public init(currentRoomID: String?, botIsSetUp: Bool,
                    purchaseRouteID: String?, botRoomIDByApp: [String: String]) {
            self.currentRoomID = currentRoomID; self.botIsSetUp = botIsSetUp
            self.purchaseRouteID = purchaseRouteID; self.botRoomIDByApp = botRoomIDByApp
        }
    }

    public static func actions(for notices: [Notice], context: Context) -> [String: AppBotMessage.Action] {
        var visible = [String: AppBotMessage.Action]()
        var claimedKinds = Set<AppBotMessage.Action.Kind>()
        for notice in notices.reversed() {
            guard let action = notice.message.action,
                  claimedKinds.insert(action.kind).inserted,
                  notice.message.code != .allowanceExhausted else { continue }
            switch action {
            case .openSetup:
                guard !context.botIsSetUp else { continue }
            case let .openAppRoute(_, routeID):
                guard !LinkPolicy.holdsAppRoute(routeID, purchaseRouteID: context.purchaseRouteID) else { continue }
            case let .openBotDM(app):
                guard let targetRoomID = context.botRoomIDByApp[app], !targetRoomID.isEmpty,
                      targetRoomID != context.currentRoomID else { continue }
            }
            visible[notice.id] = action
        }
        return visible
    }
}
