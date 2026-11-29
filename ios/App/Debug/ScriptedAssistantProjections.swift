#if DEBUG
import AtumNativeAPI
import Foundation

/// Debug only (W4-AK2): the place icon and chat companion on a scripted
/// assistant, through the same views the live root feeds from
/// `LiveAssistantProjections`. Without either flag the scripted hosts keep
/// `.none`, so every other capture is unchanged.
///
/// `-AtumScriptedAgentPlace <state>`: `cloud`, `mac` (a named MacBook),
/// `mac-unnamed`, `mac-off` (a named Mac Studio, off), `macs`, `macs-off`, or
/// `pending` (the read never settles).
///
/// `-AtumScriptedAgentPet <state>`: `gigi` and `cookie` (bundled, Cookie at
/// scale 2), `personal` (a hatched pet the phone cannot draw), `none`
/// (explicitly no companion), `off` (hidden) or `unavailable` (the read
/// fails and keeps retrying). The selection goes through the real
/// `AgentPetReader` and `AgentPetProjection`.
@MainActor
enum ScriptedAssistantProjections {
    static let placeFlag = "-AtumScriptedAgentPlace"
    static let petFlag = "-AtumScriptedAgentPet"
    private static let agent = "@atum:atum.test"

    static func value(_ flag: String, in arguments: [String] = ProcessInfo.processInfo.arguments) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    static func place(_ state: String) -> AgentPlaceProjection? {
        switch state {
        case "cloud": .cloud
        case "mac": .mac(name: "MacBook Air", machine: .laptop, online: true)
        case "mac-unnamed": .mac(name: nil, machine: .desktop, online: true)
        case "mac-off": .mac(name: "Mac Studio", machine: .macStudio, online: false)
        case "macs": .macs(online: true)
        case "macs-off": .macs(online: false)
        default: nil
        }
    }

    /// Every assistant row and chat reads the one fixture place.
    static var places: AssistantPlaces? {
        guard let state = value(placeFlag) else { return nil }
        let fixture = place(state)
        return AssistantPlaces(place: { _ in fixture }, load: { _ in
            if state == "pending" { try? await Task.sleep(for: .seconds(3_600)) }
        })
    }

    private static var reader: AgentPetReader?

    static var companions: AssistantCompanions? {
        guard let state = value(petFlag) else { return nil }
        let current = Self.reader ?? makeReader(state)
        Self.reader = current
        return AssistantCompanions(reader: { _ in current })
    }

    private static func makeReader(_ state: String) -> AgentPetReader {
        typealias Binding = AgentPetSelection.Binding
        let binding: Binding? = switch state {
        case "gigi": Binding(ref: .bundled(slug: "gigi"), enabled: true)
        case "cookie": Binding(ref: .bundled(slug: "cookie"), enabled: true, scale: 2)
        case "personal": Binding(ref: .personal(petID: "pet-1"), enabled: true)
        case "none": Binding(ref: nil, enabled: true)
        case "off": Binding(ref: .bundled(slug: "gigi"), enabled: false)
        default: nil
        }
        let selection = binding.map { AgentPetSelection(agent: agent, revision: 1, pet: $0) }
        let catalog = AgentPetCatalog(agent: agent, items: [], personal: [
            .init(petID: "pet-1", displayName: "Bơ", contentSHA256: String(repeating: "a", count: 64),
                  byteSize: 2_048),
        ])
        return AgentPetReader(agentPrincipal: agent, isPrimary: true, isCurrent: { true },
                              readSelection: {
                                  guard let selection else { throw NativeDomainClientFailure.invalidResponse }
                                  return selection
                              },
                              readCatalog: { catalog })
    }
}
#endif
