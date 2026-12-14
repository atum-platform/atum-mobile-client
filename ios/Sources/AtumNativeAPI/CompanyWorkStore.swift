import Combine
import Foundation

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

@MainActor
public final class CompanyWorkStore: ObservableObject {
    // Active scope
    @Published public private(set) var activeCompanyID: NativeID?
    @Published public private(set) var generation: UInt64 = 0

    // §14 Entry, Host, & Project States
    @Published public private(set) var capabilities: CompanyWorkCapabilitiesResponse = .empty
    @Published public private(set) var entryState: CompanyWorkEntryState = .hidden
    @Published public private(set) var hostCardState: CompanyWorkHostCardState?
    @Published public private(set) var projectAccessState: CompanyWorkProjectAccessState?
    @Published public private(set) var summary: CompanyWorkSummaryResponse?

    // §14 Thread List State
    @Published public private(set) var selectedGroup: CompanyWorkThreadGroup = .needsYou
    @Published public private(set) var threadListState: CompanyWorkThreadListState = .loading
    @Published public private(set) var threadCounts: CompanyWorkThreadCounts?
    @Published public private(set) var threads: [CompanyWorkThreadRow] = []
    @Published public private(set) var threadsNextCursor: String?
    @Published public private(set) var threadsViewToken: String?

    // §14 Thread Detail State
    @Published public private(set) var activeThreadID: String?
    @Published public private(set) var threadDetailState: CompanyWorkThreadDetailState = .loading
    @Published public private(set) var threadDetail: CompanyWorkThreadDetailResponse?

    // §14 Reply & Request States (memory-only drafts)
    @Published public private(set) var replyDraftsByThread: [String: String] = [:]
    @Published public private(set) var replyState: CompanyWorkReplyState = .idle
    @Published public private(set) var requestOverridesByID: [String: CompanyWorkRequestState] = [:]

    // Freshness & Assertion (memory-only)
    @Published public private(set) var viewLoadedAt: Date?
    @Published public private(set) var lastWipeReason: WipeReason?
    public private(set) var activeAssertion: CompanyWorkValidatedReadAssertion?

    public enum WipeReason: Equatable, Sendable {
        case backgrounded
        case companySwitched
        case accountSwitched
        case signedOut
        case viewExpired
        case accessRevoked
    }

    private let client: any CompanyWorkClientProtocol
    private let signer: any CompanyWorkSigner
    private let clock: @Sendable () -> Date
    private let uuidGenerator: @Sendable () -> NativeID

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
        guard let viewLoadedAt else { return nil }
        let viewCap = viewLoadedAt.addingTimeInterval(CompanyWorkContract.viewMaxAgeSeconds)
        if let assertion = activeAssertion {
            return min(viewCap, assertion.expiresAtDate)
        }
        return viewCap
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
        wipeAllMemory(reason: .backgrounded, preserveActiveCompanyID: true, preserveCapabilities: true)
    }

    /// Switches Team Space company context, immediately wiping all prior company views & drafts.
    public func switchCompany(to companyID: NativeID?) {
        guard companyID != activeCompanyID else { return }
        wipeAllMemory(reason: .companySwitched, preserveActiveCompanyID: false, preserveCapabilities: true)
        activeCompanyID = companyID
        if let companyID {
            entryState = capabilities.isEnabled(for: companyID) ? .loading : .hidden
        } else {
            entryState = .hidden
        }
    }

    /// Immediate full wipe on account switch (including capability cache).
    public func handleAccountSwitch() {
        wipeAllMemory(reason: .accountSwitched, preserveActiveCompanyID: false, preserveCapabilities: false)
    }

    /// Immediate full wipe on sign-out (including capability cache).
    public func handleSignOut() {
        wipeAllMemory(reason: .signedOut, preserveActiveCompanyID: false, preserveCapabilities: false)
    }

    // MARK: - Draft Management (Memory-Only)

    public func updateReplyDraft(_ text: String, for threadID: String) {
        if text.isEmpty {
            replyDraftsByThread.removeValue(forKey: threadID)
        } else {
            replyDraftsByThread[threadID] = text
        }
        if case .failed = replyState {
            replyState = .idle
        }
    }

    public func replyDraft(for threadID: String) -> String {
        replyDraftsByThread[threadID] ?? ""
    }

    // MARK: - Capability Probe & Summary Entry (§10.4, §14)

    /// Probes `GET /api/matrix/v1/company-capabilities` (`Atum-Company-Work: 1`).
    /// Fail-closed: any error or `allowOnce == true` collapses to `.empty` and hides entry.
    public func loadCapabilities(for companyID: NativeID) async {
        if activeCompanyID != companyID {
            switchCompany(to: companyID)
        }
        let gen = generation
        do {
            let fetched = try await client.fetchCapabilities()
            guard gen == generation, activeCompanyID == companyID else { return }
            capabilities = fetched
            if !fetched.isEnabled(for: companyID) {
                entryState = .hidden
                hostCardState = nil
                projectAccessState = nil
                summary = nil
            }
        } catch {
            guard gen == generation, activeCompanyID == companyID else { return }
            capabilities = .empty
            entryState = .hidden
            hostCardState = nil
            projectAccessState = nil
            summary = nil
        }
    }

    /// Loads Team Space -> Work summary for `companyID`.
    /// Strict fail-closed gate: if capability is off/absent, stays `.hidden` and makes ZERO route calls.
    public func loadSummary(for companyID: NativeID) async {
        if activeCompanyID != companyID {
            switchCompany(to: companyID)
        }
        guard capabilities.isEnabled(for: companyID) else {
            entryState = .hidden
            return
        }
        let gen = generation
        entryState = .loading
        do {
            let fetched = try await client.fetchWorkSummary(companyID: companyID)
            guard gen == generation, activeCompanyID == companyID else { return }
            applySummary(fetched)
        } catch let error as CompanyWorkClientError {
            guard gen == generation, activeCompanyID == companyID else { return }
            applySummaryError(error)
        } catch {
            guard gen == generation, activeCompanyID == companyID else { return }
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
        let targetGroup = group ?? selectedGroup
        selectedGroup = targetGroup

        guard let summary else {
            await loadSummary(for: companyID)
            guard self.summary != nil else { return }
            return await loadThreads(group: targetGroup)
        }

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

        guard host.state == .active else {
            hostCardState = host.cardState
            threads = []
            threadListState = host.state == .suspended ? .denied : .unavailable
            return
        }

        guard host.online else {
            hostCardState = .offline(lastSyncAt: host.lastSyncAt)
            threads = []
            threadListState = .offline
            return
        }

        let gen = generation
        threadListState = threads.isEmpty ? .loading : .refreshing

        do {
            let assertion = try await ensureFreshAssertion(companyID: companyID, designationID: host.designationId)
            guard gen == generation, activeCompanyID == companyID else { return }

            let page = try await client.fetchThreads(
                assertion: assertion,
                group: targetGroup,
                cursor: nil,
                now: clock()
            )
            guard gen == generation, activeCompanyID == companyID else { return }

            if case let .first(firstPage) = page {
                threadCounts = firstPage.counts
                threads = firstPage.threads
                threadsNextCursor = firstPage.next
                threadsViewToken = firstPage.view
                viewLoadedAt = clock()
                threadListState = firstPage.threads.isEmpty ? .empty : .live
            }
        } catch let error as CompanyWorkClientError {
            guard gen == generation, activeCompanyID == companyID else { return }
            applyThreadListError(error)
        } catch {
            guard gen == generation, activeCompanyID == companyID else { return }
            threadListState = .unavailable
        }
    }

    public func loadThreadDetail(threadID: String) async {
        guard let companyID = activeCompanyID,
              capabilities.isEnabled(for: companyID),
              let summary,
              summary.projectAccess == .onProject,
              let host = summary.host else {
            return
        }

        let gen = generation
        let isSameThread = (activeThreadID == threadID && threadDetail != nil)
        activeThreadID = threadID
        threadDetailState = isSameThread ? .refreshing : .loading

        do {
            let assertion = try await ensureFreshAssertion(companyID: companyID, designationID: host.designationId)
            guard gen == generation, activeCompanyID == companyID, activeThreadID == threadID else { return }

            let previousView = threadDetail?.view
            let detail = try await client.fetchThreadDetail(
                assertion: assertion,
                threadID: threadID,
                olderCursor: nil,
                now: clock()
            )
            guard gen == generation, activeCompanyID == companyID, activeThreadID == threadID else { return }

            threadDetail = detail
            viewLoadedAt = clock()
            if let previousView, previousView != detail.view {
                threadDetailState = .replaced
            } else if detail.older != nil {
                threadDetailState = .partial
            } else {
                threadDetailState = .live
            }
        } catch let error as CompanyWorkClientError {
            guard gen == generation, activeCompanyID == companyID, activeThreadID == threadID else { return }
            applyThreadDetailError(error)
        } catch {
            guard gen == generation, activeCompanyID == companyID, activeThreadID == threadID else { return }
            threadDetailState = .unavailable
        }
    }

    // MARK: - Mutations (Mobile M1 v1: Reply & Deny ONLY)

    /// Sends a `Reply` for `threadID`.
    /// - Preserves draft text on recoverable failure (`failed (text kept)`).
    /// - Clears draft text on `.started` / `.queued`.
    /// - Fenced by `generation`: a failure arriving after background wipe CANNOT restore cleared drafts.
    public func sendReply(threadID: String) async {
        guard let companyID = activeCompanyID,
              capabilities.isEnabled(for: companyID),
              let host = summary?.host else {
            return
        }
        let draft = replyDraft(for: threadID)
        guard !draft.isEmpty else { return }

        let gen = generation
        replyState = .sending
        let actionID = uuidGenerator()
        let messageID = uuidGenerator()

        do {
            let assertion = try await ensureFreshAssertion(companyID: companyID, designationID: host.designationId)
            guard gen == generation, activeCompanyID == companyID else { return }

            let envelope = try await client.issueReplyTicket(
                context: assertion.bindingContext,
                threadID: threadID,
                messageID: messageID,
                text: draft,
                actionID: actionID,
                signer: signer,
                now: clock()
            )
            guard gen == generation, activeCompanyID == companyID else { return }

            let response = try await client.submitReply(
                assertion: assertion,
                ticketEnvelope: envelope,
                text: draft,
                now: clock()
            )
            guard gen == generation, activeCompanyID == companyID else { return }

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
                replyState = .started(messageID: messageID, runID: "unknown")
            }
        } catch let error as CompanyWorkClientError {
            // Stale-response & post-wipe fence: NEVER restore a wiped draft!
            guard gen == generation, activeCompanyID == companyID else { return }
            applyReplyError(error, threadID: threadID, draft: draft)
        } catch {
            guard gen == generation, activeCompanyID == companyID else { return }
            replyDraftsByThread[threadID] = draft
            replyState = .failed(preservedDraft: draft, reason: .unavailable)
        }
    }

    /// Sends a `Deny` for a pending approval request (`Mobile M1 v1`).
    public func denyRequest(threadID: String,
                            requestID: String,
                            evidenceSha256: String? = nil,
                            roster: CompanyWorkRosterLookup = .unavailable) async {
        guard let companyID = activeCompanyID,
              capabilities.isEnabled(for: companyID),
              let host = summary?.host else {
            return
        }

        let gen = generation
        let actionID = uuidGenerator()

        do {
            let assertion = try await ensureFreshAssertion(companyID: companyID, designationID: host.designationId)
            guard gen == generation, activeCompanyID == companyID else { return }

            let envelope = try await client.issueDenyTicket(
                context: assertion.bindingContext,
                threadID: threadID,
                requestID: requestID,
                evidenceSha256: evidenceSha256,
                cause: .user,
                actionID: actionID,
                signer: signer,
                now: clock()
            )
            guard gen == generation, activeCompanyID == companyID else { return }

            let response = try await client.submitDeny(
                assertion: assertion,
                ticketEnvelope: envelope,
                now: clock()
            )
            guard gen == generation, activeCompanyID == companyID else { return }

            switch response {
            case .recorded(_, _, .pending):
                requestOverridesByID[requestID] = .recordedDeliveryPending
            case .recorded(_, _, .delivered):
                requestOverridesByID[requestID] = .deniedByYou
            case .recorded(_, _, .failed):
                requestOverridesByID[requestID] = .deliveryFailed
            case .recorded(_, _, .unknown), .prunedUnknown:
                requestOverridesByID[requestID] = .recordedDeliveryPending
            }
        } catch let CompanyWorkClientError.doorRefusal(.alreadyResolved, _, detail) {
            guard gen == generation, activeCompanyID == companyID else { return }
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
            guard gen == generation, activeCompanyID == companyID else { return }
            if case .platformRefusal(let code, _, _) = error, code.isAuthorityRefusal {
                handleAccessRevoked(code: code)
            } else if case .doorRefusal(.authorityChanged, _, _) = error {
                wipeRenderedContentAndDrafts(reason: .accessRevoked)
                threadListState = .denied
                threadDetailState = .withdrawn
            }
        } catch {
            guard gen == generation, activeCompanyID == companyID else { return }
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

    private func ensureFreshAssertion(companyID: NativeID,
                                      designationID: NativeID) async throws -> CompanyWorkValidatedReadAssertion {
        let now = clock()
        if let current = activeAssertion,
           current.claims.company == companyID,
           current.claims.designation.id == designationID,
           (try? current.requireFresh(at: now)) != nil {
            return current
        }
        let minted = try await client.mintReadAssertion(
            companyID: companyID,
            designationID: designationID,
            signer: signer,
            nonce: nil,
            now: now
        )
        activeAssertion = minted
        return minted
    }

    private func applySummary(_ fetched: CompanyWorkSummaryResponse) {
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

    private func applySummaryError(_ error: CompanyWorkClientError) {
        switch error {
        case .capabilityOff:
            entryState = .hidden
            hostCardState = nil
            projectAccessState = nil
            summary = nil
        case let .platformRefusal(code, _, _):
            switch code {
            case .capabilityOff:
                entryState = .hidden
            case .notMember, .authorityDenied, .deviceNotRegistered:
                entryState = .denied
                projectAccessState = .error
            case .noProject:
                entryState = .hostListed
                projectAccessState = .noneForYou
                hostCardState = nil
            case .hostUnknown:
                entryState = .noHost
                hostCardState = nil
            case .hostSuspended:
                entryState = .workOff
                hostCardState = .suspendedNeedsOwnerOrAdmin
            case .hostReleased:
                entryState = .hostListed
                hostCardState = .releasedSealed
            case .contractUnsupported:
                entryState = .error
                hostCardState = .needsWorkUpdate
            case .hostUnavailable, .unavailable:
                entryState = .error
                hostCardState = .unavailable
            default:
                entryState = .error
                hostCardState = .unavailable
            }
        case .offline:
            entryState = .error
            hostCardState = .offline(lastSyncAt: summary?.host?.lastSyncAt)
        default:
            entryState = .error
            hostCardState = .unavailable
        }
    }

    private func applyThreadListError(_ error: CompanyWorkClientError) {
        switch error {
        case .offline:
            threadListState = .offline
            hostCardState = .offline(lastSyncAt: summary?.host?.lastSyncAt)
        case .capabilityOff:
            wipeAllMemory(reason: .accessRevoked, preserveActiveCompanyID: true, preserveCapabilities: false)
            entryState = .hidden
        case let .platformRefusal(code, _, _):
            if code == .noProject {
                projectAccessState = .noneForYou
                threads = []
                threadListState = .denied
            } else if code.isAuthorityRefusal {
                handleAccessRevoked(code: code)
            } else if code == .contractUnsupported {
                hostCardState = .needsWorkUpdate
                threadListState = .unavailable
            } else {
                threadListState = .unavailable
            }
        case let .doorRefusal(code, _, _):
            switch code {
            case .authorityChanged:
                wipeRenderedContentAndDrafts(reason: .accessRevoked)
                threadListState = .denied
            case .contractUnsupported:
                hostCardState = .needsWorkUpdate
                threadListState = .unavailable
            default:
                threadListState = .unavailable
            }
        case .assertionExpired:
            activeAssertion = nil
            threadListState = .unavailable
        default:
            threadListState = .unavailable
        }
    }

    private func applyThreadDetailError(_ error: CompanyWorkClientError) {
        switch error {
        case .offline:
            threadDetailState = .offline
        case let .doorRefusal(code, _, _):
            switch code {
            case .notAvailable, .authorityChanged:
                threadDetail = nil
                threadDetailState = .withdrawn
                if code == .authorityChanged {
                    wipeRenderedContentAndDrafts(reason: .accessRevoked)
                }
            case .contractUnsupported:
                hostCardState = .needsWorkUpdate
                threadDetailState = .unavailable
            default:
                threadDetailState = .unavailable
            }
        case let .platformRefusal(code, _, _) where code.isAuthorityRefusal:
            handleAccessRevoked(code: code)
            threadDetailState = .withdrawn
        default:
            threadDetailState = .unavailable
        }
    }

    private func applyReplyError(_ error: CompanyWorkClientError, threadID: String, draft: String) {
        // Recoverable errors preserve the reply draft (`failed (text kept)`).
        switch error {
        case .offline:
            replyDraftsByThread[threadID] = draft
            replyState = .failed(preservedDraft: draft, reason: .offline)
        case .cancelled:
            replyDraftsByThread[threadID] = draft
            replyState = .failed(preservedDraft: draft, reason: .cancelled)
        case .signerUnavailable:
            replyDraftsByThread[threadID] = draft
            replyState = .failed(preservedDraft: draft, reason: .signerUnavailable)
        case .invalidReplyText:
            replyDraftsByThread[threadID] = draft
            replyState = .failed(preservedDraft: draft, reason: .invalidReply)
        case let .platformRefusal(code, _, _):
            replyDraftsByThread[threadID] = draft
            if code.isFundingRefusal {
                replyState = .refusedFunding(code)
            } else if code.isAuthorityRefusal {
                replyState = .refusedAuthority(code)
                if code == .notMember || code == .noProject || code == .capabilityOff {
                    handleAccessRevoked(code: code)
                }
            } else if code == .rateLimited {
                replyState = .failed(preservedDraft: draft, reason: .rateLimited)
            } else {
                replyState = .failed(preservedDraft: draft, reason: .unavailable)
            }
        case let .doorRefusal(code, _, _):
            replyDraftsByThread[threadID] = draft
            switch code {
            case .queueFull:
                replyState = .queueFull
            case .authorityChanged:
                replyState = .refusedAuthority(.authorityDenied)
                wipeRenderedContentAndDrafts(reason: .accessRevoked)
            case .idempotencyConflict, .runChanged, .viewChanged:
                replyState = .failed(preservedDraft: draft, reason: .conflict)
            default:
                replyState = .failed(preservedDraft: draft, reason: .unavailable)
            }
        case .reservedKindNotEnabled:
            replyDraftsByThread[threadID] = draft
            replyState = .refusedAuthority(.kindNotEnabled)
        default:
            replyDraftsByThread[threadID] = draft
            replyState = .failed(preservedDraft: draft, reason: .unavailable)
        }
    }

    private func handleAccessRevoked(code: CompanyWorkPlatformRefusalCode) {
        wipeRenderedContentAndDrafts(reason: .accessRevoked)
        if code == .capabilityOff {
            entryState = .hidden
        } else if code == .noProject {
            projectAccessState = .noneForYou
            threadListState = .denied
        } else {
            entryState = .denied
            threadListState = .denied
        }
    }

    private func wipeRenderedContentAndDrafts(reason: WipeReason) {
        generation &+= 1
        lastWipeReason = reason
        activeAssertion = nil
        viewLoadedAt = nil
        threads = []
        threadCounts = nil
        threadsNextCursor = nil
        threadsViewToken = nil
        threadDetail = nil
        activeThreadID = nil
        replyDraftsByThread = [:]
        replyState = .idle
        requestOverridesByID = [:]
    }

    private func wipeAllMemory(reason: WipeReason,
                               preserveActiveCompanyID: Bool,
                               preserveCapabilities: Bool) {
        wipeRenderedContentAndDrafts(reason: reason)
        summary = nil
        hostCardState = nil
        projectAccessState = nil
        threadListState = .loading
        threadDetailState = .loading
        if !preserveCapabilities {
            capabilities = .empty
            entryState = .hidden
        }
        if !preserveActiveCompanyID {
            activeCompanyID = nil
        }
    }
}
