import Combine
import Foundation

/// Typed failures surfaced by `CompanyBotProfileStore`.
/// Never carries raw server bodies or credentials.
public enum CompanyBotProfileFailure: Error, Equatable, Sendable {
    case disabled
    case forbidden
    case unauthenticated
    case invalid
    case nameReserved
    case conflict
    case revisionConflict
    case handleUnavailable
    case handleReserved
    case renameTooSoon(retryAfterSeconds: Int, retryAt: Date)
    case unavailable
    case transportUnavailable
    case invalidResponse
    case writeInProgress
    case cancelled
    case unbound

    init(_ error: any Error, now: Date) {
        if let failure = error as? CompanyBotProfileFailure {
            self = failure
            return
        }
        if let wire = error as? CompanyBotProfileWireError {
            switch wire {
            case .disabled: self = .disabled
            case .forbidden: self = .forbidden
            case .unauthenticated: self = .unauthenticated
            case .invalid: self = .invalid
            case .nameReserved: self = .nameReserved
            case .conflict: self = .conflict
            case .revisionConflict: self = .revisionConflict
            case .handleUnavailable: self = .handleUnavailable
            case .handleReserved: self = .handleReserved
            case let .renameTooSoon(seconds):
                self = .renameTooSoon(retryAfterSeconds: seconds,
                                      retryAt: now.addingTimeInterval(TimeInterval(seconds)))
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
        if error is NativeDispatchBlocked || error is CancellationError {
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

/// Owner's unsaved editor draft, preserved intact across `409 revision_conflict`
/// background refetches so the user's edits are never clobbered.
public struct CompanyBotProfileDraft: Equatable, Sendable {
    public var displayName: String?
    public var avatarMxc: CompanyBotAvatarPatch
    public var soul: String?

    public init(displayName: String? = nil,
                avatarMxc: CompanyBotAvatarPatch = .unchanged,
                soul: String? = nil) {
        self.displayName = displayName
        self.avatarMxc = avatarMxc
        self.soul = soul
    }

    public var isEmpty: Bool {
        displayName == nil && avatarMxc == .unchanged && soul == nil
    }
}

/// Account- and company-scoped `@MainActor` store for `atum.company-bot-profile/1`.
///
/// Key invariants:
/// - Strictly fenced by `(accountID, companyID, generation)`: switching account,
///   signing out, switching companies, or entering Personal space immediately wipes
///   all cached state, drafts, cooldowns, and cancels/discards in-flight tasks.
/// - Non-owner (`canEdit == false`) NEVER exposes edit actions, NEVER retains owner
///   `definition`, and refuses write/handle-check mutations locally.
/// - Single-flight `refresh()` coalesces concurrent reads; single-flight write guard
///   prevents overlapping profile/handle mutations from racing on `profileRevision`.
/// - On `409 revision_conflict`, preserves `unsavedDraft`, marks
///   `hasConflictNeedingReview = true`, and refetches the latest server profile so
///   the user can retry cleanly without losing their draft.
/// - Surfaces `429 rename_too_soon` with both `retryAfterSeconds` and computed
///   `renameCooldownUntil`.
@MainActor public final class CompanyBotProfileStore: ObservableObject {
    public enum State: Equatable, Sendable {
        case idle
        case loading
        case loaded(CompanyBotProfileView)
        case disabled
        case forbidden
        case failed(CompanyBotProfileFailure)
    }

    public enum HandleCheckState: Equatable, Sendable {
        case idle
        case checking(handle: String)
        case result(CompanyBotHandleCheckResponse)
        case failed(CompanyBotProfileFailure)
    }

    public var onChange: (@MainActor (State) -> Void)?

    /// Optional external fence verified before every dispatch (`NativeDispatchGate`)
    /// and before adopting every answer (e.g., open space / active session check).
    public var externalScopeCheck: (@MainActor (_ accountID: String, _ companyID: NativeID) -> Bool)?

    @Published public private(set) var accountID: String?
    @Published public private(set) var companyID: NativeID?
    @Published public private(set) var state: State = .idle
    @Published public private(set) var profile: CompanyBotProfileView?
    @Published public private(set) var isStale: Bool = false
    @Published public private(set) var isSaving: Bool = false
    @Published public private(set) var lastError: CompanyBotProfileFailure?
    @Published public private(set) var unsavedDraft: CompanyBotProfileDraft?
    @Published public private(set) var hasConflictNeedingReview: Bool = false
    @Published public private(set) var handleCheckState: HandleCheckState = .idle
    @Published public private(set) var renameCooldownSeconds: Int?
    @Published public private(set) var renameCooldownUntil: Date?
    @Published public private(set) var writePermissionRevoked: Bool = false

    private var api: (any CompanyBotProfileAPI)?
    private var generation: UInt64 = 0
    private var refreshNonce: UInt64 = 0
    private var handleCheckNonce: UInt64 = 0
    private var highestProfileRevision: Int64 = 0
    private var refreshTask: Task<Void, Never>?
    private var handleCheckTask: Task<HandleCheckState, Never>?
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = Date.init) {
        self.now = now
    }

    /// True iff a profile is loaded for the active scope, the server authorized
    /// `canEdit == true` (current workspace owner), and no write denial revoked it.
    public var canEdit: Bool {
        guard !writePermissionRevoked, let profile, profile.canEdit else { return false }
        return true
    }

    /// Owner-only bot definition. Always `nil` for non-owners or when write
    /// permission has been revoked.
    public var ownerDefinition: CompanyBotDefinition? {
        guard canEdit else { return nil }
        return profile?.definition
    }

    /// Current monotonic scope generation (exposed for deterministic diagnostics/tests).
    public var currentGeneration: UInt64 { generation }

    // MARK: - Scope Lifecycle & Fencing

    /// Bind an authenticated account. Switching accounts or signing out (`nil`)
    /// immediately wipes all cached state, drafts, cooldowns, and advances `generation`.
    public func bind(accountID: String?) {
        guard self.accountID != accountID else { return }
        wipeForScopeChange(nextAccountID: accountID, nextCompanyID: nil, clearAPI: true)
    }

    /// Bind an account and attach its API transport in one call.
    public func bind(accountID: String?, api: (any CompanyBotProfileAPI)?) {
        if self.accountID != accountID {
            bind(accountID: accountID)
        }
        if accountID != nil {
            setAPI(api)
        }
    }

    /// Replace the API transport for the currently bound account.
    public func setAPI(_ api: (any CompanyBotProfileAPI)?) {
        generation &+= 1
        refreshNonce &+= 1
        handleCheckNonce &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        handleCheckTask?.cancel()
        handleCheckTask = nil
        isSaving = false
        self.api = accountID == nil ? nil : api
        if state == .loading {
            setState(profile.map { .loaded($0) } ?? .idle)
        }
    }

    /// Switch the active Team Space, or pass `nil` when entering Personal space.
    /// Immediately wipes the prior company's profile, draft, cooldown, and handle check.
    public func selectCompany(_ companyID: NativeID?) {
        let resolved: NativeID? = accountID == nil ? nil : companyID
        guard self.companyID != resolved else { return }
        wipeForScopeChange(nextAccountID: accountID, nextCompanyID: resolved, clearAPI: false)
    }

    /// Convenience for switching to Personal space (wipes Team Space bot state).
    public func enterPersonalSpace() {
        selectCompany(nil)
    }

    /// Convenience for signing out (wipes account, company, and all cached state).
    public func signOut() {
        bind(accountID: nil)
    }

    // MARK: - Draft Management (Owner-Only)

    /// Store or update the owner's unsaved draft. Ignored if viewer is not the owner.
    public func setUnsavedDraft(_ draft: CompanyBotProfileDraft?) {
        guard canEdit else {
            unsavedDraft = nil
            return
        }
        unsavedDraft = (draft?.isEmpty == true) ? nil : draft
        if unsavedDraft == nil {
            hasConflictNeedingReview = false
        }
    }

    public func clearConflictNotice() {
        hasConflictNeedingReview = false
    }

    // MARK: - Reads (Single-Flight)

    /// Fetches `GET /api/matrix/v1/companies/{companyId}/bot-profile`.
    /// Coalesces concurrent calls in the same `(accountID, companyID, generation)` scope.
    public func refresh() async {
        guard let expectedAccountID = accountID,
              let expectedCompanyID = companyID,
              let currentAPI = api,
              externalScopeCheck?(expectedAccountID, expectedCompanyID) ?? true else { return }

        if let existingTask = refreshTask {
            await existingTask.value
            return
        }

        let epoch = generation
        let readNonce = refreshNonce
        let scopeGate: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.isCurrentScope(accountID: expectedAccountID, companyID: expectedCompanyID, epoch: epoch)
                && self.refreshNonce == readNonce
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.generation == epoch, self.refreshNonce == readNonce {
                    self.refreshTask = nil
                    if self.state == .loading {
                        self.setState(self.profile.map { .loaded($0) } ?? .idle)
                    }
                }
            }
            guard scopeGate(), !Task.isCancelled else { return }
            do {
                let view = try await currentAPI.companyBotProfile(companyID: expectedCompanyID,
                                                                  isCurrent: scopeGate)
                guard scopeGate(), !Task.isCancelled else { return }
                guard view.companyId == expectedCompanyID else {
                    throw NativeDomainClientFailure.invalidResponse
                }
                self.adoptProfile(view, preserveDraft: true, clearConflict: false, clearError: true)
            } catch {
                guard scopeGate(), !Task.isCancelled else { return }
                let failure = CompanyBotProfileFailure(error, now: self.now())
                switch failure {
                case .disabled:
                    self.clearLoadedData(nextState: .disabled, error: nil)
                case .forbidden:
                    self.writePermissionRevoked = true
                    self.clearLoadedData(nextState: .forbidden, error: .forbidden)
                default:
                    if let existing = self.profile {
                        self.isStale = true
                        self.lastError = failure
                        self.setState(.loaded(existing))
                    } else {
                        self.lastError = failure
                        self.setState(.failed(failure))
                    }
                }
            }
        }

        refreshTask = task
        if profile == nil {
            isStale = false
            lastError = nil
            setState(.loading)
        }
        await task.value
    }

    // MARK: - Owner Mutations (Single-Flight, CAS Conflict Recovery)

    /// Submits `POST /api/matrix/v1/companies/{companyId}/bot-profile` with CAS
    /// `expectedProfileRevision`. Preserves `unsavedDraft` and refetches the latest
    /// profile on `409 revision_conflict`.
    @discardableResult
    public func saveProfile(
        requestId: NativeID? = nil,
        expectedProfileRevision: Int64? = nil,
        expectedDefinitionRevision: Int64? = nil,
        displayName: String? = nil,
        avatarMxc: CompanyBotAvatarPatch = .unchanged,
        definition: CompanyBotDefinition? = nil
    ) async throws -> CompanyBotProfileView {
        guard let expectedAccountID = accountID,
              let expectedCompanyID = companyID,
              let currentAPI = api else {
            throw CompanyBotProfileFailure.unbound
        }
        if let loaded = profile, !loaded.canEdit {
            throw CompanyBotProfileFailure.forbidden
        }
        if writePermissionRevoked {
            throw CompanyBotProfileFailure.forbidden
        }
        guard !isSaving else {
            throw CompanyBotProfileFailure.writeInProgress
        }
        guard let revision = expectedProfileRevision ?? profile?.profileRevision else {
            throw CompanyBotProfileFailure.invalid
        }

        let resolvedRequestID: NativeID
        if let requestId {
            resolvedRequestID = requestId
        } else {
            resolvedRequestID = try NativeID(UUID().uuidString.lowercased())
        }

        let writeRequest: CompanyBotProfileWriteRequest
        do {
            writeRequest = try CompanyBotProfileWriteRequest(
                requestId: resolvedRequestID,
                expectedProfileRevision: revision,
                expectedDefinitionRevision: expectedDefinitionRevision,
                displayName: displayName,
                avatarMxc: avatarMxc,
                definition: definition
            )
        } catch {
            throw CompanyBotProfileFailure.invalid
        }

        let epoch = generation
        let scopeGate: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.isCurrentScope(accountID: expectedAccountID, companyID: expectedCompanyID, epoch: epoch)
        }
        guard scopeGate() else { throw CompanyBotProfileFailure.cancelled }

        // Keep an explicit unsaved draft snapshot so a 409 conflict never loses user input.
        if unsavedDraft == nil {
            unsavedDraft = CompanyBotProfileDraft(
                displayName: displayName,
                avatarMxc: avatarMxc,
                soul: definition?.soul
            )
        }

        isSaving = true
        defer {
            if generation == epoch {
                isSaving = false
            }
        }

        do {
            let updated = try await currentAPI.updateCompanyBotProfile(companyID: expectedCompanyID,
                                                                       writeRequest,
                                                                       isCurrent: scopeGate)
            guard scopeGate(), !Task.isCancelled else {
                throw CompanyBotProfileFailure.cancelled
            }
            guard updated.companyId == expectedCompanyID else {
                lastError = .invalidResponse
                throw CompanyBotProfileFailure.invalidResponse
            }
            adoptProfile(updated, preserveDraft: false, clearConflict: true, clearError: true)
            return updated
        } catch {
            guard scopeGate(), !Task.isCancelled else {
                throw CompanyBotProfileFailure.cancelled
            }
            let failure = CompanyBotProfileFailure(error, now: now())
            if failure == .revisionConflict {
                hasConflictNeedingReview = true
                lastError = .revisionConflict
                // Refetch the authoritative latest revision while keeping `unsavedDraft` intact.
                await refetchAfterConflict(expectedAccountID: expectedAccountID,
                                           expectedCompanyID: expectedCompanyID,
                                           epoch: epoch)
                throw CompanyBotProfileFailure.revisionConflict
            }
            if failure == .forbidden {
                writePermissionRevoked = true
                unsavedDraft = nil
                hasConflictNeedingReview = false
                lastError = .forbidden
                refreshNonce &+= 1
                refreshTask?.cancel()
                refreshTask = nil
                schedulePostDenialRefresh(epoch: epoch)
                throw CompanyBotProfileFailure.forbidden
            }
            if failure == .disabled {
                clearLoadedData(nextState: .disabled, error: nil)
                throw CompanyBotProfileFailure.disabled
            }
            lastError = failure
            throw failure
        }
    }

    /// Submits `POST /api/matrix/v1/companies/{companyId}/bot-profile/handle`.
    /// Enforces `_bot` suffix before transport and surfaces `429 rename_too_soon`
    /// cooldown timing cleanly.
    @discardableResult
    public func updateHandle(
        _ rawHandle: String,
        requestId: NativeID? = nil
    ) async throws -> CompanyBotHandleWriteResponse {
        guard let expectedAccountID = accountID,
              let expectedCompanyID = companyID,
              let currentAPI = api else {
            throw CompanyBotProfileFailure.unbound
        }
        if let loaded = profile, !loaded.canEdit {
            throw CompanyBotProfileFailure.forbidden
        }
        if writePermissionRevoked {
            throw CompanyBotProfileFailure.forbidden
        }
        guard !isSaving else {
            throw CompanyBotProfileFailure.writeInProgress
        }

        let resolvedRequestID: NativeID
        if let requestId {
            resolvedRequestID = requestId
        } else {
            resolvedRequestID = try NativeID(UUID().uuidString.lowercased())
        }

        let writeRequest: CompanyBotHandleWriteRequest
        do {
            writeRequest = try CompanyBotHandleWriteRequest(requestId: resolvedRequestID, handle: rawHandle)
        } catch {
            throw CompanyBotProfileFailure.invalid
        }

        let epoch = generation
        let scopeGate: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.isCurrentScope(accountID: expectedAccountID, companyID: expectedCompanyID, epoch: epoch)
        }
        guard scopeGate() else { throw CompanyBotProfileFailure.cancelled }

        isSaving = true
        defer {
            if generation == epoch {
                isSaving = false
            }
        }

        do {
            let response = try await currentAPI.updateCompanyBotHandle(companyID: expectedCompanyID,
                                                                       writeRequest,
                                                                       isCurrent: scopeGate)
            guard scopeGate(), !Task.isCancelled else {
                throw CompanyBotProfileFailure.cancelled
            }
            renameCooldownSeconds = nil
            renameCooldownUntil = nil
            lastError = nil
            adoptHandleWrite(response)
            return response
        } catch {
            guard scopeGate(), !Task.isCancelled else {
                throw CompanyBotProfileFailure.cancelled
            }
            let failure = CompanyBotProfileFailure(error, now: now())
            switch failure {
            case let .renameTooSoon(seconds, retryAt):
                renameCooldownSeconds = seconds
                renameCooldownUntil = retryAt
                lastError = failure
            case .forbidden:
                writePermissionRevoked = true
                unsavedDraft = nil
                hasConflictNeedingReview = false
                lastError = .forbidden
                refreshNonce &+= 1
                refreshTask?.cancel()
                refreshTask = nil
                schedulePostDenialRefresh(epoch: epoch)
            case .disabled:
                clearLoadedData(nextState: .disabled, error: nil)
            default:
                lastError = failure
            }
            throw failure
        }
    }

    // MARK: - Debounced & Fenced Handle Availability Check

    /// Schedules a debounced, scope- and nonce-fenced handle availability check.
    /// Any previously scheduled check is cancelled immediately.
    @discardableResult
    public func scheduleHandleCheck(
        _ rawHandle: String,
        debounceNanoseconds: UInt64 = 300_000_000
    ) -> Task<HandleCheckState, Never> {
        handleCheckNonce &+= 1
        handleCheckTask?.cancel()

        let task = Task { @MainActor [weak self] () -> HandleCheckState in
            guard let self else { return .idle }
            return await self.performHandleCheck(rawHandle,
                                                 debounceNanoseconds: debounceNanoseconds,
                                                 expectedNonce: self.handleCheckNonce)
        }
        handleCheckTask = task
        return task
    }

    /// Runs a fenced handle availability check immediately (no debounce).
    @discardableResult
    public func checkHandle(_ rawHandle: String) async -> HandleCheckState {
        await scheduleHandleCheck(rawHandle, debounceNanoseconds: 0).value
    }

    public func clearHandleCheck() {
        handleCheckNonce &+= 1
        handleCheckTask?.cancel()
        handleCheckTask = nil
        handleCheckState = .idle
    }

    // MARK: - Private Helpers

    private func performHandleCheck(
        _ rawHandle: String,
        debounceNanoseconds: UInt64,
        expectedNonce: UInt64
    ) async -> HandleCheckState {
        guard let expectedAccountID = accountID,
              let expectedCompanyID = companyID,
              let currentAPI = api else {
            return .idle
        }
        if let loaded = profile, !loaded.canEdit {
            return .failed(.forbidden)
        }
        if writePermissionRevoked {
            return .failed(.forbidden)
        }

        let trimmed = rawHandle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if handleCheckNonce == expectedNonce {
                handleCheckState = .idle
            }
            return .idle
        }

        // Fast local validation before network to save round-trips and enforce `_bot`.
        if let localResponse = localHandleCheckRefusal(trimmed) {
            if handleCheckNonce == expectedNonce {
                handleCheckState = .result(localResponse)
            }
            return .result(localResponse)
        }

        let epoch = generation
        let scopeGate: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.isCurrentScope(accountID: expectedAccountID, companyID: expectedCompanyID, epoch: epoch)
                && self.handleCheckNonce == expectedNonce
        }
        guard scopeGate() else { return .idle }

        handleCheckState = .checking(handle: trimmed)

        if debounceNanoseconds > 0 {
            do {
                try await Task.sleep(nanoseconds: debounceNanoseconds)
            } catch {
                return handleCheckState
            }
        }

        guard scopeGate(), !Task.isCancelled else { return handleCheckState }

        do {
            let response = try await currentAPI.checkCompanyBotHandle(companyID: expectedCompanyID,
                                                                      handle: trimmed,
                                                                      isCurrent: scopeGate)
            guard scopeGate(), !Task.isCancelled else { return handleCheckState }
            let next: HandleCheckState = .result(response)
            handleCheckState = next
            return next
        } catch {
            guard scopeGate(), !Task.isCancelled else { return handleCheckState }
            let failure = CompanyBotProfileFailure(error, now: now())
            let next: HandleCheckState = .failed(failure)
            handleCheckState = next
            return next
        }
    }

    private func localHandleCheckRefusal(_ trimmed: String) -> CompanyBotHandleCheckResponse? {
        guard !CompanyBotProfileContract.isValidBotHandleInput(trimmed) else { return nil }
        let stripped = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
        let lowered = stripped.lowercased()
        let isValidStemWithoutBot = (3...32).contains(lowered.unicodeScalars.count)
            && lowered.unicodeScalars.first.map({ ("a"..."z").contains($0) }) == true
            && lowered.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" })
        let code: CompanyBotHandleCheckCode = (isValidStemWithoutBot && !lowered.hasSuffix("_bot"))
            ? .aliasBotSuffixRequired
            : .aliasInvalid
        return try? CompanyBotHandleCheckResponse(handle: nil, available: false, code: code)
    }

    private func refetchAfterConflict(expectedAccountID: String,
                                      expectedCompanyID: NativeID,
                                      epoch: UInt64) async {
        guard let currentAPI = api else { return }
        let scopeGate: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.isCurrentScope(accountID: expectedAccountID, companyID: expectedCompanyID, epoch: epoch)
        }
        guard scopeGate(), !Task.isCancelled else { return }
        do {
            let latest = try await currentAPI.companyBotProfile(companyID: expectedCompanyID, isCurrent: scopeGate)
            guard scopeGate(), !Task.isCancelled, latest.companyId == expectedCompanyID else { return }
            adoptProfile(latest, preserveDraft: true, clearConflict: false, clearError: false)
        } catch {
            guard scopeGate(), !Task.isCancelled else { return }
            isStale = true
        }
    }

    private func schedulePostDenialRefresh(epoch: UInt64) {
        Task { @MainActor [weak self] in
            guard let self, self.generation == epoch else { return }
            await self.refresh()
        }
    }

    private func adoptProfile(_ view: CompanyBotProfileView,
                              preserveDraft: Bool,
                              clearConflict: Bool,
                              clearError: Bool) {
        // Monotonic profileRevision fence within the same scope.
        if view.profileRevision < highestProfileRevision {
            isStale = true
            return
        }
        highestProfileRevision = max(highestProfileRevision, view.profileRevision)
        profile = view
        isStale = false
        writePermissionRevoked = false
        if !view.canEdit {
            // Non-owner MUST NEVER retain an edit draft or conflict state.
            unsavedDraft = nil
            hasConflictNeedingReview = false
            handleCheckState = .idle
            renameCooldownSeconds = nil
            renameCooldownUntil = nil
        } else {
            if !preserveDraft {
                unsavedDraft = nil
            }
            if clearConflict {
                hasConflictNeedingReview = false
            }
        }
        if clearError {
            lastError = nil
        }
        setState(.loaded(view))
    }

    private func adoptHandleWrite(_ response: CompanyBotHandleWriteResponse) {
        if response.profileRevision < highestProfileRevision {
            return
        }
        highestProfileRevision = max(highestProfileRevision, response.profileRevision)
        guard let existing = profile else {
            isStale = true
            return
        }
        let nextHandleState: CompanyBotHandleState = response.state == .assigned ? .assigned : .pending
        guard let updated = try? CompanyBotProfileView(
            companyId: existing.companyId,
            displayName: existing.displayName,
            customDisplayName: existing.customDisplayName,
            isNamed: existing.isNamed,
            handle: response.handle,
            handleState: nextHandleState,
            avatarMxc: existing.avatarMxc,
            modelAlias: existing.modelAlias,
            profileRevision: response.profileRevision,
            definitionRevision: existing.definitionRevision,
            canEdit: existing.canEdit,
            enabled: existing.enabled,
            agentState: existing.agentState,
            agentUserId: existing.agentUserId,
            definition: existing.canEdit ? existing.definition : nil
        ) else {
            isStale = true
            return
        }
        profile = updated
        isStale = false
        setState(.loaded(updated))
    }

    private func isCurrentScope(accountID expectedAccountID: String,
                                companyID expectedCompanyID: NativeID,
                                epoch: UInt64) -> Bool {
        generation == epoch
            && accountID == expectedAccountID
            && companyID == expectedCompanyID
            && (externalScopeCheck?(expectedAccountID, expectedCompanyID) ?? true)
    }

    private func wipeForScopeChange(nextAccountID: String?,
                                    nextCompanyID: NativeID?,
                                    clearAPI: Bool) {
        generation &+= 1
        refreshNonce &+= 1
        handleCheckNonce &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        handleCheckTask?.cancel()
        handleCheckTask = nil
        if clearAPI {
            api = nil
        }
        accountID = nextAccountID
        companyID = nextCompanyID
        highestProfileRevision = 0
        isSaving = false
        writePermissionRevoked = false
        clearLoadedData(nextState: .idle, error: nil)
    }

    private func clearLoadedData(nextState: State, error: CompanyBotProfileFailure?) {
        profile = nil
        isStale = false
        lastError = error
        unsavedDraft = nil
        hasConflictNeedingReview = false
        handleCheckState = .idle
        renameCooldownSeconds = nil
        renameCooldownUntil = nil
        setState(nextState)
    }

    private func setState(_ nextState: State) {
        state = nextState
        onChange?(nextState)
    }
}
