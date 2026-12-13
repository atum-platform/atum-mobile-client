import Foundation

/// Frozen `atum.contacts/1` contract constants and scalar validators
/// (`REQ-CONTACT-MANAGEMENT-01` Wave `P1`).
public enum PersonalContactsContract {
    public static let profile = "atum.contacts/1"
    public static let schemaVersion = 1
    public static let maxContacts = 500
    public static let aliasMaxCodePoints = 120
    public static let relationshipMaxCodePoints = 64
    public static let noteMaxCodePoints = 1_000
    public static let noteMaxUTF8Bytes = 4_000
    public static let writesPerHour = 120
    public static let createsPerHour = 60
    public static let maximumRequestBodyBytes = 16_384
    public static let maximumResponseBodyBytes = 2_500_000

    static let clientForbiddenFields: Set<String> = [
        "accessToken", "access_token", "refreshToken", "refresh_token", "idToken", "id_token",
        "clientSecret", "client_secret", "token", "credential", "password", "leaseToken", "recoveryKey",
        "principal", "principalId", "owner", "ownerPrincipal", "subjectPrincipal", "requestId", "updatedVia",
    ]

    static let platformForbiddenFields: Set<String> = clientForbiddenFields.union([
        "handle", "displayName",
    ])

    private static let matrixUserPattern = "@[a-z0-9._=/-]{1,255}:[A-Za-z0-9.-]{1,253}(:[0-9]{1,5})?"
    private static let isoUTCPattern = "[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]{1,6})?Z"

    public static func isValidMatrixUser(_ value: String) -> Bool {
        (try? checkedString(value, minimum: 4, maximum: 1_024, pattern: matrixUserPattern)) != nil
    }

    public static func isValidISOUTC(_ value: String) -> Bool {
        (try? checkedString(value, minimum: 20, maximum: 27, pattern: isoUTCPattern)) != nil
    }

    static func validateMatrixUser(_ value: NativeMatrixUser) throws -> NativeMatrixUser {
        guard isValidMatrixUser(value.rawValue) else { throw ContractViolation.invalidValue }
        return value
    }

    static func validateISOUTC(_ value: String) throws -> String {
        guard isValidISOUTC(value) else { throw ContractViolation.invalidValue }
        return value
    }

    static func validateBookRevision(_ value: Int) throws -> Int {
        guard value >= 0, Int64(value) <= NativeAPI.maximumInteger else { throw ContractViolation.invalidValue }
        return value
    }

    static func validateContactRevision(_ value: Int) throws -> Int {
        guard value >= 1, Int64(value) <= NativeAPI.maximumInteger else { throw ContractViolation.invalidValue }
        return value
    }
}

/// Text field categories governed by `atum.contacts/1` canonical text rules.
public enum PersonalContactTextKind: Equatable, Hashable, Sendable {
    case alias
    case relationship
    case note

    public var maxCodePoints: Int {
        switch self {
        case .alias: return PersonalContactsContract.aliasMaxCodePoints
        case .relationship: return PersonalContactsContract.relationshipMaxCodePoints
        case .note: return PersonalContactsContract.noteMaxCodePoints
        }
    }
}

/// Typed client-side sanitization errors for owner-authored contact text.
public enum PersonalContactTextError: Error, Equatable, Sendable {
    case disallowedCharacters
    case tooLong(maxScalars: Int)
    case tooManyUTF8Bytes(maxBytes: Int)
}

/// Exact `atum.contacts/1` canonical wire text validator and client-side sanitizer.
public enum PersonalContactText {
    /// Returns `true` iff `value` satisfies the exact canonical wire rules in
    /// `spec/contacts/v1/contract.json` for `kind` (strict NFC, scalar bounds,
    /// trimmed, single ASCII `0x20` horizontal spaces, zero bidi/control/non-ASCII
    /// whitespace, and `\n` permitted only between non-empty tokens in `.note`).
    public static func isCanonical(_ value: String, kind: PersonalContactTextKind) -> Bool {
        // Swift `String ==` uses canonical equivalence and would accept NFD;
        // compare Unicode scalars directly to enforce strict NFC on the wire.
        let nfc = value.precomposedStringWithCanonicalMapping
        guard value.unicodeScalars.elementsEqual(nfc.unicodeScalars) else { return false }

        let scalars = value.unicodeScalars
        let count = scalars.count
        guard count >= 1, count <= kind.maxCodePoints else { return false }
        if kind == .note, value.utf8.count > PersonalContactsContract.noteMaxUTF8Bytes {
            return false
        }

        var previousWasSpace = false
        var previousWasNewline = false
        var sawFirst = false

        for scalar in scalars {
            let v = scalar.value
            if v == 0x0020 {
                // Leading space, repeated spaces, or space right after `\n` are forbidden.
                guard sawFirst, !previousWasSpace, !previousWasNewline else { return false }
                previousWasSpace = true
                previousWasNewline = false
            } else if v == 0x000A {
                guard kind == .note else { return false }
                // Leading `\n` or space right before `\n` are forbidden.
                guard sawFirst, !previousWasSpace else { return false }
                previousWasSpace = false
                previousWasNewline = true
            } else {
                guard isCanonicalTokenScalar(v) else { return false }
                sawFirst = true
                previousWasSpace = false
                previousWasNewline = false
            }
        }

        // Trailing space or trailing `\n` is forbidden.
        return sawFirst && !previousWasSpace && !previousWasNewline
    }

    public static func isCanonicalAlias(_ value: String) -> Bool {
        isCanonical(value, kind: .alias)
    }

    public static func isCanonicalRelationship(_ value: String) -> Bool {
        isCanonical(value, kind: .relationship)
    }

    public static func isCanonicalNote(_ value: String) -> Bool {
        isCanonical(value, kind: .note)
    }

    /// Sanitizes user-entered `alias` text before wire submission.
    /// Blank / whitespace-only input returns `nil` (clear). Disallowed control,
    /// line-break, or bidi characters and over-length values throw `PersonalContactTextError`.
    public static func sanitizeAlias(_ raw: String) throws -> String? {
        try sanitize(raw, kind: .alias)
    }

    /// Sanitizes user-entered `relationship` text before wire submission.
    public static func sanitizeRelationship(_ raw: String) throws -> String? {
        try sanitize(raw, kind: .relationship)
    }

    /// Sanitizes user-entered `note` text before wire submission.
    /// Preserves `\n` between non-empty tokens while stripping spaces adjacent
    /// to `\n` and trimming leading/trailing spaces and `\n`.
    public static func sanitizeNote(_ raw: String) throws -> String? {
        try sanitize(raw, kind: .note)
    }

    public static func sanitize(_ raw: String, kind: PersonalContactTextKind) throws -> String? {
        try rejectDisallowedInputScalars(raw, kind: kind)
        let nfc = raw.precomposedStringWithCanonicalMapping
        try rejectDisallowedInputScalars(nfc, kind: kind)

        let normalized: String
        switch kind {
        case .alias, .relationship:
            normalized = normalizeSingleLine(nfc)
        case .note:
            normalized = normalizeNote(nfc)
        }

        guard !normalized.isEmpty else { return nil }
        if normalized.unicodeScalars.count > kind.maxCodePoints {
            throw PersonalContactTextError.tooLong(maxScalars: kind.maxCodePoints)
        }
        if kind == .note, normalized.utf8.count > PersonalContactsContract.noteMaxUTF8Bytes {
            throw PersonalContactTextError.tooManyUTF8Bytes(maxBytes: PersonalContactsContract.noteMaxUTF8Bytes)
        }
        guard isCanonical(normalized, kind: kind) else {
            throw PersonalContactTextError.disallowedCharacters
        }
        return normalized
    }

    private static func rejectDisallowedInputScalars(_ text: String, kind: PersonalContactTextKind) throws {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if isBidiOrLineSeparator(v) {
                throw PersonalContactTextError.disallowedCharacters
            }
            if isControlScalar(v) {
                if kind == .note && v == 0x000A { continue }
                throw PersonalContactTextError.disallowedCharacters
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

    private static func normalizeNote(_ nfc: String) -> String {
        var out = String.UnicodeScalarView()
        var pendingSpace = false
        var pendingNewlines = 0

        for scalar in nfc.unicodeScalars {
            let v = scalar.value
            if v == 0x000A {
                // Drop any space immediately before `\n`, and ignore leading `\n`s.
                pendingSpace = false
                if !out.isEmpty {
                    pendingNewlines += 1
                }
            } else if isHorizontalWhitespace(v) {
                // Ignore leading spaces and spaces immediately after `\n`.
                if !out.isEmpty && pendingNewlines == 0 {
                    pendingSpace = true
                }
            } else {
                if pendingNewlines > 0 {
                    for _ in 0..<pendingNewlines {
                        out.append(UnicodeScalar(0x000A))
                    }
                    pendingNewlines = 0
                    pendingSpace = false
                } else if pendingSpace {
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

    /// Exact complement of `NON_WS_CLASS` from `spec/contacts/v1/contract.json`.
    private static func isCanonicalTokenScalar(_ v: UInt32) -> Bool {
        !isHorizontalWhitespace(v) && !isControlScalar(v) && !isBidiOrLineSeparator(v)
    }
}

// MARK: - Wire Models

public enum PersonalContactSubjectState: String, Codable, Equatable, Hashable, Sendable {
    case active
    case unavailable
}

public struct PersonalContactSubject: Codable, Equatable, Hashable, Sendable {
    public let matrixUser: NativeMatrixUser
    public let state: PersonalContactSubjectState

    public init(matrixUser: NativeMatrixUser, state: PersonalContactSubjectState) throws {
        self.matrixUser = try PersonalContactsContract.validateMatrixUser(matrixUser)
        self.state = state
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["matrixUser", "state"])
        matrixUser = try PersonalContactsContract.validateMatrixUser(c.value("matrixUser"))
        state = try c.value("state")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(matrixUser.rawValue, forKey: Field("matrixUser"))
        try c.encode(state, forKey: Field("state"))
    }
}

public struct PersonalContactSaveSubject: Codable, Equatable, Hashable, Sendable {
    public let matrixUser: NativeMatrixUser

    public init(matrixUser: NativeMatrixUser) throws {
        self.matrixUser = try PersonalContactsContract.validateMatrixUser(matrixUser)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["matrixUser"])
        matrixUser = try PersonalContactsContract.validateMatrixUser(c.value("matrixUser"))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(matrixUser.rawValue, forKey: Field("matrixUser"))
    }
}

public struct PersonalContact: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: NativeID { contactId }
    public let contactId: NativeID
    public let subject: PersonalContactSubject
    public let alias: String?
    public let relationship: String?
    public let note: String?
    public let revision: Int
    public let createdAt: String
    public let updatedAt: String

    public init(contactId: NativeID,
                subject: PersonalContactSubject,
                alias: String?,
                relationship: String?,
                note: String?,
                revision: Int,
                createdAt: String,
                updatedAt: String) throws {
        self.contactId = contactId
        self.subject = subject
        self.alias = try Self.validateOptionalCanonical(alias, kind: .alias)
        self.relationship = try Self.validateOptionalCanonical(relationship, kind: .relationship)
        self.note = try Self.validateOptionalCanonical(note, kind: .note)
        self.revision = try PersonalContactsContract.validateContactRevision(revision)
        self.createdAt = try PersonalContactsContract.validateISOUTC(createdAt)
        self.updatedAt = try PersonalContactsContract.validateISOUTC(updatedAt)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["contactId", "subject", "alias", "relationship", "note", "revision", "createdAt", "updatedAt"])
        contactId = try c.value("contactId")
        subject = try c.value("subject")
        alias = try Self.validateOptionalCanonical(try c.nullable("alias"), kind: .alias)
        relationship = try Self.validateOptionalCanonical(try c.nullable("relationship"), kind: .relationship)
        note = try Self.validateOptionalCanonical(try c.nullable("note"), kind: .note)
        revision = try c.contactRevision("revision")
        createdAt = try PersonalContactsContract.validateISOUTC(try c.value("createdAt"))
        updatedAt = try PersonalContactsContract.validateISOUTC(try c.value("updatedAt"))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(contactId, forKey: Field("contactId"))
        try c.encode(subject, forKey: Field("subject"))
        try c.encodeNullableString(alias, forKey: Field("alias"))
        try c.encodeNullableString(relationship, forKey: Field("relationship"))
        try c.encodeNullableString(note, forKey: Field("note"))
        try c.encode(revision, forKey: Field("revision"))
        try c.encode(createdAt, forKey: Field("createdAt"))
        try c.encode(updatedAt, forKey: Field("updatedAt"))
    }

    fileprivate static func validateOptionalCanonical(_ value: String?, kind: PersonalContactTextKind) throws -> String? {
        guard let value else { return nil }
        guard PersonalContactText.isCanonical(value, kind: kind) else { throw ContractViolation.invalidValue }
        return value
    }
}

public struct PersonalContactsListResponse: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let bookRevision: Int
    public let contacts: [PersonalContact]

    public init(bookRevision: Int, contacts: [PersonalContact]) throws {
        guard contacts.count <= PersonalContactsContract.maxContacts else { throw ContractViolation.invalidValue }
        schemaVersion = PersonalContactsContract.schemaVersion
        self.bookRevision = try PersonalContactsContract.validateBookRevision(bookRevision)
        self.contacts = contacts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "bookRevision", "contacts"])
        schemaVersion = try c.contactsSchemaVersion()
        bookRevision = try c.bookRevision("bookRevision")
        let items: [PersonalContact] = try c.value("contacts")
        guard items.count <= PersonalContactsContract.maxContacts else { throw ContractViolation.invalidValue }
        contacts = items
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(bookRevision, forKey: Field("bookRevision"))
        try c.encode(contacts, forKey: Field("contacts"))
    }
}

public struct PersonalContactReadResponse: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let bookRevision: Int
    public let contact: PersonalContact

    public init(bookRevision: Int, contact: PersonalContact) throws {
        schemaVersion = PersonalContactsContract.schemaVersion
        self.bookRevision = try PersonalContactsContract.validateBookRevision(bookRevision)
        self.contact = contact
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "bookRevision", "contact"])
        schemaVersion = try c.contactsSchemaVersion()
        bookRevision = try c.bookRevision("bookRevision")
        contact = try c.value("contact")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(bookRevision, forKey: Field("bookRevision"))
        try c.encode(contact, forKey: Field("contact"))
    }
}

public struct PersonalContactSaveRequest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let expectedBookRevision: Int
    public let subject: PersonalContactSaveSubject
    public let alias: String?
    public let relationship: String?
    public let note: String?

    public var subjectMatrixUser: NativeMatrixUser { subject.matrixUser }

    public init(expectedBookRevision: Int,
                subjectMatrixUser: NativeMatrixUser,
                alias: String? = nil,
                relationship: String? = nil,
                note: String? = nil) throws {
        schemaVersion = PersonalContactsContract.schemaVersion
        self.expectedBookRevision = try PersonalContactsContract.validateBookRevision(expectedBookRevision)
        subject = try PersonalContactSaveSubject(matrixUser: subjectMatrixUser)
        self.alias = try PersonalContact.validateOptionalCanonical(alias, kind: .alias)
        self.relationship = try PersonalContact.validateOptionalCanonical(relationship, kind: .relationship)
        self.note = try PersonalContact.validateOptionalCanonical(note, kind: .note)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "expectedBookRevision", "subject", "alias", "relationship", "note"])
        schemaVersion = try c.contactsSchemaVersion()
        expectedBookRevision = try c.bookRevision("expectedBookRevision")
        subject = try c.value("subject")
        alias = try c.optionalNullableCanonical("alias", kind: .alias)
        relationship = try c.optionalNullableCanonical("relationship", kind: .relationship)
        note = try c.optionalNullableCanonical("note", kind: .note)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(expectedBookRevision, forKey: Field("expectedBookRevision"))
        try c.encode(subject, forKey: Field("subject"))
        if let alias { try c.encode(alias, forKey: Field("alias")) }
        if let relationship { try c.encode(relationship, forKey: Field("relationship")) }
        if let note { try c.encode(note, forKey: Field("note")) }
    }
}

public struct PersonalContactSaveResponse: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let bookRevision: Int
    public let contact: PersonalContact

    public init(bookRevision: Int, contact: PersonalContact) throws {
        schemaVersion = PersonalContactsContract.schemaVersion
        self.bookRevision = try PersonalContactsContract.validateBookRevision(bookRevision)
        self.contact = contact
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "bookRevision", "contact"])
        schemaVersion = try c.contactsSchemaVersion()
        bookRevision = try c.bookRevision("bookRevision")
        contact = try c.value("contact")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(bookRevision, forKey: Field("bookRevision"))
        try c.encode(contact, forKey: Field("contact"))
    }
}

/// Tri-state field patch for `PATCH /api/matrix/v1/contacts/{contactId}`:
/// `.unchanged` omits the JSON key, `.clear` emits explicit `null`, and
/// `.set(String)` emits a canonical string.
public enum PersonalContactFieldPatch: Equatable, Hashable, Sendable {
    case unchanged
    case set(String)
    case clear

    public var isPresent: Bool {
        if case .unchanged = self { return false }
        return true
    }

    public static func fromOptional(_ value: String?) -> PersonalContactFieldPatch {
        value.map(PersonalContactFieldPatch.set) ?? .clear
    }
}

public struct PersonalContactUpdateRequest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let expectedRevision: Int
    public let alias: PersonalContactFieldPatch
    public let relationship: PersonalContactFieldPatch
    public let note: PersonalContactFieldPatch

    public init(expectedRevision: Int,
                alias: PersonalContactFieldPatch = .unchanged,
                relationship: PersonalContactFieldPatch = .unchanged,
                note: PersonalContactFieldPatch = .unchanged) throws {
        guard alias.isPresent || relationship.isPresent || note.isPresent else {
            throw ContractViolation.invalidValue
        }
        schemaVersion = PersonalContactsContract.schemaVersion
        self.expectedRevision = try PersonalContactsContract.validateContactRevision(expectedRevision)
        self.alias = try Self.validatePatch(alias, kind: .alias)
        self.relationship = try Self.validatePatch(relationship, kind: .relationship)
        self.note = try Self.validatePatch(note, kind: .note)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "expectedRevision", "alias", "relationship", "note"])
        schemaVersion = try c.contactsSchemaVersion()
        expectedRevision = try c.contactRevision("expectedRevision")
        alias = try c.fieldPatch("alias", kind: .alias)
        relationship = try c.fieldPatch("relationship", kind: .relationship)
        note = try c.fieldPatch("note", kind: .note)
        guard alias.isPresent || relationship.isPresent || note.isPresent else {
            throw ContractViolation.invalidValue
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(expectedRevision, forKey: Field("expectedRevision"))
        try c.encodeFieldPatch(alias, forKey: Field("alias"))
        try c.encodeFieldPatch(relationship, forKey: Field("relationship"))
        try c.encodeFieldPatch(note, forKey: Field("note"))
    }

    private static func validatePatch(_ patch: PersonalContactFieldPatch,
                                      kind: PersonalContactTextKind) throws -> PersonalContactFieldPatch {
        if case let .set(value) = patch {
            guard PersonalContactText.isCanonical(value, kind: kind) else {
                throw ContractViolation.invalidValue
            }
        }
        return patch
    }
}

public struct PersonalContactUpdateResponse: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let bookRevision: Int
    public let contact: PersonalContact

    public init(bookRevision: Int, contact: PersonalContact) throws {
        schemaVersion = PersonalContactsContract.schemaVersion
        self.bookRevision = try PersonalContactsContract.validateBookRevision(bookRevision)
        self.contact = contact
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "bookRevision", "contact"])
        schemaVersion = try c.contactsSchemaVersion()
        bookRevision = try c.bookRevision("bookRevision")
        contact = try c.value("contact")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(bookRevision, forKey: Field("bookRevision"))
        try c.encode(contact, forKey: Field("contact"))
    }
}

public struct PersonalContactRemoveRequest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let expectedRevision: Int

    public init(expectedRevision: Int) throws {
        schemaVersion = PersonalContactsContract.schemaVersion
        self.expectedRevision = try PersonalContactsContract.validateContactRevision(expectedRevision)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "expectedRevision"])
        schemaVersion = try c.contactsSchemaVersion()
        expectedRevision = try c.contactRevision("expectedRevision")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(expectedRevision, forKey: Field("expectedRevision"))
    }
}

public struct PersonalContactRemoveResponse: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let bookRevision: Int
    public let contactId: NativeID
    public let removed: Bool

    public init(bookRevision: Int, contactId: NativeID) throws {
        schemaVersion = PersonalContactsContract.schemaVersion
        self.bookRevision = try PersonalContactsContract.validateBookRevision(bookRevision)
        self.contactId = contactId
        removed = true
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "bookRevision", "contactId", "removed"])
        schemaVersion = try c.contactsSchemaVersion()
        bookRevision = try c.bookRevision("bookRevision")
        contactId = try c.value("contactId")
        let removedValue: Bool = try c.value("removed")
        guard removedValue == true else { throw ContractViolation.invalidValue }
        removed = true
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(bookRevision, forKey: Field("bookRevision"))
        try c.encode(contactId, forKey: Field("contactId"))
        try c.encode(removed, forKey: Field("removed"))
    }
}

// MARK: - Typed Refusals & Conflicts

public enum PersonalContactConflictScope: String, Codable, Equatable, Hashable, Sendable {
    case book
    case contact
}

public struct PersonalContactsConflict: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let error: String
    public let scope: PersonalContactConflictScope
    public let current: PersonalContact?
    public let bookRevision: Int

    public init(scope: PersonalContactConflictScope, current: PersonalContact?, bookRevision: Int) throws {
        if scope == .contact, current == nil { throw ContractViolation.invariant }
        schemaVersion = PersonalContactsContract.schemaVersion
        error = "conflict"
        self.scope = scope
        self.current = current
        self.bookRevision = try PersonalContactsContract.validateBookRevision(bookRevision)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "error", "scope", "current", "bookRevision"])
        schemaVersion = try c.contactsSchemaVersion()
        let errorCode: String = try c.value("error")
        guard errorCode == "conflict" else { throw ContractViolation.invalidValue }
        error = errorCode
        let decodedScope: PersonalContactConflictScope = try c.value("scope")
        // `current` key MUST be present on the wire (explicit null or Contact object).
        let decodedCurrent: PersonalContact? = try c.nullable("current")
        if decodedScope == .contact, decodedCurrent == nil {
            throw ContractViolation.invariant
        }
        scope = decodedScope
        current = decodedCurrent
        bookRevision = try c.bookRevision("bookRevision")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(error, forKey: Field("error"))
        try c.encode(scope, forKey: Field("scope"))
        if let current {
            try c.encode(current, forKey: Field("current"))
        } else {
            try c.encodeNil(forKey: Field("current"))
        }
        try c.encode(bookRevision, forKey: Field("bookRevision"))
    }
}

public struct PersonalContactsLimitReached: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let error: String
    public let limit: Int
    public let bookRevision: Int

    public init(bookRevision: Int) throws {
        schemaVersion = PersonalContactsContract.schemaVersion
        error = "limit_reached"
        limit = PersonalContactsContract.maxContacts
        self.bookRevision = try PersonalContactsContract.validateBookRevision(bookRevision)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "error", "limit", "bookRevision"])
        schemaVersion = try c.contactsSchemaVersion()
        let errorCode: String = try c.value("error")
        guard errorCode == "limit_reached" else { throw ContractViolation.invalidValue }
        error = errorCode
        let decodedLimit = try c.integer("limit", minimum: 0)
        guard decodedLimit == Int64(PersonalContactsContract.maxContacts) else {
            throw ContractViolation.invalidValue
        }
        limit = PersonalContactsContract.maxContacts
        bookRevision = try c.bookRevision("bookRevision")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(error, forKey: Field("error"))
        try c.encode(limit, forKey: Field("limit"))
        try c.encode(bookRevision, forKey: Field("bookRevision"))
    }
}

public enum PersonalContactsErrorCode: String, Codable, Equatable, Hashable, Sendable {
    case invalid
    case unauthenticated
    case denied
    case notFound = "not_found"
    case subjectUnavailable = "subject_unavailable"
    case tooLarge = "too_large"
    case rateLimited = "rate_limited"
    case unavailable
}

public struct PersonalContactsErrorResponse: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let error: PersonalContactsErrorCode

    public init(error: PersonalContactsErrorCode) {
        schemaVersion = PersonalContactsContract.schemaVersion
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "error"])
        schemaVersion = try c.contactsSchemaVersion()
        error = try c.value("error")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        try c.encode(error, forKey: Field("error"))
    }
}

/// Typed wire-level refusal or conflict returned by `/api/matrix/v1/contacts`.
public enum PersonalContactsWireError: Error, Equatable, Sendable {
    case invalid
    case unauthenticated
    case denied
    case notFound
    case subjectUnavailable
    case conflict(PersonalContactsConflict)
    case limitReached(PersonalContactsLimitReached)
    case tooLarge
    case rateLimited(retryAfterSeconds: Int?)
    case unavailable

    public static func decode(status: Int, headers: [String: String] = [:], body: Data) throws -> PersonalContactsWireError {
        if status == 409 {
            guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let code = object["error"] as? String else {
                throw ContractViolation.invalidValue
            }
            switch code {
            case "conflict":
                return .conflict(try PersonalContactsWire.decodePlatform(PersonalContactsConflict.self, from: body))
            case "limit_reached":
                return .limitReached(try PersonalContactsWire.decodePlatform(PersonalContactsLimitReached.self, from: body))
            default:
                throw ContractViolation.invalidValue
            }
        }

        let response = try PersonalContactsWire.decodePlatform(PersonalContactsErrorResponse.self, from: body)
        switch (status, response.error) {
        case (400, .invalid): return .invalid
        case (401, .unauthenticated): return .unauthenticated
        case (403, .denied): return .denied
        case (404, .notFound): return .notFound
        case (404, .subjectUnavailable): return .subjectUnavailable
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

public enum PersonalContactsWire {
    public static func decodePlatform<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try NativeAPI.decode(type, from: data, forbidden: PersonalContactsContract.platformForbiddenFields)
    }

    public static func decodeClient<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try NativeAPI.decode(type, from: data, forbidden: PersonalContactsContract.clientForbiddenFields)
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
}

// MARK: - Private Coding Helpers

private extension KeyedDecodingContainer where Key == Field {
    func contactsSchemaVersion() throws -> Int {
        let version = try integer("schemaVersion", minimum: 1)
        guard version == Int64(PersonalContactsContract.schemaVersion) else {
            throw ContractViolation.invalidValue
        }
        return PersonalContactsContract.schemaVersion
    }

    func bookRevision(_ key: String) throws -> Int {
        let value = try integer(key, minimum: 0)
        guard let intValue = Int(exactly: value) else { throw ContractViolation.invalidValue }
        return intValue
    }

    func contactRevision(_ key: String) throws -> Int {
        let value = try integer(key, minimum: 1)
        guard let intValue = Int(exactly: value) else { throw ContractViolation.invalidValue }
        return intValue
    }

    func optionalNullableCanonical(_ key: String, kind: PersonalContactTextKind) throws -> String? {
        guard contains(Field(key)) else { return nil }
        if try decodeNil(forKey: Field(key)) { return nil }
        let raw: String = try decode(String.self, forKey: Field(key))
        guard PersonalContactText.isCanonical(raw, kind: kind) else {
            throw ContractViolation.invalidValue
        }
        return raw
    }

    func fieldPatch(_ key: String, kind: PersonalContactTextKind) throws -> PersonalContactFieldPatch {
        guard contains(Field(key)) else { return .unchanged }
        if try decodeNil(forKey: Field(key)) { return .clear }
        let raw: String = try decode(String.self, forKey: Field(key))
        guard PersonalContactText.isCanonical(raw, kind: kind) else {
            throw ContractViolation.invalidValue
        }
        return .set(raw)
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

    mutating func encodeFieldPatch(_ patch: PersonalContactFieldPatch, forKey key: Field) throws {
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
