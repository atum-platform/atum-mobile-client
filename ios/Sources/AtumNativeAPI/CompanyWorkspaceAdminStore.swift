import Combine
import Foundation

/// What a workspace settings write came to, for the section's notice.
public enum CompanyWorkspaceAdminOutcome<Value: Equatable & Sendable>: Equatable, Sendable {
    /// Saved; the store already holds the answer.
    case saved(Value)
    /// Not an owner or admin.
    case forbidden
    /// The settings moved elsewhere (`409`); they are being re-read.
    case conflict
    /// `404`: an older server, or the route is off.
    case unavailable
    /// Not sent, unreadable, lost or dropped; a sent policy write is re-read, never replayed.
    case failed
}

/// What the administration read said about one company, for this account.
public struct CompanyWorkspaceAdminState: Equatable, Sendable {
    public let role: CompanyWorkspaceRole
    public let policy: CompanyWorkspacePolicy
    public let authorityGeneration: Int64

    public init(role: CompanyWorkspaceRole, policy: CompanyWorkspacePolicy, authorityGeneration: Int64) {
        self.role = role
        self.policy = policy
        self.authorityGeneration = authorityGeneration
    }
}

/// A logo this phone saved, shown until the company's room catches up.
public struct CompanyWorkspaceLogoOverride: Equatable, Sendable {
    public let uri: String
    public let avatarRevision: Int64
    /// The room's original logo and any earlier saves still propagating to it.
    let replacing: Set<String?>
}

/// Team Space › Workspace settings (REQ-TEAMSPACE-WORKSPACE-LOGO-POLICY-01): the
/// channel creation policy and the company logo, per company for one account.
///
/// - Scope is `(accountID, api, generation)`: a new account, a sign-out or a
///   new client wipes every entry and bumps `generation`, so every answer
///   from the prior scope is dropped.
/// - Entries are keyed by company, so a late answer for A lands only under A.
/// - `authorityGeneration` only moves forward: an older read never overwrites
///   a newer write, and a read refusal that started before a saved write never
///   erases it.
/// - One write per company at a time. A policy conflict or lost answer re-reads
///   the administration snapshot instead of replaying the write.
@MainActor public final class CompanyWorkspaceAdminStore: ObservableObject {
    @Published public private(set) var states = [NativeID: CompanyWorkspaceAdminState]()
    @Published public private(set) var logoOverrides = [NativeID: CompanyWorkspaceLogoOverride]()
    /// Companies with a write in flight (at most one write per company).
    @Published public private(set) var mutatingCompanyIDs = Set<NativeID>()
    public private(set) var accountID: String?
    @Published public private(set) var generation: UInt64 = 0

    private var api: (any CompanyWorkspaceAdminAPI)?
    private var reads = [NativeID: Task<Void, Never>]()
    /// Bumped by every saved policy write, so a read that started before it cannot erase it.
    private var savedWrites = [NativeID: UInt64]()

    public init() {}

    // MARK: Reading

    public func state(for companyID: String?) -> CompanyWorkspaceAdminState? {
        guard accountID != nil, let id = Self.id(companyID) else { return nil }
        return states[id]
    }

    /// Nil until `/administration` answered for this company.
    public func policy(for companyID: String?) -> CompanyWorkspacePolicy? {
        state(for: companyID)?.policy
    }

    /// The policy control is drawn only for an owner or admin whose read answered.
    public func canManagePolicy(companyID: String?) -> Bool {
        state(for: companyID)?.role.canManage == true
    }

    public func isMutating(companyID: String?) -> Bool {
        guard let id = Self.id(companyID) else { return false }
        return mutatingCompanyIDs.contains(id)
    }

    /// The logo to draw: the one saved here while the room still shows the logo it
    /// replaced, else the room's own (which also wins once anyone changes it again).
    public func logoURI(for companyID: String?, roomLogoURI: String?) -> String? {
        guard accountID != nil, let id = Self.id(companyID), let saved = logoOverrides[id],
              saved.replacing.contains(roomLogoURI) else { return roomLogoURI }
        return saved.uri
    }

    /// Retire a save once the room reaches it or shows a different writer's logo.
    /// Missing rooms during a company switch are not an acknowledgement.
    public func reconcileRoomLogos(_ logos: [String: String]) {
        for (id, saved) in logoOverrides {
            guard let uri = logos[id.rawValue] else { continue }
            if uri == saved.uri || !saved.replacing.contains(uri) {
                logoOverrides[id] = nil
            }
        }
    }

    /// Company ID → logo, with every logo saved here applied by `logoURI(for:roomLogoURI:)`.
    public func logoURIs(merging roomLogos: [String: String]) -> [String: String] {
        guard accountID != nil, !logoOverrides.isEmpty else { return roomLogos }
        var merged = roomLogos
        for id in logoOverrides.keys {
            merged[id.rawValue] = logoURI(for: id.rawValue, roomLogoURI: roomLogos[id.rawValue])
        }
        return merged
    }

    /// Check the scope captured by a settings action before and after asynchronous work.
    public func isCurrent(generation: UInt64) -> Bool {
        accountID != nil && self.generation == generation
    }

    // MARK: Scope

    /// Binds the account and its client. Any change wipes every entry.
    public func bind(accountID: String?, api: (any CompanyWorkspaceAdminAPI)?) {
        let nextAPI = accountID == nil ? nil : api
        guard self.accountID != accountID || self.api !== nextAPI else { return }
        self.accountID = accountID
        self.api = nextAPI
        generation &+= 1
        for read in reads.values { read.cancel() }
        reads.removeAll()
        savedWrites.removeAll()
        if !states.isEmpty { states.removeAll() }
        if !logoOverrides.isEmpty { logoOverrides.removeAll() }
        if !mutatingCompanyIDs.isEmpty { mutatingCompanyIDs.removeAll() }
    }

    public func signOut() { bind(accountID: nil, api: nil) }

    // MARK: Administration read

    /// `GET /administration` for `companyID`, capturing the account and client
    /// before yielding. A newer read for the same company retires the older one.
    @discardableResult
    public func refresh(companyID: NativeID) -> Task<Void, Never>? {
        guard accountID != nil, let api else { return nil }
        let epoch = generation
        let writesBefore = savedWrites[companyID, default: 0]
        reads[companyID]?.cancel()
        let isCurrent: NativeDispatchGate = { [weak self] in
            self?.generation == epoch && !Task.isCancelled
        }
        let read = Task { @MainActor [weak self] in
            guard isCurrent() else { return }
            let answer: CompanyWorkspaceAdminResult<CompanyWorkspaceAdminSnapshot>?
            do {
                answer = try await api.companyWorkspaceAdministration(companyID: companyID, isCurrent: isCurrent)
            } catch {
                // Transport, cancellation or an unreadable answer: keep what is held.
                answer = nil
            }
            guard isCurrent(), let self else { return }
            self.reads[companyID] = nil
            switch answer {
            case let .success(snapshot):
                guard snapshot.companyId == companyID else { return }
                self.adopt(CompanyWorkspaceAdminState(role: snapshot.role, policy: snapshot.policy,
                                                      authorityGeneration: snapshot.authorityGeneration),
                           companyID: companyID)
            case .forbidden, .unavailable:
                // A delayed refusal must not erase a write saved meanwhile.
                if self.savedWrites[companyID, default: 0] == writesBefore, self.states[companyID] != nil {
                    self.states[companyID] = nil
                }
            case .conflict, nil:
                break
            }
        }
        reads[companyID] = read
        return read
    }

    // MARK: Policy write

    /// Owners and admins: who can create channels, against the read's
    /// `authorityGeneration`. Sent once; a conflict or a lost answer re-reads.
    public func updateChannelCreationPolicy(companyID: NativeID, policy: CompanyChannelCreationPolicy,
                                            requestID: String = CompanyWorkspaceAdminContract.newRequestID())
        async -> CompanyWorkspaceAdminOutcome<CompanyWorkspacePolicy> {
        let epoch = generation
        guard accountID != nil, let api, !mutatingCompanyIDs.contains(companyID),
              let current = states[companyID], current.role.canManage,
              let request = try? CompanyPolicyUpdateRequest(
                  requestId: requestID, policy: CompanyWorkspacePolicy(channelCreation: policy),
                  expectedAuthorityGeneration: current.authorityGeneration)
        else { return .failed }
        if current.policy == request.policy { return .saved(current.policy) }
        let isCurrent: NativeDispatchGate = { [weak self] in self?.generation == epoch }
        mutatingCompanyIDs.insert(companyID)
        let result: Result<CompanyWorkspaceAdminResult<CompanyPolicyUpdateResponse>, any Error>
        do {
            result = .success(try await api.updateCompanyWorkspacePolicy(companyID: companyID, request: request,
                                                                         isCurrent: isCurrent))
        } catch {
            result = .failure(error)
        }
        // A rebind already cleared the flag (and everything else) for its new scope.
        guard generation == epoch else { return .failed }
        mutatingCompanyIDs.remove(companyID)
        switch result {
        case let .success(.success(answer)):
            guard answer.companyId == companyID else {
                refresh(companyID: companyID)
                return .failed
            }
            savedWrites[companyID, default: 0] &+= 1
            let role = states[companyID]?.role ?? current.role
            adopt(CompanyWorkspaceAdminState(role: role, policy: answer.policy,
                                             authorityGeneration: answer.authorityGeneration),
                  companyID: companyID)
            return .saved(answer.policy)
        case .success(.forbidden):
            return .forbidden
        case .success(.unavailable):
            return .unavailable
        case .success(.conflict):
            refresh(companyID: companyID)
            return .conflict
        case .failure:
            // A lost answer may have committed: read the generation, never replay.
            refresh(companyID: companyID)
            return .failed
        }
    }

    // MARK: Logo write

    /// Owners and admins: points the company logo at an `mxc://` this phone
    /// already uploaded. `replacing` is the logo shown when the save started.
    public func setAvatar(companyID: NativeID, avatarURI: String,
                          requestID: String = CompanyWorkspaceAdminContract.newRequestID(),
                          replacing: String? = nil) async -> CompanyWorkspaceAdminOutcome<CompanyAvatarSetResponse> {
        let epoch = generation
        guard accountID != nil, let api, !mutatingCompanyIDs.contains(companyID),
              states[companyID]?.role != .member,
              let request = try? CompanyAvatarSetRequest(requestId: requestID, avatarUri: avatarURI)
        else { return .failed }
        let isCurrent: NativeDispatchGate = { [weak self] in self?.generation == epoch }
        // The room can acknowledge the previous save while this POST is in flight.
        let prior = logoOverrides[companyID]
        mutatingCompanyIDs.insert(companyID)
        let result: CompanyWorkspaceAdminResult<CompanyAvatarSetResponse>?
        do {
            result = try await api.setCompanyAvatar(companyID: companyID, request: request, isCurrent: isCurrent)
        } catch {
            result = nil
        }
        guard generation == epoch else { return .failed }
        mutatingCompanyIDs.remove(companyID)
        switch result {
        case let .success(answer):
            guard answer.companyId == companyID, answer.avatarUri == avatarURI else { return .failed }
            var pending: Set<String?> = [replacing]
            if let prior {
                guard prior.avatarRevision <= answer.avatarRevision else { return .saved(answer) }
                if prior.replacing.contains(replacing) {
                    pending.formUnion(prior.replacing)
                    pending.insert(prior.uri)
                }
            }
            logoOverrides[companyID] = CompanyWorkspaceLogoOverride(uri: answer.avatarUri,
                                                                     avatarRevision: answer.avatarRevision,
                                                                     replacing: pending)
            return .saved(answer)
        case .forbidden: return .forbidden
        case .conflict: return .conflict
        case .unavailable: return .unavailable
        case nil: return .failed
        }
    }

    // MARK: Private

    /// Stores `state` unless the held one is at a newer authority generation.
    private func adopt(_ state: CompanyWorkspaceAdminState, companyID: NativeID) {
        if let prior = states[companyID], prior.authorityGeneration > state.authorityGeneration { return }
        if states[companyID] != state { states[companyID] = state }
    }

    private static func id(_ companyID: String?) -> NativeID? {
        companyID.flatMap { try? NativeID($0) }
    }
}
