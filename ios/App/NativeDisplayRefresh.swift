import AtumNativeAPI
import Foundation
import Observation

/// Restores display projections synchronously after local account reconciliation.
/// Each live read publishes independently and carries its own request identity.
@MainActor @Observable
final class NativeDisplayRefresh {
    enum Condition: Error, Equatable, Sendable {
        case waiting, refreshing, fresh, offline, unavailable, denied, failed
    }

    struct State<Value: Equatable & Sendable>: Equatable {
        var entry: NativeDisplayValue<Value>?
        var condition: Condition = .waiting

        var isStale: Bool { entry != nil && condition != .fresh }
    }

    enum Stream: Hashable { case profile, roster, lookGallery }

    struct Request {
        fileprivate let stream: Stream
        fileprivate let generation: NativeDisplaySnapshots.Generation
        fileprivate let id: UUID
    }

    private(set) var profile = State<NativeDisplayProfile>()
    private(set) var roster = State<[NativeDisplayAssistant]>()
    private(set) var lookGallery = State<[LookPack]>()

    let snapshots: NativeDisplaySnapshots
    private(set) var generation: NativeDisplaySnapshots.Generation?
    @ObservationIgnored private var requests = [Stream: UUID]()

    init(snapshots: NativeDisplaySnapshots = NativeDisplaySnapshots()) {
        self.snapshots = snapshots
    }

    func activate(_ scope: NativeDisplaySnapshots.Scope) {
        let next = snapshots.activate(scope)
        guard generation != next else { return }
        requests.removeAll()
        generation = next
        profile = State(entry: snapshots.profile(in: next))
        roster = State(entry: snapshots.roster(in: next))
        lookGallery = State(entry: snapshots.lookGallery(in: next))
    }

    func retire(clear: Bool = true) {
        requests.removeAll()
        generation = nil
        snapshots.retire(clear: clear)
        profile = State()
        roster = State()
        lookGallery = State()
    }

    /// Domain client replacement is a read fence even when the account and
    /// installation survived. The Matrix self-profile read has its own owner.
    func cancelDomainReads() {
        requests[.roster] = nil
        requests[.lookGallery] = nil
        if roster.condition == .refreshing { roster.condition = .waiting }
        if lookGallery.condition == .refreshing { lookGallery.condition = .waiting }
    }

    func begin(_ stream: Stream) -> Request? {
        guard let generation, !Task.isCancelled else { return nil }
        let id = UUID()
        requests[stream] = id
        switch stream {
        case .profile: profile.condition = .refreshing
        case .roster: roster.condition = .refreshing
        case .lookGallery: lookGallery.condition = .refreshing
        }
        return Request(stream: stream, generation: generation, id: id)
    }

    @discardableResult
    func finishProfile(_ result: Result<NativeDisplayProfile, Condition>, request: Request?) -> Bool {
        guard let generation = consume(request, stream: .profile) else { return false }
        apply(result, to: &profile, save: { snapshots.saveProfile($0, in: generation) },
              clear: { snapshots.clearProfile(in: generation) })
        return true
    }

    /// Returning true lets the model apply the corresponding live response in
    /// the same actor turn. The cached rows never enter the live agents read.
    @discardableResult
    func finishRoster(_ result: Result<AgentsResponse, Condition>, request: Request?) -> Bool {
        guard let generation = consume(request, stream: .roster) else { return false }
        let rows = result.map { response in
            var seen = Set<NativeID>()
            return response.agents.compactMap(NativeDisplayAssistant.init).filter { seen.insert($0.id).inserted }
        }
        apply(rows, to: &roster, save: { snapshots.saveRoster($0, in: generation) },
              clear: { snapshots.clearRoster(in: generation) })
        return true
    }

    @discardableResult
    func finishLookGallery(_ result: Result<[LookPack], Condition>, request: Request?) -> Bool {
        guard let generation = consume(request, stream: .lookGallery) else { return false }
        apply(result, to: &lookGallery, save: { snapshots.saveLookGallery($0, in: generation) },
              clear: { snapshots.clearLookGallery(in: generation) })
        return true
    }

    /// The confirmed write owns the edited field and supersedes pending reads.
    func replaceProfile(_ value: NativeDisplayProfile) {
        guard let generation, snapshots.isCurrent(generation) else { return }
        requests[.profile] = nil
        let entry = NativeDisplayValue(value: value, observedAt: Date())
        snapshots.saveProfile(entry, in: generation)
        profile = State(entry: entry, condition: .fresh)
    }

    /// A successful retirement takes effect even when the next roster read
    /// fails. Preserve the age of the other rows.
    func removeAssistant(_ identity: NativeDisplayAssistantID) {
        guard let generation else { return }
        requests[.roster] = nil
        if roster.condition == .refreshing { roster.condition = .waiting }
        if let entry = roster.entry {
            let remaining = NativeDisplayValue(value: entry.value.filter { $0.identity != identity },
                                               observedAt: entry.observedAt)
            snapshots.saveRoster(remaining, in: generation)
            roster.entry = remaining
        }
        snapshots.clearAssistant(identity, in: generation)
    }

    private func consume(_ request: Request?, stream: Stream) -> NativeDisplaySnapshots.Generation? {
        guard let request, request.stream == stream, requests[stream] == request.id,
              request.generation == generation, snapshots.isCurrent(request.generation), !Task.isCancelled else {
            return nil
        }
        requests[stream] = nil
        return request.generation
    }

    private func apply<Value>(_ result: Result<Value, Condition>, to state: inout State<Value>,
                              save: (NativeDisplayValue<Value>) -> Void, clear: () -> Void) {
        switch result {
        case .success(let value):
            let entry = NativeDisplayValue(value: value, observedAt: Date())
            save(entry)
            state = State(entry: entry, condition: .fresh)
        case .failure(.denied):
            clear()
            state = State(condition: .denied)
        case .failure(let condition):
            state.condition = condition
        }
    }
}
