#if DEBUG
import AtumNativeAPI
import SwiftUI

/// Models restoration and a live roster without touching account or widget storage.
struct ScriptedWidgetRouteHost: View {
    private static let generation = "a" + String(repeating: "0", count: 63)
    private static let roomID = "!widget-route:example.test"
    private static let withheldRoomID = "!widget-withheld:example.test"
    private static let roomName = "Widget test chat"

    static var isSelected: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-AtumScripted"), index + 1 < arguments.count else { return false }
        return arguments[index + 1] == "widget-route"
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var router = Router()
    @State private var isReady = false

    private var adapter: WidgetRouteAdapter {
        WidgetRouteAdapter {
            WidgetSnapshot.Identity(generation: Self.generation, chats: [
                .init(id: WidgetSnapshot.roomKey(generation: Self.generation, roomID: Self.roomID),
                      roomID: Self.roomID, kind: .person, name: Self.roomName, isAtum: false),
                .init(id: WidgetSnapshot.roomKey(generation: Self.generation, roomID: Self.withheldRoomID),
                      roomID: Self.withheldRoomID, kind: .person, name: "Withheld", isAtum: false)
            ])
        }
    }

    var body: some View {
        NavigationStack(path: $router.homePath) {
            List {
                if isReady {
                    Button(Self.roomName) { router.open(roomId: Self.roomID) }
                        .accessibilityIdentifier("widget.scripted.room")
                } else {
                    Button("Restore session") {
                        isReady = true
                        router.widgetSessionReady(Self.generation)
                        land()
                    }
                    .accessibilityIdentifier("widget.scripted.restore")
                    if router.widgetArrival != nil {
                        Text("Widget route held").accessibilityIdentifier("widget.scripted.held")
                    }
                }
            }
            .navigationDestination(for: String.self) { _ in
                Text(Self.roomName).accessibilityIdentifier("widget.scripted.chat")
            }
        }
        .onOpenURL { url in
            guard let route = WidgetRoute(url: url) else { return }
            router.holdWidgetActivation(.route(route), generation: isReady ? Self.generation : nil)
            land()
        }
        .onChange(of: scenePhase) { _, _ in land() }
    }

    private func land() {
        guard isReady, scenePhase == .active,
              let action = router.widgetAction(generation: Self.generation, adapter: adapter) else { return }
        let target: String? = if case let .chat(roomID) = action.navigation { roomID } else { nil }
        switch router.takeWidgetLanding(action, roomID: target, decide: { $0 == Self.roomID ? .allow : .deny }) {
        case .home: router.showHomeRoot()
        case let .open(roomID): router.open(roomId: roomID)
        case .alreadyOpen, nil: break
        }
    }
}
#endif
