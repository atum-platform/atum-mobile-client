import Foundation

/// Frozen `company-people-roles` v1 contract constants and validators
/// (`REQ-CONTACT-MANAGEMENT-01` Wave `P3` Part 1 / Slice 3A).
public enum CompanyPeopleRolesContract {
    public static let schemaVersion = 1
    public static let titleMaxCodePoints = 160
    public static let snapshotDigestLength = 64
    public static let maximumRequestBodyBytes = 16_384
    public static let maximumResponseBodyBytes = 1_048_576

    static let clientForbiddenFields: Set<String> = [
        "accessToken", "access_token", "refreshToken", "refresh_token", "idToken", "id_token",
        "clientSecret", "client_secret", "token", "credential", "password", "leaseToken", "recoveryKey",
        "principal", "principalId", "ownerPrincipal", "actorPrincipal",
    ]

    static let platformForbiddenFields: Set<String> = clientForbiddenFields.union([
        "matrixUser", "userId", "handle", "displayName", "email",
    ])

    private static let snapshotDigestPattern = "[a-f0-9]{64}"

    public static func isValidMemberRef(_ value: String) -> Bool {
        (try? CompanyMemberRef.checked(value)) != nil
    }

    public static func validateMemberRef(_ value: String) throws -> String {
        try CompanyMemberRef.checked(value)
    }

    public static func isValidSnapshotDigest(_ value: String) -> Bool {
        (try? checkedString(value,
                            minimum: snapshotDigestLength,
                            maximum: snapshotDigestLength,
                            pattern: snapshotDigestPattern)) != nil
    }

    static func validateSnapshotDigest(_ value: String) throws -> String {
        try checkedString(value,
                          minimum: snapshotDigestLength,
                          maximum: snapshotDigestLength,
                          pattern: snapshotDigestPattern)
    }

    static func validateDescriptionRevision(_ value: Int) throws -> Int {
        guard value >= 0, Int64(value) <= NativeAPI.maximumInteger else {
            throw ContractViolation.invalidValue
        }
        return value
    }

    static func validateChannelLeadRevision(_ value: Int) throws -> Int {
        guard value >= 1, Int64(value) <= NativeAPI.maximumInteger else {
            throw ContractViolation.invalidValue
        }
        return value
    }
}

/// Typed client-side sanitization errors for Team Space member titles.
public enum CompanyPeopleRolesTextError: Error, Equatable, Sendable {
    case disallowedCharacters
    case tooLong(maxScalars: Int)
}

/// Exact `company-people-roles` v1 canonical wire title validator and client-side
/// sanitizer matching `packages/protocol/src/company-people-roles.ts` and `0636` SQL 1:1.
public enum CompanyPeopleRolesText {
    /// Returns `true` iff `value` satisfies the exact canonical wire predicate:
    /// strict NFC, `1...160` Unicode scalar values, trimmed, single ASCII `0x20`
    /// internal spaces, and zero control / bidi / line-sep / non-ASCII whitespace scalars.
    public static func isCanonicalTitle(_ value: String) -> Bool {
        // Compare Unicode scalars directly so NFD strings are rejected even though
        // Swift `String ==` treats canonically equivalent strings as equal.
        let nfc = value.precomposedStringWithCanonicalMapping
        guard value.unicodeScalars.elementsEqual(nfc.unicodeScalars) else { return false }

        let scalars = value.unicodeScalars
        let count = scalars.count
        guard count >= 1, count <= CompanyPeopleRolesContract.titleMaxCodePoints else { return false }

        var previousWasSpace = false
        var sawFirst = false

        for scalar in scalars {
            let v = scalar.value
            if v == 0x0020 {
                guard sawFirst, !previousWasSpace else { return false }
                previousWasSpace = true
            } else {
                guard isCanonicalTokenScalar(v) else { return false }
                sawFirst = true
                previousWasSpace = false
            }
        }

        return sawFirst && !previousWasSpace
    }

    /// Sanitizes a user-entered Team Space member title into canonical wire form.
    /// Blank / horizontal-whitespace-only input returns `nil` (clears cleanly).
    /// Control, newline, tab, bidi, or line-separator characters and values exceeding
    /// 160 Unicode scalar values throw `CompanyPeopleRolesTextError`.
    public static func sanitizeTitle(_ raw: String) throws -> String? {
        try rejectDisallowedInputScalars(raw)
        let nfc = raw.precomposedStringWithCanonicalMapping
        try rejectDisallowedInputScalars(nfc)

        let normalized = normalizeSingleLine(nfc)
        guard !normalized.isEmpty else { return nil }
        if normalized.unicodeScalars.count > CompanyPeopleRolesContract.titleMaxCodePoints {
            throw CompanyPeopleRolesTextError.tooLong(maxScalars: CompanyPeopleRolesContract.titleMaxCodePoints)
        }
        guard isCanonicalTitle(normalized) else {
            throw CompanyPeopleRolesTextError.disallowedCharacters
        }
        return normalized
    }

    private static func rejectDisallowedInputScalars(_ text: String) throws {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if isBidiOrLineSeparator(v) || isControlScalar(v) {
                throw CompanyPeopleRolesTextError.disallowedCharacters
            }
        }
    }

    private static func normalizeSingleLine(_ nfc: String) -> String {
        var out = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in nfc.unicodeScalars {
            if isHorizontalWhitespace(scalar.value) {
                if !out.isEmpty { pendingSpace = true }
            } else {
                if pendingSpace {
                    out.append(UnicodeScalar(0x0020))
                    pendingSpace = false
                }
                out.append(scalar)
            }
        }
        return String(out)
    }

    private static func isControlScalar(_ v: UInt32) -> Bool {
        v <= 0x001F || (v >= 0x007F && v <= 0x009F)
    }

    private static func isBidiOrLineSeparator(_ v: UInt32) -> Bool {
        v == 0x061C
            || v == 0x200E || v == 0x200F
            || v == 0x2028 || v == 0x2029
            || (v >= 0x202A && v <= 0x202E)
            || (v >= 0x2066 && v <= 0x2069)
    }

    private static func isHorizontalWhitespace(_ v: UInt32) -> Bool {
        v == 0x0020
            || v == 0x00A0
            || v == 0x1680
            || (v >= 0x2000 && v <= 0x200A)
            || v == 0x202F
            || v == 0x205F
            || v == 0x3000
    }

    /// Exact complement of `NON_WS_CLASS` from `company-people-roles.ts`.
    private static func isCanonicalTokenScalar(_ v: UInt32) -> Bool {
        !isHorizontalWhitespace(v) && !isControlScalar(v) && !isBidiOrLineSeparator(v)
    }
}

// MARK: - Wire Models

/// Exact server-authorized Team Space membership role (`owner` | `admin` | `member`).
/// Never conflate with reporting line (`reportsTo`) or job title (`title`).
public enum CompanyPersonRole: String, Codable, Equatable, Hashable, Sendable {
    case owner
    case admin
    case member

    /// Only Team Space owners and admins are authorized to edit member descriptions.
    public var canEditDescriptions: Bool {
        self == .owner || self == .admin
    }
}

public struct CompanyChannelLeadEntry: Codable, Equatable, Hashable, Sendable {
    public let channelId: NativeID
    public let revision: Int

    public init(channelId: NativeID, revision: Int) throws {
        self.channelId = channelId
        self.revision = try CompanyPeopleRolesContract.validateChannelLeadRevision(revision)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["channelId", "revision"])
        channelId = try c.value("channelId")
        revision = try c.channelLeadRevision("revision")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(channelId, forKey: Field("channelId"))
        try c.encode(revision, forKey: Field("revision"))
    }
}

public struct CompanyPeopleRolesViewer: Codable, Equatable, Hashable, Sendable {
    public let memberRef: String
    public let role: CompanyPersonRole

    public var canEditDescriptions: Bool {
        role.canEditDescriptions
    }

    public init(memberRef: String, role: CompanyPersonRole) throws {
        self.memberRef = try CompanyPeopleRolesContract.validateMemberRef(memberRef)
        self.role = role
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["memberRef", "role"])
        memberRef = try CompanyPeopleRolesContract.validateMemberRef(c.value("memberRef"))
        role = try c.value("role")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(memberRef, forKey: Field("memberRef"))
        try c.encode(role, forKey: Field("role"))
    }
}

public struct CompanyPersonRoleEntry: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { memberRef }
    public let memberRef: String
    public let role: CompanyPersonRole
    public let channelLeadOf: [CompanyChannelLeadEntry]
    public let title: String?
    public let reportsTo: String?
    public let descriptionRevision: Int

    public init(memberRef: String,
                role: CompanyPersonRole,
                channelLeadOf: [CompanyChannelLeadEntry],
                title: String?,
                reportsTo: String?,
                descriptionRevision: Int) throws {
        self.memberRef = try CompanyPeopleRolesContract.validateMemberRef(memberRef)
        self.role = role
        guard Set(channelLeadOf.map(\.channelId)).count == channelLeadOf.count else {
            throw ContractViolation.invariant
        }
        self.channelLeadOf = channelLeadOf
        self.title = try Self.validateOptionalCanonicalTitle(title)
        self.reportsTo = try Self.validateOptionalMemberRef(reportsTo)
        self.descriptionRevision = try CompanyPeopleRolesContract.validateDescriptionRevision(descriptionRevision)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["memberRef", "role", "channelLeadOf", "title", "reportsTo", "descriptionRevision"])
        memberRef = try CompanyPeopleRolesContract.validateMemberRef(c.value("memberRef"))
        role = try c.value("role")
        let leadEntries: [CompanyChannelLeadEntry] = try c.value("channelLeadOf")
        guard Set(leadEntries.map(\.channelId)).count == leadEntries.count else {
            throw ContractViolation.invariant
        }
        channelLeadOf = leadEntries
        title = try Self.validateOptionalCanonicalTitle(try c.nullable("title", as: String.self))
        reportsTo = try Self.validateOptionalMemberRef(try c.nullable("reportsTo", as: String.self))
        descriptionRevision = try c.descriptionRevision("descriptionRevision")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(memberRef, forKey: Field("memberRef"))
        try c.encode(role, forKey: Field("role"))
        try c.encode(channelLeadOf, forKey: Field("channelLeadOf"))
        try c.encodeNullableString(title, forKey: Field("title"))
        try c.encodeNullableString(reportsTo, forKey: Field("reportsTo"))
        try c.encode(descriptionRevision, forKey: Field("descriptionRevision"))
    }

    /// Returns a copy with an authoritative `CompanyMemberDescription` applied while
    /// preserving the server-authorized membership `role` and `channelLeadOf` entries.
    func applying(_ description: CompanyMemberDescription) -> CompanyPersonRoleEntry {
        // Both `self` and `description` are already validated at construction/decode time.
        try! CompanyPersonRoleEntry(memberRef: memberRef,
                                    role: role,
                                    channelLeadOf: channelLeadOf,
                                    title: description.title,
                                    reportsTo: description.reportsTo,
                                    descriptionRevision: description.descriptionRevision)
    }

    static func validateOptionalCanonicalTitle(_ value: String?) throws -> String? {
        guard let value else { return nil }
        guard CompanyPeopleRolesText.isCanonicalTitle(value) else {
            throw ContractViolation.invalidValue
        }
        return value
    }

    static func validateOptionalMemberRef(_ value: String?) throws -> String? {
        guard let value else { return nil }
        return try CompanyPeopleRolesContract.validateMemberRef(value)
    }
}

public struct CompanyPeopleRolesResponse: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let companyId: NativeID
    public let viewer: CompanyPeopleRolesViewer
    public let snapshotDigest: String
    public let people: [CompanyPersonRoleEntry]

    public init(companyId: NativeID,
                viewer: CompanyPeopleRolesViewer,
                snapshotDigest: String,
                people: [CompanyPersonRoleEntry]) throws {
        schemaVersion = CompanyPeopleRolesContract.schemaVersion
        self.companyId = companyId
        self.viewer = viewer
        self.snapshotDigest = try CompanyPeopleRolesContract.validateSnapshotDigest(snapshotDigest)
        guard Set(people.map(\.memberRef)).count == people.count else {
            throw ContractViolation.invariant
        }
        self.people = people
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "companyId", "viewer", "snapshotDigest", "people"])
        schemaVersion = try c.peopleRolesSchemaVersion()
        companyId = try c.value("companyId")
        viewer = try c.value("viewer")
        snapshotDigest = try CompanyPeopleRolesContract.validateSnapshotDigest(c.value("snapshotDigest"))
        let entries: [CompanyPersonRoleEntry] = try c.value("people")
        guard Set(entries.map(\.memberRef)).count == entries.count else {
            throw ContractViolation.invariant
        }
        people = entries
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(companyId, forKey: Field("companyId"))
        try c.encode(viewer, forKey: Field("viewer"))
        try c.encode(snapshotDigest, forKey: Field("snapshotDigest"))
        try c.encode(people, forKey: Field("people"))
    }
}

public struct CompanyMemberDescription: Codable, Equatable, Hashable, Sendable {
    public let memberRef: String
    public let title: String?
    public let reportsTo: String?
    public let descriptionRevision: Int

    public init(memberRef: String,
                title: String?,
                reportsTo: String?,
                descriptionRevision: Int) throws {
        self.memberRef = try CompanyPeopleRolesContract.validateMemberRef(memberRef)
        self.title = try CompanyPersonRoleEntry.validateOptionalCanonicalTitle(title)
        self.reportsTo = try CompanyPersonRoleEntry.validateOptionalMemberRef(reportsTo)
        self.descriptionRevision = try CompanyPeopleRolesContract.validateDescriptionRevision(descriptionRevision)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["memberRef", "title", "reportsTo", "descriptionRevision"])
        memberRef = try CompanyPeopleRolesContract.validateMemberRef(c.value("memberRef"))
        title = try CompanyPersonRoleEntry.validateOptionalCanonicalTitle(try c.nullable("title", as: String.self))
        reportsTo = try CompanyPersonRoleEntry.validateOptionalMemberRef(try c.nullable("reportsTo", as: String.self))
        descriptionRevision = try c.descriptionRevision("descriptionRevision")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(memberRef, forKey: Field("memberRef"))
        try c.encodeNullableString(title, forKey: Field("title"))
        try c.encodeNullableString(reportsTo, forKey: Field("reportsTo"))
        try c.encode(descriptionRevision, forKey: Field("descriptionRevision"))
    }
}

/// Tri-state field patch for `PATCH /api/matrix/v1/companies/{companyId}/people/{memberRef}/description`:
/// `.unchanged` omits the JSON key, `.clear` emits explicit `null`, and `.set(T)` emits the value.
public enum CompanyMemberDescriptionFieldPatch<T: Equatable & Hashable & Sendable>: Equatable, Hashable, Sendable {
    case unchanged
    case set(T)
    case clear

    public var isPresent: Bool {
        if case .unchanged = self { return false }
        return true
    }

    public static func fromOptional(_ value: T?) -> CompanyMemberDescriptionFieldPatch<T> {
        value.map(CompanyMemberDescriptionFieldPatch.set) ?? .clear
    }
}

public typealias CompanyMemberTitlePatch = CompanyMemberDescriptionFieldPatch<String>
public typealias CompanyMemberReportsToPatch = CompanyMemberDescriptionFieldPatch<String>

public struct CompanyMemberDescriptionPatchRequest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let expectedRevision: Int
    public let title: CompanyMemberTitlePatch
    public let reportsTo: CompanyMemberReportsToPatch

    public init(expectedRevision: Int,
                title: CompanyMemberTitlePatch = .unchanged,
                reportsTo: CompanyMemberReportsToPatch = .unchanged) throws {
        guard title.isPresent || reportsTo.isPresent else {
            throw ContractViolation.invalidValue
        }
        schemaVersion = CompanyPeopleRolesContract.schemaVersion
        self.expectedRevision = try CompanyPeopleRolesContract.validateDescriptionRevision(expectedRevision)
        self.title = try Self.validateTitlePatch(title)
        self.reportsTo = try Self.validateReportsToPatch(reportsTo)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "expectedRevision", "title", "reportsTo"])
        schemaVersion = try c.peopleRolesSchemaVersion()
        expectedRevision = try c.descriptionRevision("expectedRevision")
        title = try c.titlePatch("title")
        reportsTo = try c.reportsToPatch("reportsTo")
        guard title.isPresent || reportsTo.isPresent else {
            throw ContractViolation.invalidValue
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(expectedRevision, forKey: Field("expectedRevision"))
        try c.encodeFieldPatch(title, forKey: Field("title"))
        try c.encodeFieldPatch(reportsTo, forKey: Field("reportsTo"))
    }

    private static func validateTitlePatch(_ patch: CompanyMemberTitlePatch) throws -> CompanyMemberTitlePatch {
        if case let .set(value) = patch {
            guard CompanyPeopleRolesText.isCanonicalTitle(value) else {
                throw ContractViolation.invalidValue
            }
        }
        return patch
    }

    private static func validateReportsToPatch(
        _ patch: CompanyMemberReportsToPatch
    ) throws -> CompanyMemberReportsToPatch {
        if case let .set(value) = patch {
            _ = try CompanyPeopleRolesContract.validateMemberRef(value)
        }
        return patch
    }
}

public struct CompanyMemberDescriptionPatchResponse: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let companyId: NativeID
    public let description: CompanyMemberDescription

    public init(companyId: NativeID, description: CompanyMemberDescription) {
        schemaVersion = CompanyPeopleRolesContract.schemaVersion
        self.companyId = companyId
        self.description = description
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "companyId", "description"])
        schemaVersion = try c.peopleRolesSchemaVersion()
        companyId = try c.value("companyId")
        description = try c.value("description")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(companyId, forKey: Field("companyId"))
        try c.encode(description, forKey: Field("description"))
    }
}

public struct CompanyMemberDescriptionConflict: Codable, Equatable, Sendable {
    public enum Scope: String, Codable, Equatable, Hashable, Sendable {
        case description
    }

    public let schemaVersion: Int
    public let error: String
    public let scope: Scope
    public let current: CompanyMemberDescription

    public init(scope: Scope = .description, current: CompanyMemberDescription) {
        schemaVersion = CompanyPeopleRolesContract.schemaVersion
        error = "conflict"
        self.scope = scope
        self.current = current
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "error", "scope", "current"])
        schemaVersion = try c.peopleRolesSchemaVersion()
        let rawError: String = try c.value("error")
        guard rawError == "conflict" else { throw ContractViolation.invalidValue }
        error = rawError
        scope = try c.value("scope")
        current = try c.value("current")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(error, forKey: Field("error"))
        try c.encode(scope, forKey: Field("scope"))
        try c.encode(current, forKey: Field("current"))
    }
}

public enum CompanyPeopleRolesErrorCode: String, Codable, Equatable, Hashable, Sendable {
    case invalid
    case unauthenticated
    case denied
    case notFound = "not_found"
    case tooLarge = "too_large"
    case rateLimited = "rate_limited"
    case unavailable
}

public struct CompanyPeopleRolesErrorResponse: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let error: CompanyPeopleRolesErrorCode

    public init(error: CompanyPeopleRolesErrorCode) {
        schemaVersion = CompanyPeopleRolesContract.schemaVersion
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "error"])
        schemaVersion = try c.peopleRolesSchemaVersion()
        error = try c.value("error")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(error, forKey: Field("error"))
    }
}

/// Typed HTTP error envelope for `company-people-roles` v1 endpoints.
/// Never carries raw server bodies or credentials.
public enum CompanyPeopleRolesWireError: Error, Equatable, Sendable {
    case invalid
    case unauthenticated
    case denied
    case notFound
    case conflict(CompanyMemberDescriptionConflict)
    case tooLarge
    case rateLimited(retryAfterSeconds: Int?)
    case unavailable

    public static func decode(status: Int,
                              headers: [String: String],
                              body: Data) throws -> CompanyPeopleRolesWireError {
        if status == 409 {
            return .conflict(
                try CompanyPeopleRolesWire.decodePlatform(CompanyMemberDescriptionConflict.self, from: body)
            )
        }

        let response = try CompanyPeopleRolesWire.decodePlatform(CompanyPeopleRolesErrorResponse.self, from: body)
        switch (status, response.error) {
        case (400, .invalid): return .invalid
        case (401, .unauthenticated): return .unauthenticated
        case (403, .denied): return .denied
        case (404, .notFound): return .notFound
        case (413, .tooLarge): return .tooLarge
        case (429, .rateLimited): return .rateLimited(retryAfterSeconds: parseRetryAfter(headers))
        case (503, .unavailable): return .unavailable
        default: throw ContractViolation.statusMismatch
        }
    }

    private static func parseRetryAfter(_ headers: [String: String]) -> Int? {
        guard let raw = headers.first(where: { $0.key.caseInsensitiveCompare("Retry-After") == .orderedSame })?.value
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw.allSatisfy({ $0.isASCII && $0.isNumber }),
              let seconds = Int(raw), seconds >= 0 else { return nil }
        return seconds
    }
}

// MARK: - Strict Wire Codec

public enum CompanyPeopleRolesWire {
    public static func decodePlatform<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try NativeAPI.decode(type, from: data, forbidden: CompanyPeopleRolesContract.platformForbiddenFields)
    }

    public static func decodeClient<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try NativeAPI.decode(type, from: data, forbidden: CompanyPeopleRolesContract.clientForbiddenFields)
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
}

// MARK: - Private Coding Helpers

private extension KeyedDecodingContainer where Key == Field {
    func peopleRolesSchemaVersion() throws -> Int {
        let version = try integer("schemaVersion", minimum: 1)
        guard version == Int64(CompanyPeopleRolesContract.schemaVersion) else {
            throw ContractViolation.invalidValue
        }
        return CompanyPeopleRolesContract.schemaVersion
    }

    func descriptionRevision(_ key: String) throws -> Int {
        let value = try integer(key, minimum: 0)
        guard let intValue = Int(exactly: value) else { throw ContractViolation.invalidValue }
        return intValue
    }

    func channelLeadRevision(_ key: String) throws -> Int {
        let value = try integer(key, minimum: 1)
        guard let intValue = Int(exactly: value) else { throw ContractViolation.invalidValue }
        return intValue
    }

    func titlePatch(_ key: String) throws -> CompanyMemberTitlePatch {
        guard contains(Field(key)) else { return .unchanged }
        if try decodeNil(forKey: Field(key)) { return .clear }
        let raw: String = try decode(String.self, forKey: Field(key))
        guard CompanyPeopleRolesText.isCanonicalTitle(raw) else {
            throw ContractViolation.invalidValue
        }
        return .set(raw)
    }

    func reportsToPatch(_ key: String) throws -> CompanyMemberReportsToPatch {
        guard contains(Field(key)) else { return .unchanged }
        if try decodeNil(forKey: Field(key)) { return .clear }
        let raw: String = try decode(String.self, forKey: Field(key))
        let validated = try CompanyPeopleRolesContract.validateMemberRef(raw)
        return .set(validated)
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

    mutating func encodeFieldPatch(_ patch: CompanyMemberDescriptionFieldPatch<String>, forKey key: Field) throws {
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
