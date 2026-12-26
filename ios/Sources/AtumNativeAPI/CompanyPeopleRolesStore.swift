import Foundation
import Observation

/// Typed failures surfaced by `CompanyPeopleRolesStore`.
/// Never carries raw server bodies or credentials.
public enum CompanyPeopleRolesFailure: Error, Equatable, Sendable {
    case invalid
    case unauthenticated
    case denied
    case notFound
    case conflict(CompanyMemberDescriptionConflict)
    case tooLarge
    case rateLimited(retryAfterSeconds: Int?)
    case unavailable
    case transportUnavailable
    case invalidResponse
    case cancelled
    case unbound

    init(_ error: any Error) {
        if let failure = error as? CompanyPeopleRolesFailure {
            self = failure
            return
        }
        if let wire = error as? CompanyPeopleRolesWireError {
            switch wire {
            case .invalid: self = .invalid
            case .unauthenticated: self = .unauthenticated
            case .denied: self = .denied
            case .notFound: self = .notFound
            case let .conflict(conflict): self = .conflict(conflict)
            case .tooLarge: self = .tooLarge
            case let .rateLimited(retryAfterSeconds): self = .rateLimited(retryAfterSeconds: retryAfterSeconds)
            case .unavailable: self = .unavailable
            }
            return
        }
        if let clientError = error as? NativeDomainClientFailure {
            switch clientError {
            case .invalidRequest: self = .invalid
            case .invalidResponse, .responseTooLarge, .redirectRefused: self = .invalidResponse
            case .transportUnavailable: self = .transportUnavailable
            case .cancelled: self = .cancelled
            case .authenticationRefused: self = .unauthenticated
            case .http, .assistantName: self = .invalidResponse
            }
            return
        }
        if error is CancellationError {
            self = .cancelled
            return
        }
        if error is ContractViolation || error is CompanyPeopleRolesTextError {
            self = .invalid
            return
        }
        self = .transportUnavailable
    }
}

/// Account- and company-scoped authoritative store for Team Space `company-people-roles` v1.
///
/// Key invariants:
/// - Strictly fenced by `(owner, activeCompanyID, generation)`: switching account,
///   signing out, or switching/leaving a Team Space immediately wipes the prior cache
///   and discards any late in-flight responses.
/// - `hasConfirmedAvailability` is set ONLY from decoded service answers (`200` or
///   `CompanyPeopleRolesWireError` other than `.notFound`), NEVER from
///   `NativeDomainClientFailure`, and is cleared on `bind`/`selectCompany`/`signOut`/`404`.
/// - `hasCompleteSnapshot` is set ONLY by full `GET people-roles` adoption; a single-member
///   `PATCH` or `409 conflict` never publishes `.loaded` without a complete snapshot.
/// - Monotonic per-member `descriptionRevision` guard: late `PATCH`, `409 conflict`, or
///   `GET` responses never rewind a member's `descriptionRevision`.
/// - Error-as-empty prohibition: transient `503`/transport failures preserve the loaded
///   snapshot with `isStale = true` and `lastError`; `404 not_found` enters `.unavailable`
///   cleanly with `lastError = nil`.
@available(macOS 14.0, *)
@MainActor @Observable public final class CompanyPeopleRolesStore {
    public enum State: Equatable, Sendable {
        case idle
        case loading
        case loaded(companyId: NativeID,
                    viewer: CompanyPeopleRolesViewer,
                    snapshotDigest: String,
                    people: [CompanyPersonRoleEntry])
        case unavailable
        case failed(CompanyPeopleRolesFailure)
    }

    @ObservationIgnored public var onChange: (@MainActor (State) -> Void)?

    /// The app's own fence, checked with the store's generation before every
    /// dispatch (as the request's `NativeDispatchGate`) and before adopting
    /// every answer: true while `(owner, companyID)` is still the app's live
    /// account and open company, and that company is not being left. It
    /// closes the gap between the app changing its open company (room
    /// routing, a leave) and the store being re-bound to it.
    @ObservationIgnored public var externalScopeCheck: (@MainActor (_ owner: String, _ companyID: NativeID) -> Bool)?

    public private(set) var owner: String?
    public private(set) var activeCompanyID: NativeID?
    public private(set) var state: State = .idle
    public private(set) var viewer: CompanyPeopleRolesViewer?
    public private(set) var snapshotDigest: String?
    public private(set) var people: [CompanyPersonRoleEntry] = []
    public private(set) var hasCompleteSnapshot: Bool = false
    public private(set) var isStale: Bool = false
    public private(set) var lastError: CompanyPeopleRolesFailure?
    public private(set) var hasConfirmedAvailability: Bool = false
    /// A description save was refused with `403 denied` (the viewer was
    /// demoted or removed): editing stops at once, before the re-read of the
    /// viewer's role lands. Cleared by a complete snapshot or a wipe.
    public private(set) var writePermissionRevoked: Bool = false
    /// A full GET for the active company returned `403 denied` (the viewer is
    /// no longer an active member). Stays true across subsequent retries
    /// (`.loading` or transient failures) so cached legacy roster UI stays
    /// closed until a fresh authoritative `200` succeeds or the scope wipes.
    public private(set) var membershipDenied: Bool = false

    @ObservationIgnored private var api: (any CompanyPeopleRolesAPI)?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var refreshNonce: UInt64 = 0
    private var peopleByMemberRef: [String: CompanyPersonRoleEntry] = [:]
    private var descriptionRevisionFence: [String: Int] = [:]
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    public init() {}

    /// True iff a complete snapshot is loaded and the viewer's server-authorized
    /// Team Space membership role is `.owner` or `.admin`.
    public var viewerCanEditDescriptions: Bool {
        guard hasCompleteSnapshot, !writePermissionRevoked, let viewer else { return false }
        return viewer.role == .owner || viewer.role == .admin
    }

    /// Canonical lookup by opaque 43-character company-scoped `memberRef`.
    public func person(memberRef: String) -> CompanyPersonRoleEntry? {
        peopleByMemberRef[memberRef]
    }

    /// Highest authoritative `descriptionRevision` observed for `memberRef` in the
    /// current `(owner, activeCompanyID, generation)` scope.
    public func descriptionRevision(for memberRef: String) -> Int? {
        descriptionRevisionFence[memberRef]
    }

    /// Convenience lookup for whether `memberRef` is listed as lead of `channelId`
    /// in the current authoritative snapshot.
    public func isChannelLead(memberRef: String, channelId: NativeID) -> Bool {
        peopleByMemberRef[memberRef]?.channelLeadOf.contains { $0.channelId == channelId } ?? false
    }

    /// Bind an account before selecting a Team Space or reading/mutating data.
    /// Switching accounts or signing out (`owner == nil`) wipes all cached state,
    /// clears `activeCompanyID`, resets `hasConfirmedAvailability`, and advances
    /// `generation` so `A -> nil -> A` fences prior in-flight work.
    public func bind(owner: String?) {
        guard self.owner != owner else { return }
        generation &+= 1
        refreshNonce &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        api = nil
        self.owner = owner
        activeCompanyID = nil
        clearCache(nextState: .idle, error: nil)
    }

    /// Convenience to bind an account and attach its API client in one call.
    public func bind(owner: String?, api: (any CompanyPeopleRolesAPI)?) {
        if self.owner != owner {
            bind(owner: owner)
        }
        if owner != nil {
            setAPI(api)
        }
    }

    /// Replace the API transport (e.g. on bearer client rotation for the same account).
    /// Retires any in-flight refresh while preserving the current company's cache.
    public func setAPI(_ api: (any CompanyPeopleRolesAPI)?) {
        generation &+= 1
        refreshNonce &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        self.api = owner == nil ? nil : api
        if state == .loading {
            isStale = !descriptionRevisionFence.isEmpty
            setState(.idle)
        }
    }

    /// Switch or clear the active Team Space. Immediately wipes the prior company's
    /// cache, resets `hasConfirmedAvailability`, and advances `generation` so any
    /// late in-flight responses for the prior company are discarded.
    public func selectCompany(_ companyID: NativeID?) {
        let resolved: NativeID? = owner == nil ? nil : companyID
        guard activeCompanyID != resolved else { return }
        generation &+= 1
        refreshNonce &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        activeCompanyID = resolved
        clearCache(nextState: .idle, error: nil)
    }

    /// Convenience for leaving or closing the active Team Space.
    public func leaveCompany() {
        selectCompany(nil)
    }

    /// Explicit sign-out: wipes state, clears company, and fences all prior requests.
    public func signOut() {
        bind(owner: nil)
    }

    /// Refreshes the full Team Space people & roles snapshot from
    /// `GET /api/matrix/v1/companies/{companyId}/people-roles`.
    /// Never blanks previously loaded people on transient errors.
    public func refresh() async {
        guard let expectedOwner = owner,
              let expectedCompanyID = activeCompanyID,
              let currentAPI = api,
              externalScopeCheck?(expectedOwner, expectedCompanyID) ?? true else { return }
        if let existingTask = refreshTask {
            await existingTask.value
            return
        }
        let epoch = generation
        let readNonce = refreshNonce
        let scopeGate: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.isCurrentScope(owner: expectedOwner, companyID: expectedCompanyID, epoch: epoch)
                && self.refreshNonce == readNonce
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.generation == epoch, self.refreshNonce == readNonce {
                    self.refreshTask = nil
                    // Fenced off by the app's scope check mid-read: never stay loading.
                    if self.state == .loading { self.setState(.idle) }
                }
            }
            guard scopeGate(), !Task.isCancelled else { return }
            do {
                let response = try await currentAPI.companyPeopleRoles(companyID: expectedCompanyID,
                                                                       isCurrent: scopeGate)
                guard scopeGate(), !Task.isCancelled else { return }
                guard response.companyId == expectedCompanyID else {
                    throw NativeDomainClientFailure.invalidResponse
                }
                self.hasConfirmedAvailability = true

                if self.hasRewoundMember(in: response) {
                    if !self.hasCompleteSnapshot {
                        let retry = try await currentAPI.companyPeopleRoles(companyID: expectedCompanyID,
                                                                            isCurrent: scopeGate)
                        guard scopeGate(), !Task.isCancelled else { return }
                        guard retry.companyId == expectedCompanyID else {
                            throw NativeDomainClientFailure.invalidResponse
                        }
                        if self.hasRewoundMember(in: retry) {
                            self.isStale = true
                            self.lastError = .unavailable
                            self.setState(.failed(.unavailable))
                            return
                        }
                        self.adoptSnapshot(retry)
                        return
                    }
                    self.isStale = true
                    return
                }

                self.adoptSnapshot(response)
            } catch {
                guard scopeGate(), !Task.isCancelled else { return }
                let failure = CompanyPeopleRolesFailure(error)
                self.noteAnswer(from: error)
                if failure == .notFound {
                    self.clearCache(nextState: .unavailable, error: nil)
                } else if failure == .denied {
                    // Definitive membership denial: clear previously authorized roster,
                    // viewer role, and edit permission while retaining confirmation that
                    // the service answered and keeping membershipDenied latched across
                    // any subsequent retry until a fresh 200 succeeds or scope clears.
                    self.clearSnapshot(nextState: .failed(.denied), error: .denied, membershipDenied: true)
                } else if self.hasCompleteSnapshot,
                          let existingViewer = self.viewer,
                          let existingDigest = self.snapshotDigest {
                    self.isStale = true
                    self.lastError = failure
                    self.setState(.loaded(companyId: expectedCompanyID,
                                          viewer: existingViewer,
                                          snapshotDigest: existingDigest,
                                          people: self.people))
                } else {
                    // Preserve any partial per-member revision fence (and any latched
                    // membershipDenied state) on first-load failure and exit `.loading`.
                    self.people = []
                    self.peopleByMemberRef = [:]
                    self.viewer = nil
                    self.snapshotDigest = nil
                    self.hasCompleteSnapshot = false
                    self.isStale = !self.descriptionRevisionFence.isEmpty
                    self.lastError = failure
                    self.setState(.failed(failure))
                }
            }
        }
        // Register the task before invoking observers so a synchronous `setAPI`,
        // `selectCompany`, or `bind` inside `onChange(.loading)` cancels and clears it.
        refreshTask = task
        if !hasCompleteSnapshot {
            isStale = false
            lastError = nil
            setState(.loading)
        }
        await task.value
    }

    /// Updates a member's descriptive fields (`title` and/or `reportsTo`) via
    /// `PATCH /api/matrix/v1/companies/{companyId}/people/{memberRef}/description`.
    /// Adopts authoritative `200` and matching `409 conflict(scope: .description, current)`
    /// subject to monotonic `descriptionRevision` ordering.
    @discardableResult
    public func updateDescription(
        memberRef: String,
        expectedRevision: Int? = nil,
        title: CompanyMemberTitlePatch = .unchanged,
        reportsTo: CompanyMemberReportsToPatch = .unchanged
    ) async throws -> CompanyMemberDescription {
        guard let expectedOwner = owner,
              let expectedCompanyID = activeCompanyID,
              let currentAPI = api else {
            throw CompanyPeopleRolesFailure.unbound
        }
        let validatedMemberRef: String
        do {
            validatedMemberRef = try CompanyPeopleRolesContract.validateMemberRef(memberRef)
        } catch {
            throw CompanyPeopleRolesFailure.invalid
        }
        guard let revision = expectedRevision ?? peopleByMemberRef[validatedMemberRef]?.descriptionRevision else {
            throw CompanyPeopleRolesFailure.invalid
        }
        let request: CompanyMemberDescriptionPatchRequest
        do {
            request = try CompanyMemberDescriptionPatchRequest(expectedRevision: revision,
                                                               title: title,
                                                               reportsTo: reportsTo)
        } catch {
            throw CompanyPeopleRolesFailure.invalid
        }

        let epoch = generation
        let scopeGate: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.isCurrentScope(owner: expectedOwner, companyID: expectedCompanyID, epoch: epoch)
        }
        guard scopeGate() else { throw CompanyPeopleRolesFailure.cancelled }
        do {
            let response = try await currentAPI.updateCompanyMemberDescription(companyID: expectedCompanyID,
                                                                               memberRef: validatedMemberRef,
                                                                               request,
                                                                               isCurrent: scopeGate)
            guard scopeGate(), !Task.isCancelled else {
                throw CompanyPeopleRolesFailure.cancelled
            }
            guard response.companyId == expectedCompanyID,
                  response.description.memberRef == validatedMemberRef else {
                lastError = .invalidResponse
                throw CompanyPeopleRolesFailure.invalidResponse
            }
            adoptMemberDescription(response.description, clearError: true)
            return response.description
        } catch {
            guard scopeGate(), !Task.isCancelled else {
                throw CompanyPeopleRolesFailure.cancelled
            }
            let failure = CompanyPeopleRolesFailure(error)
            if case let .conflict(conflict) = failure {
                guard conflict.current.memberRef == validatedMemberRef else {
                    lastError = .invalidResponse
                    throw CompanyPeopleRolesFailure.invalidResponse
                }
                noteAnswer(from: error)
                adoptMemberDescription(conflict.current, clearError: false)
                lastError = failure
                throw failure
            }
            noteAnswer(from: error)
            if (failure == .notFound || failure == .denied), hasCompleteSnapshot {
                isStale = true
            }
            lastError = failure
            if failure == .denied {
                // Demoted or removed: no more edits from this snapshot, cancel and
                // fence any pre-denial GET already in flight so it cannot restore
                // stale admin permissions, and start a fresh post-denial role read.
                writePermissionRevoked = true
                refreshAfterAccessChange()
            }
            throw failure
        }
    }

    // MARK: - Authoritative State Adoption

    private func isCurrentScope(owner expectedOwner: String,
                                companyID expectedCompanyID: NativeID,
                                epoch: UInt64) -> Bool {
        generation == epoch && owner == expectedOwner && activeCompanyID == expectedCompanyID
            && (externalScopeCheck?(expectedOwner, expectedCompanyID) ?? true)
    }

    /// A saved role change, transfer or denied edit needs a GET started after
    /// the write. Joining an earlier GET can restore the previous permissions.
    @discardableResult
    public func refreshAfterAccessChange() -> Task<Void, Never> {
        refreshNonce &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        let epoch = generation, nonce = refreshNonce
        return Task { @MainActor [weak self] in
            guard let self, self.generation == epoch, self.refreshNonce == nonce else { return }
            await self.refresh()
        }
    }

    private func hasRewoundMember(in response: CompanyPeopleRolesResponse) -> Bool {
        response.people.contains { entry in
            if let fenced = descriptionRevisionFence[entry.memberRef] {
                return entry.descriptionRevision < fenced
            }
            return false
        }
    }

    private func adoptSnapshot(_ response: CompanyPeopleRolesResponse) {
        hasConfirmedAvailability = true
        viewer = response.viewer
        snapshotDigest = response.snapshotDigest
        people = response.people
        peopleByMemberRef.removeAll(keepingCapacity: true)
        var nextFence: [String: Int] = [:]
        nextFence.reserveCapacity(response.people.count)
        for entry in response.people {
            peopleByMemberRef[entry.memberRef] = entry
            let previous = descriptionRevisionFence[entry.memberRef] ?? 0
            nextFence[entry.memberRef] = max(previous, entry.descriptionRevision)
        }
        descriptionRevisionFence = nextFence
        hasCompleteSnapshot = true
        writePermissionRevoked = false
        membershipDenied = false
        isStale = false
        lastError = nil
        setState(.loaded(companyId: response.companyId,
                         viewer: response.viewer,
                         snapshotDigest: response.snapshotDigest,
                         people: response.people))
    }

    private func adoptMemberDescription(_ description: CompanyMemberDescription, clearError: Bool) {
        hasConfirmedAvailability = true
        let memberRef = description.memberRef
        if let fencedRevision = descriptionRevisionFence[memberRef],
           description.descriptionRevision < fencedRevision {
            return
        }
        if let existing = peopleByMemberRef[memberRef],
           description.descriptionRevision < existing.descriptionRevision {
            return
        }
        descriptionRevisionFence[memberRef] = description.descriptionRevision
        if clearError { lastError = nil }

        guard hasCompleteSnapshot,
              let companyID = activeCompanyID,
              let viewer,
              let snapshotDigest else {
            // Never publish `.loaded` from a single-member PATCH or conflict
            // without a complete GET snapshot.
            isStale = true
            return
        }

        if let index = people.firstIndex(where: { $0.memberRef == memberRef }) {
            let updated = people[index].applying(description)
            people[index] = updated
            peopleByMemberRef[memberRef] = updated
            setState(.loaded(companyId: companyID,
                             viewer: viewer,
                             snapshotDigest: snapshotDigest,
                             people: people))
        } else {
            isStale = true
        }
    }

    /// Records that a failed request came from the `company-people-roles` service itself.
    /// Only decoded `CompanyPeopleRolesWireError` answers other than `.notFound` confirm
    /// availability; `NativeDomainClientFailure` (including `.authenticationRefused`,
    /// `.transportUnavailable`, `.cancelled`, `.invalidResponse`) never confirms availability.
    private func noteAnswer(from error: any Error) {
        guard let wireError = error as? CompanyPeopleRolesWireError else { return }
        switch wireError {
        case .notFound:
            return
        case .invalid, .unauthenticated, .denied, .conflict, .tooLarge, .rateLimited, .unavailable:
            hasConfirmedAvailability = true
        }
    }

    private func clearCache(nextState: State, error: CompanyPeopleRolesFailure?) {
        hasConfirmedAvailability = false
        clearSnapshot(nextState: nextState, error: error, membershipDenied: false)
    }

    private func clearSnapshot(nextState: State, error: CompanyPeopleRolesFailure?, membershipDenied: Bool = false) {
        viewer = nil
        snapshotDigest = nil
        people = []
        peopleByMemberRef = [:]
        descriptionRevisionFence = [:]
        hasCompleteSnapshot = false
        writePermissionRevoked = false
        self.membershipDenied = membershipDenied
        isStale = false
        lastError = error
        setState(nextState)
    }

    private func setState(_ nextState: State) {
        state = nextState
        onChange?(nextState)
    }
}
