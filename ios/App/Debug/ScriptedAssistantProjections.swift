#if DEBUG
import AtumNativeAPI
import Foundation
import Observation

/// Debug only (W4-AK2): the place icon on a scripted assistant, through the
/// same views the live root feeds from `LiveAssistantProjections`. Without the
/// flag the scripted hosts keep `.none`, so every other capture is unchanged.
///
/// `-AtumScriptedAgentPlace <state>`: `cloud`, `mac` (a named MacBook),
/// `mac-unnamed`, `mac-off` (a named Mac Studio, off), `macs`, `macs-off`, or
/// `pending` (publishes cloud after `release-agent-place` appears in the probe folder).
@MainActor
enum ScriptedAssistantProjections {
    static let placeFlag = "-AtumScriptedAgentPlace"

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
    static let places: AssistantPlaces? = {
        guard let state = value(placeFlag) else { return nil }
        let fixture = PlaceFixture(value: place(state), pending: state == "pending")
        return AssistantPlaces(place: { _ in fixture.value }, load: { _ in await fixture.load() })
    }()

    @MainActor @Observable
    final class PlaceFixture {
        var value: AgentPlaceProjection?
        private let pending: Bool

        init(value: AgentPlaceProjection?, pending: Bool) {
            self.value = value
            self.pending = pending
        }

        func load() async {
            guard pending, let release = UITestProbe.folder?.appendingPathComponent("release-agent-place") else { return }
            while value == nil, !Task.isCancelled {
                if FileManager.default.fileExists(atPath: release.path) {
                    value = .cloud
                    return
                }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
        }
    }
}
#endif
