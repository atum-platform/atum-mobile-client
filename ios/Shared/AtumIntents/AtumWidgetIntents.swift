import AppIntents
import Foundation

enum AtumOpenDestination: String, AppEnum {
    case askAtum

    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("shared.matrix-phone-widget-copy.copy.askAtum", table: "WidgetLocalizable")
    )
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .askAtum: DisplayRepresentation(
            title: LocalizedStringResource("shared.matrix-phone-widget-copy.copy.askAtum", table: "WidgetLocalizable")
        )
    ]
}

protocol AtumWidgetNavigating: Sendable {
    @MainActor func open(_ destination: AtumOpenDestination) async
}

struct AskAtumIntent: OpenIntent {
    static let title = LocalizedStringResource("shared.matrix-phone-widget-copy.copy.askAtum", table: "WidgetLocalizable")
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: LocalizedStringResource("shared.matrix-phone-widget-copy.copy.askAtum", table: "WidgetLocalizable"), default: .askAtum)
    var target: AtumOpenDestination

    #if !ATUM_WIDGET_EXTENSION
    @Dependency private var navigation: any AtumWidgetNavigating
    #endif

    init() {
        target = .askAtum
    }

    @MainActor func perform() async throws -> some IntentResult {
        #if !ATUM_WIDGET_EXTENSION
        await navigation.open(target)
        #endif
        return .result()
    }
}

struct ChatEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("shared.matrix-phone-widget-copy.copy.chatDisplayName", table: "WidgetLocalizable")
    )
    static let defaultQuery = ChatEntityQuery()

    let id: String
    let generation: String
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

struct ChatEntityQuery: EntityQuery {
    func entities(for identifiers: [ChatEntity.ID]) async throws -> [ChatEntity] {
        []
    }

    func suggestedEntities() async throws -> [ChatEntity] {
        // F1 connects this to the generation-consistent W1 snapshot store.
        []
    }
}

struct SelectChatIntent: WidgetConfigurationIntent {
    static let title = LocalizedStringResource("shared.matrix-phone-widget-copy.copy.chooseChat", table: "WidgetLocalizable")

    @Parameter(title: LocalizedStringResource("shared.matrix-phone-widget-copy.copy.chatDisplayName", table: "WidgetLocalizable"))
    var chat: ChatEntity?
}
