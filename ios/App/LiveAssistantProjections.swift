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

    private typealias AgentKey = NativeDisplayAssistantID
    private enum PlaceRead {
        case resolved(AgentPlaceProjection, verified: Bool)
        case withdrawn
        case failed
    }

    @ObservationIgnored private var pets = [AgentKey: AgentPetReader]()
    @ObservationIgnored private var placeReads = [AgentKey: Task<Void, Never>]()
    @ObservationIgnored private var requestedPlaces = Set<AgentKey>()
    @ObservationIgnored private var workReadbacks = [AgentKey: WorkModelSelectionSnapshot]()
    @ObservationIgnored private var committedMoves = [AgentKey: AgentHomeMoveProgress]()
    @ObservationIgnored private var displayCache: (NativeDisplaySnapshots, NativeDisplaySnapshots.Generation)?
    /// agent-turns/1.7: the newest `io.atum.served` receipt each assistant's
    /// open chat has read (this app session).
    @ObservationIgnored private var servedReceipts = [AgentKey: AgentServedPlace]()
    /// The last Work inputs a place was resolved from, so a new receipt
    /// re-resolves without another network read.
    @ObservationIgnored private var workInputs = [AgentKey: WorkPlaceInputs]()
    private var places = [AgentKey: AgentPlaceProjection]()

    private struct WorkPlaceInputs {
        let home: AgentHomeSnapshot?
        let answering: AgentsResponse.Agent.Answering?
        let work: WorkModelSelectionSnapshot
        let macs: [WorkPlanMachine]
        let ranked: [NativeID]?
        let verified: Bool
    }

    func bindDisplayCache(_ snapshots: NativeDisplaySnapshots, generation: NativeDisplaySnapshots.Generation) {
        guard displayCache?.1 != generation else { return }
        retire()
        displayCache = (snapshots, generation)
    }

    func pet(for agent: AgentsResponse.Agent, client: NativeDomainClient,
             isCurrent: @escaping NativeDispatchGate) -> AgentPetReader {
        let key = AgentKey(agent)
        if let pet = pets[key] { return pet }
        let cache = displayCache
        let pet = AgentPetReader(agentPrincipal: agent.principal.rawValue, isPrimary: agent.isDefault,
                                 isCurrent: isCurrent,
                                 readSelection: { try await client.agentPet(assistantID: agent.id) },
                                 readCatalog: { try await client.agentPetCatalog(assistantID: agent.id) },
                                 writeSelection: { revision, pet in
                                     try await client.writeAgentPet(
                                         assistantID: agent.id, agent: agent.principal.rawValue,
                                         value: try AgentPetWrite(expectedRevision: revision, pet: pet))
                                 },
                                 seed: cachedPet(for: key),
                                 cacheDisplay: { entry in
                                     guard let (snapshots, generation) = cache else { return }
                                     snapshots.setPet(entry, for: key, in: generation)
                                 })
        pets[key] = pet
        return pet
    }

    func place(for agent: AgentsResponse.Agent) -> AgentPlaceProjection? { places[AgentKey(agent)] }

    func cachedPlace(for key: NativeDisplayAssistantID) -> NativeDisplayValue<NativeDisplayPlace>? {
        // A successful/withdrawn live read can update the fallback even when
        // the live projection was already nil.
        _ = places[key]
        guard let (snapshots, generation) = displayCache else { return nil }
        return snapshots.place(for: key, in: generation)
    }

    func cachedPet(for key: NativeDisplayAssistantID) -> NativeDisplayValue<NativeDisplayPet>? {
        guard let (snapshots, generation) = displayCache else { return nil }
        return snapshots.pet(for: key, in: generation)
    }

    func reconcileAssistants(_ rows: [NativeDisplayAssistant]) {
        let active = Set(rows.map(\.identity))
        let known = Set(pets.keys).union(requestedPlaces)
        for key in known.subtracting(active) { removeAssistant(key) }
    }

    func removeAssistant(_ key: NativeDisplayAssistantID) {
        pets.removeValue(forKey: key)?.retire()
        placeReads.removeValue(forKey: key)?.cancel()
        requestedPlaces.remove(key)
        workReadbacks[key] = nil
        committedMoves[key] = nil
        servedReceipts[key] = nil
        workInputs[key] = nil
        places[key] = nil
    }

    func didRequestPlace(for agent: AgentsResponse.Agent) -> Bool { requestedPlaces.contains(AgentKey(agent)) }

    /// The open chat read a newer served receipt (or none). With Work inputs
    /// already read, the icon follows at once; otherwise the next read uses it.
    func recordServed(_ served: AgentServedPlace?, for agent: AgentsResponse.Agent) {
        let key = AgentKey(agent)
        guard servedReceipts[key] != served else { return }
        servedReceipts[key] = served
        guard let inputs = workInputs[key],
              let place = AgentPlaceProjection.resolve(home: inputs.home, answering: inputs.answering,
                                                       work: inputs.work, macs: inputs.macs,
                                                       ranked: inputs.ranked, served: served) else { return }
        places[key] = place
        if inputs.verified { setCachedPlace(.init(place), for: key) }
    }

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
            setCachedPlace(nil, for: key)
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
            guard isCurrent() else { return }
            switch place {
            case .resolved(let projection, let verified):
                if verified { self.setCachedPlace(.init(projection), for: key) }
                self.places[key] = projection
            case .withdrawn:
                self.setCachedPlace(nil, for: key)
                self.places[key] = nil
            case .failed:
                self.places[key] = nil
            }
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
        servedReceipts.removeAll()
        workInputs.removeAll()
        places.removeAll()
    }

    private func setCachedPlace(_ place: NativeDisplayPlace?, for key: AgentKey) {
        guard let (snapshots, generation) = displayCache else { return }
        let entry = place.map { NativeDisplayValue(value: $0, observedAt: Date()) }
        snapshots.setPlace(entry, for: key, in: generation)
    }

    private func readPlace(for agent: AgentsResponse.Agent, client: NativeDomainClient, accountID: String,
                           isCurrent: @escaping NativeDispatchGate,
                           confirmedWork: WorkModelSelectionSnapshot?) async -> PlaceRead {
        guard isCurrent(), !Task.isCancelled else { return .failed }
        let key = AgentKey(agent)
        let home: AgentHomeSnapshot?
        do {
            home = try await client.agentHome(agentPrincipal: agent.principal)
        } catch {
            if NativeDisplaySnapshots.wasWithdrawn(error) { return .withdrawn }
            home = nil
        }
        guard isCurrent(), !Task.isCancelled else { return .failed }
        if let home, home.ownerUserID.rawValue != accountID { return .withdrawn }
        var answering = agent.answering
        if let move = committedMoves[key] {
            // Wait for the owner read to catch up before naming the new Mac.
            // A committed cloud home can precede the roster's route update.
            if let home, home.placement.location != move.authoritativeHome {
                guard home.observedAtPlatform > move.updatedAtPlatform else { return .failed }
            } else if move.authoritativeHome == .cloud {
                answering = .cloud
            } else if home == nil {
                return .failed
            }
        }
        if let place = AgentPlaceProjection.resolve(home: home, answering: answering, work: nil, macs: []) {
            workInputs[key] = nil
            return .resolved(place, verified: true)
        }
        guard answering == .cloud else { return .failed }

        let work: WorkModelSelectionSnapshot?
        if let confirmedWork {
            work = confirmedWork
        } else {
            work = try? await client.workSelection(agentPrincipal: agent.principal, isCurrent: isCurrent)
        }
        guard isCurrent(), !Task.isCancelled, var snapshot = work else { return .failed }
        if let previous = workReadbacks[key], previous.revision > snapshot.revision { snapshot = previous }
        workReadbacks[key] = snapshot
        let macs: [WorkPlanMachine]?
        if let selection = snapshot.selection {
            macs = try? await client.workPlanMachines(plan: selection.plan, isCurrent: isCurrent)
        } else {
            macs = []
        }
        // work-route/1.5: Automatic with two or more awake Macs predicts the
        // platform's first-ranked one; only then is the ranked order read.
        var ranked: [NativeID]?
        if let selection = snapshot.selection, snapshot.deviceServiceID == nil,
           (macs ?? []).filter({ $0.plan == selection.plan && $0.online }).count >= 2 {
            let eligibility = try? await client.workPlanEligibility(agentPrincipal: agent.principal, isCurrent: isCurrent)
            ranked = eligibility?.plans.first { $0.plan == selection.plan.rawValue }?.machines
        }
        guard isCurrent(), !Task.isCancelled,
              let place = AgentPlaceProjection.resolve(home: home, answering: answering, work: snapshot,
                                                       macs: macs ?? [], ranked: ranked, served: servedReceipts[key])
        else { return .failed }
        let verified = home != nil && macs != nil
        workInputs[key] = WorkPlaceInputs(home: home, answering: answering, work: snapshot, macs: macs ?? [],
                                          ranked: ranked, verified: verified)
        return .resolved(place, verified: verified)
    }
}
