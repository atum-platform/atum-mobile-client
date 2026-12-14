import Foundation

/// Frozen wire contract constants and scalar validators for
/// `REQ-AGENT-DEFAULT-REACHABILITY-01` & `REQ-CONTACTS-AUTO-SIGNUP-01` Wave `W4`
/// (assistant access policy, contact reachability & blocks, and strangers-to-bot).
public enum AssistantReachabilityContract {
    /// Owner Decision OD-6 defaults: US$0.50 per contact, US$10/month total.
    public static let defaultContactMonthlyMicroUsd: Int64 = 500_000
    public static let defaultContactsMonthlyBudgetMicroUsd: Int64 = 10_000_000

    public static let maxContactMonthlyMicroUsd: Int64 = 10_000_000
    public static let maxContactsMonthlyBudgetMicroUsd: Int64 = 50_000_000
    public static let maxStrangerMonthlyMicroUsd: Int64 = 50_000_000
    public static let maxPromoteMonthlyMicroUsd: Int64 = 10_000_000

    public static let defaultStrangerDailyTurns = 5
    public static let minStrangerDailyTurns = 1
    public static let maxStrangerDailyTurns = 50

    public static let defaultStrangerMaxMonthlyVisitors = 50
    public static let minStrangerMaxMonthlyVisitors = 1
    public static let maxStrangerMaxMonthlyVisitors = 500

    public static let maxPublicBioScalars = 4_000
    public static let maxPublicGreetingScalars = 500
    public static let maxIntroNoteScalars = 500

    public static let maximumPolicyRequestBodyBytes = 16_384
    public static let maximumPublicAgentStartRequestBodyBytes = 8_192
    public static let maximumActionRequestBodyBytes = 4_096
    public static let maximumResponseBodyBytes = 1_048_576

    private static let mxidPattern = "@[^\\s,]{1,255}:[^\\s,]{1,255}"
    private static let roomIDPattern = "![^\\s,]{1,255}:[^\\s,]{1,255}"
    private static let timestampPattern =
        "[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]{1,6})?(Z|[+-][0-9]{2}(:[0-9]{2})?)"

    /// Shell passes the path value directly as p_agent. Access and visitor
    /// RPCs look up assistants.principal, which can differ from assistants.id.
    public static func routePrincipal(for agent: AgentsResponse.Agent) -> NativeID? {
        agent.status == .active ? agent.principal : nil
    }

    /// Strict UUID path-segment validator: rejects path traversal (`..`, `/`),
    /// percent-encoded separators, query/fragment characters, and non-UUID strings.
    public static func validatedPathID(_ raw: String) throws -> NativeID {
        guard !raw.contains("/"), !raw.contains("\\"), !raw.contains("%"),
              !raw.contains("?"), !raw.contains("#"), !raw.contains("..") else {
            throw ContractViolation.invalidValue
        }
        return try NativeID(raw)
    }

    /// Matches Shell `isHumanMxid` (`matrix-strangers.ts`): valid MXID that does
    /// not start with `@agent-` or `@app-` (case-insensitive).
    public static func isValidHumanMXID(_ value: String) -> Bool {
        guard (try? checkedString(value, minimum: 4, maximum: 512, pattern: mxidPattern)) != nil else {
            return false
        }
        let lower = value.lowercased()
        return !lower.hasPrefix("@agent-") && !lower.hasPrefix("@app-")
    }

    public static func validateHumanMXID(_ value: String) throws -> String {
        guard isValidHumanMXID(value) else { throw ContractViolation.invalidValue }
        return value
    }

    public static func isValidRoomID(_ value: String) -> Bool {
        (try? checkedString(value, minimum: 4, maximum: 512, pattern: roomIDPattern)) != nil
    }

    public static func validateRoomID(_ value: String) throws -> String {
        guard isValidRoomID(value) else { throw ContractViolation.invalidValue }
        return value
    }

    public static func isValidTimestamp(_ value: String) -> Bool {
        (try? checkedString(value, minimum: 19, maximum: 64, pattern: timestampPattern)) != nil
    }

    public static func validateTimestamp(_ value: String) throws -> String {
        guard isValidTimestamp(value) else { throw ContractViolation.invalidValue }
        return value
    }

    public static func validateBoundedOptionalText(_ value: String?, maxScalars: Int) throws -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.unicodeScalars.count <= maxScalars else { throw ContractViolation.invalidValue }
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Access Policy Wire Models

public enum AssistantAudienceMode: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case onlyMe = "only_me"
    case friends = "friends"
    case anyoneRequests = "anyone_requests"
    case anyoneFrontDesk = "anyone_front_desk"

    public var allowsOutsideVisitors: Bool {
        self == .anyoneRequests || self == .anyoneFrontDesk
    }
}

public enum AssistantPayerMode: String, Codable, Equatable, Hashable, Sendable {
    case ownerCapped = "owner_capped"
}

/// Authoritative response from `GET` and `PUT /api/matrix/v1/agents/{assistantId}/access-policy`.
///
/// When the server's `ATUM_MATRIX_CONTACT_REACH_ENABLED` flag is off, the five
/// `contacts*` fields are omitted from the legacy wire payload (`policyReply` in
/// Shell). Decoding preserves that distinction via `contactsReachSupported` and
/// fails closed (`contactsReach == false`).
public struct AssistantAccessPolicy: Codable, Equatable, Hashable, Sendable {
    public let audienceMode: AssistantAudienceMode
    public let publicDiscoverable: Bool
    public let publicBio: String?
    public let publicGreeting: String?
    public let strangerMonthlyMicroUsd: Int64
    public let strangerDailyTurns: Int
    public let strangerMaxMonthlyVisitors: Int
    public let payerMode: AssistantPayerMode
    public let fundingReady: Bool
    /// `true` iff the server returned the contact-reach fields on this policy payload.
    public let contactsReachSupported: Bool
    public let contactsReach: Bool
    public let contactMonthlyMicroUsd: Int64
    public let contactsMonthlyBudgetMicroUsd: Int64
    public let contactsAllocatedMicroUsd: Int64
    public let contactsSpendMicroUsd: Int64
    public let revision: Int64

    /// Effective reach is active only when the server supports reach, the owner
    /// enabled `contactsReach`, and `audienceMode` is not `only_me`.
    public var effectiveContactsReach: Bool {
        contactsReachSupported && contactsReach && audienceMode != .onlyMe
    }

    public init(audienceMode: AssistantAudienceMode,
                publicDiscoverable: Bool,
                publicBio: String?,
                publicGreeting: String?,
                strangerMonthlyMicroUsd: Int64,
                strangerDailyTurns: Int,
                strangerMaxMonthlyVisitors: Int,
                payerMode: AssistantPayerMode = .ownerCapped,
                fundingReady: Bool,
                contactsReachSupported: Bool = true,
                contactsReach: Bool = false,
                contactMonthlyMicroUsd: Int64 = AssistantReachabilityContract.defaultContactMonthlyMicroUsd,
                contactsMonthlyBudgetMicroUsd: Int64 = AssistantReachabilityContract.defaultContactsMonthlyBudgetMicroUsd,
                contactsAllocatedMicroUsd: Int64 = 0,
                contactsSpendMicroUsd: Int64 = 0,
                revision: Int64) throws {
        guard (0...AssistantReachabilityContract.maxStrangerMonthlyMicroUsd).contains(strangerMonthlyMicroUsd),
              (AssistantReachabilityContract.minStrangerDailyTurns...AssistantReachabilityContract.maxStrangerDailyTurns)
                .contains(strangerDailyTurns),
              (AssistantReachabilityContract.minStrangerMaxMonthlyVisitors...AssistantReachabilityContract.maxStrangerMaxMonthlyVisitors)
                .contains(strangerMaxMonthlyVisitors),
              (0...AssistantReachabilityContract.maxContactMonthlyMicroUsd).contains(contactMonthlyMicroUsd),
              (0...AssistantReachabilityContract.maxContactsMonthlyBudgetMicroUsd).contains(contactsMonthlyBudgetMicroUsd),
              contactsAllocatedMicroUsd >= 0, contactsAllocatedMicroUsd <= NativeAPI.maximumInteger,
              contactsSpendMicroUsd >= 0, contactsSpendMicroUsd <= NativeAPI.maximumInteger,
              revision >= 0, revision <= NativeAPI.maximumInteger else {
            throw ContractViolation.invalidValue
        }
        self.audienceMode = audienceMode
        self.publicDiscoverable = publicDiscoverable
        self.publicBio = try AssistantReachabilityContract.validateBoundedOptionalText(
            publicBio, maxScalars: AssistantReachabilityContract.maxPublicBioScalars
        )
        self.publicGreeting = try AssistantReachabilityContract.validateBoundedOptionalText(
            publicGreeting, maxScalars: AssistantReachabilityContract.maxPublicGreetingScalars
        )
        self.strangerMonthlyMicroUsd = strangerMonthlyMicroUsd
        self.strangerDailyTurns = strangerDailyTurns
        self.strangerMaxMonthlyVisitors = strangerMaxMonthlyVisitors
        self.payerMode = payerMode
        self.fundingReady = fundingReady
        self.contactsReachSupported = contactsReachSupported
        self.contactsReach = contactsReachSupported ? contactsReach : false
        self.contactMonthlyMicroUsd = contactMonthlyMicroUsd
        self.contactsMonthlyBudgetMicroUsd = contactsMonthlyBudgetMicroUsd
        self.contactsAllocatedMicroUsd = contactsAllocatedMicroUsd
        self.contactsSpendMicroUsd = contactsSpendMicroUsd
        self.revision = revision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        audienceMode = try c.value("audienceMode")
        publicDiscoverable = try c.value("publicDiscoverable")
        let rawBio: String? = try c.nullable("publicBio")
        let rawGreeting: String? = try c.nullable("publicGreeting")
        publicBio = try AssistantReachabilityContract.validateBoundedOptionalText(
            rawBio, maxScalars: AssistantReachabilityContract.maxPublicBioScalars
        )
        publicGreeting = try AssistantReachabilityContract.validateBoundedOptionalText(
            rawGreeting, maxScalars: AssistantReachabilityContract.maxPublicGreetingScalars
        )
        let strangerMonthly = try c.integer("strangerMonthlyMicroUsd", minimum: 0)
        guard strangerMonthly <= AssistantReachabilityContract.maxStrangerMonthlyMicroUsd else {
            throw ContractViolation.invalidValue
        }
        strangerMonthlyMicroUsd = strangerMonthly

        let dailyTurns = try c.integer("strangerDailyTurns",
                                       minimum: Int64(AssistantReachabilityContract.minStrangerDailyTurns))
        guard dailyTurns <= Int64(AssistantReachabilityContract.maxStrangerDailyTurns),
              let dailyInt = Int(exactly: dailyTurns) else {
            throw ContractViolation.invalidValue
        }
        strangerDailyTurns = dailyInt

        let maxVisitors = try c.integer("strangerMaxMonthlyVisitors",
                                        minimum: Int64(AssistantReachabilityContract.minStrangerMaxMonthlyVisitors))
        guard maxVisitors <= Int64(AssistantReachabilityContract.maxStrangerMaxMonthlyVisitors),
              let visitorsInt = Int(exactly: maxVisitors) else {
            throw ContractViolation.invalidValue
        }
        strangerMaxMonthlyVisitors = visitorsInt

        payerMode = try c.value("payerMode")
        fundingReady = try c.value("fundingReady")
        revision = try c.integer("revision", minimum: 0)

        let hasContactsReach = c.contains(Field("contactsReach"))
        let hasAnyReachField = hasContactsReach
            || c.contains(Field("contactMonthlyMicroUsd"))
            || c.contains(Field("contactsMonthlyBudgetMicroUsd"))
            || c.contains(Field("contactsAllocatedMicroUsd"))
            || c.contains(Field("contactsSpendMicroUsd"))
        if hasAnyReachField {
            guard hasContactsReach else { throw ContractViolation.missingField }
            contactsReachSupported = true
            contactsReach = try c.value("contactsReach")
            let contactCap = try c.integer("contactMonthlyMicroUsd", minimum: 0)
            guard contactCap <= AssistantReachabilityContract.maxContactMonthlyMicroUsd else {
                throw ContractViolation.invalidValue
            }
            contactMonthlyMicroUsd = contactCap

            let budget = try c.integer("contactsMonthlyBudgetMicroUsd", minimum: 0)
            guard budget <= AssistantReachabilityContract.maxContactsMonthlyBudgetMicroUsd else {
                throw ContractViolation.invalidValue
            }
            contactsMonthlyBudgetMicroUsd = budget
            contactsAllocatedMicroUsd = try c.integer("contactsAllocatedMicroUsd", minimum: 0)
            contactsSpendMicroUsd = try c.integer("contactsSpendMicroUsd", minimum: 0)
        } else {
            contactsReachSupported = false
            contactsReach = false
            contactMonthlyMicroUsd = AssistantReachabilityContract.defaultContactMonthlyMicroUsd
            contactsMonthlyBudgetMicroUsd = AssistantReachabilityContract.defaultContactsMonthlyBudgetMicroUsd
            contactsAllocatedMicroUsd = 0
            contactsSpendMicroUsd = 0
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(audienceMode, forKey: Field("audienceMode"))
        try c.encode(publicDiscoverable, forKey: Field("publicDiscoverable"))
        try c.encodeNullable(publicBio, forKey: Field("publicBio"))
        try c.encodeNullable(publicGreeting, forKey: Field("publicGreeting"))
        try c.encode(strangerMonthlyMicroUsd, forKey: Field("strangerMonthlyMicroUsd"))
        try c.encode(strangerDailyTurns, forKey: Field("strangerDailyTurns"))
        try c.encode(strangerMaxMonthlyVisitors, forKey: Field("strangerMaxMonthlyVisitors"))
        try c.encode(payerMode, forKey: Field("payerMode"))
        try c.encode(fundingReady, forKey: Field("fundingReady"))
        if contactsReachSupported {
            try c.encode(contactsReach, forKey: Field("contactsReach"))
            try c.encode(contactMonthlyMicroUsd, forKey: Field("contactMonthlyMicroUsd"))
            try c.encode(contactsMonthlyBudgetMicroUsd, forKey: Field("contactsMonthlyBudgetMicroUsd"))
            try c.encode(contactsAllocatedMicroUsd, forKey: Field("contactsAllocatedMicroUsd"))
            try c.encode(contactsSpendMicroUsd, forKey: Field("contactsSpendMicroUsd"))
        }
        try c.encode(revision, forKey: Field("revision"))
    }
}

/// Tri-state text patch for `publicBio` and `publicGreeting` on policy PUT:
/// `.unchanged` omits the key, `.clear` sends `null`, `.set` sends trimmed text.
public enum AssistantPolicyTextPatch: Equatable, Hashable, Sendable {
    case unchanged
    case set(String)
    case clear
}

/// Strict client-side validation error for policy edits before sending to Shell.
public enum AssistantAccessPolicyValidationError: Error, Equatable, Sendable {
    case invalidRevision
    case discoverableRequiresNonPrivateMode
    case contactsReachRequiresNonPrivateMode
    case frontDeskRequiresPositiveStrangerCap
    case contactCapOutOfRange
    case contactsBudgetOutOfRange
    case contactCapRequiresPositiveWhenReachEnabled
    case contactCapExceedsMonthlyBudget
    case contactsBudgetBelowAllocated(allocatedMicroUsd: Int64)
    case strangerCapOutOfRange
    case strangerDailyTurnsOutOfRange
    case strangerMaxMonthlyVisitorsOutOfRange
    case publicBioTooLong
    case publicGreetingTooLong
}

/// Request body for `PUT /api/matrix/v1/agents/{assistantId}/access-policy`.
///
/// Only keys explicitly allowed by Shell's `assertAllowedKeys` are emitted;
/// `contactsReach`, `contactMonthlyMicroUsd`, and `contactsMonthlyBudgetMicroUsd`
/// are omitted when `nil` so legacy Shell deployments without reach enabled
/// never reject the write with `400 invalid`.
public struct AssistantAccessPolicyUpdateRequest: Codable, Equatable, Sendable {
    public let expectedRevision: Int64
    public let audienceMode: AssistantAudienceMode
    public let publicDiscoverable: Bool?
    public let publicBio: AssistantPolicyTextPatch
    public let publicGreeting: AssistantPolicyTextPatch
    public let strangerMonthlyMicroUsd: Int64?
    public let strangerDailyTurns: Int?
    public let strangerMaxMonthlyVisitors: Int?
    public let contactsReach: Bool?
    public let contactMonthlyMicroUsd: Int64?
    public let contactsMonthlyBudgetMicroUsd: Int64?

    public init(expectedRevision: Int64,
                audienceMode: AssistantAudienceMode,
                publicDiscoverable: Bool? = nil,
                publicBio: AssistantPolicyTextPatch = .unchanged,
                publicGreeting: AssistantPolicyTextPatch = .unchanged,
                strangerMonthlyMicroUsd: Int64? = nil,
                strangerDailyTurns: Int? = nil,
                strangerMaxMonthlyVisitors: Int? = nil,
                contactsReach: Bool? = nil,
                contactMonthlyMicroUsd: Int64? = nil,
                contactsMonthlyBudgetMicroUsd: Int64? = nil) throws {
        guard expectedRevision >= 0, expectedRevision <= NativeAPI.maximumInteger else {
            throw AssistantAccessPolicyValidationError.invalidRevision
        }
        if audienceMode == .onlyMe, publicDiscoverable == true {
            throw AssistantAccessPolicyValidationError.discoverableRequiresNonPrivateMode
        }
        if audienceMode == .onlyMe, contactsReach == true {
            throw AssistantAccessPolicyValidationError.contactsReachRequiresNonPrivateMode
        }
        if let strangerMonthlyMicroUsd {
            guard (0...AssistantReachabilityContract.maxStrangerMonthlyMicroUsd).contains(strangerMonthlyMicroUsd) else {
                throw AssistantAccessPolicyValidationError.strangerCapOutOfRange
            }
            if audienceMode == .anyoneFrontDesk, strangerMonthlyMicroUsd < 1 {
                throw AssistantAccessPolicyValidationError.frontDeskRequiresPositiveStrangerCap
            }
        }
        if let strangerDailyTurns {
            guard (AssistantReachabilityContract.minStrangerDailyTurns...AssistantReachabilityContract.maxStrangerDailyTurns)
                .contains(strangerDailyTurns) else {
                throw AssistantAccessPolicyValidationError.strangerDailyTurnsOutOfRange
            }
        }
        if let strangerMaxMonthlyVisitors {
            guard (AssistantReachabilityContract.minStrangerMaxMonthlyVisitors...AssistantReachabilityContract.maxStrangerMaxMonthlyVisitors)
                .contains(strangerMaxMonthlyVisitors) else {
                throw AssistantAccessPolicyValidationError.strangerMaxMonthlyVisitorsOutOfRange
            }
        }
        if let contactMonthlyMicroUsd {
            guard (0...AssistantReachabilityContract.maxContactMonthlyMicroUsd).contains(contactMonthlyMicroUsd) else {
                throw AssistantAccessPolicyValidationError.contactCapOutOfRange
            }
        }
        if let contactsMonthlyBudgetMicroUsd {
            guard (0...AssistantReachabilityContract.maxContactsMonthlyBudgetMicroUsd).contains(contactsMonthlyBudgetMicroUsd) else {
                throw AssistantAccessPolicyValidationError.contactsBudgetOutOfRange
            }
        }
        if contactsReach == true {
            if let cap = contactMonthlyMicroUsd, cap < 1 {
                throw AssistantAccessPolicyValidationError.contactCapRequiresPositiveWhenReachEnabled
            }
            if let cap = contactMonthlyMicroUsd, let budget = contactsMonthlyBudgetMicroUsd, budget < cap {
                throw AssistantAccessPolicyValidationError.contactCapExceedsMonthlyBudget
            }
        }

        let normalizedBio: AssistantPolicyTextPatch
        switch publicBio {
        case .unchanged: normalizedBio = .unchanged
        case .clear: normalizedBio = .clear
        case let .set(raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.unicodeScalars.count <= AssistantReachabilityContract.maxPublicBioScalars else {
                throw AssistantAccessPolicyValidationError.publicBioTooLong
            }
            normalizedBio = trimmed.isEmpty ? .clear : .set(trimmed)
        }

        let normalizedGreeting: AssistantPolicyTextPatch
        switch publicGreeting {
        case .unchanged: normalizedGreeting = .unchanged
        case .clear: normalizedGreeting = .clear
        case let .set(raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.unicodeScalars.count <= AssistantReachabilityContract.maxPublicGreetingScalars else {
                throw AssistantAccessPolicyValidationError.publicGreetingTooLong
            }
            normalizedGreeting = trimmed.isEmpty ? .clear : .set(trimmed)
        }

        self.expectedRevision = expectedRevision
        self.audienceMode = audienceMode
        self.publicDiscoverable = publicDiscoverable
        self.publicBio = normalizedBio
        self.publicGreeting = normalizedGreeting
        self.strangerMonthlyMicroUsd = strangerMonthlyMicroUsd
        self.strangerDailyTurns = strangerDailyTurns
        self.strangerMaxMonthlyVisitors = strangerMaxMonthlyVisitors
        self.contactsReach = contactsReach
        self.contactMonthlyMicroUsd = contactMonthlyMicroUsd
        self.contactsMonthlyBudgetMicroUsd = contactsMonthlyBudgetMicroUsd
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([
            "expectedRevision", "audienceMode", "publicDiscoverable", "publicBio", "publicGreeting",
            "strangerMonthlyMicroUsd", "strangerDailyTurns", "strangerMaxMonthlyVisitors",
            "contactsReach", "contactMonthlyMicroUsd", "contactsMonthlyBudgetMicroUsd",
        ])
        let rev = try c.integer("expectedRevision", minimum: 0)
        let mode: AssistantAudienceMode = try c.value("audienceMode")
        let discoverable: Bool? = try c.optional("publicDiscoverable")
        let bioPatch = try c.textPatch("publicBio")
        let greetingPatch = try c.textPatch("publicGreeting")
        let strangerMonthly: Int64? = c.contains(Field("strangerMonthlyMicroUsd"))
            ? try c.integer("strangerMonthlyMicroUsd", minimum: 0) : nil
        let dailyTurns: Int?
        if c.contains(Field("strangerDailyTurns")) {
            let v = try c.integer("strangerDailyTurns", minimum: 1)
            guard let i = Int(exactly: v) else { throw ContractViolation.invalidValue }
            dailyTurns = i
        } else {
            dailyTurns = nil
        }
        let maxVisitors: Int?
        if c.contains(Field("strangerMaxMonthlyVisitors")) {
            let v = try c.integer("strangerMaxMonthlyVisitors", minimum: 1)
            guard let i = Int(exactly: v) else { throw ContractViolation.invalidValue }
            maxVisitors = i
        } else {
            maxVisitors = nil
        }
        let reach: Bool? = try c.optional("contactsReach")
        let contactCap: Int64? = c.contains(Field("contactMonthlyMicroUsd"))
            ? try c.integer("contactMonthlyMicroUsd", minimum: 0) : nil
        let budget: Int64? = c.contains(Field("contactsMonthlyBudgetMicroUsd"))
            ? try c.integer("contactsMonthlyBudgetMicroUsd", minimum: 0) : nil
        try self.init(expectedRevision: rev,
                      audienceMode: mode,
                      publicDiscoverable: discoverable,
                      publicBio: bioPatch,
                      publicGreeting: greetingPatch,
                      strangerMonthlyMicroUsd: strangerMonthly,
                      strangerDailyTurns: dailyTurns,
                      strangerMaxMonthlyVisitors: maxVisitors,
                      contactsReach: reach,
                      contactMonthlyMicroUsd: contactCap,
                      contactsMonthlyBudgetMicroUsd: budget)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(expectedRevision, forKey: Field("expectedRevision"))
        try c.encode(audienceMode, forKey: Field("audienceMode"))
        if let publicDiscoverable { try c.encode(publicDiscoverable, forKey: Field("publicDiscoverable")) }
        try c.encodeTextPatch(publicBio, forKey: Field("publicBio"))
        try c.encodeTextPatch(publicGreeting, forKey: Field("publicGreeting"))
        if let strangerMonthlyMicroUsd {
            try c.encode(strangerMonthlyMicroUsd, forKey: Field("strangerMonthlyMicroUsd"))
        }
        if let strangerDailyTurns {
            try c.encode(strangerDailyTurns, forKey: Field("strangerDailyTurns"))
        }
        if let strangerMaxMonthlyVisitors {
            try c.encode(strangerMaxMonthlyVisitors, forKey: Field("strangerMaxMonthlyVisitors"))
        }
        if let contactsReach { try c.encode(contactsReach, forKey: Field("contactsReach")) }
        if let contactMonthlyMicroUsd {
            try c.encode(contactMonthlyMicroUsd, forKey: Field("contactMonthlyMicroUsd"))
        }
        if let contactsMonthlyBudgetMicroUsd {
            try c.encode(contactsMonthlyBudgetMicroUsd, forKey: Field("contactsMonthlyBudgetMicroUsd"))
        }
    }
}

// MARK: - Contact Block & Unblock Wire Models

public struct AssistantContactBlockEntry: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { visitorMxid + "|" + (blockAllAssistants ? "all" : "assistant") }
    public let visitorMxid: String
    public let visitorPrincipal: NativeID
    public let blockAllAssistants: Bool
    public let blockedAt: String

    public init(visitorMxid: String,
                visitorPrincipal: NativeID,
                blockAllAssistants: Bool,
                blockedAt: String) throws {
        self.visitorMxid = try AssistantReachabilityContract.validateHumanMXID(visitorMxid)
        self.visitorPrincipal = visitorPrincipal
        self.blockAllAssistants = blockAllAssistants
        self.blockedAt = try AssistantReachabilityContract.validateTimestamp(blockedAt)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["visitorMxid", "visitorPrincipal", "blockAllAssistants", "blockedAt"])
        visitorMxid = try AssistantReachabilityContract.validateHumanMXID(try c.value("visitorMxid"))
        visitorPrincipal = try c.value("visitorPrincipal")
        blockAllAssistants = try c.value("blockAllAssistants")
        blockedAt = try AssistantReachabilityContract.validateTimestamp(try c.value("blockedAt"))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(visitorMxid, forKey: Field("visitorMxid"))
        try c.encode(visitorPrincipal, forKey: Field("visitorPrincipal"))
        try c.encode(blockAllAssistants, forKey: Field("blockAllAssistants"))
        try c.encode(blockedAt, forKey: Field("blockedAt"))
    }
}

public struct AssistantContactBlocksResponse: Codable, Equatable, Sendable {
    public let blocks: [AssistantContactBlockEntry]

    public init(blocks: [AssistantContactBlockEntry]) {
        self.blocks = blocks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["blocks"])
        blocks = try c.value("blocks")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(blocks, forKey: Field("blocks"))
    }
}

public struct AssistantContactBlockRequest: Codable, Equatable, Sendable {
    public let visitorMxid: String
    public let blockAllAssistants: Bool
    public let leaveRoom: Bool

    public init(visitorMxid: String, blockAllAssistants: Bool = false, leaveRoom: Bool = true) throws {
        self.visitorMxid = try AssistantReachabilityContract.validateHumanMXID(visitorMxid)
        self.blockAllAssistants = blockAllAssistants
        self.leaveRoom = leaveRoom
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["visitorMxid", "blockAllAssistants", "leaveRoom"])
        visitorMxid = try AssistantReachabilityContract.validateHumanMXID(try c.value("visitorMxid"))
        blockAllAssistants = try c.optional("blockAllAssistants") ?? false
        leaveRoom = try c.optional("leaveRoom") ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(visitorMxid, forKey: Field("visitorMxid"))
        try c.encode(blockAllAssistants, forKey: Field("blockAllAssistants"))
        try c.encode(leaveRoom, forKey: Field("leaveRoom"))
    }
}

public struct AssistantContactBlockResponse: Codable, Equatable, Sendable {
    public let blocked: Bool
    public let visitorMxid: String
    public let blockAllAssistants: Bool
    public let roomsRevoked: Int
    public let roomsTotal: Int

    public init(visitorMxid: String,
                blockAllAssistants: Bool,
                roomsRevoked: Int,
                roomsTotal: Int) throws {
        guard roomsRevoked >= 0, roomsTotal >= 0 else { throw ContractViolation.invalidValue }
        blocked = true
        self.visitorMxid = try AssistantReachabilityContract.validateHumanMXID(visitorMxid)
        self.blockAllAssistants = blockAllAssistants
        self.roomsRevoked = roomsRevoked
        self.roomsTotal = roomsTotal
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["blocked", "visitorMxid", "blockAllAssistants", "roomsRevoked", "roomsTotal"])
        let isBlocked: Bool = try c.value("blocked")
        guard isBlocked else { throw ContractViolation.invariant }
        blocked = true
        visitorMxid = try AssistantReachabilityContract.validateHumanMXID(try c.value("visitorMxid"))
        blockAllAssistants = try c.value("blockAllAssistants")
        let revoked = try c.integer("roomsRevoked", minimum: 0)
        let total = try c.integer("roomsTotal", minimum: 0)
        guard let r = Int(exactly: revoked), let t = Int(exactly: total) else {
            throw ContractViolation.invalidValue
        }
        roomsRevoked = r
        roomsTotal = t
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(blocked, forKey: Field("blocked"))
        try c.encode(visitorMxid, forKey: Field("visitorMxid"))
        try c.encode(blockAllAssistants, forKey: Field("blockAllAssistants"))
        try c.encode(roomsRevoked, forKey: Field("roomsRevoked"))
        try c.encode(roomsTotal, forKey: Field("roomsTotal"))
    }
}

public struct AssistantContactUnblockRequest: Codable, Equatable, Sendable {
    public let visitorMxid: String
    public let unblockAllAssistants: Bool

    public init(visitorMxid: String, unblockAllAssistants: Bool = false) throws {
        self.visitorMxid = try AssistantReachabilityContract.validateHumanMXID(visitorMxid)
        self.unblockAllAssistants = unblockAllAssistants
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["visitorMxid", "unblockAllAssistants"])
        visitorMxid = try AssistantReachabilityContract.validateHumanMXID(try c.value("visitorMxid"))
        unblockAllAssistants = try c.optional("unblockAllAssistants") ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(visitorMxid, forKey: Field("visitorMxid"))
        try c.encode(unblockAllAssistants, forKey: Field("unblockAllAssistants"))
    }
}

public struct AssistantContactUnblockResponse: Codable, Equatable, Sendable {
    public let blocked: Bool
    public let unblocked: Bool
    public let visitorMxid: String
    public let blockedAllAssistants: Bool
    public let clearedRows: Int

    public init(blocked: Bool,
                visitorMxid: String,
                blockedAllAssistants: Bool,
                clearedRows: Int) throws {
        guard !(blockedAllAssistants && !blocked), clearedRows >= 0 else {
            throw ContractViolation.invariant
        }
        self.blocked = blocked
        self.unblocked = !blocked
        self.visitorMxid = try AssistantReachabilityContract.validateHumanMXID(visitorMxid)
        self.blockedAllAssistants = blockedAllAssistants
        self.clearedRows = clearedRows
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["blocked", "unblocked", "visitorMxid", "blockedAllAssistants", "clearedRows"])
        let isBlocked: Bool = try c.value("blocked")
        let isUnblocked: Bool = try c.value("unblocked")
        let isBlockedAll: Bool = try c.value("blockedAllAssistants")
        guard isUnblocked == !isBlocked, !(isBlockedAll && !isBlocked) else {
            throw ContractViolation.invariant
        }
        blocked = isBlocked
        unblocked = isUnblocked
        visitorMxid = try AssistantReachabilityContract.validateHumanMXID(try c.value("visitorMxid"))
        blockedAllAssistants = isBlockedAll
        let rows = try c.integer("clearedRows", minimum: 0)
        guard let count = Int(exactly: rows) else { throw ContractViolation.invalidValue }
        clearedRows = count
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(blocked, forKey: Field("blocked"))
        try c.encode(unblocked, forKey: Field("unblocked"))
        try c.encode(visitorMxid, forKey: Field("visitorMxid"))
        try c.encode(blockedAllAssistants, forKey: Field("blockedAllAssistants"))
        try c.encode(clearedRows, forKey: Field("clearedRows"))
    }
}

// MARK: - Strangers-to-Bot Wire Models

public enum AssistantStrangerSessionState: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case pendingApproval = "pending_approval"
    case active = "active"
    case paused = "paused"
    case blocked = "blocked"
    case promotedGuest = "promoted_guest"
}

public enum AssistantStrangerBlockScope: String, Codable, Equatable, Hashable, Sendable {
    case assistant = "assistant"
    case allAssistants = "all_assistants"
}

public struct AssistantStrangerSession: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: NativeID
    public let visitorMxid: String
    public let visitorDisplayName: String
    public let room: String
    public let state: AssistantStrangerSessionState
    public let introNote: String?
    public let dailyTurnsLimit: Int
    public let revision: Int64
    public let createdAt: String
    public let lastActivityAt: String
    public let revokedAt: String?

    public init(id: NativeID,
                visitorMxid: String,
                visitorDisplayName: String,
                room: String,
                state: AssistantStrangerSessionState,
                introNote: String?,
                dailyTurnsLimit: Int,
                revision: Int64,
                createdAt: String,
                lastActivityAt: String,
                revokedAt: String? = nil) throws {
        guard (AssistantReachabilityContract.minStrangerDailyTurns...AssistantReachabilityContract.maxStrangerDailyTurns)
            .contains(dailyTurnsLimit),
              revision >= 1, revision <= NativeAPI.maximumInteger else {
            throw ContractViolation.invalidValue
        }
        self.id = id
        self.visitorMxid = try AssistantReachabilityContract.validateHumanMXID(visitorMxid)
        self.visitorDisplayName = visitorDisplayName
        self.room = try AssistantReachabilityContract.validateRoomID(room)
        self.state = state
        self.introNote = introNote
        self.dailyTurnsLimit = dailyTurnsLimit
        self.revision = revision
        self.createdAt = try AssistantReachabilityContract.validateTimestamp(createdAt)
        self.lastActivityAt = try AssistantReachabilityContract.validateTimestamp(lastActivityAt)
        self.revokedAt = try revokedAt.map(AssistantReachabilityContract.validateTimestamp)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        id = try c.value("id")
        visitorMxid = try AssistantReachabilityContract.validateHumanMXID(try c.value("visitorMxid"))
        visitorDisplayName = try c.value("visitorDisplayName")
        room = try AssistantReachabilityContract.validateRoomID(try c.value("room"))
        state = try c.value("state")
        introNote = try c.nullable("introNote")
        let turns = try c.integer("dailyTurnsLimit",
                                  minimum: Int64(AssistantReachabilityContract.minStrangerDailyTurns))
        guard turns <= Int64(AssistantReachabilityContract.maxStrangerDailyTurns),
              let turnsInt = Int(exactly: turns) else {
            throw ContractViolation.invalidValue
        }
        dailyTurnsLimit = turnsInt
        revision = try c.integer("revision", minimum: 1)
        createdAt = try AssistantReachabilityContract.validateTimestamp(try c.value("createdAt"))
        lastActivityAt = try AssistantReachabilityContract.validateTimestamp(try c.value("lastActivityAt"))
        let rawRevoked: String? = try c.nullable("revokedAt")
        revokedAt = try rawRevoked.map(AssistantReachabilityContract.validateTimestamp)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(id, forKey: Field("id"))
        try c.encode(visitorMxid, forKey: Field("visitorMxid"))
        try c.encode(visitorDisplayName, forKey: Field("visitorDisplayName"))
        try c.encode(room, forKey: Field("room"))
        try c.encode(state, forKey: Field("state"))
        try c.encodeNullable(introNote, forKey: Field("introNote"))
        try c.encode(dailyTurnsLimit, forKey: Field("dailyTurnsLimit"))
        try c.encode(revision, forKey: Field("revision"))
        try c.encode(createdAt, forKey: Field("createdAt"))
        try c.encode(lastActivityAt, forKey: Field("lastActivityAt"))
        try c.encodeNullable(revokedAt, forKey: Field("revokedAt"))
    }
}

public struct AssistantStrangerBlockedEntry: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: NativeID
    public let agent: NativeID?
    public let scope: AssistantStrangerBlockScope
    public let visitorMxid: String
    public let visitorDisplayName: String
    public let createdAt: String

    public init(id: NativeID,
                agent: NativeID?,
                scope: AssistantStrangerBlockScope,
                visitorMxid: String,
                visitorDisplayName: String,
                createdAt: String) throws {
        if scope == .allAssistants && agent != nil { throw ContractViolation.invariant }
        if scope == .assistant && agent == nil { throw ContractViolation.invariant }
        self.id = id
        self.agent = agent
        self.scope = scope
        self.visitorMxid = try AssistantReachabilityContract.validateHumanMXID(visitorMxid)
        self.visitorDisplayName = visitorDisplayName
        self.createdAt = try AssistantReachabilityContract.validateTimestamp(createdAt)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        id = try c.value("id")
        agent = try c.nullable("agent")
        scope = try c.value("scope")
        if scope == .allAssistants && agent != nil { throw ContractViolation.invariant }
        if scope == .assistant && agent == nil { throw ContractViolation.invariant }
        visitorMxid = try AssistantReachabilityContract.validateHumanMXID(try c.value("visitorMxid"))
        visitorDisplayName = try c.value("visitorDisplayName")
        createdAt = try AssistantReachabilityContract.validateTimestamp(try c.value("createdAt"))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(id, forKey: Field("id"))
        if let agent {
            try c.encode(agent, forKey: Field("agent"))
        } else {
            try c.encodeNil(forKey: Field("agent"))
        }
        try c.encode(scope, forKey: Field("scope"))
        try c.encode(visitorMxid, forKey: Field("visitorMxid"))
        try c.encode(visitorDisplayName, forKey: Field("visitorDisplayName"))
        try c.encode(createdAt, forKey: Field("createdAt"))
    }
}

public struct AssistantStrangersListResponse: Codable, Equatable, Sendable {
    public let sessions: [AssistantStrangerSession]
    public let blocked: [AssistantStrangerBlockedEntry]
    public let monthlySpendMicroUsd: Int64
    public let monthlyCapMicroUsd: Int64

    public init(sessions: [AssistantStrangerSession],
                blocked: [AssistantStrangerBlockedEntry],
                monthlySpendMicroUsd: Int64,
                monthlyCapMicroUsd: Int64) throws {
        guard monthlySpendMicroUsd >= 0, monthlySpendMicroUsd <= NativeAPI.maximumInteger,
              monthlyCapMicroUsd >= 0, monthlyCapMicroUsd <= AssistantReachabilityContract.maxStrangerMonthlyMicroUsd else {
            throw ContractViolation.invalidValue
        }
        self.sessions = sessions
        self.blocked = blocked
        self.monthlySpendMicroUsd = monthlySpendMicroUsd
        self.monthlyCapMicroUsd = monthlyCapMicroUsd
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        sessions = try c.value("sessions")
        blocked = try c.value("blocked")
        monthlySpendMicroUsd = try c.integer("monthlySpendMicroUsd", minimum: 0)
        let cap = try c.integer("monthlyCapMicroUsd", minimum: 0)
        guard cap <= AssistantReachabilityContract.maxStrangerMonthlyMicroUsd else {
            throw ContractViolation.invalidValue
        }
        monthlyCapMicroUsd = cap
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(sessions, forKey: Field("sessions"))
        try c.encode(blocked, forKey: Field("blocked"))
        try c.encode(monthlySpendMicroUsd, forKey: Field("monthlySpendMicroUsd"))
        try c.encode(monthlyCapMicroUsd, forKey: Field("monthlyCapMicroUsd"))
    }
}

/// Request body for `POST /api/matrix/v1/agents/{assistantId}/strangers/{sessionId}/approve`.
///
/// Mirrors Shell's exact schema: `monthlyMicroUsd` is forbidden when `promoteToGuest == false`
/// and required in `1...10_000_000` when `promoteToGuest == true`.
public struct AssistantStrangerApproveRequest: Codable, Equatable, Sendable {
    public let promoteToGuest: Bool
    public let monthlyMicroUsd: Int64?

    public init(promoteToGuest: Bool = false, monthlyMicroUsd: Int64? = nil) throws {
        if promoteToGuest {
            guard let cap = monthlyMicroUsd,
                  (1...AssistantReachabilityContract.maxPromoteMonthlyMicroUsd).contains(cap) else {
                throw ContractViolation.invalidValue
            }
            self.promoteToGuest = true
            self.monthlyMicroUsd = cap
        } else {
            guard monthlyMicroUsd == nil else {
                throw ContractViolation.invalidValue
            }
            self.promoteToGuest = false
            self.monthlyMicroUsd = nil
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["promoteToGuest", "monthlyMicroUsd"])
        let promote = try c.optional("promoteToGuest", as: Bool.self) ?? false
        let cap: Int64? = c.contains(Field("monthlyMicroUsd"))
            ? try c.integer("monthlyMicroUsd", minimum: 1) : nil
        try self.init(promoteToGuest: promote, monthlyMicroUsd: cap)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(promoteToGuest, forKey: Field("promoteToGuest"))
        if let monthlyMicroUsd {
            try c.encode(monthlyMicroUsd, forKey: Field("monthlyMicroUsd"))
        }
    }
}

public struct AssistantStrangerSessionMutationSummary: Codable, Equatable, Hashable, Sendable {
    public let id: NativeID
    public let visitorMxid: String
    public let room: String
    public let state: AssistantStrangerSessionState
    public let dailyTurnsLimit: Int?
    public let revision: Int64
    public let revokedAt: String?

    public init(id: NativeID,
                visitorMxid: String,
                room: String,
                state: AssistantStrangerSessionState,
                dailyTurnsLimit: Int? = nil,
                revision: Int64,
                revokedAt: String? = nil) throws {
        if let dailyTurnsLimit {
            guard (AssistantReachabilityContract.minStrangerDailyTurns...AssistantReachabilityContract.maxStrangerDailyTurns)
                .contains(dailyTurnsLimit) else {
                throw ContractViolation.invalidValue
            }
        }
        guard revision >= 1, revision <= NativeAPI.maximumInteger else {
            throw ContractViolation.invalidValue
        }
        self.id = id
        self.visitorMxid = try AssistantReachabilityContract.validateHumanMXID(visitorMxid)
        self.room = try AssistantReachabilityContract.validateRoomID(room)
        self.state = state
        self.dailyTurnsLimit = dailyTurnsLimit
        self.revision = revision
        self.revokedAt = try revokedAt.map(AssistantReachabilityContract.validateTimestamp)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        id = try c.value("id")
        visitorMxid = try AssistantReachabilityContract.validateHumanMXID(try c.value("visitorMxid"))
        room = try AssistantReachabilityContract.validateRoomID(try c.value("room"))
        state = try c.value("state")
        if c.contains(Field("dailyTurnsLimit")) {
            let turns = try c.integer("dailyTurnsLimit",
                                      minimum: Int64(AssistantReachabilityContract.minStrangerDailyTurns))
            guard turns <= Int64(AssistantReachabilityContract.maxStrangerDailyTurns),
                  let turnsInt = Int(exactly: turns) else {
                throw ContractViolation.invalidValue
            }
            dailyTurnsLimit = turnsInt
        } else {
            dailyTurnsLimit = nil
        }
        revision = try c.integer("revision", minimum: 1)
        if c.contains(Field("revokedAt")) {
            let raw: String? = try c.nullable("revokedAt")
            revokedAt = try raw.map(AssistantReachabilityContract.validateTimestamp)
        } else {
            revokedAt = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(id, forKey: Field("id"))
        try c.encode(visitorMxid, forKey: Field("visitorMxid"))
        try c.encode(room, forKey: Field("room"))
        try c.encode(state, forKey: Field("state"))
        if let dailyTurnsLimit { try c.encode(dailyTurnsLimit, forKey: Field("dailyTurnsLimit")) }
        try c.encode(revision, forKey: Field("revision"))
        if let revokedAt { try c.encode(revokedAt, forKey: Field("revokedAt")) }
    }
}

/// Subset of promoted `guest_contacts` row serialized via SQL `to_jsonb(v_guest)`.
public struct AssistantStrangerPromotedGuestContact: Codable, Equatable, Hashable, Sendable {
    public let id: NativeID
    public let mxid: String
    public let room: String
    public let enabled: Bool
    public let monthlyMicroUsd: Int64
    public let revision: Int64

    public init(id: NativeID,
                mxid: String,
                room: String,
                enabled: Bool,
                monthlyMicroUsd: Int64,
                revision: Int64) throws {
        guard (0...AssistantReachabilityContract.maxPromoteMonthlyMicroUsd).contains(monthlyMicroUsd),
              revision >= 1, revision <= NativeAPI.maximumInteger else {
            throw ContractViolation.invalidValue
        }
        self.id = id
        self.mxid = try AssistantReachabilityContract.validateHumanMXID(mxid)
        self.room = try AssistantReachabilityContract.validateRoomID(room)
        self.enabled = enabled
        self.monthlyMicroUsd = monthlyMicroUsd
        self.revision = revision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        id = try c.value("id")
        mxid = try AssistantReachabilityContract.validateHumanMXID(try c.value("mxid"))
        room = try AssistantReachabilityContract.validateRoomID(try c.value("room"))
        enabled = try c.value("enabled")
        let cap = try c.integer("monthly_micro_usd", minimum: 0)
        guard cap <= AssistantReachabilityContract.maxPromoteMonthlyMicroUsd else {
            throw ContractViolation.invalidValue
        }
        monthlyMicroUsd = cap
        revision = try c.integer("revision", minimum: 1)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(id, forKey: Field("id"))
        try c.encode(mxid, forKey: Field("mxid"))
        try c.encode(room, forKey: Field("room"))
        try c.encode(enabled, forKey: Field("enabled"))
        try c.encode(monthlyMicroUsd, forKey: Field("monthly_micro_usd"))
        try c.encode(revision, forKey: Field("revision"))
    }
}

public struct AssistantStrangerApproveResponse: Codable, Equatable, Sendable {
    public let session: AssistantStrangerSessionMutationSummary
    public let promotedToGuest: Bool
    public let guestContact: AssistantStrangerPromotedGuestContact?

    public init(session: AssistantStrangerSessionMutationSummary,
                promotedToGuest: Bool,
                guestContact: AssistantStrangerPromotedGuestContact? = nil) throws {
        if promotedToGuest && guestContact == nil { throw ContractViolation.invariant }
        if !promotedToGuest && guestContact != nil { throw ContractViolation.invariant }
        self.session = session
        self.promotedToGuest = promotedToGuest
        self.guestContact = guestContact
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        session = try c.value("session")
        promotedToGuest = try c.value("promotedToGuest")
        guestContact = try c.nullable("guestContact")
        if promotedToGuest && guestContact == nil { throw ContractViolation.invariant }
        if !promotedToGuest && guestContact != nil { throw ContractViolation.invariant }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(session, forKey: Field("session"))
        try c.encode(promotedToGuest, forKey: Field("promotedToGuest"))
        if let guestContact {
            try c.encode(guestContact, forKey: Field("guestContact"))
        } else {
            try c.encodeNil(forKey: Field("guestContact"))
        }
    }
}

public struct AssistantStrangerBlockRequest: Codable, Equatable, Sendable {
    public let blockAllAssistants: Bool
    public let leaveRoom: Bool

    public init(blockAllAssistants: Bool = false, leaveRoom: Bool = true) {
        self.blockAllAssistants = blockAllAssistants
        self.leaveRoom = leaveRoom
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["blockAllAssistants", "leaveRoom"])
        blockAllAssistants = try c.optional("blockAllAssistants") ?? false
        leaveRoom = try c.optional("leaveRoom") ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(blockAllAssistants, forKey: Field("blockAllAssistants"))
        try c.encode(leaveRoom, forKey: Field("leaveRoom"))
    }
}

public struct AssistantStrangerBlockResponse: Codable, Equatable, Sendable {
    public let session: AssistantStrangerSessionMutationSummary
    public let blockAllAssistants: Bool
    public let matrixRevoked: Bool

    public init(session: AssistantStrangerSessionMutationSummary,
                blockAllAssistants: Bool,
                matrixRevoked: Bool) {
        self.session = session
        self.blockAllAssistants = blockAllAssistants
        self.matrixRevoked = matrixRevoked
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        session = try c.value("session")
        blockAllAssistants = try c.value("blockAllAssistants")
        matrixRevoked = try c.value("matrixRevoked")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(session, forKey: Field("session"))
        try c.encode(blockAllAssistants, forKey: Field("blockAllAssistants"))
        try c.encode(matrixRevoked, forKey: Field("matrixRevoked"))
    }
}

/// Empty `{}` request body required by `POST .../strangers/{sessionId}/unblock`.
public struct AssistantStrangerUnblockRequest: Codable, Equatable, Sendable {
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([])
    }

    public func encode(to encoder: Encoder) throws {
        _ = encoder.container(keyedBy: Field.self)
    }
}

public struct AssistantStrangerUnblockResponse: Codable, Equatable, Sendable {
    public let unblocked: Bool
    public let removedCount: Int
    public let sessionId: NativeID
    public let visitorMxid: String

    public init(removedCount: Int, sessionId: NativeID, visitorMxid: String) throws {
        guard removedCount >= 0 else { throw ContractViolation.invalidValue }
        unblocked = true
        self.removedCount = removedCount
        self.sessionId = sessionId
        self.visitorMxid = try AssistantReachabilityContract.validateHumanMXID(visitorMxid)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        let ok: Bool = try c.value("unblocked")
        guard ok else { throw ContractViolation.invariant }
        unblocked = true
        let count = try c.integer("removedCount", minimum: 0)
        guard let intCount = Int(exactly: count) else { throw ContractViolation.invalidValue }
        removedCount = intCount
        sessionId = try c.value("sessionId")
        visitorMxid = try AssistantReachabilityContract.validateHumanMXID(try c.value("visitorMxid"))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(unblocked, forKey: Field("unblocked"))
        try c.encode(removedCount, forKey: Field("removedCount"))
        try c.encode(sessionId, forKey: Field("sessionId"))
        try c.encode(visitorMxid, forKey: Field("visitorMxid"))
    }
}

// MARK: - Contact Assistant Initiator Wire Models (`POST /api/matrix/v1/public-agents/start`)

public enum PublicAgentStartState: String, Codable, Equatable, Hashable, Sendable {
    case active
    case preparing
}

/// Request body for `POST /api/matrix/v1/public-agents/start` targeting a contact's
/// assistant by human Matrix MXID (`ownerMxid`).
///
/// Server enforces `assertAllowedKeys(body, ["handle", "agentMxid", "ownerMxid", "introNote"])`
/// and `selectorCount === 1`. `introNote` is omitted from JSON when `nil`.
public struct PublicAgentStartRequest: Codable, Equatable, Hashable, Sendable {
    public let ownerMxid: String
    public let introNote: String?

    public init(ownerMxid: String, introNote: String? = nil) throws {
        guard PersonalContactsContract.isValidMatrixUser(ownerMxid) else { throw ContractViolation.invalidValue }
        self.ownerMxid = try AssistantReachabilityContract.validateHumanMXID(ownerMxid)
        self.introNote = try AssistantReachabilityContract.validateBoundedOptionalText(
            introNote,
            maxScalars: AssistantReachabilityContract.maxIntroNoteScalars
        )
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["ownerMxid", "introNote"])
        let rawOwner: String = try c.value("ownerMxid")
        let rawNote: String? = c.contains(Field("introNote")) ? try c.nullable("introNote") : nil
        try self.init(ownerMxid: rawOwner, introNote: rawNote)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(ownerMxid, forKey: Field("ownerMxid"))
        if let introNote {
            try c.encode(introNote, forKey: Field("introNote"))
        }
    }
}

public struct PublicAgentStartAttribution: Codable, Equatable, Hashable, Sendable {
    public let ownerMxid: String
    public let ownerDisplayName: String
    public let assistantDisplayName: String
    public let kind: String

    public init(ownerMxid: String,
                ownerDisplayName: String,
                assistantDisplayName: String,
                kind: String = "assistant") throws {
        self.ownerMxid = try AssistantReachabilityContract.validateHumanMXID(ownerMxid)
        let trimmedOwner = ownerDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAssistant = assistantDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOwner.isEmpty, trimmedOwner.unicodeScalars.count <= 256,
              !trimmedAssistant.isEmpty, trimmedAssistant.unicodeScalars.count <= 256,
              kind == "assistant" else {
            throw ContractViolation.invalidValue
        }
        self.ownerDisplayName = trimmedOwner
        self.assistantDisplayName = trimmedAssistant
        self.kind = kind
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        try self.init(
            ownerMxid: try c.value("ownerMxid"),
            ownerDisplayName: try c.value("ownerDisplayName"),
            assistantDisplayName: try c.value("assistantDisplayName"),
            kind: try c.value("kind")
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(ownerMxid, forKey: Field("ownerMxid"))
        try c.encode(ownerDisplayName, forKey: Field("ownerDisplayName"))
        try c.encode(assistantDisplayName, forKey: Field("assistantDisplayName"))
        try c.encode(kind, forKey: Field("kind"))
    }
}

public struct PublicAgentStartResponse: Codable, Equatable, Hashable, Sendable {
    public let room: String
    public let state: PublicAgentStartState
    public let sessionId: String?
    public let attribution: PublicAgentStartAttribution
    public let reused: Bool

    public init(room: String,
                state: PublicAgentStartState,
                sessionId: String? = nil,
                attribution: PublicAgentStartAttribution,
                reused: Bool = false) throws {
        self.room = try AssistantReachabilityContract.validateRoomID(room)
        if let sessionId {
            let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed == sessionId,
                  trimmed.unicodeScalars.count <= 128,
                  !trimmed.contains(where: \.isWhitespace) else {
                throw ContractViolation.invalidValue
            }
            self.sessionId = trimmed
        } else {
            self.sessionId = nil
        }
        self.state = state
        self.attribution = attribution
        self.reused = reused
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        let rawRoom: String = try c.value("room")
        let decodedState: PublicAgentStartState = try c.value("state")
        let decodedSessionId: String? = try c.decodeIfPresent(String.self, forKey: Field("sessionId"))
        let decodedAttribution: PublicAgentStartAttribution = try c.value("attribution")
        let decodedReused: Bool = try c.decodeIfPresent(Bool.self, forKey: Field("reused")) ?? false
        try self.init(
            room: rawRoom,
            state: decodedState,
            sessionId: decodedSessionId,
            attribution: decodedAttribution,
            reused: decodedReused
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(room, forKey: Field("room"))
        try c.encode(state, forKey: Field("state"))
        try c.encodeNullable(sessionId, forKey: Field("sessionId"))
        try c.encode(attribution, forKey: Field("attribution"))
        try c.encode(reused, forKey: Field("reused"))
    }
}

/// Fail-closed, privacy-preserving failure for `POST /api/matrix/v1/public-agents/start`.
/// Intentionally omits raw server bodies, MXIDs, room IDs, internal error codes, and
/// credentials from `description` / `debugDescription`.
public enum PublicAgentStartFailure: Error, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    case invalidOwnerMxid
    case cancelled
    case unauthorized
    case notAllowed
    case noAssistantAvailable
    case rateLimited(retryAfterSeconds: Int?)
    case unavailable
    case network
    case malformed

    public var description: String {
        switch self {
        case .invalidOwnerMxid: return "PublicAgentStartFailure.invalidOwnerMxid"
        case .cancelled: return "PublicAgentStartFailure.cancelled"
        case .unauthorized: return "PublicAgentStartFailure.unauthorized"
        case .notAllowed: return "PublicAgentStartFailure.notAllowed"
        case .noAssistantAvailable: return "PublicAgentStartFailure.noAssistantAvailable"
        case .rateLimited: return "PublicAgentStartFailure.rateLimited"
        case .unavailable: return "PublicAgentStartFailure.unavailable"
        case .network: return "PublicAgentStartFailure.network"
        case .malformed: return "PublicAgentStartFailure.malformed"
        }
    }

    public var debugDescription: String { description }

    public static func fromHTTPStatus(_ status: Int, headers: [String: String] = [:]) -> PublicAgentStartFailure {
        switch status {
        case 401:
            return .unauthorized
        case 403:
            return .notAllowed
        case 404:
            return .noAssistantAvailable
        case 409:
            return .unavailable
        case 429:
            return .rateLimited(retryAfterSeconds: AssistantReachabilityWireError.parseRetryAfter(headers))
        case 500...599:
            return .unavailable
        default:
            return .malformed
        }
    }
}

public enum PublicAgentStartResult: Equatable, Sendable {
    case started(PublicAgentStartResponse)
    case failed(PublicAgentStartFailure)
}

// MARK: - Typed Wire Error / Refusal Envelope

/// Typed wire-level refusal for assistant reachability, contact blocks, and
/// strangers-to-bot routes. Intentionally omits raw server bodies, MXIDs,
/// assistant/session IDs, and credentials from `description` / `debugDescription`.
public enum AssistantReachabilityWireError: Error, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    case invalid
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

    public var description: String {
        switch self {
        case .invalid: return "AssistantReachabilityWireError.invalid"
        case .unauthenticated: return "AssistantReachabilityWireError.unauthenticated"
        case .disabled: return "AssistantReachabilityWireError.disabled"
        case .denied: return "AssistantReachabilityWireError.denied"
        case .publicDiscoveryUnavailable: return "AssistantReachabilityWireError.publicDiscoveryUnavailable"
        case .publicAgentUnavailable: return "AssistantReachabilityWireError.publicAgentUnavailable"
        case .friendsOnly: return "AssistantReachabilityWireError.friendsOnly"
        case .notFound: return "AssistantReachabilityWireError.notFound"
        case .conflict: return "AssistantReachabilityWireError.conflict"
        case .fundingRequired: return "AssistantReachabilityWireError.fundingRequired"
        case .strangerFundingRequired: return "AssistantReachabilityWireError.strangerFundingRequired"
        case .assistantNotReady: return "AssistantReachabilityWireError.assistantNotReady"
        case .paymentSelectionRequired: return "AssistantReachabilityWireError.paymentSelectionRequired"
        case .budgetBelowAllocated: return "AssistantReachabilityWireError.budgetBelowAllocated"
        case .contactsBudgetExhausted: return "AssistantReachabilityWireError.contactsBudgetExhausted"
        case .publicAgentVisitorCap: return "AssistantReachabilityWireError.publicAgentVisitorCap"
        case .rateLimited: return "AssistantReachabilityWireError.rateLimited"
        case .unavailable: return "AssistantReachabilityWireError.unavailable"
        }
    }

    public var debugDescription: String { description }

    public static func decode(status: Int,
                              headers: [String: String] = [:],
                              body: Data,
                              isFeatureRead: Bool = false) throws -> AssistantReachabilityWireError {
        if status == 403 && (isFeatureRead || (try? AssistantReachabilityWire.decode(ErrorEnvelope.self, from: body)) == nil) {
            return .denied
        }
        if status == 404 {
            // Older Shell deployments without these routes may return non-JSON 404.
            // Feature-level reads (`GET access-policy`, `GET contacts/blocks`, `GET strangers`)
            // also map any `404` fail-closed to `.disabled`.
            guard let envelope = try? AssistantReachabilityWire.decode(ErrorEnvelope.self, from: body) else {
                return .disabled
            }
            guard envelope.error == "matrix_404" else {
                return .disabled
            }
            return isFeatureRead ? .disabled : .notFound
        }

        if status == 503 {
            // Upstream or flag-off 503s always fail closed to `.unavailable`.
            if !body.isEmpty,
               let envelope = try? AssistantReachabilityWire.decode(ErrorEnvelope.self, from: body) {
                guard envelope.error == "matrix_503" else { throw ContractViolation.statusMismatch }
            }
            return .unavailable
        }

        let envelope = try AssistantReachabilityWire.decode(ErrorEnvelope.self, from: body)
        guard envelope.error == "matrix_\(status)" else {
            throw ContractViolation.statusMismatch
        }
        let reason = envelope.details?.reason
        switch status {
        case 400:
            return .invalid
        case 401:
            return .unauthenticated
        case 403:
            switch reason {
            case "public_discovery_unavailable": return .publicDiscoveryUnavailable
            case "public_agent_unavailable": return .publicAgentUnavailable
            case "friends_only": return .friendsOnly
            default: return .denied
            }
        case 409:
            switch reason {
            case "funding_required": return .fundingRequired
            case "stranger_funding_required": return .strangerFundingRequired
            case "assistant_not_ready": return .assistantNotReady
            case "payment_selection_required": return .paymentSelectionRequired
            case "budget_below_allocated":
                return .budgetBelowAllocated(allocatedMicroUsd: envelope.details?.allocatedMicroUsd)
            default:
                return .conflict
            }
        case 429:
            let retryAfter = parseRetryAfter(headers)
            switch reason {
            case "contacts_budget_exhausted": return .contactsBudgetExhausted(retryAfterSeconds: retryAfter)
            case "public_agent_visitor_cap": return .publicAgentVisitorCap(retryAfterSeconds: retryAfter)
            default: return .rateLimited(retryAfterSeconds: retryAfter)
            }
        default:
            throw ContractViolation.statusMismatch
        }
    }

    private struct ErrorEnvelope: Decodable {
        struct Details: Decodable {
            let reason: String?
            let allocatedMicroUsd: Int64?

            init(from decoder: Decoder) throws {
                let c = try decoder.openFields()
                if let rawReason: String = try c.optional("reason") {
                    reason = try checkedString(rawReason, minimum: 1, maximum: 64, pattern: "[a-z][a-z0-9_]*")
                } else {
                    reason = nil
                }
                if c.contains(Field("allocatedMicroUsd")) {
                    allocatedMicroUsd = try? c.integer("allocatedMicroUsd", minimum: 0)
                } else {
                    allocatedMicroUsd = nil
                }
            }
        }

        let error: String
        let details: Details?

        init(from decoder: Decoder) throws {
            let c = try decoder.openFields()
            error = try checkedString(try c.value("error"), minimum: 10, maximum: 12, pattern: "matrix_[0-9]{3}")
            details = try c.optional("details")
        }
    }

    static func parseRetryAfter(_ headers: [String: String]) -> Int? {
        guard let raw = headers.first(where: { $0.key.caseInsensitiveCompare("Retry-After") == .orderedSame })?.value
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw.allSatisfy({ $0.isASCII && $0.isNumber }),
              let seconds = Int(raw), seconds >= 0 else { return nil }
        return seconds
    }
}

// MARK: - Strict Wire Codec

public enum AssistantReachabilityWire {
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try NativeAPI.decode(type, from: data)
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
}

// MARK: - Private Coding Helpers

private extension KeyedDecodingContainer where Key == Field {
    func textPatch(_ key: String) throws -> AssistantPolicyTextPatch {
        guard contains(Field(key)) else { return .unchanged }
        if try decodeNil(forKey: Field(key)) { return .clear }
        return .set(try decode(String.self, forKey: Field(key)))
    }
}

private extension KeyedEncodingContainer where Key == Field {
    mutating func encodeNullable(_ value: String?, forKey key: Field) throws {
        if let value {
            try encode(value, forKey: key)
        } else {
            try encodeNil(forKey: key)
        }
    }

    mutating func encodeTextPatch(_ patch: AssistantPolicyTextPatch, forKey key: Field) throws {
        switch patch {
        case .unchanged:
            break
        case .clear:
            try encodeNil(forKey: key)
        case let .set(value):
            try encode(value, forKey: key)
        }
    }
}
