import Foundation

/// Contract constants for `REQ-TEAMSPACE-SIMPLE-BASE-01` Slice S4
/// (`atum.company-s4-onboarding/1`): authenticated Matrix native owner route
/// `GET/POST /api/matrix/v1/companies/{companyId}/onboarding`.
public enum CompanyOwnerDmOnboardingContract {
    public static let profile = "atum.company-s4-onboarding/1"
    public static let schemaVersion: Int64 = 1
    public static let maximumRequestBodyBytes = 4_096
    public static let maximumResponseBodyBytes = 32_768
    static let roomPattern = "![!-9;-~]{1,255}:[!-~]{1,255}"
    static let userPattern = "@[!-9;-~]{1,255}:[!-~]{1,255}"
}

/// Platform `CompanyOwnerDmOnboardingStatusView.convergenceState`.
public enum CompanyOwnerDmConvergenceState: String, Decodable, Equatable, Hashable, Sendable, CaseIterable {
    case heldLegacy = "held_legacy"
    case notApplicable = "not_applicable"
    case preparing = "preparing"
    case roomReadyGreetingPending = "room_ready_greeting_pending"
    case ready = "ready"
    case retryRequired = "retry_required"
    case suppressed = "suppressed"

    /// True when the owner should remain on the CoS DM destination instead of snapping to a channel.
    public var isCosDestination: Bool {
        switch self {
        case .preparing, .roomReadyGreetingPending, .ready, .retryRequired:
            return true
        case .heldLegacy, .notApplicable, .suppressed:
            return false
        }
    }

    /// True when the client must preserve the legacy default-channel convergence path.
    public var fallsBackToLegacyChannel: Bool { !isCosDestination }
}

/// Platform `INTENT_STATES` for S4 owner-DM onboarding intents.
public enum CompanyOwnerDmIntentState: String, Decodable, Equatable, Hashable, Sendable, CaseIterable {
    case pending
    case claimed
    case publishing
    case published
    case suppressed
    case failed
}

/// Read-only setup hints surfaced by Platform `CompanyOwnerDmOnboardingStatusView.setupHints`.
public struct CompanyOwnerDmSetupHints: Decodable, Equatable, Sendable {
    public let memberCount: Int64
    public let needsInvites: Bool
    public let baseMacReady: Bool
    public let funded: Bool

    public init(memberCount: Int64, needsInvites: Bool, baseMacReady: Bool, funded: Bool) {
        self.memberCount = memberCount
        self.needsInvites = needsInvites
        self.baseMacReady = baseMacReady
        self.funded = funded
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["memberCount", "needsInvites", "baseMacReady", "funded"])
        memberCount = try c.integer("memberCount", minimum: 0)
        needsInvites = try c.value("needsInvites")
        baseMacReady = try c.value("baseMacReady")
        funded = try c.value("funded")
    }
}

/// Strict closed-key decoder for Platform's live `CompanyOwnerDmOnboardingStatusView`
/// (`apps/shell/src/lib/company-onboarding-s4.ts`, `parseOnboardingStatusView`).
public struct CompanyOwnerDmOnboardingStatus: Decodable, Equatable, Sendable {
    public let schemaVersion: Int
    public let companyId: NativeID
    public let eligible: Bool
    public let held: Bool
    public let isOwner: Bool
    public let convergenceState: CompanyOwnerDmConvergenceState
    public let intentState: CompanyOwnerDmIntentState?
    public let adoptionState: String?
    public let dmState: String?
    public let roomId: String?
    public let agentUserId: String?
    public let agentDisplayName: String
    public let greetingState: String?
    public let firstRunCompleted: Bool
    public let canRetry: Bool
    public let setupHints: CompanyOwnerDmSetupHints?

    public init(schemaVersion: Int = 1,
                companyId: NativeID,
                eligible: Bool,
                held: Bool,
                isOwner: Bool,
                convergenceState: CompanyOwnerDmConvergenceState,
                intentState: CompanyOwnerDmIntentState?,
                adoptionState: String?,
                dmState: String?,
                roomId: String?,
                agentUserId: String?,
                agentDisplayName: String,
                greetingState: String?,
                firstRunCompleted: Bool,
                canRetry: Bool,
                setupHints: CompanyOwnerDmSetupHints?) {
        self.schemaVersion = schemaVersion
        self.companyId = companyId
        self.eligible = eligible
        self.held = held
        self.isOwner = isOwner
        self.convergenceState = convergenceState
        self.intentState = intentState
        self.adoptionState = adoptionState
        self.dmState = dmState
        self.roomId = roomId
        self.agentUserId = agentUserId
        self.agentDisplayName = agentDisplayName
        self.greetingState = greetingState
        self.firstRunCompleted = firstRunCompleted
        self.canRetry = canRetry
        self.setupHints = setupHints
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([
            "schemaVersion", "companyId", "eligible", "held", "isOwner", "convergenceState",
            "intentState", "adoptionState", "dmState", "roomId", "agentUserId", "agentDisplayName",
            "greetingState", "firstRunCompleted", "canRetry", "setupHints"
        ])
        let version = try c.integer("schemaVersion", minimum: 1)
        guard version == CompanyOwnerDmOnboardingContract.schemaVersion else {
            throw ContractViolation.invalidValue
        }
        schemaVersion = Int(version)
        companyId = try c.value("companyId")
        eligible = try c.value("eligible")
        held = try c.value("held")
        isOwner = try c.value("isOwner")
        convergenceState = try c.value("convergenceState")
        intentState = try c.nullable("intentState", as: CompanyOwnerDmIntentState.self)
        adoptionState = try c.nullable("adoptionState", as: String.self)
        dmState = try c.nullable("dmState", as: String.self)
        if let rawRoom = try c.nullable("roomId", as: String.self) {
            roomId = try checkedString(rawRoom, minimum: 4, maximum: 512,
                                       pattern: CompanyOwnerDmOnboardingContract.roomPattern)
        } else {
            roomId = nil
        }
        if let rawAgent = try c.nullable("agentUserId", as: String.self) {
            agentUserId = try checkedString(rawAgent, minimum: 4, maximum: 512,
                                            pattern: CompanyOwnerDmOnboardingContract.userPattern)
        } else {
            agentUserId = nil
        }
        agentDisplayName = try c.string("agentDisplayName", minimum: 0, maximum: 128)
        greetingState = try c.nullable("greetingState", as: String.self)
        firstRunCompleted = try c.value("firstRunCompleted")
        canRetry = try c.value("canRetry")
        setupHints = try c.decodeIfPresent(CompanyOwnerDmSetupHints.self, forKey: Field("setupHints"))
    }

    /// Whether this status authorizes staying on / opening the owner's CoS DM destination.
    public var shouldUseCosDestination: Bool {
        isOwner && eligible && !held && convergenceState.isCosDestination
    }

    /// Whether this status requires preserving the legacy default-channel convergence path.
    public var shouldFallbackToLegacyChannel: Bool {
        !shouldUseCosDestination
    }

    /// Trimmed server-supplied company bot name when non-empty.
    public var preferredBotDisplayName: String? {
        let trimmed = agentDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Exact closed JSON request body for `POST /api/matrix/v1/companies/{companyId}/onboarding`:
/// `{"schemaVersion": 1, "requestId": "<uuid>", "action": "retry"}`.
public struct CompanyOwnerDmOnboardingRetryRequest: Encodable, Equatable, Sendable {
    public let schemaVersion = 1
    public let requestId: NativeID
    public let action = "retry"

    public init(requestId: NativeID) {
        self.requestId = requestId
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case requestId
        case action
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(requestId, forKey: .requestId)
        try c.encode(action, forKey: .action)
    }
}

/// Authenticated native API for S4 owner-DM onboarding.
/// Returns `nil` for clean non-fatal fallback when the endpoint returns `404` or `503`.
@MainActor public protocol CompanyOnboardingAPI: AnyObject {
    func companyOnboardingStatus(companyID: NativeID) async throws -> CompanyOwnerDmOnboardingStatus?
    func retryCompanyOnboarding(companyID: NativeID,
                                requestID: NativeID) async throws -> CompanyOwnerDmOnboardingStatus?
}

// MARK: - S4 Owner-DM Convergence State Machine

/// The truthful UI state held while a newly created company converges directly to the owner's CoS DM.
/// Send is strictly gated (`canSend == false`) until verified readiness (`.ready`).
public struct CompanyOwnerDmOnboardingDestination: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case preparing
        case ready(roomID: String)
        case retryRequired(canRetry: Bool)
    }

    public let companyID: String
    public let phase: Phase
    public let status: CompanyOwnerDmOnboardingStatus?

    public init(companyID: String, phase: Phase, status: CompanyOwnerDmOnboardingStatus?) {
        self.companyID = companyID
        self.phase = phase
        self.status = status
    }

    public var botDisplayName: String? { status?.preferredBotDisplayName }
    public var roomID: String? {
        if case let .ready(roomID) = phase { return roomID }
        return status?.roomId
    }
    public var setupHints: CompanyOwnerDmSetupHints? { status?.setupHints }
    /// Send is strictly gated until verified readiness.
    public var canSend: Bool {
        if case .ready = phase { return true }
        return false
    }
    public var isPreparing: Bool {
        if case .preparing = phase { return true }
        return false
    }
    public var isRetryRequired: Bool {
        if case .retryRequired = phase { return true }
        return false
    }
}

/// Result of one bounded S4 owner-DM convergence or retry run.
public enum CompanyOwnerDmConvergenceOutcome: Equatable, Sendable {
    /// Verified ready & joined CoS DM room — caller should open it immediately.
    case openCosDM(roomID: String, status: CompanyOwnerDmOnboardingStatus)
    /// Post-create onboarding needs explicit owner retry (`retryCompanyOnboarding` ONLY).
    case awaitingRetry(CompanyOwnerDmOnboardingDestination)
    /// Endpoint unavailable (`404`/`503`) or status is `held_legacy`/`not_applicable`/`suppressed`.
    case fallbackToLegacyChannel
    /// Account switched, signed out, or user switched to another company/Personal space.
    case cancelled
}

/// Pure S4 convergence policy and bounded driver, shared by `CompanyWorkspaceModel` and unit tests.
public enum CompanyOwnerDmConvergence {
    public static let maxPollAttempts = 10
    public static let pollDelayMilliseconds = 1_500

    public enum Step: Equatable, Sendable {
        case openRoom(roomID: String, status: CompanyOwnerDmOnboardingStatus)
        case joinAndPoll(roomID: String, status: CompanyOwnerDmOnboardingStatus)
        case poll(status: CompanyOwnerDmOnboardingStatus)
        case retryRequired(status: CompanyOwnerDmOnboardingStatus?)
        case fallbackToLegacyChannel
    }

    /// Evaluates one poll step cleanly with zero side effects.
    public static func evaluate(status: CompanyOwnerDmOnboardingStatus?,
                                presence: CompanyRoomPresence,
                                attempt: Int,
                                maxAttempts: Int = maxPollAttempts) -> Step {
        guard let status else { return .fallbackToLegacyChannel }
        guard status.shouldUseCosDestination else { return .fallbackToLegacyChannel }
        switch status.convergenceState {
        case .heldLegacy, .notApplicable, .suppressed:
            return .fallbackToLegacyChannel
        case .retryRequired:
            return .retryRequired(status: status)
        case .ready:
            if let roomID = status.roomId {
                switch presence {
                case .joined:
                    return .openRoom(roomID: roomID, status: status)
                case .invited:
                    return attempt < maxAttempts ? .joinAndPoll(roomID: roomID, status: status)
                        : .retryRequired(status: status)
                case .absent, .unknown:
                    return attempt + 1 < maxAttempts ? .poll(status: status)
                        : .retryRequired(status: status)
                }
            }
            return attempt + 1 < maxAttempts ? .poll(status: status) : .retryRequired(status: status)
        case .roomReadyGreetingPending, .preparing:
            if let roomID = status.roomId, presence == .invited, attempt < maxAttempts {
                return .joinAndPoll(roomID: roomID, status: status)
            }
            return attempt + 1 < maxAttempts ? .poll(status: status) : .retryRequired(status: status)
        }
    }

    /// Probes S4 status right after `createCompany` succeeds and runs bounded convergence.
    /// Strict fencing checks `isCurrent()` and `Task.isCancelled` before and after every `await`.
    @MainActor
    public static func convergeAfterCreate(
        companyID: NativeID,
        api: CompanyOnboardingAPI,
        presence: @MainActor (String) -> CompanyRoomPresence,
        join: @MainActor (String) async -> Bool,
        isCurrent: @MainActor () -> Bool,
        onStateChange: @MainActor (CompanyOwnerDmOnboardingDestination) -> Void,
        maxAttempts: Int = maxPollAttempts,
        delayMilliseconds: Int = pollDelayMilliseconds,
        sleep: @MainActor (Int) async throws -> Void = { ms in
            try await Task.sleep(for: .milliseconds(ms))
        }
    ) async -> CompanyOwnerDmConvergenceOutcome {
        guard !Task.isCancelled, isCurrent() else { return .cancelled }
        let initial: CompanyOwnerDmOnboardingStatus?
        do {
            initial = try await api.companyOnboardingStatus(companyID: companyID)
        } catch is CancellationError {
            return .cancelled
        } catch {
            guard !Task.isCancelled, isCurrent() else { return .cancelled }
            let destination = CompanyOwnerDmOnboardingDestination(
                companyID: companyID.rawValue,
                phase: .retryRequired(canRetry: true),
                status: nil
            )
            onStateChange(destination)
            return .awaitingRetry(destination)
        }
        guard !Task.isCancelled, isCurrent() else { return .cancelled }
        return await runLoop(
            companyID: companyID,
            firstStatus: initial,
            api: api,
            presence: presence,
            join: join,
            isCurrent: isCurrent,
            onStateChange: onStateChange,
            maxAttempts: maxAttempts,
            delayMilliseconds: delayMilliseconds,
            sleep: sleep
        )
    }

    /// Continues bounded convergence from an already-fetched initial status without
    /// issuing a redundant first GET request.
    @MainActor
    public static func continueConvergence(
        companyID: NativeID,
        initialStatus: CompanyOwnerDmOnboardingStatus,
        api: CompanyOnboardingAPI,
        presence: @MainActor (String) -> CompanyRoomPresence,
        join: @MainActor (String) async -> Bool,
        isCurrent: @MainActor () -> Bool,
        onStateChange: @MainActor (CompanyOwnerDmOnboardingDestination) -> Void,
        maxAttempts: Int = maxPollAttempts,
        delayMilliseconds: Int = pollDelayMilliseconds,
        sleep: @MainActor (Int) async throws -> Void = { ms in
            try await Task.sleep(for: .milliseconds(ms))
        }
    ) async -> CompanyOwnerDmConvergenceOutcome {
        await runLoop(
            companyID: companyID,
            firstStatus: initialStatus,
            api: api,
            presence: presence,
            join: join,
            isCurrent: isCurrent,
            onStateChange: onStateChange,
            maxAttempts: maxAttempts,
            delayMilliseconds: delayMilliseconds,
            sleep: sleep
        )
    }

    /// Retries post-create onboarding ONLY via `retryCompanyOnboarding(companyID:requestID:)`
    /// with a fresh UUID `requestId` — NEVER re-calling `createCompany`.
    @MainActor
    public static func retryOnboarding(
        companyID: NativeID,
        api: CompanyOnboardingAPI,
        presence: @MainActor (String) -> CompanyRoomPresence,
        join: @MainActor (String) async -> Bool,
        isCurrent: @MainActor () -> Bool,
        onStateChange: @MainActor (CompanyOwnerDmOnboardingDestination) -> Void,
        newRequestID: () -> NativeID? = { try? NativeID(UUID().uuidString.lowercased()) },
        maxAttempts: Int = maxPollAttempts,
        delayMilliseconds: Int = pollDelayMilliseconds,
        sleep: @MainActor (Int) async throws -> Void = { ms in
            try await Task.sleep(for: .milliseconds(ms))
        }
    ) async -> CompanyOwnerDmConvergenceOutcome {
        guard !Task.isCancelled, isCurrent() else { return .cancelled }
        guard let requestID = newRequestID() else {
            let destination = CompanyOwnerDmOnboardingDestination(
                companyID: companyID.rawValue,
                phase: .retryRequired(canRetry: true),
                status: nil
            )
            onStateChange(destination)
            return .awaitingRetry(destination)
        }
        onStateChange(CompanyOwnerDmOnboardingDestination(
            companyID: companyID.rawValue,
            phase: .preparing,
            status: nil
        ))
        let retried: CompanyOwnerDmOnboardingStatus?
        do {
            retried = try await api.retryCompanyOnboarding(companyID: companyID, requestID: requestID)
        } catch is CancellationError {
            return .cancelled
        } catch {
            guard !Task.isCancelled, isCurrent() else { return .cancelled }
            let destination = CompanyOwnerDmOnboardingDestination(
                companyID: companyID.rawValue,
                phase: .retryRequired(canRetry: true),
                status: nil
            )
            onStateChange(destination)
            return .awaitingRetry(destination)
        }
        guard !Task.isCancelled, isCurrent() else { return .cancelled }
        return await runLoop(
            companyID: companyID,
            firstStatus: retried,
            api: api,
            presence: presence,
            join: join,
            isCurrent: isCurrent,
            onStateChange: onStateChange,
            maxAttempts: maxAttempts,
            delayMilliseconds: delayMilliseconds,
            sleep: sleep
        )
    }

    @MainActor
    private static func runLoop(
        companyID: NativeID,
        firstStatus: CompanyOwnerDmOnboardingStatus?,
        api: CompanyOnboardingAPI,
        presence: @MainActor (String) -> CompanyRoomPresence,
        join: @MainActor (String) async -> Bool,
        isCurrent: @MainActor () -> Bool,
        onStateChange: @MainActor (CompanyOwnerDmOnboardingDestination) -> Void,
        maxAttempts: Int,
        delayMilliseconds: Int,
        sleep: @MainActor (Int) async throws -> Void
    ) async -> CompanyOwnerDmConvergenceOutcome {
        var currentStatus = firstStatus
        let boundedMax = max(1, maxAttempts)
        for attempt in 0..<boundedMax {
            guard !Task.isCancelled, isCurrent() else { return .cancelled }
            let roomPresence = currentStatus?.roomId.map(presence) ?? .unknown
            let step = evaluate(status: currentStatus, presence: roomPresence,
                                attempt: attempt, maxAttempts: boundedMax)
            switch step {
            case .fallbackToLegacyChannel:
                return .fallbackToLegacyChannel
            case let .openRoom(roomID, status):
                let destination = CompanyOwnerDmOnboardingDestination(
                    companyID: companyID.rawValue,
                    phase: .ready(roomID: roomID),
                    status: status
                )
                onStateChange(destination)
                return .openCosDM(roomID: roomID, status: status)
            case let .retryRequired(status):
                let destination = CompanyOwnerDmOnboardingDestination(
                    companyID: companyID.rawValue,
                    phase: .retryRequired(canRetry: status?.canRetry ?? true),
                    status: status
                )
                onStateChange(destination)
                return .awaitingRetry(destination)
            case let .joinAndPoll(roomID, status):
                onStateChange(CompanyOwnerDmOnboardingDestination(
                    companyID: companyID.rawValue,
                    phase: .preparing,
                    status: status
                ))
                let joined = await join(roomID)
                guard !Task.isCancelled, isCurrent() else { return .cancelled }
                if joined && status.convergenceState == .ready && presence(roomID) == .joined {
                    let readyDestination = CompanyOwnerDmOnboardingDestination(
                        companyID: companyID.rawValue,
                        phase: .ready(roomID: roomID),
                        status: status
                    )
                    onStateChange(readyDestination)
                    return .openCosDM(roomID: roomID, status: status)
                }
            case let .poll(status):
                onStateChange(CompanyOwnerDmOnboardingDestination(
                    companyID: companyID.rawValue,
                    phase: .preparing,
                    status: status
                ))
            }

            if attempt + 1 >= boundedMax {
                break
            }

            do {
                try await sleep(delayMilliseconds)
            } catch {
                return .cancelled
            }
            guard !Task.isCancelled, isCurrent() else { return .cancelled }

            do {
                currentStatus = try await api.companyOnboardingStatus(companyID: companyID)
            } catch is CancellationError {
                return .cancelled
            } catch {
                guard !Task.isCancelled, isCurrent() else { return .cancelled }
                let destination = CompanyOwnerDmOnboardingDestination(
                    companyID: companyID.rawValue,
                    phase: .retryRequired(canRetry: true),
                    status: currentStatus
                )
                onStateChange(destination)
                return .awaitingRetry(destination)
            }
            guard !Task.isCancelled, isCurrent() else { return .cancelled }
        }

        let destination = CompanyOwnerDmOnboardingDestination(
            companyID: companyID.rawValue,
            phase: .retryRequired(canRetry: currentStatus?.canRetry ?? true),
            status: currentStatus
        )
        onStateChange(destination)
        return .awaitingRetry(destination)
    }
}
