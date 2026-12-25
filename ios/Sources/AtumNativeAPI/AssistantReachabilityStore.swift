import Foundation
import Observation

/// Typed failures surfaced by `AssistantReachabilityStore`.
/// Never carries raw server bodies, MXIDs, IDs, or credentials in descriptions.
public enum AssistantReachabilityFailure: Error, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    case invalid
    case validation(AssistantAccessPolicyValidationError)
    case unauthenticated
    case disabled
    case denied
    case publicDiscoveryUnavailable
    case publicAgentUnavailable
    case friendsOnly
    case notFound
    case conflict
    case fundingRequired
    case strangerFundingRequired
    case assistantNotReady
    case paymentSelectionRequired
    case budgetBelowAllocated(allocatedMicroUsd: Int64?)
    case contactsBudgetExhausted(retryAfterSeconds: Int?)
    case publicAgentVisitorCap(retryAfterSeconds: Int?)
    case rateLimited(retryAfterSeconds: Int?)
    case unavailable
    case transportUnavailable
    case invalidResponse
    case cancelled
    case unbound
    case mutationInFlight

    public var description: String {
        switch self {
        case .invalid: return "AssistantReachabilityFailure.invalid"
        case .validation: return "AssistantReachabilityFailure.validation"
        case .unauthenticated: return "AssistantReachabilityFailure.unauthenticated"
        case .disabled: return "AssistantReachabilityFailure.disabled"
        case .denied: return "AssistantReachabilityFailure.denied"
        case .publicDiscoveryUnavailable: return "AssistantReachabilityFailure.publicDiscoveryUnavailable"
        case .publicAgentUnavailable: return "AssistantReachabilityFailure.publicAgentUnavailable"
        case .friendsOnly: return "AssistantReachabilityFailure.friendsOnly"
        case .notFound: return "AssistantReachabilityFailure.notFound"
        case .conflict: return "AssistantReachabilityFailure.conflict"
        case .fundingRequired: return "AssistantReachabilityFailure.fundingRequired"
        case .strangerFundingRequired: return "AssistantReachabilityFailure.strangerFundingRequired"
        case .assistantNotReady: return "AssistantReachabilityFailure.assistantNotReady"
        case .paymentSelectionRequired: return "AssistantReachabilityFailure.paymentSelectionRequired"
        case .budgetBelowAllocated: return "AssistantReachabilityFailure.budgetBelowAllocated"
        case .contactsBudgetExhausted: return "AssistantReachabilityFailure.contactsBudgetExhausted"
        case .publicAgentVisitorCap: return "AssistantReachabilityFailure.publicAgentVisitorCap"
        case .rateLimited: return "AssistantReachabilityFailure.rateLimited"
        case .unavailable: return "AssistantReachabilityFailure.unavailable"
        case .transportUnavailable: return "AssistantReachabilityFailure.transportUnavailable"
        case .invalidResponse: return "AssistantReachabilityFailure.invalidResponse"
        case .cancelled: return "AssistantReachabilityFailure.cancelled"
        case .unbound: return "AssistantReachabilityFailure.unbound"
        case .mutationInFlight: return "AssistantReachabilityFailure.mutationInFlight"
        }
    }

    public var debugDescription: String { description }

    init(_ error: any Error) {
        if let failure = error as? AssistantReachabilityFailure {
            self = failure
            return
        }
        if let validation = error as? AssistantAccessPolicyValidationError {
            self = .validation(validation)
            return
        }
        if let wire = error as? AssistantReachabilityWireError {
            switch wire {
            case .invalid: self = .invalid
            case .unauthenticated: self = .unauthenticated
            case .disabled: self = .disabled
            case .denied: self = .denied
            case .publicDiscoveryUnavailable: self = .publicDiscoveryUnavailable
            case .publicAgentUnavailable: self = .publicAgentUnavailable
            case .friendsOnly: self = .friendsOnly
            case .notFound: self = .notFound
            case .conflict: self = .conflict
            case .fundingRequired: self = .fundingRequired
            case .strangerFundingRequired: self = .strangerFundingRequired
            case .assistantNotReady: self = .assistantNotReady
            case .paymentSelectionRequired: self = .paymentSelectionRequired
            case let .budgetBelowAllocated(allocated): self = .budgetBelowAllocated(allocatedMicroUsd: allocated)
            case let .contactsBudgetExhausted(retry): self = .contactsBudgetExhausted(retryAfterSeconds: retry)
            case let .publicAgentVisitorCap(retry): self = .publicAgentVisitorCap(retryAfterSeconds: retry)
            case let .rateLimited(retry): self = .rateLimited(retryAfterSeconds: retry)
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
        if error is CancellationError || error is NativeDispatchBlocked {
            self = .cancelled
            return
        }
        if error is ContractViolation {
            self = .invalid
            return
        }
        self = .transportUnavailable
    }
}

/// App Review 1.2 report categories for stranger / outside-visitor chats.
public enum AssistantSafetyReportReason: String, CaseIterable, Equatable, Hashable, Sendable {
    case spam
    case harassment
    case impersonation
    case other
}

/// App Review 1.2 safety actions available from a stranger / visitor chat.
public enum AssistantStrangerSafetyAction: Equatable, Hashable, Sendable {
    case blockOnly
    case reportOnly
    case reportAndLeave
    case reportBlockAndLeave
    case leaveOnly
}

/// Result of coordinating a safety action (report, optional server block, optional room leave).
public struct AssistantSafetyActionResult: Equatable, Sendable {
    public let reported: Bool
    public let blocked: Bool
    public let leftRoom: Bool

    public init(reported: Bool, blocked: Bool, leftRoom: Bool) {
        self.reported = reported
        self.blocked = blocked
        self.leftRoom = leftRoom
    }
}

/// App-shell seam for submitting abuse reports and leaving Matrix rooms without
/// coupling `AtumNativeAPI` to the Matrix SDK.
@MainActor public protocol AssistantSafetyActionHandler {
    func submitStrangerReport(roomID: String, visitorMxid: String, reason: AssistantSafetyReportReason) async throws
    func leaveStrangerRoom(roomID: String) async throws
}

/// Per-assistant authoritative store for:
/// - Access policy & contact reachability (`GET`/`PUT .../access-policy`)
/// - Blocked contacts (`GET .../contacts/blocks`, `POST .../contacts/block|unblock`)
/// - Outside visitors / strangers queue (`GET .../strangers`, `POST .../strangers/{id}/approve|block|unblock`)
/// - App Review 1.2 safety action coordination (report, block, leave)
///
/// Key invariants:
/// - Fenced by `(owner, assistantID)` + monotonic `generation`: switching
///   accounts or assistants immediately clears all cached state, cancels active
///   reads, and discards every late in-flight read or mutation response.
/// - Fail-closed feature detection: `404` and `403 denied` on feature reads
///   enter `.disabled`, and `503` without a prior snapshot enters `.unavailable`.
///   A failed read NEVER fakes an enabled or "off" state, and never wipes an
///   already-loaded snapshot (instead setting `isStale = true`).
/// - Single-flight mutation guards prevent overlapping policy saves, overlapping
///   block/unblock mutations on the same MXID, and overlapping actions on the
///   same stranger session.
@available(macOS 14.0, *)
@MainActor @Observable public final class AssistantReachabilityStore {
    public enum PolicyState: Equatable, Sendable {
        case idle
        case loading
        case loaded(AssistantAccessPolicy)
        case disabled
        case unavailable
        case failed(AssistantReachabilityFailure)
    }

    public enum ContactBlocksState: Equatable, Sendable {
        case idle
        case loading
        case loaded([AssistantContactBlockEntry])
        case disabled
        case unavailable
        case failed(AssistantReachabilityFailure)
    }

    public enum StrangersState: Equatable, Sendable {
        case idle
        case loading
        case loaded(AssistantStrangersListResponse)
        case disabled
        case unavailable
        case failed(AssistantReachabilityFailure)
    }

    public private(set) var owner: String?
    public private(set) var assistantID: NativeID?

    public private(set) var policyState: PolicyState = .idle
    public private(set) var policy: AssistantAccessPolicy?
    public private(set) var isPolicyStale: Bool = false
    public private(set) var isSavingPolicy: Bool = false
    public private(set) var lastPolicyError: AssistantReachabilityFailure?

    public private(set) var contactBlocksState: ContactBlocksState = .idle
    public private(set) var contactBlocks: [AssistantContactBlockEntry] = []
    public private(set) var isContactBlocksStale: Bool = false
    public private(set) var inFlightContactMXIDs: Set<String> = []
    public private(set) var lastContactBlocksError: AssistantReachabilityFailure?

    public private(set) var strangersState: StrangersState = .idle
    public private(set) var strangersSnapshot: AssistantStrangersListResponse?
    public private(set) var isStrangersStale: Bool = false
    public private(set) var inFlightStrangerSessionIDs: Set<NativeID> = []
    public private(set) var lastStrangersError: AssistantReachabilityFailure?

    public private(set) var inFlightSafetyRoomIDs: Set<String> = []
    public private(set) var lastSafetyActionError: AssistantReachabilityFailure?

    @ObservationIgnored private var api: (any AssistantReachabilityAPI)?
    @ObservationIgnored private var safetyHandler: (any AssistantSafetyActionHandler)?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var safetyVisitors = Set<String>()
    // A successful block has no principal or timestamp. Keep its effect until
    // the next canonical list arrives, including when that read is offline.
    private var confirmedBlocks = [String: Bool]()
    // The blocked section can change while the historical session stays blocked.
    private var newlyBlockedVisitors = Set<String>()

    private func dispatchGate(_ epoch: UInt64) -> NativeDispatchGate {
        { [weak self] in self?.generation == epoch && !Task.isCancelled }
    }

    private func retireMutations() {
        isSavingPolicy = false
        inFlightContactMXIDs.removeAll()
        inFlightStrangerSessionIDs.removeAll()
        inFlightSafetyRoomIDs.removeAll()
        safetyVisitors.removeAll()
    }

    @ObservationIgnored private var policyRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var contactBlocksRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var strangersRefreshTask: Task<Void, Never>?

    public init() {}

    /// Attach or replace the App Review 1.2 report/leave handler.
    public func setSafetyHandler(_ handler: (any AssistantSafetyActionHandler)?) {
        safetyHandler = handler
    }

    /// Bind the store to a specific `(owner, assistantID)` pair. Switching either
    /// wipes all cached state, cancels in-flight reads, and advances `generation`
    /// so no late response from a previous account or assistant can leak in.
    public func bind(owner: String?, assistantID: NativeID?, api: (any AssistantReachabilityAPI)? = nil) {
        let contextChanged = self.owner != owner || self.assistantID != assistantID
        if contextChanged {
            generation &+= 1
            cancelAllRefreshTasks()
            self.owner = owner
            self.assistantID = owner == nil ? nil : assistantID
            self.api = (owner != nil && assistantID != nil) ? api : nil
            clearAllState()
            return
        }
        if owner != nil, assistantID != nil, let api {
            setAPI(api)
        }
    }

    /// Replace the API transport for the current `(owner, assistantID)` without
    /// wiping cached snapshots, while retiring in-flight reads.
    public func setAPI(_ api: (any AssistantReachabilityAPI)?) {
        generation &+= 1
        cancelAllRefreshTasks()
        retireMutations()
        isPolicyStale = policy != nil
        isContactBlocksStale = true
        isStrangersStale = strangersSnapshot != nil
        self.api = (owner != nil && assistantID != nil) ? api : nil
        if case .loading = policyState {
            isPolicyStale = policy != nil
            policyState = policy.map { .loaded($0) } ?? .idle
        }
        if case .loading = contactBlocksState {
            isContactBlocksStale = !contactBlocks.isEmpty
            contactBlocksState = .idle
        }
        if case .loading = strangersState {
            isStrangersStale = strangersSnapshot != nil
            strangersState = strangersSnapshot.map { .loaded($0) } ?? .idle
        }
    }

    /// Explicit sign-out: wipes all state and fences prior in-flight work.
    public func signOut() {
        bind(owner: nil, assistantID: nil, api: nil)
    }

    // MARK: - Queries

    public func isContactBlocked(mxid: String) -> Bool {
        confirmedBlocks[mxid] != nil || contactBlocks.contains { $0.visitorMxid == mxid }
    }

    public func isContactBlockedAllAssistants(mxid: String) -> Bool {
        confirmedBlocks[mxid] == true || contactBlocks.contains { $0.visitorMxid == mxid && $0.blockAllAssistants }
    }

    public func strangerSession(id: NativeID) -> AssistantStrangerSession? {
        strangersSnapshot?.sessions.first { $0.id == id }
    }

    // MARK: - Refresh (Reads)

    public func refreshAll() async {
        let epoch = generation
        await refreshPolicy()
        guard generation == epoch, !Task.isCancelled, policy != nil else { return }
        await refreshContactBlocks()
        guard generation == epoch, !Task.isCancelled else { return }
        await refreshStrangers()
    }

    /// Reads `GET /api/matrix/v1/agents/{assistantId}/access-policy`.
    /// Never blanks an already-loaded policy on transient errors; enters
    /// `.disabled` on `404`/`403` and `.unavailable` on `503` without prior data.
    public func refreshPolicy() async {
        guard let boundOwner = owner, let boundAssistant = assistantID, let currentAPI = api else { return }
        if let existingTask = policyRefreshTask {
            await existingTask.value
            return
        }
        let epoch = generation
        if policy == nil {
            isPolicyStale = false
            lastPolicyError = nil
            policyState = .loading
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.generation == epoch, !Task.isCancelled {
                    self.policyRefreshTask = nil
                }
            }
            do {
                let fetched = try await currentAPI.readAssistantAccessPolicy(assistantID: boundAssistant)
                guard self.isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                      !Task.isCancelled else { return }
                // Never rewind past a newer authoritative revision adopted while this GET was in flight.
                if let existing = self.policy, fetched.revision < existing.revision {
                    return
                }
                self.policy = fetched
                self.isPolicyStale = false
                self.lastPolicyError = nil
                self.policyState = .loaded(fetched)
            } catch {
                guard self.isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                      !Task.isCancelled else { return }
                let failure = AssistantReachabilityFailure(error)
                self.applyPolicyReadFailure(failure)
            }
        }
        policyRefreshTask = task
        await task.value
    }

    /// Reads `GET /api/matrix/v1/agents/{assistantId}/contacts/blocks`.
    public func refreshContactBlocks() async {
        guard let boundOwner = owner, let boundAssistant = assistantID, let currentAPI = api else { return }
        if let existingTask = contactBlocksRefreshTask {
            await existingTask.value
            return
        }
        let epoch = generation
        let hadLoaded: Bool
        if case .loaded = contactBlocksState { hadLoaded = true } else { hadLoaded = false }
        if !hadLoaded {
            isContactBlocksStale = false
            lastContactBlocksError = nil
            contactBlocksState = .loading
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.generation == epoch, !Task.isCancelled {
                    self.contactBlocksRefreshTask = nil
                }
            }
            do {
                let fetched = try await currentAPI.listAssistantContactBlocks(assistantID: boundAssistant)
                guard self.isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                      !Task.isCancelled else { return }
                self.confirmedBlocks.removeAll()
                self.contactBlocks = fetched.blocks
                self.isContactBlocksStale = false
                self.lastContactBlocksError = nil
                self.contactBlocksState = .loaded(fetched.blocks)
            } catch {
                guard self.isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                      !Task.isCancelled else { return }
                let failure = AssistantReachabilityFailure(error)
                self.applyContactBlocksReadFailure(failure, hadLoaded: hadLoaded)
            }
        }
        contactBlocksRefreshTask = task
        await task.value
    }

    /// Reads `GET /api/matrix/v1/agents/{assistantId}/strangers`.
    public func refreshStrangers() async {
        guard let boundOwner = owner, let boundAssistant = assistantID, let currentAPI = api else { return }
        if let existingTask = strangersRefreshTask {
            await existingTask.value
            return
        }
        let epoch = generation
        if strangersSnapshot == nil {
            isStrangersStale = false
            lastStrangersError = nil
            strangersState = .loading
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.generation == epoch, !Task.isCancelled {
                    self.strangersRefreshTask = nil
                }
            }
            do {
                let fetched = try await currentAPI.listAssistantStrangers(assistantID: boundAssistant)
                guard self.isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                      !Task.isCancelled else { return }
                self.newlyBlockedVisitors.removeAll()
                self.strangersSnapshot = fetched
                self.isStrangersStale = false
                self.lastStrangersError = nil
                self.strangersState = .loaded(fetched)
            } catch {
                guard self.isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                      !Task.isCancelled else { return }
                let failure = AssistantReachabilityFailure(error)
                self.applyStrangersReadFailure(failure)
            }
        }
        strangersRefreshTask = task
        await task.value
    }

    // MARK: - Access Policy Validation & Writes

    /// Validates a prospective monthly ceiling / reach update against both
    /// contract bounds and the current month's already-allocated amount.
    public func validatePolicyDraft(_ request: AssistantAccessPolicyUpdateRequest) throws {
        if let budget = request.contactsMonthlyBudgetMicroUsd,
           let current = policy,
           current.contactsReachSupported,
           budget < current.contactsAllocatedMicroUsd {
            throw AssistantReachabilityFailure.validation(
                .contactsBudgetBelowAllocated(allocatedMicroUsd: current.contactsAllocatedMicroUsd)
            )
        }
    }

    /// Sends `PUT /api/matrix/v1/agents/{assistantId}/access-policy` under single-flight
    /// protection and generation fencing.
    @discardableResult
    public func updatePolicy(_ request: AssistantAccessPolicyUpdateRequest) async throws -> AssistantAccessPolicy {
        guard let boundOwner = owner, let boundAssistant = assistantID, let currentAPI = api else {
            throw AssistantReachabilityFailure.unbound
        }
        guard !isSavingPolicy else {
            throw AssistantReachabilityFailure.mutationInFlight
        }
        try validatePolicyDraft(request)

        let epoch = generation
        isSavingPolicy = true
        defer {
            if self.generation == epoch {
                self.isSavingPolicy = false
            }
        }
        do {
            let updated = try await currentAPI.updateAssistantAccessPolicy(assistantID: boundAssistant, request, isCurrent: dispatchGate(epoch))
            guard isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                  !Task.isCancelled else {
                throw AssistantReachabilityFailure.cancelled
            }
            if let existing = policy, updated.revision < existing.revision {
                return existing
            }
            policy = updated
            isPolicyStale = false
            lastPolicyError = nil
            policyState = .loaded(updated)
            return updated
        } catch {
            guard isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                  !Task.isCancelled else {
                throw AssistantReachabilityFailure.cancelled
            }
            let failure = AssistantReachabilityFailure(error)
            lastPolicyError = failure
            if failure == .conflict {
                isPolicyStale = true
            } else if failure == .disabled || failure == .denied || failure == .notFound {
                applyPolicyReadFailure(.disabled)
            }
            throw failure
        }
    }

    /// High-level helper to toggle contact reachability and/or edit OD-6 ceilings
    /// using the currently loaded policy revision.
    @discardableResult
    public func setContactsReach(
        enabled: Bool,
        contactMonthlyMicroUsd: Int64? = nil,
        contactsMonthlyBudgetMicroUsd: Int64? = nil
    ) async throws -> AssistantAccessPolicy {
        guard let current = policy else {
            throw AssistantReachabilityFailure.invalid
        }
        guard current.contactsReachSupported else {
            throw AssistantReachabilityFailure.disabled
        }
        let targetMode: AssistantAudienceMode = (enabled && current.audienceMode == .onlyMe)
            ? .friends
            : current.audienceMode
        let effectiveCap = contactMonthlyMicroUsd ?? (
            current.contactMonthlyMicroUsd > 0
                ? current.contactMonthlyMicroUsd
                : AssistantReachabilityContract.defaultContactMonthlyMicroUsd
        )
        let effectiveBudget = contactsMonthlyBudgetMicroUsd ?? (
            current.contactsMonthlyBudgetMicroUsd > 0
                ? current.contactsMonthlyBudgetMicroUsd
                : AssistantReachabilityContract.defaultContactsMonthlyBudgetMicroUsd
        )
        let request: AssistantAccessPolicyUpdateRequest
        do {
            request = try AssistantAccessPolicyUpdateRequest(
                expectedRevision: current.revision,
                audienceMode: targetMode,
                contactsReach: enabled,
                contactMonthlyMicroUsd: effectiveCap,
                contactsMonthlyBudgetMicroUsd: effectiveBudget
            )
        } catch {
            throw AssistantReachabilityFailure(error)
        }
        return try await updatePolicy(request)
    }

    // MARK: - Contact Block & Unblock Mutations

    /// Sends `POST /api/matrix/v1/agents/{assistantId}/contacts/block` with per-MXID
    /// single-flight protection and generation fencing.
    @discardableResult
    public func blockContact(
        visitorMxid: String,
        blockAllAssistants: Bool = false,
        leaveRoom: Bool = true
    ) async throws -> AssistantContactBlockResponse {
        guard let boundOwner = owner, let boundAssistant = assistantID, let currentAPI = api else {
            throw AssistantReachabilityFailure.unbound
        }
        let request: AssistantContactBlockRequest
        do {
            request = try AssistantContactBlockRequest(
                visitorMxid: visitorMxid,
                blockAllAssistants: blockAllAssistants,
                leaveRoom: leaveRoom
            )
        } catch {
            throw AssistantReachabilityFailure.invalid
        }
        guard !inFlightContactMXIDs.contains(request.visitorMxid), !safetyVisitors.contains(request.visitorMxid) else {
            throw AssistantReachabilityFailure.mutationInFlight
        }
        let epoch = generation
        inFlightContactMXIDs.insert(request.visitorMxid)
        defer {
            if self.generation == epoch {
                self.inFlightContactMXIDs.remove(request.visitorMxid)
            }
        }
        do {
            let response = try await currentAPI.blockAssistantContact(assistantID: boundAssistant, request, isCurrent: dispatchGate(epoch))
            guard isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                  !Task.isCancelled else {
                throw AssistantReachabilityFailure.cancelled
            }
            lastContactBlocksError = nil
            recordBlock(response.visitorMxid, all: response.blockAllAssistants)
            markStrangerSessionsBlocked(forVisitorMxid: response.visitorMxid)
            await refreshContactBlocks()
            guard generation == epoch else { throw AssistantReachabilityFailure.cancelled }
            return response
        } catch {
            guard isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                  !Task.isCancelled else {
                throw AssistantReachabilityFailure.cancelled
            }
            let failure = AssistantReachabilityFailure(error)
            lastContactBlocksError = failure
            if failure == .disabled {
                contactBlocks = []
                isContactBlocksStale = false
                contactBlocksState = .disabled
            }
            throw failure
        }
    }

    /// Sends `POST /api/matrix/v1/agents/{assistantId}/contacts/unblock` with per-MXID
    /// single-flight protection and generation fencing.
    @discardableResult
    public func unblockContact(
        visitorMxid: String,
        unblockAllAssistants: Bool = false
    ) async throws -> AssistantContactUnblockResponse {
        guard let boundOwner = owner, let boundAssistant = assistantID, let currentAPI = api else {
            throw AssistantReachabilityFailure.unbound
        }
        let request: AssistantContactUnblockRequest
        do {
            request = try AssistantContactUnblockRequest(
                visitorMxid: visitorMxid,
                unblockAllAssistants: unblockAllAssistants
            )
        } catch {
            throw AssistantReachabilityFailure.invalid
        }
        guard !inFlightContactMXIDs.contains(request.visitorMxid), !safetyVisitors.contains(request.visitorMxid) else {
            throw AssistantReachabilityFailure.mutationInFlight
        }
        let epoch = generation
        inFlightContactMXIDs.insert(request.visitorMxid)
        defer {
            if self.generation == epoch {
                self.inFlightContactMXIDs.remove(request.visitorMxid)
            }
        }
        do {
            let response = try await currentAPI.unblockAssistantContact(assistantID: boundAssistant, request, isCurrent: dispatchGate(epoch))
            guard isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                  !Task.isCancelled else {
                throw AssistantReachabilityFailure.cancelled
            }
            lastContactBlocksError = nil
            invalidateVisitorReads()
            if response.unblocked {
                confirmedBlocks.removeValue(forKey: response.visitorMxid)
                newlyBlockedVisitors.remove(response.visitorMxid)
                contactBlocks.removeAll { $0.visitorMxid == response.visitorMxid }
            } else if response.blockedAllAssistants {
                // Only per-assistant block cleared; global block still applies.
                contactBlocks.removeAll { $0.visitorMxid == response.visitorMxid && !$0.blockAllAssistants }
            }
            if case .loaded = contactBlocksState {
                contactBlocksState = .loaded(contactBlocks)
            }
            if response.unblocked, let snapshot = strangersSnapshot {
                let remainingBlocked = snapshot.blocked.filter { $0.visitorMxid != response.visitorMxid }
                if let updated = try? AssistantStrangersListResponse(
                    sessions: snapshot.sessions,
                    blocked: remainingBlocked,
                    monthlySpendMicroUsd: snapshot.monthlySpendMicroUsd,
                    monthlyCapMicroUsd: snapshot.monthlyCapMicroUsd
                ) {
                    strangersSnapshot = updated
                    strangersState = .loaded(updated)
                }
            }
            return response
        } catch {
            guard isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                  !Task.isCancelled else {
                throw AssistantReachabilityFailure.cancelled
            }
            let failure = AssistantReachabilityFailure(error)
            lastContactBlocksError = failure
            if failure == .disabled {
                contactBlocks = []
                isContactBlocksStale = false
                contactBlocksState = .disabled
            }
            throw failure
        }
    }

    // MARK: - Strangers Queue Mutations

    /// Sends `POST /api/matrix/v1/agents/{assistantId}/strangers/{sessionId}/approve`.
    @discardableResult
    public func approveStranger(
        sessionID: NativeID,
        promoteToGuest: Bool = false,
        monthlyMicroUsd: Int64? = nil
    ) async throws -> AssistantStrangerApproveResponse {
        guard let boundOwner = owner, let boundAssistant = assistantID, let currentAPI = api else {
            throw AssistantReachabilityFailure.unbound
        }
        let request: AssistantStrangerApproveRequest
        do {
            request = try AssistantStrangerApproveRequest(
                promoteToGuest: promoteToGuest,
                monthlyMicroUsd: monthlyMicroUsd
            )
        } catch {
            throw AssistantReachabilityFailure.invalid
        }
        let visitor = strangerSession(id: sessionID)?.visitorMxid
        guard !inFlightStrangerSessionIDs.contains(sessionID),
              visitor.map({ !inFlightContactMXIDs.contains($0) && !safetyVisitors.contains($0) }) ?? true else {
            throw AssistantReachabilityFailure.mutationInFlight
        }
        let epoch = generation
        inFlightStrangerSessionIDs.insert(sessionID)
        if let visitor { inFlightContactMXIDs.insert(visitor) }
        defer {
            if self.generation == epoch {
                if let visitor { inFlightContactMXIDs.remove(visitor) }
                self.inFlightStrangerSessionIDs.remove(sessionID)
            }
        }
        do {
            let response = try await currentAPI.approveAssistantStranger(
                assistantID: boundAssistant,
                sessionID: sessionID,
                request, isCurrent: dispatchGate(epoch)
            )
            guard isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                  !Task.isCancelled else {
                throw AssistantReachabilityFailure.cancelled
            }
            lastStrangersError = nil
            adoptStrangerSessionUpdate(response.session)
            return response
        } catch {
            guard isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                  !Task.isCancelled else {
                throw AssistantReachabilityFailure.cancelled
            }
            let failure = AssistantReachabilityFailure(error)
            lastStrangersError = failure
            if failure == .conflict { isStrangersStale = true }
            throw failure
        }
    }

    /// Sends `POST /api/matrix/v1/agents/{assistantId}/strangers/{sessionId}/block`.
    @discardableResult
    public func blockStranger(
        sessionID: NativeID,
        blockAllAssistants: Bool = false,
        leaveRoom: Bool = true
    ) async throws -> AssistantStrangerBlockResponse {
        guard let boundOwner = owner, let boundAssistant = assistantID, let currentAPI = api else {
            throw AssistantReachabilityFailure.unbound
        }
        let visitor = strangerSession(id: sessionID)?.visitorMxid
        guard !inFlightStrangerSessionIDs.contains(sessionID),
              visitor.map({ !inFlightContactMXIDs.contains($0) && !safetyVisitors.contains($0) }) ?? true else {
            throw AssistantReachabilityFailure.mutationInFlight
        }
        let request = AssistantStrangerBlockRequest(
            blockAllAssistants: blockAllAssistants,
            leaveRoom: leaveRoom
        )
        let epoch = generation
        inFlightStrangerSessionIDs.insert(sessionID)
        if let visitor { inFlightContactMXIDs.insert(visitor) }
        defer {
            if self.generation == epoch {
                if let visitor { inFlightContactMXIDs.remove(visitor) }
                self.inFlightStrangerSessionIDs.remove(sessionID)
            }
        }
        do {
            let response = try await currentAPI.blockAssistantStranger(
                assistantID: boundAssistant,
                sessionID: sessionID,
                request, isCurrent: dispatchGate(epoch)
            )
            guard isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                  !Task.isCancelled else {
                throw AssistantReachabilityFailure.cancelled
            }
            lastStrangersError = nil
            guard response.session.state == .blocked,
                  strangerSession(id: sessionID).map({ $0.room == response.session.room && $0.visitorMxid == response.session.visitorMxid }) ?? true
            else { throw AssistantReachabilityFailure.invalidResponse }
            recordBlock(response.session.visitorMxid, all: response.blockAllAssistants)
            adoptStrangerSessionUpdate(response.session)
            return response
        } catch {
            guard isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                  !Task.isCancelled else {
                throw AssistantReachabilityFailure.cancelled
            }
            let failure = AssistantReachabilityFailure(error)
            lastStrangersError = failure
            if failure == .conflict { isStrangersStale = true }
            throw failure
        }
    }

    /// Sends `POST /api/matrix/v1/agents/{assistantId}/strangers/{sessionId}/unblock`.
    @discardableResult
    public func unblockStranger(sessionID: NativeID) async throws -> AssistantStrangerUnblockResponse {
        guard let boundOwner = owner, let boundAssistant = assistantID, let currentAPI = api else {
            throw AssistantReachabilityFailure.unbound
        }
        let visitor = strangerSession(id: sessionID)?.visitorMxid
        guard !inFlightStrangerSessionIDs.contains(sessionID),
              visitor.map({ !inFlightContactMXIDs.contains($0) && !safetyVisitors.contains($0) }) ?? true else {
            throw AssistantReachabilityFailure.mutationInFlight
        }
        let epoch = generation
        inFlightStrangerSessionIDs.insert(sessionID)
        if let visitor { inFlightContactMXIDs.insert(visitor) }
        defer {
            if self.generation == epoch {
                if let visitor { inFlightContactMXIDs.remove(visitor) }
                self.inFlightStrangerSessionIDs.remove(sessionID)
            }
        }
        do {
            let response = try await currentAPI.unblockAssistantStranger(
                assistantID: boundAssistant,
                sessionID: sessionID, isCurrent: dispatchGate(epoch)
            )
            guard isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                  !Task.isCancelled else {
                throw AssistantReachabilityFailure.cancelled
            }
            lastStrangersError = nil
            invalidateVisitorReads()
            confirmedBlocks.removeValue(forKey: response.visitorMxid)
            newlyBlockedVisitors.remove(response.visitorMxid)
            // Intentionally keeps session state as `.blocked` (matching SQL: old room does not auto-reopen),
            // while removing active block rows for this visitor.
            if let snapshot = strangersSnapshot {
                let remainingBlocked = snapshot.blocked.filter { $0.visitorMxid != response.visitorMxid }
                if let updated = try? AssistantStrangersListResponse(
                    sessions: snapshot.sessions,
                    blocked: remainingBlocked,
                    monthlySpendMicroUsd: snapshot.monthlySpendMicroUsd,
                    monthlyCapMicroUsd: snapshot.monthlyCapMicroUsd
                ) {
                    strangersSnapshot = updated
                    strangersState = .loaded(updated)
                }
            }
            contactBlocks.removeAll { $0.visitorMxid == response.visitorMxid }
            if case .loaded = contactBlocksState {
                contactBlocksState = .loaded(contactBlocks)
            }
            return response
        } catch {
            guard isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                  !Task.isCancelled else {
                throw AssistantReachabilityFailure.cancelled
            }
            let failure = AssistantReachabilityFailure(error)
            lastStrangersError = failure
            throw failure
        }
    }

    // MARK: - App Review 1.2 Safety Coordination (Report / Block / Leave)

    /// Coordinates report, server block for a verified visitor session,
    /// and Matrix room leave under generation fencing and per-room single-flight.
    @discardableResult
    public func performSafetyAction(
        roomID: String,
        visitorMxid: String,
        sessionID: NativeID? = nil,
        action: AssistantStrangerSafetyAction,
        reason: AssistantSafetyReportReason? = nil,
        blockAllAssistants: Bool = false
    ) async throws -> AssistantSafetyActionResult {
        guard let boundOwner = owner, let boundAssistant = assistantID else {
            throw AssistantReachabilityFailure.unbound
        }
        guard AssistantReachabilityContract.isValidRoomID(roomID),
              AssistantReachabilityContract.isValidHumanMXID(visitorMxid) else {
            throw AssistantReachabilityFailure.invalid
        }
        guard let sessionID, let session = strangerSession(id: sessionID),
              session.room == roomID, session.visitorMxid == visitorMxid,
              session.state != .promotedGuest, session.state != .blocked || action == .leaveOnly else {
            throw AssistantReachabilityFailure.invalid
        }
        guard !inFlightSafetyRoomIDs.contains(roomID), !safetyVisitors.contains(visitorMxid),
              !inFlightContactMXIDs.contains(visitorMxid), !inFlightStrangerSessionIDs.contains(sessionID) else {
            throw AssistantReachabilityFailure.mutationInFlight
        }
        let needsReport = action == .reportOnly || action == .reportAndLeave || action == .reportBlockAndLeave
        let needsBlock = action == .reportBlockAndLeave || action == .blockOnly
        let needsLeave = action == .reportAndLeave || action == .reportBlockAndLeave || action == .leaveOnly
        if needsReport && reason == nil {
            throw AssistantReachabilityFailure.invalid
        }

        let epoch = generation
        let handler = safetyHandler
        safetyVisitors.insert(visitorMxid)
        inFlightSafetyRoomIDs.insert(roomID)
        defer {
            if self.generation == epoch {
                self.safetyVisitors.remove(visitorMxid)
                self.inFlightSafetyRoomIDs.remove(roomID)
            }
        }

        var didReport = false
        var didBlock = false
        var didLeave = false

        do {
            if needsReport, let reportReason = reason {
                guard let handler else {
                    throw AssistantReachabilityFailure.unavailable
                }
                try await handler.submitStrangerReport(roomID: roomID, visitorMxid: visitorMxid, reason: reportReason)
                guard isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                      !Task.isCancelled else {
                    throw AssistantReachabilityFailure.cancelled
                }
                didReport = true
            }

            if needsBlock {
                guard strangerSession(id: sessionID) == session else { throw AssistantReachabilityFailure.conflict }
                // Transfer the visitor lock to the session mutation without suspending.
                safetyVisitors.remove(visitorMxid)
                _ = try await blockStranger(sessionID: sessionID, blockAllAssistants: blockAllAssistants)
                guard isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                      !Task.isCancelled else {
                    throw AssistantReachabilityFailure.cancelled
                }
                safetyVisitors.insert(visitorMxid)
                didBlock = true
            }

            if needsLeave {
                guard let current = strangerSession(id: sessionID), current.room == roomID,
                      current.visitorMxid == visitorMxid, let handler else {
                    throw AssistantReachabilityFailure.unavailable
                }
                try await handler.leaveStrangerRoom(roomID: roomID)
                guard isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                      !Task.isCancelled else {
                    throw AssistantReachabilityFailure.cancelled
                }
                didLeave = true
            }

            lastSafetyActionError = nil
            return AssistantSafetyActionResult(reported: didReport, blocked: didBlock, leftRoom: didLeave)
        } catch {
            guard isCurrentContext(epoch: epoch, owner: boundOwner, assistantID: boundAssistant),
                  !Task.isCancelled else {
                throw AssistantReachabilityFailure.cancelled
            }
            let failure = AssistantReachabilityFailure(error)
            lastSafetyActionError = failure
            // A sent report cannot be rolled back. Offer only the remaining actions.
            if didReport { return AssistantSafetyActionResult(reported: true, blocked: didBlock, leftRoom: false) }
            throw failure
        }
    }

    // MARK: - Private State Helpers

    private func isCurrentContext(epoch: UInt64, owner expectedOwner: String, assistantID expectedAssistant: NativeID) -> Bool {
        generation == epoch && owner == expectedOwner && assistantID == expectedAssistant
    }

    private func cancelAllRefreshTasks() {
        policyRefreshTask?.cancel()
        policyRefreshTask = nil
        contactBlocksRefreshTask?.cancel()
        contactBlocksRefreshTask = nil
        strangersRefreshTask?.cancel()
        strangersRefreshTask = nil
    }

    private func clearAllState() {
        retireMutations()
        confirmedBlocks.removeAll()
        newlyBlockedVisitors.removeAll()
        policy = nil
        isPolicyStale = false
        isSavingPolicy = false
        lastPolicyError = nil
        policyState = .idle

        contactBlocks = []
        isContactBlocksStale = false
        inFlightContactMXIDs = []
        lastContactBlocksError = nil
        contactBlocksState = .idle

        strangersSnapshot = nil
        isStrangersStale = false
        inFlightStrangerSessionIDs = []
        lastStrangersError = nil
        strangersState = .idle

        inFlightSafetyRoomIDs = []
        lastSafetyActionError = nil
    }

    private func applyPolicyReadFailure(_ failure: AssistantReachabilityFailure) {
        if failure == .disabled || failure == .denied || failure == .unauthenticated {
            generation &+= 1
            cancelAllRefreshTasks()
            clearAllState()
            policyState = .disabled
            return
        }
        if let existing = policy {
            isPolicyStale = true
            lastPolicyError = failure
            policyState = .loaded(existing)
            return
        }
        isPolicyStale = false
        lastPolicyError = failure
        policyState = failure == .unavailable ? .unavailable : .failed(failure)
    }

    private func applyContactBlocksReadFailure(_ failure: AssistantReachabilityFailure, hadLoaded: Bool) {
        if failure == .disabled || failure == .denied {
            contactBlocks = []
            isContactBlocksStale = false
            lastContactBlocksError = nil
            contactBlocksState = .disabled
            return
        }
        if hadLoaded {
            isContactBlocksStale = true
            lastContactBlocksError = failure
            contactBlocksState = .loaded(contactBlocks)
            return
        }
        contactBlocks = []
        isContactBlocksStale = false
        lastContactBlocksError = failure
        contactBlocksState = failure == .unavailable ? .unavailable : .failed(failure)
    }

    private func applyStrangersReadFailure(_ failure: AssistantReachabilityFailure) {
        if failure == .disabled || failure == .denied {
            strangersSnapshot = nil
            isStrangersStale = false
            lastStrangersError = nil
            strangersState = .disabled
            return
        }
        if let existing = strangersSnapshot {
            isStrangersStale = true
            lastStrangersError = failure
            strangersState = .loaded(existing)
            return
        }
        isStrangersStale = false
        lastStrangersError = failure
        strangersState = failure == .unavailable ? .unavailable : .failed(failure)
    }

    private func invalidateVisitorReads() {
        contactBlocksRefreshTask?.cancel()
        contactBlocksRefreshTask = nil
        strangersRefreshTask?.cancel()
        strangersRefreshTask = nil
        if case .loading = contactBlocksState { contactBlocksState = .idle }
        if case .loading = strangersState { strangersState = .idle }
    }

    private func recordBlock(_ mxid: String, all: Bool) {
        invalidateVisitorReads()
        confirmedBlocks[mxid] = all || isContactBlockedAllAssistants(mxid: mxid)
        newlyBlockedVisitors.insert(mxid)
        isContactBlocksStale = true
    }

    func hasActiveVisitorBlock(_ mxid: String) -> Bool {
        newlyBlockedVisitors.contains(mxid) || strangersSnapshot?.blocked.contains { $0.visitorMxid == mxid } == true
    }

    private func adoptStrangerSessionUpdate(_ summary: AssistantStrangerSessionMutationSummary) {
        strangersRefreshTask?.cancel()
        strangersRefreshTask = nil
        guard let snapshot = strangersSnapshot,
              let index = snapshot.sessions.firstIndex(where: { $0.id == summary.id }) else {
            isStrangersStale = true
            return
        }
        let existing = snapshot.sessions[index]
        guard summary.revision >= existing.revision else { return }
        guard let updatedSession = try? AssistantStrangerSession(
            id: existing.id,
            visitorMxid: summary.visitorMxid,
            visitorDisplayName: existing.visitorDisplayName,
            room: summary.room,
            state: summary.state,
            introNote: existing.introNote,
            dailyTurnsLimit: summary.dailyTurnsLimit ?? existing.dailyTurnsLimit,
            revision: summary.revision,
            createdAt: existing.createdAt,
            lastActivityAt: existing.lastActivityAt,
            revokedAt: summary.revokedAt ?? (summary.state == .active || summary.state == .promotedGuest ? nil : existing.revokedAt)
        ) else {
            isStrangersStale = true
            return
        }
        var sessions = snapshot.sessions
        sessions[index] = updatedSession
        guard let nextSnapshot = try? AssistantStrangersListResponse(
            sessions: sessions,
            blocked: snapshot.blocked,
            monthlySpendMicroUsd: snapshot.monthlySpendMicroUsd,
            monthlyCapMicroUsd: snapshot.monthlyCapMicroUsd
        ) else {
            isStrangersStale = true
            return
        }
        strangersSnapshot = nextSnapshot
        strangersState = .loaded(nextSnapshot)
    }

    private func markStrangerSessionsBlocked(forVisitorMxid visitorMxid: String) {
        guard let snapshot = strangersSnapshot else { return }
        var changed = false
        let updatedSessions: [AssistantStrangerSession] = snapshot.sessions.map { session in
            guard session.visitorMxid == visitorMxid, session.state != .blocked else { return session }
            if let blocked = try? AssistantStrangerSession(
                id: session.id,
                visitorMxid: session.visitorMxid,
                visitorDisplayName: session.visitorDisplayName,
                room: session.room,
                state: .blocked,
                introNote: session.introNote,
                dailyTurnsLimit: session.dailyTurnsLimit,
                revision: session.revision + 1,
                createdAt: session.createdAt,
                lastActivityAt: session.lastActivityAt,
                revokedAt: session.revokedAt
            ) {
                changed = true
                return blocked
            }
            return session
        }
        guard changed,
              let nextSnapshot = try? AssistantStrangersListResponse(
                sessions: updatedSessions,
                blocked: snapshot.blocked,
                monthlySpendMicroUsd: snapshot.monthlySpendMicroUsd,
                monthlyCapMicroUsd: snapshot.monthlyCapMicroUsd
              ) else {
            return
        }
        strangersSnapshot = nextSnapshot
        strangersState = .loaded(nextSnapshot)
        isStrangersStale = true
    }
}
