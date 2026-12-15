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

    @ObservationIgnored private var placeReads = [AgentKey: Task<Void, Never>]()
    @ObservationIgnored private var requestedPlaces = Set<AgentKey>()
    @ObservationIgnored private let workReadbackLedger = AgentPlaceWorkReadbackLedger<AgentKey>()
    @ObservationIgnored private var committedMoves = [AgentKey: AgentHomeMoveProgress]()
    @ObservationIgnored private var displayCache: (NativeDisplaySnapshots, NativeDisplaySnapshots.Generation)?
    @ObservationIgnored private weak var modelBootstrap: LiveModelBootstrapStore?
    /// Authoritative live place projections resolved during this session.
    private var places = [AgentKey: AgentPlaceProjection]()
    /// In-memory mirror of persisted `NativeDisplaySnapshots.place` entries, used
    /// strictly as a cold-launch presentation fallback before the first live read
    /// resolves. Kept separate from `places` so cold launch always revalidates
    /// against the live server and adopts any real status transition immediately.
    @ObservationIgnored private var cachedPlaces = [AgentKey: AgentPlaceProjection]()
    @ObservationIgnored private var probedCachedPlaces = Set<AgentKey>()

    func bindModelBootstrap(_ store: LiveModelBootstrapStore?) {
        modelBootstrap = store
    }

    func bindDisplayCache(_ snapshots: NativeDisplaySnapshots, generation: NativeDisplaySnapshots.Generation) {
        guard displayCache?.1 != generation else { return }
        retire()
        displayCache = (snapshots, generation)
    }

    func place(for agent: AgentsResponse.Agent) -> AgentPlaceProjection? {
        place(forKey: AgentKey(agent))
    }

    func place(forKey key: NativeDisplayAssistantID) -> AgentPlaceProjection? {
        if let live = places[key] { return live }
        if let cached = cachedPlaces[key] { return cached }
        guard !probedCachedPlaces.contains(key), let (snapshots, generation) = displayCache else { return nil }
        probedCachedPlaces.insert(key)
        if let entry = snapshots.place(for: key, in: generation) {
            let projection = entry.value.displayProjection
            cachedPlaces[key] = projection
            return projection
        }
        return nil
    }

    func cachedPlace(for key: NativeDisplayAssistantID) -> NativeDisplayValue<NativeDisplayPlace>? {
        // A successful/withdrawn live read can update the fallback even when
        // the live projection was already nil.
        _ = places[key]
        guard let (snapshots, generation) = displayCache else { return nil }
        return snapshots.place(for: key, in: generation)
    }

    func reconcileAssistants(_ rows: [NativeDisplayAssistant]) {
        let active = Set(rows.map(\.identity))
        // A cold row can disappear before its first network read starts.
        for key in requestedPlaces.union(cachedPlaces.keys).subtracting(active) { removeAssistant(key) }
    }

    func removeAssistant(_ key: NativeDisplayAssistantID) {
        placeReads.removeValue(forKey: key)?.cancel()
        requestedPlaces.remove(key)
        workReadbackLedger.remove(key)
        committedMoves[key] = nil
        setCachedPlace(nil, for: key)
        cachedPlaces[key] = nil
        probedCachedPlaces.insert(key)
        places[key] = nil
    }

    func didRequestPlace(for agent: AgentsResponse.Agent) -> Bool { requestedPlaces.contains(AgentKey(agent)) }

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
            cachedPlaces[key] = nil
            probedCachedPlaces.insert(key)
            setCachedPlace(nil, for: key)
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
                                             isCurrent: isCurrent, confirmedWork: work, refresh: refresh)
            guard !Task.isCancelled else { return }
            self.placeReads[key] = nil
            guard isCurrent() else { return }
            switch place {
            case .resolved(let projection, let verified, let adoptedWork):
                guard self.workReadbackLedger.adopt(place: projection, work: adoptedWork,
                                                    for: key, isCurrent: isCurrent) else { return }
                if verified { self.setCachedPlace(.init(projection), for: key) }
                self.cachedPlaces[key] = nil
                self.probedCachedPlaces.insert(key)
                self.places[key] = projection
            case .withdrawn:
                self.workReadbackLedger.clearPlace(for: key)
                self.setCachedPlace(nil, for: key)
                self.cachedPlaces[key] = nil
                self.probedCachedPlaces.insert(key)
                self.places[key] = nil
            case .failed:
                // Transient transport/5xx failure during background revalidation:
                // keep the last-known-good projection instead of blanking the icon.
                // Real status changes (Mac -> Cloud, offline/asleep, or withdrawn)
                // always arrive as `.resolved` or `.withdrawn` and update immediately.
                break
            }
        }
        placeReads[key] = read
        await read.value
    }

    func retire() {
        for read in placeReads.values { read.cancel() }
        placeReads.removeAll()
        requestedPlaces.removeAll()
        workReadbackLedger.removeAll()
        committedMoves.removeAll()
        displayCache = nil
        cachedPlaces.removeAll()
        probedCachedPlaces.removeAll()
        places.removeAll()
    }

    private func setCachedPlace(_ place: NativeDisplayPlace?, for key: AgentKey) {
        guard let (snapshots, generation) = displayCache else { return }
        let entry = place.map { NativeDisplayValue(value: $0, observedAt: Date()) }
        snapshots.setPlace(entry, for: key, in: generation)
    }

    private func readPlace(for agent: AgentsResponse.Agent, client: NativeDomainClient, accountID: String,
                           isCurrent: @escaping NativeDispatchGate,
                           confirmedWork: WorkModelSelectionSnapshot?, refresh: Bool) async -> PlaceRead {
        guard isCurrent(), !Task.isCancelled else { return .failed }
        let key = AgentKey(agent)
        let home: AgentHomeSnapshot?
        do {
            home = try await client.agentHome(agentPrincipal: agent.principal)
        } catch {
            if NativeDisplaySnapshots.wasWithdrawn(error) { return .withdrawn }
            // A Work fallback without a home answer cannot supersede a
            // verified Mac home on a transient owner-read failure.
            if confirmedWork == nil, place(forKey: key) != nil { return .failed }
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
            work = await modelBootstrap.workSelection(for: agent.principal, revalidate: refresh)
        } else {
            work = try? await client.workSelection(agentPrincipal: agent.principal, isCurrent: isCurrent)
        }
        guard isCurrent(), !Task.isCancelled, let rawSnapshot = work else { return .failed }
        let snapshot = workReadbackLedger.effectiveWorkSnapshot(rawSnapshot, for: key)
        let macs: [WorkPlanMachine]?
        if let selection = snapshot.selection {
            if let modelBootstrap {
                macs = await modelBootstrap.planMachines(for: selection.plan, revalidate: refresh)
            } else {
                macs = try? await client.workPlanMachines(plan: selection.plan, isCurrent: isCurrent)
            }
        } else {
            macs = []
        }
        guard isCurrent(), !Task.isCancelled, let macs,
              let place = AgentPlaceProjection.resolve(home: home, answering: answering, work: snapshot, macs: macs)
        else { return .failed }
        return .resolved(place, verified: home != nil || confirmedWork != nil, work: snapshot)
    }
}
