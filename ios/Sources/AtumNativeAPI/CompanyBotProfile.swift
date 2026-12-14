import Foundation

/// Frozen `atum.company-bot-profile/1` contract constants and strict validators
/// (`REQ-TEAMSPACE-SLACK-UX-NAMED-BOT-01`, migration `0648_company_bot_profile.sql`).
public enum CompanyBotProfileContract {
    public static let contractID = "atum.company-bot-profile"
    public static let version = "1"
    public static let schemaVersion = 1
    public static let pinnedSHA256 = "c623843a4940d195981519477677b7134a14176a0015e0ee1c1ffeed4ac66146"

    public static let maximumRequestBodyBytes = 100_000
    public static let maximumHandleRequestBodyBytes = 8_192
    public static let maximumResponseBodyBytes = 262_144

    public static let maximumDisplayNameReadLength = 128
    public static let maximumDisplayNameWriteLength = 40
    public static let maximumCompanyNameLength = 120
    public static let maximumMxcLength = 1_024
    public static let maximumSoulUTF8Bytes = 65_536
    public static let maximumSkillsCount = 512
    public static let maximumTargetsUpdated = 10_000
    public static let maximumRetryAfterSeconds = 2_678_400
    public static let maximumHandleQueryLength = 64

    static let nativeToPlatformForbiddenFields: Set<String> = [
        "actor", "ownerPrincipal", "companyPrincipal", "masUser", "accessToken",
    ]

    static let controllerToPlatformForbiddenFields: Set<String> = [
        "actor", "masUser", "accessToken",
    ]

    static let platformForbiddenSubstrings: [String] = [
        "token", "secret", "credential",
    ]

    static let platformToNativeExactForbiddenFields: Set<String> = [
        "masUser",
    ]

    private static let mxcPattern = "mxc://[A-Za-z0-9._-]{1,253}(?::[0-9]{1,5})?/[A-Za-z0-9_-]{1,255}"
    private static let botHandlePattern = "[a-z][a-z0-9_]{0,27}_bot"
    private static let botHandleInputPattern = "@?[A-Za-z][A-Za-z0-9_]{0,27}_[Bb][Oo][Tt]"
    private static let sha256HexPattern = "[0-9a-f]{64}"

    /// Validates a path-segment `companyId` strictly as a canonical lowercase UUID
    /// before any URL construction, blocking path traversal and injection.
    public static func validateCompanyID(_ raw: String) throws -> NativeID {
        guard !raw.contains("/"), !raw.contains("\\"), !raw.contains(".."), !raw.contains("%") else {
            throw ContractViolation.invalidValue
        }
        return try NativeID(raw)
    }

    public static func isValidMxc(_ value: String) -> Bool {
        (try? validateMxc(value)) != nil
    }

    /// Strict `mxc://` media URI validation. Explicitly rejects `https://`, `http://`,
    /// and any non-MXC URI.
    public static func validateMxc(_ value: String) throws -> String {
        guard value.utf16.count <= maximumMxcLength else {
            throw ContractViolation.invalidValue
        }
        return try checkedString(value, minimum: 8, maximum: maximumMxcLength, pattern: mxcPattern)
    }

    public static func isValidBotHandle(_ value: String) -> Bool {
        (try? validateBotHandle(value)) != nil
    }

    /// Canonical assigned bot handle: lowercase ASCII, 5...32 chars, ending with `_bot`.
    public static func validateBotHandle(_ value: String) throws -> String {
        try checkedString(value, minimum: 5, maximum: 32, pattern: botHandlePattern)
    }

    public static func isValidBotHandleInput(_ value: String) -> Bool {
        (try? validateBotHandleInput(value)) != nil
    }

    /// Write input handle: optional leading `@`, ASCII letters/digits/underscore,
    /// case-insensitive `_bot` suffix, 5...33 chars.
    public static func validateBotHandleInput(_ value: String) throws -> String {
        try checkedString(value, minimum: 5, maximum: 33, pattern: botHandleInputPattern)
    }

    /// Advisory handle-check query parameter (`?handle=...`). Bounded to `1...64`
    /// printable non-control characters so malformed queries fail before transport.
    public static func isValidHandleCheckQuery(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf16.count <= maximumHandleQueryLength else { return false }
        return !value.unicodeScalars.contains { scalar in
            scalar.properties.generalCategory == .control
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
                || scalar == "/" || scalar == "\\" || scalar == "#" || scalar == "?" || scalar == "&"
        }
    }

    public static func validateDisplayNameRead(_ value: String) throws -> String {
        try validateDisplayName(value, maximumUTF16: maximumDisplayNameReadLength)
    }

    public static func validateDisplayNameWrite(_ value: String) throws -> String {
        try validateDisplayName(value, maximumUTF16: maximumDisplayNameWriteLength)
    }

    static func validateCompanyName(_ value: String) throws -> String {
        try validateDisplayName(value, maximumUTF16: maximumCompanyNameLength)
    }

    static func validateDisplayName(_ value: String, maximumUTF16: Int) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf16.count <= maximumUTF16 else {
            throw ContractViolation.invalidValue
        }
        guard !trimmed.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw ContractViolation.invalidValue
        }
        return trimmed
    }

    static func validateSkillName(_ value: String) throws -> String {
        guard !value.isEmpty, value.utf16.count <= 200 else {
            throw ContractViolation.invalidValue
        }
        return value
    }

    static func validateSkillSHA256(_ value: String) throws -> String {
        try checkedString(value, minimum: 64, maximum: 64, pattern: sha256HexPattern)
    }

    static func validateSoul(_ value: String) throws -> String {
        guard value.utf8.count <= maximumSoulUTF8Bytes else {
            throw ContractViolation.invalidValue
        }
        return value
    }

    static func validateRevision(_ value: Int64) throws -> Int64 {
        guard (1...NativeAPI.maximumInteger).contains(value) else {
            throw ContractViolation.invalidValue
        }
        return value
    }

    static func validateNonNegativeInt(_ value: Int64) throws -> Int64 {
        guard (0...NativeAPI.maximumInteger).contains(value) else {
            throw ContractViolation.invalidValue
        }
        return value
    }
}

// MARK: - Definition Models

public struct CompanyBotSkillRef: Codable, Equatable, Hashable, Sendable {
    public let name: String
    public let sha256: String

    public init(name: String, sha256: String) throws {
        self.name = try CompanyBotProfileContract.validateSkillName(name)
        self.sha256 = try CompanyBotProfileContract.validateSkillSHA256(sha256)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["name", "sha256"])
        name = try CompanyBotProfileContract.validateSkillName(try c.value("name"))
        sha256 = try CompanyBotProfileContract.validateSkillSHA256(try c.value("sha256"))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(name, forKey: Field("name"))
        try c.encode(sha256, forKey: Field("sha256"))
    }
}

public enum CompanyBotReasoningEffort: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case minimal
    case low
    case medium
    case high
    case xhigh
    case max
}

public enum CompanyBotReasoning: Codable, Equatable, Hashable, Sendable {
    case disabled
    case enabled(effort: CompanyBotReasoningEffort)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["enabled", "effort"])
        let enabled: Bool = try c.value("enabled")
        if enabled {
            guard c.contains(Field("effort")), try !c.decodeNil(forKey: Field("effort")) else {
                throw ContractViolation.invalidValue
            }
            let effort: CompanyBotReasoningEffort = try c.value("effort")
            self = .enabled(effort: effort)
        } else {
            guard c.contains(Field("effort")), try c.decodeNil(forKey: Field("effort")) else {
                throw ContractViolation.invalidValue
            }
            self = .disabled
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        switch self {
        case .disabled:
            try c.encode(false, forKey: Field("enabled"))
            try c.encodeNil(forKey: Field("effort"))
        case let .enabled(effort):
            try c.encode(true, forKey: Field("enabled"))
            try c.encode(effort, forKey: Field("effort"))
        }
    }
}

public enum CompanyBotModelAlias: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case gpt6Luna = "openai/gpt-6-luna"
    case binhMinh = "binh-minh"
    case nguyetThuc = "nguyet-thuc"
    case nhatThuc = "nhat-thuc"
}

public struct CompanyBotDefinition: Codable, Equatable, Hashable, Sendable {
    public let schemaVersion: Int
    public let soul: String
    public let modelAlias: CompanyBotModelAlias
    public let reasoning: CompanyBotReasoning?
    public let skills: [CompanyBotSkillRef]

    public init(soul: String,
                modelAlias: CompanyBotModelAlias,
                reasoning: CompanyBotReasoning? = nil,
                skills: [CompanyBotSkillRef] = []) throws {
        schemaVersion = CompanyBotProfileContract.schemaVersion
        self.soul = try CompanyBotProfileContract.validateSoul(soul)
        self.modelAlias = modelAlias
        self.reasoning = reasoning
        guard skills.count <= CompanyBotProfileContract.maximumSkillsCount else {
            throw ContractViolation.invalidValue
        }
        self.skills = skills
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schema_version", "soul", "model_alias", "reasoning", "skills"])
        let version = try c.integer("schema_version", minimum: 1)
        guard version == Int64(CompanyBotProfileContract.schemaVersion) else {
            throw ContractViolation.invalidValue
        }
        schemaVersion = CompanyBotProfileContract.schemaVersion
        soul = try CompanyBotProfileContract.validateSoul(try c.value("soul"))
        modelAlias = try c.value("model_alias")
        reasoning = try c.nullable("reasoning")
        let decodedSkills: [CompanyBotSkillRef] = try c.value("skills")
        guard decodedSkills.count <= CompanyBotProfileContract.maximumSkillsCount else {
            throw ContractViolation.invalidValue
        }
        skills = decodedSkills
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schema_version"))
        try c.encode(soul, forKey: Field("soul"))
        try c.encode(modelAlias, forKey: Field("model_alias"))
        if let reasoning {
            try c.encode(reasoning, forKey: Field("reasoning"))
        } else {
            try c.encodeNil(forKey: Field("reasoning"))
        }
        try c.encode(skills, forKey: Field("skills"))
    }
}

// MARK: - Profile View & Write Models

public enum CompanyBotHandleState: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case assigned
    case pending
    case unset
}

public enum CompanyBotAgentState: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case notProvisioned = "not_provisioned"
    case preparing
    case ready
    case paused
    case attention
}

/// Canonical `GET /api/matrix/v1/companies/{companyId}/bot-profile` response
/// (and `POST` write response). Strictly enforces the owner/member variant split:
/// - `canEdit == true` REQUIRES `definition` to be present and valid.
/// - `canEdit == false` FORBIDS any `definition` field (rejects member leaks).
public struct CompanyBotProfileView: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let companyId: NativeID
    public let displayName: String
    public let customDisplayName: String?
    public let isNamed: Bool
    public let handle: String?
    public let handleState: CompanyBotHandleState
    public let avatarMxc: String?
    public let modelAlias: String
    public let profileRevision: Int64
    public let definitionRevision: Int64
    public let canEdit: Bool
    public let enabled: Bool
    public let agentState: CompanyBotAgentState
    public let agentUserId: String?
    public let definition: CompanyBotDefinition?

    private static let memberKeys: Set<String> = [
        "schemaVersion", "companyId", "displayName", "customDisplayName", "isNamed",
        "handle", "handleState", "avatarMxc", "modelAlias",
        "profileRevision", "definitionRevision", "canEdit", "enabled",
        "agentState", "agentUserId",
    ]

    private static let ownerKeys: Set<String> = memberKeys.union(["definition"])

    public init(companyId: NativeID,
                displayName: String,
                customDisplayName: String?,
                isNamed: Bool,
                handle: String?,
                handleState: CompanyBotHandleState,
                avatarMxc: String?,
                modelAlias: String,
                profileRevision: Int64,
                definitionRevision: Int64,
                canEdit: Bool,
                enabled: Bool,
                agentState: CompanyBotAgentState,
                agentUserId: String?,
                definition: CompanyBotDefinition?) throws {
        schemaVersion = CompanyBotProfileContract.schemaVersion
        self.companyId = companyId
        self.displayName = try CompanyBotProfileContract.validateDisplayNameRead(displayName)
        self.customDisplayName = try customDisplayName.map {
            try CompanyBotProfileContract.validateDisplayNameRead($0)
        }
        self.isNamed = isNamed
        self.handle = try handle.map { try CompanyBotProfileContract.validateBotHandle($0) }
        self.handleState = handleState
        self.avatarMxc = try avatarMxc.map { try CompanyBotProfileContract.validateMxc($0) }
        guard !modelAlias.isEmpty, modelAlias.utf16.count <= 128 else {
            throw ContractViolation.invalidValue
        }
        self.modelAlias = modelAlias
        self.profileRevision = try CompanyBotProfileContract.validateRevision(profileRevision)
        self.definitionRevision = try CompanyBotProfileContract.validateRevision(definitionRevision)
        self.canEdit = canEdit
        self.enabled = enabled
        self.agentState = agentState
        if let agentUserId {
            guard (4...512).contains(agentUserId.utf16.count) else {
                throw ContractViolation.invalidValue
            }
            self.agentUserId = agentUserId
        } else {
            self.agentUserId = nil
        }
        if canEdit {
            guard let definition else { throw ContractViolation.missingField }
            self.definition = definition
        } else {
            guard definition == nil else { throw ContractViolation.invariant }
            self.definition = nil
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        let canEdit: Bool = try c.value("canEdit")
        if canEdit {
            try c.closed(Self.ownerKeys)
        } else {
            // Strictly reject any response where `canEdit == false` leaks `definition`
            // (even if null).
            guard !c.contains(Field("definition")) else {
                throw ContractViolation.invariant
            }
            try c.closed(Self.memberKeys)
        }

        schemaVersion = try c.botProfileSchemaVersion()
        companyId = try c.value("companyId")
        displayName = try CompanyBotProfileContract.validateDisplayNameRead(try c.value("displayName"))
        if let rawCustom: String = try c.nullable("customDisplayName") {
            customDisplayName = try CompanyBotProfileContract.validateDisplayNameRead(rawCustom)
        } else {
            customDisplayName = nil
        }
        isNamed = try c.value("isNamed")
        if let rawHandle: String = try c.nullable("handle") {
            handle = try CompanyBotProfileContract.validateBotHandle(rawHandle)
        } else {
            handle = nil
        }
        handleState = try c.value("handleState")
        if let rawAvatar: String = try c.nullable("avatarMxc") {
            avatarMxc = try CompanyBotProfileContract.validateMxc(rawAvatar)
        } else {
            avatarMxc = nil
        }
        let rawModelAlias: String = try c.value("modelAlias")
        guard !rawModelAlias.isEmpty, rawModelAlias.utf16.count <= 128 else {
            throw ContractViolation.invalidValue
        }
        modelAlias = rawModelAlias
        profileRevision = try c.integer("profileRevision", minimum: 1)
        definitionRevision = try c.integer("definitionRevision", minimum: 1)
        self.canEdit = canEdit
        enabled = try c.value("enabled")
        agentState = try c.value("agentState")
        if let rawAgentUserId: String = try c.nullable("agentUserId") {
            guard (4...512).contains(rawAgentUserId.utf16.count) else {
                throw ContractViolation.invalidValue
            }
            agentUserId = rawAgentUserId
        } else {
            agentUserId = nil
        }
        if canEdit {
            guard c.contains(Field("definition")), try !c.decodeNil(forKey: Field("definition")) else {
                throw ContractViolation.missingField
            }
            definition = try c.value("definition")
        } else {
            definition = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(companyId, forKey: Field("companyId"))
        try c.encode(displayName, forKey: Field("displayName"))
        try c.encodeNullableString(customDisplayName, forKey: Field("customDisplayName"))
        try c.encode(isNamed, forKey: Field("isNamed"))
        try c.encodeNullableString(handle, forKey: Field("handle"))
        try c.encode(handleState, forKey: Field("handleState"))
        try c.encodeNullableString(avatarMxc, forKey: Field("avatarMxc"))
        try c.encode(modelAlias, forKey: Field("modelAlias"))
        try c.encode(profileRevision, forKey: Field("profileRevision"))
        try c.encode(definitionRevision, forKey: Field("definitionRevision"))
        try c.encode(canEdit, forKey: Field("canEdit"))
        try c.encode(enabled, forKey: Field("enabled"))
        try c.encode(agentState, forKey: Field("agentState"))
        try c.encodeNullableString(agentUserId, forKey: Field("agentUserId"))
        if canEdit, let definition {
            try c.encode(definition, forKey: Field("definition"))
        }
    }
}

/// Three-state avatar patch for `POST .../bot-profile`:
/// - `.unchanged`: omit `"avatarMxc"` from the request JSON
/// - `.clear`: encode `"avatarMxc": null`
/// - `.set(mxc)`: encode `"avatarMxc": "mxc://..."` (validated)
public enum CompanyBotAvatarPatch: Equatable, Hashable, Sendable {
    case unchanged
    case clear
    case set(String)
}

public struct CompanyBotProfileWriteRequest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let requestId: NativeID
    public let expectedProfileRevision: Int64
    public let expectedDefinitionRevision: Int64?
    public let displayName: String?
    public let avatarMxc: CompanyBotAvatarPatch
    public let definition: CompanyBotDefinition?

    public init(requestId: NativeID,
                expectedProfileRevision: Int64,
                expectedDefinitionRevision: Int64? = nil,
                displayName: String? = nil,
                avatarMxc: CompanyBotAvatarPatch = .unchanged,
                definition: CompanyBotDefinition? = nil) throws {
        schemaVersion = CompanyBotProfileContract.schemaVersion
        self.requestId = requestId
        self.expectedProfileRevision = try CompanyBotProfileContract.validateRevision(expectedProfileRevision)
        self.expectedDefinitionRevision = try expectedDefinitionRevision.map {
            try CompanyBotProfileContract.validateRevision($0)
        }
        self.displayName = try displayName.map {
            try CompanyBotProfileContract.validateDisplayNameWrite($0)
        }
        switch avatarMxc {
        case .unchanged:
            self.avatarMxc = .unchanged
        case .clear:
            self.avatarMxc = .clear
        case let .set(uri):
            self.avatarMxc = .set(try CompanyBotProfileContract.validateMxc(uri))
        }
        self.definition = definition
        guard self.displayName != nil || self.avatarMxc != .unchanged || self.definition != nil else {
            throw ContractViolation.invalidValue
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([
            "schemaVersion", "requestId", "expectedProfileRevision",
            "expectedDefinitionRevision", "displayName", "avatarMxc", "definition",
        ])
        schemaVersion = try c.botProfileSchemaVersion()
        requestId = try c.value("requestId")
        expectedProfileRevision = try c.integer("expectedProfileRevision", minimum: 1)
        if c.contains(Field("expectedDefinitionRevision")) {
            expectedDefinitionRevision = try c.integer("expectedDefinitionRevision", minimum: 1)
        } else {
            expectedDefinitionRevision = nil
        }
        if let rawName: String = try c.optional("displayName") {
            displayName = try CompanyBotProfileContract.validateDisplayNameWrite(rawName)
        } else {
            displayName = nil
        }
        if c.contains(Field("avatarMxc")) {
            if try c.decodeNil(forKey: Field("avatarMxc")) {
                avatarMxc = .clear
            } else {
                let rawAvatar: String = try c.value("avatarMxc")
                avatarMxc = .set(try CompanyBotProfileContract.validateMxc(rawAvatar))
            }
        } else {
            avatarMxc = .unchanged
        }
        definition = try c.optional("definition")
        guard displayName != nil || avatarMxc != .unchanged || definition != nil else {
            throw ContractViolation.invalidValue
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(requestId, forKey: Field("requestId"))
        try c.encode(expectedProfileRevision, forKey: Field("expectedProfileRevision"))
        if let expectedDefinitionRevision {
            try c.encode(expectedDefinitionRevision, forKey: Field("expectedDefinitionRevision"))
        }
        if let displayName {
            try c.encode(displayName, forKey: Field("displayName"))
        }
        switch avatarMxc {
        case .unchanged:
            break
        case .clear:
            try c.encodeNil(forKey: Field("avatarMxc"))
        case let .set(uri):
            try c.encode(uri, forKey: Field("avatarMxc"))
        }
        if let definition {
            try c.encode(definition, forKey: Field("definition"))
        }
    }
}

// MARK: - Handle Write & Check Models

public struct CompanyBotHandleWriteRequest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let requestId: NativeID
    public let handle: String

    public init(requestId: NativeID, handle: String) throws {
        schemaVersion = CompanyBotProfileContract.schemaVersion
        self.requestId = requestId
        self.handle = try CompanyBotProfileContract.validateBotHandleInput(handle)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "requestId", "handle"])
        schemaVersion = try c.botProfileSchemaVersion()
        requestId = try c.value("requestId")
        handle = try CompanyBotProfileContract.validateBotHandleInput(try c.value("handle"))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(requestId, forKey: Field("requestId"))
        try c.encode(handle, forKey: Field("handle"))
    }
}

public enum CompanyBotHandleWriteState: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case assigned
    case heldUnassigned = "held_unassigned"
}

public struct CompanyBotHandleWriteResponse: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let handle: String
    public let state: CompanyBotHandleWriteState
    public let principal: NativeID?
    public let generation: Int64
    public let previous: String?
    public let profileRevision: Int64
    public let replayed: Bool

    public init(handle: String,
                state: CompanyBotHandleWriteState,
                principal: NativeID?,
                generation: Int64,
                previous: String?,
                profileRevision: Int64,
                replayed: Bool) throws {
        schemaVersion = CompanyBotProfileContract.schemaVersion
        self.handle = try CompanyBotProfileContract.validateBotHandle(handle)
        self.state = state
        self.principal = principal
        self.generation = try CompanyBotProfileContract.validateNonNegativeInt(generation)
        self.previous = try previous.map { try CompanyBotProfileContract.validateBotHandle($0) }
        self.profileRevision = try CompanyBotProfileContract.validateRevision(profileRevision)
        self.replayed = replayed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([
            "schemaVersion", "handle", "state", "principal",
            "generation", "previous", "profileRevision", "replayed",
        ])
        schemaVersion = try c.botProfileSchemaVersion()
        handle = try CompanyBotProfileContract.validateBotHandle(try c.value("handle"))
        state = try c.value("state")
        principal = try c.nullable("principal")
        generation = try c.integer("generation", minimum: 0)
        if let rawPrev: String = try c.nullable("previous") {
            previous = try CompanyBotProfileContract.validateBotHandle(rawPrev)
        } else {
            previous = nil
        }
        profileRevision = try c.integer("profileRevision", minimum: 1)
        replayed = try c.value("replayed")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(handle, forKey: Field("handle"))
        try c.encode(state, forKey: Field("state"))
        if let principal {
            try c.encode(principal, forKey: Field("principal"))
        } else {
            try c.encodeNil(forKey: Field("principal"))
        }
        try c.encode(generation, forKey: Field("generation"))
        try c.encodeNullableString(previous, forKey: Field("previous"))
        try c.encode(profileRevision, forKey: Field("profileRevision"))
        try c.encode(replayed, forKey: Field("replayed"))
    }
}

public enum CompanyBotHandleCheckCode: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case aliasInvalid = "alias_invalid"
    case aliasBotSuffixRequired = "alias_bot_suffix_required"
    case aliasReserved = "alias_reserved"
    case aliasUnavailable = "alias_unavailable"
}

public struct CompanyBotHandleCheckResponse: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let handle: String?
    public let available: Bool
    public let code: CompanyBotHandleCheckCode?

    public init(handle: String?, available: Bool, code: CompanyBotHandleCheckCode?) throws {
        schemaVersion = CompanyBotProfileContract.schemaVersion
        if let handle {
            guard (1...32).contains(handle.unicodeScalars.count) else {
                throw ContractViolation.invalidValue
            }
            self.handle = handle
        } else {
            self.handle = nil
        }
        self.available = available
        self.code = code
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "handle", "available", "code"])
        schemaVersion = try c.botProfileSchemaVersion()
        if let rawHandle: String = try c.nullable("handle") {
            guard (1...32).contains(rawHandle.unicodeScalars.count) else {
                throw ContractViolation.invalidValue
            }
            handle = rawHandle
        } else {
            handle = nil
        }
        available = try c.value("available")
        code = try c.nullable("code")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encodeNullableString(handle, forKey: Field("handle"))
        try c.encode(available, forKey: Field("available"))
        if let code {
            try c.encode(code, forKey: Field("code"))
        } else {
            try c.encodeNil(forKey: Field("code"))
        }
    }
}

// MARK: - Controller-Direction Contract Models (for full 17-fixture parity)

public struct CompanyBotDefinitionReadRequest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let includeBody: Bool?

    public init(includeBody: Bool? = nil) {
        schemaVersion = CompanyBotProfileContract.schemaVersion
        self.includeBody = includeBody
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "includeBody"])
        schemaVersion = try c.botProfileSchemaVersion()
        includeBody = try c.optional("includeBody")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        if let includeBody {
            try c.encode(includeBody, forKey: Field("includeBody"))
        }
    }
}

public struct CompanyBotDefinitionReadResponse: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let companyId: NativeID
    public let companyName: String
    public let displayName: String
    public let profileRevision: Int64
    public let definitionRevision: Int64
    public let enabled: Bool
    public let definition: CompanyBotDefinition?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([
            "schemaVersion", "companyId", "companyName", "displayName",
            "profileRevision", "definitionRevision", "enabled", "definition",
        ])
        schemaVersion = try c.botProfileSchemaVersion()
        companyId = try c.value("companyId")
        companyName = try CompanyBotProfileContract.validateCompanyName(try c.value("companyName"))
        displayName = try CompanyBotProfileContract.validateDisplayNameRead(try c.value("displayName"))
        profileRevision = try c.integer("profileRevision", minimum: 1)
        definitionRevision = try c.integer("definitionRevision", minimum: 1)
        enabled = try c.value("enabled")
        definition = try c.optional("definition")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(companyId, forKey: Field("companyId"))
        try c.encode(companyName, forKey: Field("companyName"))
        try c.encode(displayName, forKey: Field("displayName"))
        try c.encode(profileRevision, forKey: Field("profileRevision"))
        try c.encode(definitionRevision, forKey: Field("definitionRevision"))
        try c.encode(enabled, forKey: Field("enabled"))
        if let definition {
            try c.encode(definition, forKey: Field("definition"))
        }
    }
}

public struct CompanyBotReconcileRequest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let companyId: NativeID

    public init(companyId: NativeID) {
        schemaVersion = CompanyBotProfileContract.schemaVersion
        self.companyId = companyId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "companyId"])
        schemaVersion = try c.botProfileSchemaVersion()
        companyId = try c.value("companyId")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(companyId, forKey: Field("companyId"))
    }
}

public struct CompanyBotReconcileResponse: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let companyId: NativeID
    public let profileRevision: Int64
    public let reconciledProfileRevision: Int64
    public let applied: Bool
    public let targetsUpdated: Int
    public let handle: String?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([
            "schemaVersion", "companyId", "profileRevision",
            "reconciledProfileRevision", "applied", "targetsUpdated", "handle",
        ])
        schemaVersion = try c.botProfileSchemaVersion()
        companyId = try c.value("companyId")
        profileRevision = try c.integer("profileRevision", minimum: 1)
        reconciledProfileRevision = try c.integer("reconciledProfileRevision", minimum: 0)
        applied = try c.value("applied")
        let rawTargets = try c.integer("targetsUpdated", minimum: 0)
        guard rawTargets <= Int64(CompanyBotProfileContract.maximumTargetsUpdated),
              let count = Int(exactly: rawTargets) else {
            throw ContractViolation.invalidValue
        }
        targetsUpdated = count
        if let rawHandle: String = try c.nullable("handle") {
            handle = try CompanyBotProfileContract.validateBotHandle(rawHandle)
        } else {
            handle = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(companyId, forKey: Field("companyId"))
        try c.encode(profileRevision, forKey: Field("profileRevision"))
        try c.encode(reconciledProfileRevision, forKey: Field("reconciledProfileRevision"))
        try c.encode(applied, forKey: Field("applied"))
        try c.encode(targetsUpdated, forKey: Field("targetsUpdated"))
        try c.encodeNullableString(handle, forKey: Field("handle"))
    }
}

// MARK: - Error Models

public enum CompanyBotProfileErrorCode: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case invalid
    case denied
    case notFound = "not_found"
    case conflict
    case revisionConflict = "revision_conflict"
    case nameReserved = "name_reserved"
    case unavailable
    case handleUnavailable = "handle_unavailable"
    case handleReserved = "handle_reserved"
    case renameTooSoon = "rename_too_soon"
}

public struct CompanyBotProfileErrorPayload: Codable, Equatable, Sendable {
    public let code: CompanyBotProfileErrorCode
    public let retryAfterSeconds: Int?

    public init(code: CompanyBotProfileErrorCode, retryAfterSeconds: Int? = nil) throws {
        if let retryAfterSeconds {
            guard (1...CompanyBotProfileContract.maximumRetryAfterSeconds).contains(retryAfterSeconds) else {
                throw ContractViolation.invalidValue
            }
        }
        self.code = code
        self.retryAfterSeconds = retryAfterSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["code", "retryAfterSeconds"])
        code = try c.value("code")
        if c.contains(Field("retryAfterSeconds")) {
            let seconds = try c.integer("retryAfterSeconds", minimum: 1)
            guard seconds <= Int64(CompanyBotProfileContract.maximumRetryAfterSeconds),
                  let intSeconds = Int(exactly: seconds) else {
                throw ContractViolation.invalidValue
            }
            retryAfterSeconds = intSeconds
        } else {
            retryAfterSeconds = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(code, forKey: Field("code"))
        if let retryAfterSeconds {
            try c.encode(retryAfterSeconds, forKey: Field("retryAfterSeconds"))
        }
    }
}

public struct CompanyBotProfileErrorResponse: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let error: CompanyBotProfileErrorPayload

    public init(error: CompanyBotProfileErrorPayload) {
        schemaVersion = CompanyBotProfileContract.schemaVersion
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "error"])
        schemaVersion = try c.botProfileSchemaVersion()
        error = try c.value("error")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(error, forKey: Field("error"))
    }
}

/// Typed HTTP error envelope for `atum.company-bot-profile/1` routes.
/// Never carries raw server text or credentials.
public enum CompanyBotProfileWireError: Error, Equatable, Sendable {
    /// Server does not serve the route (`404`) or workspace/route is unavailable on older shells.
    case disabled
    /// Caller is not authorized (`403` — non-member on read, non-owner on write).
    case forbidden
    case unauthenticated
    case invalid
    case nameReserved
    case conflict
    case revisionConflict
    case handleUnavailable
    case handleReserved
    case renameTooSoon(retryAfterSeconds: Int)
    case unavailable

    public static func decode(status: Int,
                              headers: [String: String],
                              body: Data) throws -> CompanyBotProfileWireError {
        if !body.isEmpty, let json = try? JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed) {
            try CompanyBotProfileWire.rejectForbiddenFields(in: json, direction: .platformToNative)
        }

        // Older servers without `/bot-profile` may answer 404 with non-JSON or
        // a legacy error body. Always fail closed to `.disabled`.
        if status == 404 {
            return .disabled
        }

        // First try the canonical v1 structured error envelope.
        if let v1 = try? CompanyBotProfileWire.decodePlatformToNative(CompanyBotProfileErrorResponse.self, from: body) {
            return try mapV1Error(status: status, payload: v1.error, headers: headers)
        }

        // Handle Shell's generic `companyAIFailure` flat error shape (`{"error":"..."}`).
        if let legacy = try? CompanyBotProfileWire.decodePlatformToNative(LegacyShellErrorEnvelope.self, from: body) {
            switch (status, legacy.error) {
            case (400, "invalid"): return .invalid
            case (401, "unauthenticated"): return .unauthenticated
            case (403, "denied"), (403, "forbidden"): return .forbidden
            case (409, "conflict"): return .conflict
            case (503, "unavailable"): return .unavailable
            default: break
            }
        }

        // Fail closed for definitive authorization/session refusals.
        if status == 403 { return .forbidden }
        if status == 401 { return .unauthenticated }

        throw ContractViolation.statusMismatch
    }

    private static func mapV1Error(status: Int,
                                   payload: CompanyBotProfileErrorPayload,
                                   headers: [String: String]) throws -> CompanyBotProfileWireError {
        switch (status, payload.code) {
        case (400, .invalid): return .invalid
        case (400, .nameReserved): return .nameReserved
        case (403, .denied): return .forbidden
        case (404, .notFound): return .disabled
        case (409, .conflict): return .conflict
        case (409, .revisionConflict): return .revisionConflict
        case (409, .handleUnavailable): return .handleUnavailable
        case (409, .handleReserved): return .handleReserved
        case (429, .renameTooSoon):
            let seconds = payload.retryAfterSeconds ?? parseRetryAfter(headers)
            guard let seconds, (1...CompanyBotProfileContract.maximumRetryAfterSeconds).contains(seconds) else {
                throw ContractViolation.retryAfterRequired
            }
            return .renameTooSoon(retryAfterSeconds: seconds)
        case (503, .unavailable): return .unavailable
        default:
            throw ContractViolation.statusMismatch
        }
    }

    private static func parseRetryAfter(_ headers: [String: String]) -> Int? {
        guard let raw = headers.first(where: { $0.key.caseInsensitiveCompare("Retry-After") == .orderedSame })?.value
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw.allSatisfy({ $0.isASCII && $0.isNumber }),
              let seconds = Int(raw),
              (1...CompanyBotProfileContract.maximumRetryAfterSeconds).contains(seconds) else {
            return nil
        }
        return seconds
    }
}

private struct LegacyShellErrorEnvelope: Decodable {
    let error: String
}

// MARK: - Strict Wire Codec

public enum CompanyBotProfileWire {
    public enum Direction: Sendable {
        case nativeToPlatform
        case platformToNative
        case controllerToPlatform
        case platformToController
    }

    public static func decodePlatformToNative<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decode(type, from: data, direction: .platformToNative)
    }

    public static func decodeNativeToPlatform<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decode(type, from: data, direction: .nativeToPlatform)
    }

    public static func decodeControllerToPlatform<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decode(type, from: data, direction: .controllerToPlatform)
    }

    public static func decodePlatformToController<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decode(type, from: data, direction: .platformToController)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data, direction: Direction) throws -> T {
        let json = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        try rejectForbiddenFields(in: json, direction: direction)
        return try NativeAPI.decode(type, from: data, forbidden: [])
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    static func rejectForbiddenFields(in value: Any, direction: Direction) throws {
        if let object = value as? [String: Any] {
            for key in object.keys {
                if isForbiddenKey(key, direction: direction) {
                    throw ContractViolation.forbiddenField
                }
            }
            for child in object.values {
                try rejectForbiddenFields(in: child, direction: direction)
            }
        } else if let array = value as? [Any] {
            for child in array {
                try rejectForbiddenFields(in: child, direction: direction)
            }
        }
    }

    private static func isForbiddenKey(_ key: String, direction: Direction) -> Bool {
        switch direction {
        case .nativeToPlatform:
            return CompanyBotProfileContract.nativeToPlatformForbiddenFields.contains(key)
        case .controllerToPlatform:
            return CompanyBotProfileContract.controllerToPlatformForbiddenFields.contains(key)
        case .platformToNative:
            if CompanyBotProfileContract.platformToNativeExactForbiddenFields.contains(key) {
                return true
            }
            let lowered = key.lowercased()
            return CompanyBotProfileContract.platformForbiddenSubstrings.contains(where: { lowered.contains($0) })
        case .platformToController:
            let lowered = key.lowercased()
            return CompanyBotProfileContract.platformForbiddenSubstrings.contains(where: { lowered.contains($0) })
        }
    }
}

// MARK: - Private Coding Helpers

private extension KeyedDecodingContainer where Key == Field {
    func botProfileSchemaVersion() throws -> Int {
        let version = try integer("schemaVersion", minimum: 1)
        guard version == Int64(CompanyBotProfileContract.schemaVersion) else {
            throw ContractViolation.invalidValue
        }
        return CompanyBotProfileContract.schemaVersion
    }
}

private extension KeyedEncodingContainer where Key == Field {
    mutating func encodeNullableString(_ value: String?, forKey key: Field) throws {
        if let value {
            try encode(value, forKey: key)
        } else {
            try encodeNil(forKey: key)
        }
    }
}
