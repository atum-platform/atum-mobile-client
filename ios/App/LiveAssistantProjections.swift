import AtumNativeAPI
import Foundation
import Observation

/// Shared by the roster, chat and card. The model retires this state with the
/// account and its domain client. A room only provides the agent identity.
@MainActor @Observable
final class LiveAssistantProjections {
    private struct AgentKey: Hashable {
        let id: NativeID
        let principal: NativeID

        init(_ agent: AgentsResponse.Agent) {
            id = agent.id
            principal = agent.principal
        }
    }

    @ObservationIgnored private var pets = [AgentKey: AgentPetReader]()
    @ObservationIgnored private var placeReads = [AgentKey: Task<Void, Never>]()
    private var places = [AgentKey: AgentPlaceProjection]()

    func pet(for agent: AgentsResponse.Agent, client: NativeDomainClient,
             isCurrent: @escaping NativeDispatchGate) -> AgentPetReader {
        let key = AgentKey(agent)
        if let pet = pets[key] { return pet }
        let pet = AgentPetReader(agentPrincipal: agent.principal.rawValue, isPrimary: agent.isDefault,
                                 isCurrent: isCurrent,
                                 readSelection: { try await client.agentPet(assistantID: agent.id) },
                                 readCatalog: { try await client.agentPetCatalog(assistantID: agent.id) })
        pets[key] = pet
        return pet
    }

    func place(for agent: AgentsResponse.Agent) -> AgentPlaceProjection? { places[AgentKey(agent)] }

    func loadPlace(for agent: AgentsResponse.Agent, client: NativeDomainClient, accountID: String,
                   isCurrent: @escaping NativeDispatchGate, refresh: Bool = false) async {
        guard isCurrent(), !Task.isCancelled else { return }
        let key = AgentKey(agent)
        if !refresh {
            if places[key] != nil { return }
            if let read = placeReads[key] { return await read.value }
        }
        placeReads[key]?.cancel()
        let read = Task { [weak self] in
            let place = await Self.readPlace(for: agent, client: client, accountID: accountID,
                                            isCurrent: isCurrent)
            guard !Task.isCancelled else { return }
            self?.placeReads[key] = nil
            if isCurrent() { self?.places[key] = place }
        }
        placeReads[key] = read
        await read.value
    }

    func refreshPlaceIfLoaded(for agent: AgentsResponse.Agent, client: NativeDomainClient, accountID: String,
                              isCurrent: @escaping NativeDispatchGate) async {
        let key = AgentKey(agent)
        guard places[key] != nil || placeReads[key] != nil else { return }
        await loadPlace(for: agent, client: client, accountID: accountID, isCurrent: isCurrent, refresh: true)
    }

    func retire() {
        for pet in pets.values { pet.retire() }
        for read in placeReads.values { read.cancel() }
        pets.removeAll()
        placeReads.removeAll()
        places.removeAll()
    }

    private static func readPlace(for agent: AgentsResponse.Agent, client: NativeDomainClient, accountID: String,
                                  isCurrent: @escaping NativeDispatchGate) async -> AgentPlaceProjection? {
        guard isCurrent(), !Task.isCancelled else { return nil }
        let home = try? await client.agentHome(agentPrincipal: agent.principal)
        guard isCurrent(), !Task.isCancelled else { return nil }
        if let home, home.ownerUserID.rawValue != accountID { return nil }
        if let place = AgentPlaceProjection.resolve(home: home, answering: agent.answering, work: nil, macs: []) {
            return place
        }
        guard agent.answering == .cloud else { return nil }

        let work = PhoneModelPickerWorkSelection(agentPrincipal: agent.principal, client: client, isCurrent: isCurrent)
        await work.reload()
        guard isCurrent(), !Task.isCancelled, let snapshot = work.value?.readySnapshot else { return nil }
        let macs: [WorkPlanMachine]
        if let selection = snapshot.selection {
            macs = (try? await client.workPlanMachines(plan: selection.plan, isCurrent: isCurrent)) ?? []
        } else {
            macs = []
        }
        return AgentPlaceProjection.resolve(home: home, answering: agent.answering, work: snapshot, macs: macs)
    }
}
