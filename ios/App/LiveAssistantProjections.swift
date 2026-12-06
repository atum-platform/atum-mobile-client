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
        case resolved(AgentPlaceProjection, verified: Bool, work: WorkModelSelectionSnapshot?)
        case withdrawn
        case failed
    }

    @ObservationIgnored private var pets = [AgentKey: AgentPetReader]()
    @ObservationIgnored private var placeReads = [AgentKey: Task<Void, Never>]()
    @ObservationIgnored private var requestedPlaces = Set<AgentKey>()
    @ObservationIgnored private let workReadbackLedger = AgentPlaceWorkReadbackLedger<AgentKey>()
    @ObservationIgnored private var committedMoves = [AgentKey: AgentHomeMoveProgress]()
    @ObservationIgnored private var displayCache: (NativeDisplaySnapshots, NativeDisplaySnapshots.Generation)?
    @ObservationIgnored private weak var modelBootstrap: LiveModelBootstrapStore?
    private var places = [AgentKey: AgentPlaceProjection]()

    func bindModelBootstrap(_ store: LiveModelBootstrapStore?) {
        modelBootstrap = store
    }

    func bindDisplayCache(_ snapshots: NativeDisplaySnapshots, generation: NativeDisplaySnapshots.Generation) {
        guard displayCache?.1 != generation else { return }
        retire()
        displayCache = (snapshots, generation)
    }

    func pet(for agent: AgentsResponse.Agent, client: NativeDomainClient,
             isCurrent: @escaping NativeDispatchGate,
             prepareWrite: (@MainActor () async -> NativeDispatchGate?)? = nil) -> AgentPetReader {
        let key = AgentKey(agent)
        if let pet = pets[key] { return pet }
        let cache = displayCache
        let pet = AgentPetReader(agentPrincipal: agent.principal.rawValue, isPrimary: agent.isDefault,
                                 isCurrent: isCurrent,
                                 readSelection: { try await client.agentPet(assistantID: agent.id) },
                                 readCatalog: { try await client.agentPetCatalog(assistantID: agent.id) },
                                 writeSelection: { revision, pet in
                                     let dispatchCurrent: NativeDispatchGate
                                     if let prepareWrite {
                                         guard let gate = await prepareWrite() else {
                                             throw NativeDomainClientFailure.cancelled
                                         }
                                         dispatchCurrent = gate
                                     } else {
                                         dispatchCurrent = isCurrent
                                     }
                                     return try await client.writeAgentPet(
                                         assistantID: agent.id, agent: agent.principal.rawValue,
                                         value: try AgentPetWrite(expectedRevision: revision, pet: pet),
                                         isCurrent: dispatchCurrent)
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
        workReadbackLedger.remove(key)
        committedMoves[key] = nil
        places[key] = nil
    }

    func didRequestPlace(for agent: AgentsResponse.Agent) -> Bool { requestedPlaces.contains(AgentKey(agent)) }

    func refreshVisiblePets() {
        for pet in pets.values { pet.refreshIfObserved() }
    }

    /// Cancels in-flight place reads and clears cached Work readbacks immediately when
    /// AI provider consent is revoked so no late Work reply can enter projection state.
    func revokeWorkAccess() {
        for read in placeReads.values { read.cancel() }
        placeReads.removeAll()
        workReadbackLedger.revokeWorkAccess()
    }

    func loadPlace(for agent: AgentsResponse.Agent, client: NativeDomainClient, accountID: String,
                   isCurrent: @escaping NativeDispatchGate, refresh: Bool = false, update: PlaceUpdate? = nil) async {
        guard isCurrent(), !Task.isCancelled else { return }
        let key = AgentKey(agent)
        let work: WorkModelSelectionSnapshot?
        switch update {
        case let .work(snapshot):
            // Never record `workReadbacks` before the network reads settle and the live
            // sheet/room/consent fence passes at final adoption time.
            guard workReadbackLedger.canAcceptWorkUpdate(snapshot, for: key, isCurrent: isCurrent) else { return }
            work = snapshot
        case let .moved(move):
            guard move.agentPrincipal == agent.principal, move.ownerUserID.rawValue == accountID,
                  move.baseStatus == .committed else { return }
            if let previous = committedMoves[key] {
                if previous.moveID == move.moveID, move.sequence <= previous.sequence { return }
                if move.updatedAtPlatform < previous.updatedAtPlatform { return }
            }
            committedMoves[key] = move
            workReadbackLedger.clearPlace(for: key)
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
            case .resolved(let projection, let verified, let adoptedWork):
                guard self.workReadbackLedger.adopt(place: projection, work: adoptedWork,
                                                    for: key, isCurrent: isCurrent) else { return }
                if verified { self.setCachedPlace(.init(projection), for: key) }
                self.places[key] = projection
            case .withdrawn:
                self.workReadbackLedger.clearPlace(for: key)
                self.setCachedPlace(nil, for: key)
                self.places[key] = nil
            case .failed:
                self.workReadbackLedger.clearPlace(for: key)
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
        workReadbackLedger.removeAll()
        committedMoves.removeAll()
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
            return .resolved(place, verified: true, work: nil)
        }
        guard answering == .cloud else { return .failed }

        let work: WorkModelSelectionSnapshot?
        if let confirmedWork {
            work = confirmedWork
        } else if let modelBootstrap {
            work = await modelBootstrap.workSelection(for: agent.principal, force: false)
        } else {
            work = try? await client.workSelection(agentPrincipal: agent.principal, isCurrent: isCurrent)
        }
        guard isCurrent(), !Task.isCancelled, let rawSnapshot = work else { return .failed }
        let snapshot = workReadbackLedger.effectiveWorkSnapshot(rawSnapshot, for: key)
        let macs: [WorkPlanMachine]?
        if let selection = snapshot.selection {
            if let modelBootstrap {
                macs = await modelBootstrap.planMachines(for: selection.plan, force: false)
            } else {
                macs = try? await client.workPlanMachines(plan: selection.plan, isCurrent: isCurrent)
            }
        } else {
            macs = []
        }
        guard isCurrent(), !Task.isCancelled,
              let place = AgentPlaceProjection.resolve(home: home, answering: answering, work: snapshot, macs: macs ?? [])
        else { return .failed }
        return .resolved(place, verified: home != nil && macs != nil, work: snapshot)
    }
}
