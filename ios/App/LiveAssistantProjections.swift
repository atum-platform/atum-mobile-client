import AtumNativeAPI
import Foundation
import Observation

/// Shared by the roster, chat and card. The model retires this state with the
/// account and its domain client. A room only provides the agent identity.
@MainActor @Observable
final class LiveAssistantProjections {
    enum PlaceUpdate: Sendable {
        case work(WorkModelSelectionSnapshot)
        case moved(AgentHomeMoveProgress)
    }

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
    @ObservationIgnored private var requestedPlaces = Set<AgentKey>()
    @ObservationIgnored private var workReadbacks = [AgentKey: WorkModelSelectionSnapshot]()
    @ObservationIgnored private var committedMoves = [AgentKey: AgentHomeMoveProgress]()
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

    func didRequestPlace(for agent: AgentsResponse.Agent) -> Bool { requestedPlaces.contains(AgentKey(agent)) }

    func refreshVisiblePets() {
        for pet in pets.values { pet.refreshIfObserved() }
    }

    func loadPlace(for agent: AgentsResponse.Agent, client: NativeDomainClient, accountID: String,
                   isCurrent: @escaping NativeDispatchGate, refresh: Bool = false, update: PlaceUpdate? = nil) async {
        guard isCurrent(), !Task.isCancelled else { return }
        let key = AgentKey(agent)
        let work: WorkModelSelectionSnapshot?
        switch update {
        case let .work(snapshot):
            if let previous = workReadbacks[key], snapshot.revision < previous.revision { return }
            workReadbacks[key] = snapshot
            work = snapshot
        case let .moved(move):
            guard move.agentPrincipal == agent.principal, move.ownerUserID.rawValue == accountID,
                  move.baseStatus == .committed else { return }
            if let previous = committedMoves[key] {
                if previous.moveID == move.moveID, move.sequence <= previous.sequence { return }
                if move.updatedAtPlatform < previous.updatedAtPlatform { return }
            }
            committedMoves[key] = move
            places[key] = nil
            work = nil
        case nil:
            work = nil
        }
        if !refresh, update == nil {
            if places[key] != nil { return }
            if let read = placeReads[key] { return await read.value }
        }
        requestedPlaces.insert(key)
        placeReads[key]?.cancel()
        let read = Task { [weak self] in
            guard let self else { return }
            let place = await self.readPlace(for: agent, client: client, accountID: accountID,
                                             isCurrent: isCurrent, confirmedWork: work)
            guard !Task.isCancelled else { return }
            self.placeReads[key] = nil
            if isCurrent() { self.places[key] = place }
        }
        placeReads[key] = read
        await read.value
    }

    func retire() {
        for pet in pets.values { pet.retire() }
        for read in placeReads.values { read.cancel() }
        pets.removeAll()
        placeReads.removeAll()
        requestedPlaces.removeAll()
        workReadbacks.removeAll()
        committedMoves.removeAll()
        places.removeAll()
    }

    private func readPlace(for agent: AgentsResponse.Agent, client: NativeDomainClient, accountID: String,
                           isCurrent: @escaping NativeDispatchGate,
                           confirmedWork: WorkModelSelectionSnapshot?) async -> AgentPlaceProjection? {
        guard isCurrent(), !Task.isCancelled else { return nil }
        let key = AgentKey(agent)
        let home = try? await client.agentHome(agentPrincipal: agent.principal)
        guard isCurrent(), !Task.isCancelled else { return nil }
        if let home, home.ownerUserID.rawValue != accountID { return nil }
        var answering = agent.answering
        if let move = committedMoves[key] {
            // Wait for the owner read to catch up before naming the new Mac.
            // A committed cloud home can precede the roster's route update.
            if let home, home.placement.location != move.authoritativeHome {
                guard home.observedAtPlatform > move.updatedAtPlatform else { return nil }
            } else if move.authoritativeHome == .cloud {
                answering = .cloud
            } else if home == nil {
                return nil
            }
        }
        if let place = AgentPlaceProjection.resolve(home: home, answering: answering, work: nil, macs: []) {
            return place
        }
        guard answering == .cloud else { return nil }

        let work: WorkModelSelectionSnapshot?
        if let confirmedWork {
            work = confirmedWork
        } else {
            work = try? await client.workSelection(agentPrincipal: agent.principal, isCurrent: isCurrent)
        }
        guard isCurrent(), !Task.isCancelled, var snapshot = work else { return nil }
        if let previous = workReadbacks[key], previous.revision > snapshot.revision { snapshot = previous }
        workReadbacks[key] = snapshot
        let macs: [WorkPlanMachine]
        if let selection = snapshot.selection {
            macs = (try? await client.workPlanMachines(plan: selection.plan, isCurrent: isCurrent)) ?? []
        } else {
            macs = []
        }
        return AgentPlaceProjection.resolve(home: home, answering: answering, work: snapshot, macs: macs)
    }
}
