import Foundation
import Observation

// @MainActor memory-only store for Team Space -> Work (Mobile M1a, `atum.company-work/1`).
//
// Invariants enforced:
// 1. Strictly memory-only (zero disk persistence, zero UserDefaults/FileManager/Keychain cache).
// 2. Zero Personal Work imports or shared stores.
// 3. Fail-closed capability gate: when capability is off/absent, entry stays `.hidden` and
//    zero calls are made to `/work`, `/work/assertion`, `/work/tickets`, or the Company Door.
// 4. 90-second per-view maximum age, bounded by earlier read-assertion `exp` (§13 / RD-7 §10).
// 5. Immediate memory wipe on `handleDidEnterBackground()`, company switch, account switch,
//    or sign-out — clearing views, assertions, and all reply drafts.
// 6. Monotonic `generation` fencing prevents stale async responses or pre-wipe failures from
//    mutating current view state or restoring cleared reply drafts.
// 7. Distinct §14 states at every level (especially `empty`, `none_for_you`, `unavailable`,
//    `offline`, and `denied`).
// 8. Reply draft preservation on recoverable send failure (`failed (text kept)`) vs wipe-clear.

// MARK: - Roster Lookup Seam (Actor Attribution §6.6)

public enum CompanyWorkRosterLookup: Equatable, Sendable {
    /// Active roster loaded cleanly for this company (`CompanySnapshot.members`).
    case loaded([CompanyMember])
    /// Roster read failed or unavailable — MUST show "Unknown member", NEVER "Former member".
    case unavailable

    public func resolve(memberRef: String?) -> CompanyWorkActorResolution {
        // S10 erased reference is always "Former member" (§9.4).
        guard let memberRef else { return .formerMember }
        switch self {
        case .unavailable:
            return .unknownMember
        case let .loaded(members):
            guard let member = members.first(where: { $0.memberRef == memberRef }) else {
                return .formerMember
            }
            if member.state == .removed {
                return .formerMember
            }
            let label = member.displayName ?? member.handle.map { "@\($0)" } ?? "Unknown member"
            return .resolved(displayName: label, memberRef: memberRef)
        }
    }
}

// MARK: - Memory-Only Store

@available(macOS 14.0, *)
@MainActor
@Observable
public final class CompanyWorkStore {
    // Active scope
    public private(set) var activeCompanyID: NativeID?
    public private(set) var generation: UInt64 = 0

    // §14 Entry, Host, & Project States
    public private(set) var capabilities: CompanyWorkCapabilitiesResponse = .empty
    public private(set) var entryState: CompanyWorkEntryState = .hidden
    public private(set) var hostCardState: CompanyWorkHostCardState?
    public private(set) var projectAccessState: CompanyWorkProjectAccessState?
    public private(set) var summary: CompanyWorkSummaryResponse?

    // §14 Thread List State
    public private(set) var selectedGroup: CompanyWorkThreadGroup = .needsYou
    public private(set) var threadListState: CompanyWorkThreadListState = .loading
    public private(set) var threadCounts: CompanyWorkThreadCounts?
    public private(set) var threads: [CompanyWorkThreadRow] = []
    public private(set) var threadsNextCursor: String?
    public private(set) var threadsViewToken: String?

    // §14 Thread Detail State
    public private(set) var activeThreadID: String?
    public private(set) var threadDetailState: CompanyWorkThreadDetailState = .loading
    public private(set) var threadDetail: CompanyWorkThreadDetailResponse?

    // §14 Reply & Request States (memory-only drafts)
    public private(set) var replyDraftsByThread: [String: String] = [:]
    public private(set) var replyThreadID: String?
    public private(set) var replyState: CompanyWorkReplyState = .idle
    public private(set) var requestOverridesByID: [String: CompanyWorkRequestState] = [:]

    // Freshness & Assertion (memory-only)
    public private(set) var viewLoadedAt: Date?
    public private(set) var lastWipeReason: WipeReason?
    public private(set) var activeAssertion: CompanyWorkValidatedReadAssertion?

    public enum WipeReason: Equatable, Sendable {
        case backgrounded
        case companySwitched
        case accountSwitched
        case signedOut
        case viewExpired
        case accessRevoked
    }

    @ObservationIgnored private let client: any CompanyWorkClientProtocol
    @ObservationIgnored private let signer: any CompanyWorkSigner
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private let uuidGenerator: @Sendable () -> NativeID

    @ObservationIgnored private var capabilityRevision: UInt64 = 0
    @ObservationIgnored private var summaryRevision: UInt64 = 0
    @ObservationIgnored private var listRevision: UInt64 = 0
    @ObservationIgnored private var detailRevision: UInt64 = 0
    @ObservationIgnored private var listLoadedAt: Date?
    @ObservationIgnored private var detailLoadedAt: Date?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private var draftRevisions: [String: UInt64] = [:]
    @ObservationIgnored private var pendingReplies: [String: CompanyWorkSignedTicketEnvelope<CompanyWorkReplyAction>] = [:]
    @ObservationIgnored private var pendingDenials: [String: CompanyWorkSignedTicketEnvelope<CompanyWorkDenyAction>] = [:]
    @ObservationIgnored private var denying: Set<String> = []
    @ObservationIgnored private var sessionCancellations: [UUID: @Sendable () -> Void] = [:]

    public init(client: any CompanyWorkClientProtocol,
                signer: any CompanyWorkSigner,
                clock: @escaping @Sendable () -> Date = { Date() },
                uuidGenerator: @escaping @Sendable () -> NativeID = {
                    try! NativeID(UUID().uuidString.lowercased())
                }) {
        self.client = client
        self.signer = signer
        self.clock = clock
        self.uuidGenerator = uuidGenerator
    }

    // MARK: - Freshness & Lifecycle (90s Per-View Max Age & Background Wipe)

    /// Effective expiry for the current rendered view: `min(viewLoadedAt + 90s, assertion.exp)`.
    public var effectiveViewExpiry: Date? {
        let cap = viewLoadedAt?.addingTimeInterval(CompanyWorkContract.viewMaxAgeSeconds)
        return [cap, activeAssertion?.expiresAtDate].compactMap { $0 }.min()
    }

    // One assertion covers both views. Never renew it underneath rendered content.
    // A sleeping task also retires an idle pane without relying on a refresh or UI tick.
    private func scheduleExpiry() {
        expiryTask?.cancel()
        guard let expiry = effectiveViewExpiry else { return }
        // At mint the protocol's maximum remaining lifetime is 60s + 30s
        // future iat tolerance, so this timer also bounds every subsequent view.
        let delay = min(CompanyWorkContract.viewMaxAgeSeconds, max(0, expiry.timeIntervalSince(clock())))
        expiryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.wipeRenderedContentAndDrafts(reason: .viewExpired)
        }
    }

    public var isViewExpired: Bool {
        guard let expiry = effectiveViewExpiry else { return false }
        return clock() >= expiry
    }

    /// Checks whether the rendered view has exceeded either the 90-second max age or
    /// the earlier read-assertion expiry (`exp`, zero skew). If expired, wipes rendered
    /// content, assertion, and drafts immediately.
    @discardableResult
    public func enforceViewFreshness() -> Bool {
        guard isViewExpired else { return false }
        wipeRenderedContentAndDrafts(reason: .viewExpired)
        return true
    }

    /// Immediate full memory wipe when the app enters background (§13 / RD-7 §10).
    /// Increments `generation` so any in-flight responses or pre-wipe errors are discarded.
    public func handleDidEnterBackground() {
        wipeAllMemory(reason: .backgrounded, preserveActiveCompanyID: true, preserveCapabilities: false)
    }

    /// Switches Team Space company context, immediately wiping all prior company views & drafts.
    public func switchCompany(to companyID: NativeID?) {
        guard companyID != activeCompanyID else { return }
        // A capability response can describe multiple companies. Never open a
        // remembered Work page on the previous space's response before probing.
        wipeAllMemory(reason: .companySwitched, preserveActiveCompanyID: false, preserveCapabilities: false)
        activeCompanyID = companyID
    }

    /// Immediate full wipe on account switch (including capability cache).
    public func handleAccountSwitch() {
        wipeAllMemory(reason: .accountSwitched, preserveActiveCompanyID: false, preserveCapabilities: false)
    }

    /// Immediate full wipe on sign-out (including capability cache).
    public func handleSignOut() {
        wipeAllMemory(reason: .signedOut, preserveActiveCompanyID: false, preserveCapabilities: false)
    }

    /// Wipes rendered views, active read assertions, and reply drafts when the
    /// phone-approval signer state changes (enrolled, rotated, or removed),
    /// while preserving capability discovery and the active company scope.
    public func invalidateSignerSession() {
        guard !sessionCancellations.isEmpty || activeAssertion != nil || threadDetail != nil || !threads.isEmpty
                || !replyDraftsByThread.isEmpty || !pendingReplies.isEmpty || !pendingDenials.isEmpty else {
            return
        }
        wipeRenderedContentAndDrafts(reason: .accessRevoked)
    }

    /// True only when Team Space › Work entry may be shown for `companyID`
    /// (strictly default-OFF / hidden while capability is absent or `.hidden`).
    public func isEntryVisible(for companyID: NativeID) -> Bool {
        activeCompanyID == companyID && capabilities.isEnabled(for: companyID) && entryState != .hidden
    }

    // MARK: - Draft Management (Memory-Only)

    public func updateReplyDraft(_ text: String, for threadID: String) {
        guard !enforceViewFreshness(), activeAssertion != nil else { return }
        if !text.utf8.elementsEqual(replyDraft(for: threadID).utf8) {
            draftRevisions[threadID, default: 0] &+= 1
            pendingReplies[threadID] = nil
        }
        if text.isEmpty {
            replyDraftsByThread.removeValue(forKey: threadID)
        } else {
            replyDraftsByThread[threadID] = text
        }
        if replyThreadID == threadID, case .failed = replyState {
            replyState = .idle
        }
    }

    public func replyDraft(for threadID: String) -> String {
        guard !enforceViewFreshness() else { return "" }
        return replyDraftsByThread[threadID] ?? ""
    }

    // MARK: - Capability Probe & Summary Entry (§10.4, §14)

    /// Probes `GET /api/matrix/v1/company-capabilities` (`Atum-Company-Work: 1`).
    /// Fail-closed: any error or `allowOnce == true` collapses to `.empty` and hides entry.
    public func loadCapabilities(for companyID: NativeID) async {
        guard !Task.isCancelled else { return }
        if activeCompanyID != companyID {
            switchCompany(to: companyID)
        }
        capabilityRevision &+= 1
        let revision = capabilityRevision
        let fetched = (try? await client.fetchCapabilities()) ?? .empty
        guard !Task.isCancelled, revision == capabilityRevision else { return }
        capabilities = fetched
        if !fetched.isEnabled(for: companyID) {
            wipeAllMemory(reason: .accessRevoked, preserveActiveCompanyID: true, preserveCapabilities: true)
            entryState = .hidden
        } else if entryState == .hidden {
            entryState = .loading
        }
    }

    /// Loads Team Space -> Work summary for `companyID`.
    /// Strict fail-closed gate: if capability is off/absent, stays `.hidden` and makes ZERO route calls.
    public func loadSummary(for companyID: NativeID) async {
        guard !Task.isCancelled, activeCompanyID == companyID else { return }
        guard capabilities.isEnabled(for: companyID) else {
            entryState = .hidden
            return
        }
        enforceViewFreshness()
        summaryRevision &+= 1
        let revision = summaryRevision
        entryState = .loading
        do {
            let fetched = try await client.fetchWorkSummary(companyID: companyID)
            guard !Task.isCancelled, revision == summaryRevision else { return }
            applySummary(fetched)
        } catch let error as CompanyWorkClientError {
            guard !Task.isCancelled, revision == summaryRevision else { return }
            applySummaryError(error)
        } catch {
            guard !Task.isCancelled, revision == summaryRevision else { return }
            clearViews()
            entryState = .error
            projectAccessState = .error
            hostCardState = .unavailable
        }
    }

    // MARK: - Thread List & Thread Detail (Read-Only Door Calls)

    public func loadThreads(group: CompanyWorkThreadGroup? = nil) async {
        guard let companyID = activeCompanyID,
              capabilities.isEnabled(for: companyID) else {
            entryState = .hidden
            return
        }
        enforceViewFreshness()
        listRevision &+= 1
        let revision = listRevision
        let gen = generation
        let targetGroup = group ?? selectedGroup
        if selectedGroup != targetGroup { clearList() }
        selectedGroup = targetGroup
        if summary == nil { await loadSummary(for: companyID) }
        guard gen == generation, revision == listRevision, !Task.isCancelled, let summary else { return }

        if summary.projectAccess == .noneForYou {
            projectAccessState = .noneForYou
            threads = []
            threadListState = .denied
            return
        }

        guard let host = summary.host else {
            entryState = .noHost
            threads = []
            threadListState = .unavailable
            return
        }

        guard summary.workEnabled, host.state == .active, summary.callerAuthority != nil else {
            hostCardState = host.cardState
            threads = []
            threadListState = !summary.workEnabled || host.state == .suspended ? .denied : .unavailable
            return
        }

        guard host.online else {
            hostCardState = .offline(lastSyncAt: host.lastSyncAt)
            threads = []
            threadListState = .offline
            return
        }

        threadListState = threads.isEmpty ? .loading : .refreshing

        do {
            let assertion = try await ensureFreshAssertion(companyID: companyID, host: host) {
                revision == self.listRevision
            }
            guard isCurrent(gen), revision == listRevision else { return }

            let page = try await withSignerSession { [client, clock] in
                try await client.fetchThreads(assertion: assertion, group: targetGroup, cursor: nil, now: clock())
            }
            guard isCurrent(gen), revision == listRevision else { return }

            if case let .first(firstPage) = page {
                threadCounts = firstPage.counts
                threads = firstPage.threads
                threadsNextCursor = firstPage.next
                threadsViewToken = firstPage.view
                listLoadedAt = clock()
                updateViewAge()
                threadListState = firstPage.threads.isEmpty ? .empty : .live
            }
        } catch let error as CompanyWorkClientError {
            guard isCurrent(gen), revision == listRevision else { return }
            clearList()
            applyThreadListError(error)
        } catch {
            guard isCurrent(gen), revision == listRevision else { return }
            clearViews()
            threadListState = .unavailable
        }
    }

    public func loadThreadDetail(threadID: String) async {
        enforceViewFreshness()
        guard let companyID = activeCompanyID,
              capabilities.isEnabled(for: companyID),
              let host = readableHost else {
            return
        }

        let gen = generation
        detailRevision &+= 1
        let revision = detailRevision
        let isSameThread = (activeThreadID == threadID && threadDetail != nil)
        if !isSameThread { clearDetail() }
        activeThreadID = threadID
        threadDetailState = isSameThread ? .refreshing : .loading

        do {
            let assertion = try await ensureFreshAssertion(companyID: companyID, host: host) {
                revision == self.detailRevision
            }
            guard isCurrent(gen), revision == detailRevision else { return }

            let previousView = threadDetail?.view
            let detail = try await withSignerSession { [client, clock] in
                try await client.fetchThreadDetail(
                    assertion: assertion, threadID: threadID, olderCursor: nil, now: clock()
                )
            }
            guard isCurrent(gen), revision == detailRevision else { return }

            guard detail.row.id == threadID, detail.companyBinding.homeId == host.homeId,
                  detail.companyBinding.designation == host.designationId else {
                throw CompanyWorkClientError.invalidContractResponse(.invariant)
            }
            threadDetail = detail
            detailLoadedAt = clock()
            updateViewAge()
            if let previousView, previousView != detail.view {
                threadDetailState = .replaced
            } else if detail.older != nil {
                threadDetailState = .partial
            } else {
                threadDetailState = .live
            }
        } catch let error as CompanyWorkClientError {
            guard isCurrent(gen), revision == detailRevision else { return }
            clearDetail()
            applyThreadDetailError(error)
        } catch {
            guard isCurrent(gen), revision == detailRevision else { return }
            clearViews()
            threadDetailState = .unavailable
        }
    }

    // MARK: - Mutations (Mobile M1 v1: Reply & Deny ONLY)

    /// Sends a `Reply` for `threadID`.
    /// - Preserves draft text on recoverable failure (`failed (text kept)`).
    /// - Clears draft text on `.started` / `.queued`.
    /// - Fenced by `generation`: a failure arriving after background wipe CANNOT restore cleared drafts.
    public func sendReply(threadID: String) async {
        guard !Task.isCancelled, !enforceViewFreshness(), replyState != .sending,
              let assertion = writableAssertion else { return }
        let draft = replyDraft(for: threadID)
        guard !draft.isEmpty else { return }

        let gen = generation
        let revision = draftRevisions[threadID]
        replyThreadID = threadID
        replyState = .sending
        defer {
            if gen == generation, replyState == .sending { replyState = .idle }
        }
        do {
            // A lost door response can follow a committed send. Retry the identical
            // signed action until its draft changes or this authorization is wiped.
            let envelope: CompanyWorkSignedTicketEnvelope<CompanyWorkReplyAction>
            if let pending = pendingReplies[threadID] {
                envelope = pending
            } else {
                envelope = try await withSignerSession { [client, signer, uuidGenerator, clock] in
                    try await client.issueReplyTicket(
                        context: assertion.bindingContext, threadID: threadID, messageID: uuidGenerator(),
                        text: draft, actionID: uuidGenerator(), signer: signer, now: clock()
                    )
                }
                guard isCurrent(gen), revision == draftRevisions[threadID] else { return }
                pendingReplies[threadID] = envelope
            }
            let response = try await withSignerSession { [client, clock] in
                try await client.submitReply(assertion: assertion, ticketEnvelope: envelope, text: draft, now: clock())
            }
            guard isCurrent(gen), revision == draftRevisions[threadID] else { return }
            pendingReplies[threadID] = nil
            replyDraftsByThread.removeValue(forKey: threadID)
            switch response {
            case let .recorded(state, recordedMessageID, runID, _):
                switch state {
                case .started:
                    replyState = .started(messageID: recordedMessageID, runID: runID)
                case .queued:
                    let existingQueued = threadDetail?.items.filter {
                        if case .queuedReply(_, _, .queued, _, _) = $0 { return true }
                        return false
                    }.count ?? 0
                    replyState = .queued(position: existingQueued + 1)
                }
            case .prunedUnknown:
                replyState = .committedUnknown
            }
        } catch let error as CompanyWorkClientError {
            guard isCurrent(gen) else { return }
            if handleRefusal(error) {
                if case let .platformRefusal(code, _, _) = error, code.isAuthorityRefusal {
                    replyState = .refusedAuthority(code)
                } else if case .doorRefusal(.authorityChanged, _, _) = error {
                    replyState = .refusedAuthority(.authorityDenied)
                }
                return
            }
            guard revision == draftRevisions[threadID] else { return }
            if case .doorRefusal(.queueFull, _, _) = error { pendingReplies[threadID] = nil }
            applyReplyError(error, draft: draft)
        } catch {
            guard isCurrent(gen), revision == draftRevisions[threadID] else { return }
            clearViews()
            replyState = .failed(preservedDraft: draft, reason: .unavailable)
        }
    }

    /// Sends a `Deny` for a pending approval request (`Mobile M1 v1`).
    public func denyRequest(threadID: String,
                            requestID: String,
                            generation expectedGeneration: UInt64,
                            view expectedView: String,
                            evidenceSha256: String? = nil,
                            roster: CompanyWorkRosterLookup = .unavailable) async {
        // A refresh or navigation can replace the confirmed detail both before the
        // button's Task starts and while signing / issuing the ticket.
        func stillOffered() -> Bool {
            guard isCurrent(expectedGeneration), activeThreadID == threadID,
                  threadDetailState != .refreshing, let detail = threadDetail,
                  detail.row.id == threadID, detail.view == expectedView else { return false }
            return detail.items.contains { item in
                guard case let .request(request) = item, request.id == requestID else { return false }
                return requestState(for: request, roster: roster) == .denyAvailable
            }
        }
        guard stillOffered(), let assertion = writableAssertion,
              denying.insert(requestID).inserted else { return }
        let gen = generation
        defer { if gen == generation { denying.remove(requestID) } }
        do {
            let envelope: CompanyWorkSignedTicketEnvelope<CompanyWorkDenyAction>
            if let pending = pendingDenials[requestID],
               pending.action.thread == threadID, pending.action.evidenceSha256 == evidenceSha256 {
                envelope = pending
            } else {
                envelope = try await withSignerSession { [client, signer, uuidGenerator, clock] in
                    try await client.issueDenyTicket(
                        context: assertion.bindingContext, threadID: threadID, requestID: requestID,
                        evidenceSha256: evidenceSha256, cause: .user, actionID: uuidGenerator(),
                        signer: signer, now: clock()
                    )
                }
                guard stillOffered() else { return }
                pendingDenials[requestID] = envelope
            }
            let response = try await withSignerSession { [client, clock] in
                try await client.submitDeny(assertion: assertion, ticketEnvelope: envelope, now: clock())
            }
            guard isCurrent(gen) else { return }
            pendingDenials[requestID] = nil

            switch response {
            case .recorded(_, _, .pending):
                requestOverridesByID[requestID] = .recordedDeliveryPending
            case .recorded(_, _, .delivered):
                requestOverridesByID[requestID] = .deniedByYou
            case .recorded(_, _, .failed):
                requestOverridesByID[requestID] = .deliveryFailed
            case .recorded(_, _, .unknown), .prunedUnknown:
                requestOverridesByID[requestID] = .committedUnknown
            }
        } catch let CompanyWorkClientError.doorRefusal(.alreadyResolved, _, detail) {
            guard isCurrent(gen) else { return }
            pendingDenials[requestID] = nil
            if let detail {
                requestOverridesByID[requestID] = resolveSettledRequestState(
                    decision: detail.decision,
                    resolver: detail.resolver,
                    delivery: .delivered,
                    viewerMemberRef: activeAssertion?.claims.sub,
                    roster: roster
                )
            } else {
                requestOverridesByID[requestID] = .resolverUnknown
            }
        } catch let error as CompanyWorkClientError {
            guard isCurrent(gen) else { return }
            handleRefusal(error)
        } catch {
            guard isCurrent(gen) else { return }
            clearViews()
        }
    }

    // MARK: - §14 Actor & Request State Resolution

    public func resolveActor(memberRef: String?, roster: CompanyWorkRosterLookup) -> CompanyWorkActorResolution {
        roster.resolve(memberRef: memberRef)
    }

    public func requestState(for item: CompanyWorkRequestItem,
                             viewerMemberRef: String? = nil,
                             roster: CompanyWorkRosterLookup) -> CompanyWorkRequestState {
        if let override = requestOverridesByID[item.id], item.status == .pending {
            return override
        }
        let effectiveViewer = viewerMemberRef ?? activeAssertion?.claims.sub
        switch item.status {
        case .pending:
            switch item.kind {
            case .approval:
                if item.remote.deny {
                    return .denyAvailable
                }
                if item.remote.reason == .notGranted {
                    return .readOnly
                }
                return .reviewOnHost
            case .question:
                return .reviewOnHost
            }
        case .expired:
            return .expired
        case .cancelled:
            return .cancelled
        case .resolved:
            return resolveSettledRequestState(
                decision: item.decision,
                resolver: item.resolver,
                delivery: item.delivery,
                viewerMemberRef: effectiveViewer,
                roster: roster
            )
        }
    }

    private func resolveSettledRequestState(decision: CompanyWorkRequestDecision?,
                                            resolver: CompanyWorkResolver?,
                                            delivery: CompanyWorkRequestDelivery?,
                                            viewerMemberRef: String?,
                                            roster: CompanyWorkRosterLookup) -> CompanyWorkRequestState {
        if delivery == .pending {
            return .recordedDeliveryPending
        }
        if delivery == .failed {
            return .deliveryFailed
        }
        switch resolver {
        case .hostLocal:
            return .resolvedAtHost
        case .unknown, .none:
            return .resolverUnknown
        case let .member(ref, _):
            if decision == .deny, let ref, let viewerMemberRef, ref == viewerMemberRef {
                return .deniedByYou
            }
            return .resolvedByTeammate(roster.resolve(memberRef: ref))
        }
    }

    // MARK: - Private State Transitions

    private var readableHost: CompanyWorkHostCard? {
        guard let summary, capabilities.isEnabled(for: summary.companyId), summary.workEnabled,
              summary.projectAccess == .onProject, summary.callerAuthority != nil,
              let host = summary.host, host.state == .active, host.online else { return nil }
        return host
    }

    private var writableAssertion: CompanyWorkValidatedReadAssertion? {
        guard readableHost != nil, summary?.callerAuthority?.canReplyOrDeny == true,
              let assertion = activeAssertion, assertion.claims.authority.canReplyOrDeny else { return nil }
        return assertion
    }

    private func isCurrent(_ gen: UInt64) -> Bool {
        gen == generation && !enforceViewFreshness() && !Task.isCancelled
    }

    // Generation checks discard late results. Also cancel the work itself so an
    // in-flight key prompt or request cannot outlive the authorizing session.
    private func withSignerSession<Value: Sendable>(
        _ operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let id = UUID()
        let task = Task {
            try Task.checkCancellation()
            return try await operation()
        }
        sessionCancellations[id] = { task.cancel() }
        defer { sessionCancellations[id] = nil }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func ensureFreshAssertion(companyID: NativeID, host: CompanyWorkHostCard,
                                      stillSelected: () -> Bool) async throws -> CompanyWorkValidatedReadAssertion {
        let gen = generation
        let now = clock()
        if let current = activeAssertion {
            try current.requireFresh(at: now)
            return current
        }
        let minted = try await withSignerSession { [client, signer] in
            try await client.mintReadAssertion(
                companyID: companyID, designationID: host.designationId, signer: signer, nonce: nil, now: now
            )
        }
        guard isCurrent(gen), stillSelected(), readableHost != nil else { throw CancellationError() }
        try minted.requireFresh(at: clock())
        guard minted.endpointURL.absoluteString == host.endpoint,
              minted.claims.designation.epoch == host.designationEpoch,
              minted.claims.designation.agen == host.agen else {
            throw CompanyWorkClientError.platformRefusal(code: .staleBinding, status: 409, minimumAcceptanceEpoch: nil)
        }
        // Concurrent list/detail mints share the first installed, still-live assertion.
        if let current = activeAssertion { return current }
        activeAssertion = minted
        scheduleExpiry()
        return minted
    }

    private func applySummary(_ fetched: CompanyWorkSummaryResponse) {
        if let previous = summary,
           previous.host?.designationId != fetched.host?.designationId ||
           previous.host?.designationEpoch != fetched.host?.designationEpoch ||
           previous.host?.agen != fetched.host?.agen || previous.host?.homeId != fetched.host?.homeId ||
           previous.host?.endpoint != fetched.host?.endpoint || previous.callerAuthority != fetched.callerAuthority ||
           !fetched.workEnabled || fetched.projectAccess != .onProject || fetched.host?.state != .active {
            wipeRenderedContentAndDrafts(reason: .accessRevoked)
        }
        if fetched.host?.online == false {
            clearViews()
            threadListState = .offline
            threadDetailState = .offline
        }
        summary = fetched
        if !fetched.workEnabled {
            entryState = .workOff
            hostCardState = fetched.host?.cardState ?? .suspendedWorkOff
            projectAccessState = fetched.projectAccess == .noneForYou ? .noneForYou : fetched.host.map {
                .onProject(projectID: $0.companyProjectId, projectName: $0.projectName)
            }
            return
        }
        if fetched.projectAccess == .noneForYou {
            threadListState = .denied
            entryState = .hostListed
            projectAccessState = .noneForYou
            hostCardState = nil
            return
        }
        guard let host = fetched.host else {
            entryState = .noHost
            hostCardState = nil
            projectAccessState = nil
            return
        }
        entryState = .hostListed
        hostCardState = host.cardState
        projectAccessState = .onProject(projectID: host.companyProjectId, projectName: host.projectName)
    }

    // All routes can revoke access. Process this before mapping an error to a
    // particular pane so a refusal can never leave another pane or draft live.
    @discardableResult
    private func handleRefusal(_ error: CompanyWorkClientError) -> Bool {
        let code: CompanyWorkPlatformRefusalCode
        switch error {
        case .capabilityOff: code = .capabilityOff
        case .unauthorized, .doorRefusal(.authorityChanged, _, _): code = .authorityDenied
        case let .platformRefusal(reason, _, _) where reason.isAuthorityRefusal ||
            reason == .grantSuperseded || reason == .badHostProof ||
            reason == .hostUnknown || reason == .staleBinding:
            code = reason
        case .assertionExpired, .assertionNotYetValid:
            wipeRenderedContentAndDrafts(reason: .viewExpired)
            return true
        case .doorRefusal(.notAvailable, _, _):
            wipeRenderedContentAndDrafts(reason: .accessRevoked)
            threadDetailState = .withdrawn
            return true
        case .offline:
            clearViews()
            threadListState = .offline
            threadDetailState = .offline
            hostCardState = .offline(lastSyncAt: summary?.host?.lastSyncAt)
            return false
        case .unavailable, .doorRefusal(.unavailable, _, _), .doorRefusal(.visibilityUnavailable, _, _),
             .doorRefusal(.viewChanged, _, _), .doorRefusal(.cursorStale, _, _):
            clearViews()
            return false
        default:
            return false
        }

        wipeAllMemory(reason: .accessRevoked, preserveActiveCompanyID: true, preserveCapabilities: code != .capabilityOff)
        threadListState = .denied
        threadDetailState = .withdrawn
        switch code {
        case .capabilityOff:
            entryState = .hidden
        case .noProject:
            entryState = .hostListed
            projectAccessState = .noneForYou
        case .hostUnknown:
            entryState = .noHost
        case .hostSuspended:
            entryState = .workOff
            hostCardState = .suspendedNeedsOwnerOrAdmin
        case .hostReleased:
            entryState = .hostListed
            hostCardState = .releasedSealed
        default:
            entryState = .denied
            projectAccessState = .error
        }
        return true
    }

    private func applySummaryError(_ error: CompanyWorkClientError) {
        guard !handleRefusal(error) else { return }
        if case .invalidContractResponse = error {
            // An invalid summary (including allowOnce=true) cannot leave a
            // previously authorized company usable behind the error state.
            wipeAllMemory(reason: .accessRevoked, preserveActiveCompanyID: true, preserveCapabilities: false)
        }
        entryState = .error
        if error == .offline { return }
        clearViews()
        if case .platformRefusal(.contractUnsupported, _, _) = error {
            hostCardState = .needsWorkUpdate
        } else {
            hostCardState = .unavailable
        }
    }

    private func applyThreadListError(_ error: CompanyWorkClientError) {
        guard !handleRefusal(error), error != .offline else { return }
        switch error {
        case .platformRefusal(.contractUnsupported, _, _), .doorRefusal(.contractUnsupported, _, _):
            hostCardState = .needsWorkUpdate
        default: break
        }
        threadListState = .unavailable
    }

    private func applyThreadDetailError(_ error: CompanyWorkClientError) {
        guard !handleRefusal(error), error != .offline else { return }
        if case .doorRefusal(.contractUnsupported, _, _) = error {
            hostCardState = .needsWorkUpdate
        }
        threadDetailState = .unavailable
    }

    private func applyReplyError(_ error: CompanyWorkClientError, draft: String) {
        // Recoverable errors preserve the reply draft (`failed (text kept)`).
        switch error {
        case .offline:
            replyState = .failed(preservedDraft: draft, reason: .offline)
        case .cancelled:
            replyState = .failed(preservedDraft: draft, reason: .cancelled)
        case .signerUnavailable:
            replyState = .failed(preservedDraft: draft, reason: .signerUnavailable)
        case .invalidReplyText:
            replyState = .failed(preservedDraft: draft, reason: .invalidReply)
        case let .platformRefusal(code, _, _):
            if code.isFundingRefusal {
                replyState = .refusedFunding(code)
            } else if code.isAuthorityRefusal {
                replyState = .refusedAuthority(code)
            } else if code == .rateLimited {
                replyState = .failed(preservedDraft: draft, reason: .rateLimited)
            } else {
                replyState = .failed(preservedDraft: draft, reason: .unavailable)
            }
        case let .doorRefusal(code, _, _):
            switch code {
            case .queueFull:
                replyState = .queueFull
            case .idempotencyConflict, .runChanged, .viewChanged:
                replyState = .failed(preservedDraft: draft, reason: .conflict)
            default:
                replyState = .failed(preservedDraft: draft, reason: .unavailable)
            }
        case .reservedKindNotEnabled:
            replyState = .refusedAuthority(.kindNotEnabled)
        default:
            replyState = .failed(preservedDraft: draft, reason: .unavailable)
        }
    }

    private func updateViewAge() {
        viewLoadedAt = [listLoadedAt, detailLoadedAt].compactMap { $0 }.min()
    }

    private func clearList() {
        listLoadedAt = nil
        threads = []
        threadCounts = nil
        threadsNextCursor = nil
        threadsViewToken = nil
        updateViewAge()
    }

    private func clearDetail() {
        detailLoadedAt = nil
        threadDetail = nil
        activeThreadID = nil
        updateViewAge()
    }

    private func clearViews() {
        listRevision &+= 1
        detailRevision &+= 1
        clearList()
        clearDetail()
        requestOverridesByID = [:]
        threadListState = .unavailable
        threadDetailState = .unavailable
    }

    private func wipeRenderedContentAndDrafts(reason: WipeReason) {
        generation &+= 1
        for cancel in sessionCancellations.values { cancel() }
        sessionCancellations.removeAll()
        lastWipeReason = reason
        expiryTask?.cancel()
        expiryTask = nil
        activeAssertion = nil
        clearViews()
        draftRevisions = [:]
        pendingReplies = [:]
        pendingDenials = [:]
        denying = []
        replyDraftsByThread = [:]
        replyThreadID = nil
        replyState = .idle
    }

    private func wipeAllMemory(reason: WipeReason,
                               preserveActiveCompanyID: Bool,
                               preserveCapabilities: Bool) {
        // Signer-only wipes must not discard a concurrent capability revocation
        // or strand a summary in .loading. Retire both reads on full resets.
        capabilityRevision &+= 1
        summaryRevision &+= 1
        wipeRenderedContentAndDrafts(reason: reason)
        summary = nil
        hostCardState = nil
        projectAccessState = nil
        selectedGroup = .needsYou
        entryState = .hidden
        threadListState = .loading
        threadDetailState = .loading
        if !preserveCapabilities { capabilities = .empty }
        if !preserveActiveCompanyID {
            activeCompanyID = nil
        }
    }
}
