import AtumDesign
import AtumNativeAPI
import SwiftUI

struct AssistantPlaceBindingID: Hashable, Sendable {
    let accountID: String
    let generation: NativeDisplaySnapshots.Generation
    let client: ObjectIdentifier
    let agentID: NativeID
    let principal: NativeID
}

/// Where an assistant is working, as the roster row, the chat title and the
/// card read it (desktop `useAgentPlace`, `agent-place-icon.tsx:47`): the
/// model's one shared projection per agent (`LiveAssistantProjections`,
/// W4-AK1). `load` starts or joins that agent's read; `place` is what has
/// settled. A pending or failed read is nil, and nil draws nothing.
struct AssistantPlaces: Sendable {
    var place: @MainActor @Sendable (String) -> AgentPlaceProjection?
    var load: @MainActor @Sendable (String) async -> Void
    var binding: @MainActor @Sendable (String) -> AssistantPlaceBindingID? = { _ in nil }

    /// Hosts without a signed-in account (scripted runs without a fixture).
    static let none = AssistantPlaces(place: { _ in nil }, load: { _ in })
}

extension EnvironmentValues {
    @Entry var assistantPlaces: AssistantPlaces = .none
}

extension LiveAppModel {
    /// The live reads behind every place icon.
    var assistantPlaceReads: AssistantPlaces {
        AssistantPlaces(place: { [weak self] in self?.assistantPlace(roomID: $0) },
                        load: { [weak self] in await self?.loadAssistantPlace(roomID: $0) },
                        binding: { [weak self] in self?.assistantPlaceBindingID(roomID: $0) })
    }
}

/// The icon's one label (desktop `agentPlaceLabel`, `agent-place-copy.ts:64`):
/// what desktop's tooltip says and a screen reader hears, from the pinned
/// `agent-place-copy.COPY` keys. A Mac with no name reads "a Mac".
@MainActor
enum AgentPlaceCopy {
    static func label(_ place: AgentPlaceProjection, design: LiveDesign) -> String {
        switch place {
        case .cloud, .macs:
            return design.text(place.labelKey.rawValue)
        case let .mac(name, _, _):
            let mac = name ?? design.text(AgentPlaceProjection.LabelKey.aMac.rawValue)
            return design.text(place.labelKey.rawValue, arguments: [.text(mac)])
        }
    }

    /// Desktop draws `CloudIcon`, or `MachineIcon` by machine kind with the
    /// generic desktop for several Macs (`agent-place-icon.tsx:78`). The Kit
    /// pin has no Phosphor laptop, mini or studio: a MacBook takes the
    /// exported `Laptop` alias and every other Mac the `Monitor` alias, which
    /// is desktop's own fallback kind.
    static func glyph(_ place: AgentPlaceProjection) -> AtumGlyph {
        switch place {
        case .cloud: .cloud
        case let .mac(_, machine, _): machine == .laptop ? .laptop : .monitor
        case .macs: .monitor
        }
    }
}

/// Desktop `AgentPlaceGlyph` (`agent-place-icon.tsx:78`): the cloud or the
/// Mac in muted ink beside the name, an offline Mac dimmed to 40 %. The host
/// decides whether it is its own accessibility element (`spoken`) or folds
/// `AgentPlaceCopy.label` into its own label, as desktop's hidden span does.
struct AgentPlaceGlyph: View {
    let place: AgentPlaceProjection
    let design: LiveDesign
    var spoken = false
    var identifier = "agent.place"

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let atum = AtumVisualSystem(design: design)
        let glyph = Image(atum.symbol(AgentPlaceCopy.glyph(place)))
            .font(.footnote)
            .foregroundStyle(atum.color(.muted, scheme: scheme))
            .opacity(place.isDimmed ? 0.4 : 1)
        if spoken {
            glyph
                .accessibilityLabel(AgentPlaceCopy.label(place, design: design))
                .accessibilityAddTraits(.isImage)
                .accessibilityIdentifier(identifier)
        } else {
            glyph.accessibilityHidden(true)
        }
    }
}

extension View {
    /// Starts (or joins) the agent's shared place read where its icon is
    /// drawn, as desktop's `useAgentPlace` effect does. Nil reads nothing.
    func agentPlaceRead(roomID: String?) -> some View {
        modifier(AgentPlaceRead(roomID: roomID))
    }
}

private struct AgentPlaceRead: ViewModifier {
    private struct Key: Equatable {
        let roomID: String?
        let binding: AssistantPlaceBindingID?
    }

    let roomID: String?
    @Environment(\.assistantPlaces) private var places

    func body(content: Content) -> some View {
        let key = Key(roomID: roomID, binding: roomID.flatMap { places.binding($0) })
        return content.task(id: key) {
            guard let roomID else { return }
            await places.load(roomID)
        }
    }
}
