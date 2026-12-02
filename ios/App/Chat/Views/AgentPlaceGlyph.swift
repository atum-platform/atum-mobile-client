import AtumChat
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
    /// The open chat reports its newest `io.atum.served` receipt (agent-turns/1.7).
    var served: @MainActor @Sendable (String, AgentServedPlace?) -> Void = { _, _ in }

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
                        binding: { [weak self] in self?.assistantPlaceBindingID(roomID: $0) },
                        served: { [weak self] in self?.recordAssistantServed(roomID: $0, served: $1) })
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
        case let .mac(name, _, online, automatic):
            let mac = name ?? design.text(AgentPlaceProjection.LabelKey.aMac.rawValue)
            if online, automatic { return text(.macAutomatic, mac: mac, design: design) }
            return design.text(place.labelKey.rawValue, arguments: [.text(mac)])
        case let .cloudInstead(name):
            return text(.cloudMacAsleep, mac: name ?? design.text(AgentPlaceProjection.LabelKey.aMac.rawValue),
                        design: design)
        }
    }

    /// The pin first; a Mac-choice key the pin does not carry yet answers
    /// from `AgentPlacePendingCopy` (`design.copy.contains` guard).
    private static func text(_ key: AgentPlacePendingKey, mac: String, design: LiveDesign) -> String {
        if design.copy.contains(key.rawValue) { return design.text(key.rawValue, arguments: [.text(mac)]) }
        return AgentPlacePendingCopy.text(key, mac: mac, locale: design.locale)
    }

    /// Desktop draws `CloudIcon`, or `MachineIcon` by machine kind with the
    /// generic desktop for several Macs (`agent-place-icon.tsx:78`). The Kit
    /// pin has no Phosphor laptop, mini or studio: a MacBook takes the
    /// exported `Laptop` alias and every other Mac the `Monitor` alias, which
    /// is desktop's own fallback kind.
    static func glyph(_ place: AgentPlaceProjection) -> AtumGlyph {
        switch place {
        case .cloud, .cloudInstead: .cloud
        case let .mac(_, machine, _, _): machine == .laptop ? .laptop : .monitor
        case .macs: .monitor
        }
    }
}

/// The Mac-choice place words (design `mac-choice-1203` §1.2) in the pinned
/// `agent-place-copy` style, until the desktop export carries these keys:
/// "{Mac} · Automatic" when Automatic chose among several Macs, and the cloud
/// answer when the Mac the owner named was asleep. Every shipped locale.
enum AgentPlacePendingKey: String, CaseIterable {
    case macAutomatic = "src.matrix.agent-place-copy.COPY.macAutomatic"
    case cloudMacAsleep = "src.matrix.agent-place-copy.COPY.cloudMacAsleep"
}

enum AgentPlacePendingCopy {
    private static let tables: [String: [AgentPlacePendingKey: String]] = [
        "en": [.macAutomatic: "Working on %1$@ · Automatic",
               .cloudMacAsleep: "Working in the cloud · %1$@ is asleep"],
        "vi": [.macAutomatic: "Đang làm việc trên %1$@ · Tự động",
               .cloudMacAsleep: "Đang làm việc trên đám mây · %1$@ đang ngủ"],
        "ja": [.macAutomatic: "%1$@ で作業中 · 自動",
               .cloudMacAsleep: "クラウドで作業中 · %1$@ はスリープ中"],
        "zh": [.macAutomatic: "正在 %1$@ 上工作 · 自动",
               .cloudMacAsleep: "正在云端工作 · %1$@ 已休眠"],
        "zh-Hant": [.macAutomatic: "正在 %1$@ 上工作 · 自動",
                    .cloudMacAsleep: "正在雲端工作 · %1$@ 已休眠"],
    ]

    static var locales: [String] { tables.keys.sorted() }

    static func text(_ key: AgentPlacePendingKey, mac: String, locale: String) -> String {
        let template = tables[locale]?[key] ?? tables["en"]?[key] ?? key.rawValue
        return template.replacingOccurrences(of: "%1$@", with: mac)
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

extension AgentServedPlace {
    /// The place icon's reading of a chat's served marker; a malformed id
    /// was already refused by the reader, so this never drops a valid one.
    init?(_ marker: ChatServedMarker) {
        switch marker {
        case let .mac(id):
            guard let id = try? NativeID(id) else { return nil }
            self = .mac(id)
        case .cloud:
            self = .cloud
        }
    }
}
