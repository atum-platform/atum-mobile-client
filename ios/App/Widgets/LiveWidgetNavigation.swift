import AtumNativeAPI

@MainActor
final class LiveWidgetNavigation: AtumWidgetNavigating {
    private let model: LiveAppModel

    init(model: LiveAppModel) { self.model = model }

    func open(_ destination: AtumOpenDestination) async {
        switch destination {
        case .askAtum: model.holdWidgetActivation(.askAtum)
        }
    }
}
