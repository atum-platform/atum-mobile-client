import AtumNativeAPI
import Foundation

/// A snapshot can suggest a room. The router still needs a live roster decision.
struct WidgetRouteAdapter {
    enum Resolution: Equatable {
        case home, chat(roomID: String), unknown
    }

    let identity: () -> WidgetSnapshot.Identity?

    func resolve(_ route: WidgetRoute, generation: String) -> Resolution {
        switch route {
        case .home:
            return .home
        case let .chat(key):
            guard let identity = identity(), identity.generation == generation,
                  let chat = identity.chats.first(where: { $0.id == key }) else { return .unknown }
            return .chat(roomID: chat.roomID)
        }
    }

    func action(for activation: WidgetActivationStore.Activation) -> PendingWidgetAction {
        let navigation: WidgetNavigation = switch activation.destination {
        case .askAtum: .askAtum
        case let .route(route):
            switch resolve(route, generation: activation.generation) {
            case let .chat(roomID): .chat(roomID: roomID)
            case .home, .unknown: .home
            }
        }
        return PendingWidgetAction(id: activation.id, generation: activation.generation,
                                   navigation: navigation, createdAt: activation.createdAt)
    }
}
