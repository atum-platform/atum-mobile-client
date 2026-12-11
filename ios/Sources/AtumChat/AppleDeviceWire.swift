import Foundation

// REQ-APPLE-INTEGRATIONS-01 Wave 3 (iPhone Calendar, Reminders, Contacts):
// the closed wire of the encrypted Matrix to-device bridge (audit F4 §2.3,
// plan §7.2 P1-3). Six event types, each parsed with exact keys and bounds
// and encoded canonically. Nothing here enters room history, and nothing
// here is display copy: the model-facing sentences belong to the platform.
//
// The operation map is closed (plan §7.1 P0-2): an operation outside it is
// refused, never mapped onto a neighbour. Bounds follow plan §2.2 and §3.2:
// a request is at most 4 KiB, a phone response at most 64 KiB, and an
// oversize response becomes `unavailable`, never a truncated half-answer.

/// The three iPhone sources, in their canonical order on the wire.
public enum AppleSource: String, CaseIterable, Codable, CodingKeyRepresentable, Hashable, Sendable {
    case calendar
    case reminders
    case contacts
}

/// The closed operation map. A string outside it does not parse.
public enum AppleDeviceOperation: String, CaseIterable, Codable, Hashable, Sendable {
    case calendarEvents = "calendar.events"
    case calendarCreate = "calendar.create"
    case remindersList = "reminders.list"
    case remindersCreate = "reminders.create"
    case remindersComplete = "reminders.complete"
    case contactsSearch = "contacts.search"
    case status

    /// The source whose switch and OS grant the operation needs; `status`
    /// reads only state and needs none.
    public var source: AppleSource? {
        switch self {
        case .calendarEvents, .calendarCreate: .calendar
        case .remindersList, .remindersCreate, .remindersComplete: .reminders
        case .contactsSearch: .contacts
        case .status: nil
        }
    }

    /// What a write does to the owner's data; nil for a read (plan §2.2 W1–W3).
    public var writeKind: AppleWriteKind? {
        switch self {
        case .calendarCreate, .remindersCreate: .create
        case .remindersComplete: .completion
        case .calendarEvents, .remindersList, .contactsSearch, .status: nil
        }
    }

    public var isWrite: Bool { writeKind != nil }
}

/// The kinds of write OD-2 distinguishes. v1 sends only `create` and
/// `completion`; `update` (`calendar.update`, Wave 2+) and `delete` (never
/// built) are named so the decision function covers them.
public enum AppleWriteKind: String, Codable, Hashable, Sendable {
    case create
    case completion
    case update
    case delete
}

/// The exact status vocabulary of `io.atum.device.response`.
public enum AppleDeviceStatus: String, CaseIterable, Codable, Hashable, Sendable {
    case ok
    case sourceOff = "source_off"
    case needsPermission = "needs_permission"
    case phoneNotOpen = "phone_not_open"
    case outcomeUnknown = "outcome_unknown"
    case cancelled
    case confirmRequired = "confirm_required"
    case limitReached = "limit_reached"
    case unavailable
    case conflict
}

/// Why a to-device payload did not parse. A closed code for logs: it never
/// carries the payload's values.
public enum AppleDeviceWireError: Error, Equatable, Sendable {
    case tooLarge
    case notJSONObject
    case wrongVersion
    case unknownKey(String)
    case missingField(String)
    case invalidField(String)
    case unknownOperation
}

/// The wire's constants and shared field rules.
public enum AppleDeviceWire {
    public static let version = 1
    /// Plan §3.2: a request (and any other inbound payload) is at most 4 KiB.
    public static let inboundByteCap = 4_096
    /// Plan §3.2: a phone response is at most 64 KiB of UTF-8.
    public static let responseByteCap = 65_536
    /// Matrix identifiers are at most 255 bytes; request and effect IDs use
    /// the same bound.
    public static let identifierByteCap = 255
    /// Plan §2.2 bounds.
    public static let maxWindow: TimeInterval = 31 * 86_400
    public static let maxRows = 50
    public static let maxReminderDays = 30
    public static let maxContactRows = 10
    public static let contactQueryLength = 2...80
    public static let maxTitleLength = 200
    public static let maxLocationLength = 200
    public static let maxNotesLength = 2_000

    public enum EventType: String, CaseIterable, Sendable {
        case origin = "io.atum.origin"
        case request = "io.atum.device.request"
        case progress = "io.atum.device.progress"
        case response = "io.atum.device.response"
        case presence = "io.atum.device.presence"
        case cancel = "io.atum.device.cancel"
    }
}

// MARK: - JSON value

/// A JSON value that keeps `true` apart from `1`, so exact-type checks hold.
/// Results travel as this value; the phone never interprets them.
public indirect enum AppleDeviceJSON: Codable, Hashable, Sendable {
    case object([String: AppleDeviceJSON])
    case array([AppleDeviceJSON])
    case string(String)
    case integer(Int64)
    case number(Double)
    case bool(Bool)
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int64.self) { self = .integer(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([String: AppleDeviceJSON].self) { self = .object(value) }
        else if let value = try? container.decode([AppleDeviceJSON].self) { self = .array(value) }
        else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value") }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .object(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .integer(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    /// Canonical text: sorted keys, unescaped slashes.
    public var encodedString: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }

    /// The top-level object of `text`, refusing anything over `maxBytes`.
    static func object(_ text: String, maxBytes: Int) throws -> [String: AppleDeviceJSON] {
        guard text.utf8.count <= maxBytes else { throw AppleDeviceWireError.tooLarge }
        guard let value = try? JSONDecoder().decode(AppleDeviceJSON.self, from: Data(text.utf8)),
              case let .object(object) = value else { throw AppleDeviceWireError.notJSONObject }
        return object
    }
}

// MARK: - Field rules

/// Exact-key reading of one object. Every getter validates type and bound.
struct AppleWireFields {
    let object: [String: AppleDeviceJSON]

    init(_ object: [String: AppleDeviceJSON], required: Set<String>, optional: Set<String> = []) throws {
        for key in object.keys.sorted() where !required.contains(key) && !optional.contains(key) {
            throw AppleDeviceWireError.unknownKey(key)
        }
        for key in required.sorted() where object[key] == nil {
            throw AppleDeviceWireError.missingField(key)
        }
        self.object = object
    }

    /// `v` must be exactly the integer 1.
    func requireVersion() throws {
        guard case .integer(Int64(AppleDeviceWire.version)) = object["v"] else {
            throw AppleDeviceWireError.wrongVersion
        }
    }

    func has(_ key: String) -> Bool {
        guard let value = object[key] else { return false }
        return value != .null
    }

    /// A non-empty identifier of at most 255 bytes, with an optional prefix.
    func identifier(_ key: String, prefix: String? = nil) throws -> String {
        guard case let .string(value)? = object[key], !value.isEmpty,
              value.utf8.count <= AppleDeviceWire.identifierByteCap,
              !value.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            throw AppleDeviceWireError.invalidField(key)
        }
        if let prefix, !value.hasPrefix(prefix) || value.count == prefix.count {
            throw AppleDeviceWireError.invalidField(key)
        }
        return value
    }

    func optionalIdentifier(_ key: String) throws -> String? {
        has(key) ? try identifier(key) : nil
    }

    func bool(_ key: String) throws -> Bool {
        guard case let .bool(value)? = object[key] else { throw AppleDeviceWireError.invalidField(key) }
        return value
    }

    func integer(_ key: String, in range: ClosedRange<Int64>) throws -> Int64 {
        guard case let .integer(value)? = object[key], range.contains(value) else {
            throw AppleDeviceWireError.invalidField(key)
        }
        return value
    }

    func optionalInteger(_ key: String, in range: ClosedRange<Int64>) throws -> Int64? {
        has(key) ? try integer(key, in: range) : nil
    }

    /// Trimmed text whose length (in characters) lies in `length`.
    func text(_ key: String, length: ClosedRange<Int>) throws -> String {
        guard case let .string(raw)? = object[key] else { throw AppleDeviceWireError.invalidField(key) }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard length.contains(value.count) else { throw AppleDeviceWireError.invalidField(key) }
        return value
    }

    func optionalText(_ key: String, maxLength: Int) throws -> String? {
        guard has(key) else { return nil }
        let value = try text(key, length: 0...maxLength)
        return value.isEmpty ? nil : value
    }

    func string(_ key: String) throws -> String {
        guard case let .string(value)? = object[key] else { throw AppleDeviceWireError.invalidField(key) }
        return value
    }

    func instant(_ key: String) throws -> Date {
        guard let date = AppleWireTime.instant(try string(key)) else { throw AppleDeviceWireError.invalidField(key) }
        return date
    }
}

/// ISO 8601 instants with an explicit offset (`Z` or `±hh:mm`), and
/// date-only `YYYY-MM-DD` reminder due dates.
enum AppleWireTime {
    static func instant(_ text: String) -> Date? {
        guard text.utf8.count <= 40, hasExplicitOffset(text) else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }

    /// UTC with `Z`. A whole second is written without a fraction; any
    /// sub-second part is written as milliseconds, the precision the parser
    /// keeps, so a parsed fractional instant re-encodes without loss.
    static func string(_ date: Date) -> String {
        let millis = (date.timeIntervalSince1970 * 1_000).rounded()
        let formatter = ISO8601DateFormatter()
        guard millis.truncatingRemainder(dividingBy: 1_000) != 0 else {
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.string(from: Date(timeIntervalSince1970: millis / 1_000))
        }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date(timeIntervalSince1970: millis / 1_000))
    }

    private static func hasExplicitOffset(_ text: String) -> Bool {
        if text.hasSuffix("Z") { return true }
        let tail = Array(text.utf8.suffix(6))
        guard tail.count == 6, tail[0] == UInt8(ascii: "+") || tail[0] == UInt8(ascii: "-"),
              tail[3] == UInt8(ascii: ":") else { return false }
        return [tail[1], tail[2], tail[4], tail[5]].allSatisfy { (48...57).contains($0) }
    }
}

/// A calendar day with no time, for date-only reminder due dates.
public struct AppleLocalDate: Hashable, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int

    public init?(year: Int, month: Int, day: Int) {
        var components = DateComponents(year: year, month: month, day: day)
        components.calendar = Calendar(identifier: .gregorian)
        guard (1...9_999).contains(year), components.isValidDate else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    public init?(wire text: String) {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        self.init(year: year, month: month, day: day)
    }

    public var wire: String { String(format: "%04d-%02d-%02d", year, month, day) }
}

// MARK: - Operation arguments

public enum AppleReminderScope: String, Hashable, Sendable {
    case open
    case due
}

public enum AppleReminderRepeat: String, Hashable, Sendable {
    case daily
    case weekly
    case monthly
    case yearly
}

/// A reminder's due: a timed instant or a date-only day.
public enum AppleReminderDue: Hashable, Sendable {
    case timed(Date)
    case date(AppleLocalDate)

    init?(wire text: String) {
        if let day = AppleLocalDate(wire: text) { self = .date(day) }
        else if let instant = AppleWireTime.instant(text) { self = .timed(instant) }
        else { return nil }
    }

    var wire: String {
        switch self {
        case let .timed(date): AppleWireTime.string(date)
        case let .date(day): day.wire
        }
    }
}

/// `args` of each operation, parsed with exact keys and bounds. Every write
/// carries the platform's `external_content_read_in_turn` flag (OD-2); a
/// write without it does not parse, so a missing flag never reads as "none".
public enum AppleDeviceArgs: Hashable, Sendable {
    /// `{start, end, limit?}`: `end > start`, span ≤ 31 days, limit 1…50.
    case calendarEvents(start: Date, end: Date, limit: Int)
    /// `{title, start, end, all_day?, location?, notes?, external_content_read_in_turn}`.
    case calendarCreate(CalendarCreate)
    /// `{scope, days?, limit?}`: days 1…30, limit 1…50.
    case remindersList(scope: AppleReminderScope, days: Int?, limit: Int)
    /// `{title, due?, notes?, repeat?, external_content_read_in_turn}`.
    case remindersCreate(ReminderCreate)
    /// `{id, external_content_read_in_turn}`: one reminder per call; the
    /// ledger caps three per owner message (W2).
    case remindersComplete(reminderID: String, externalContentReadInTurn: Bool)
    /// `{query, limit?}`: trimmed query 2…80 characters, limit 1…10.
    case contactsSearch(query: String, limit: Int)
    /// `{}`.
    case status

    public struct CalendarCreate: Hashable, Sendable {
        public var title: String
        public var start: Date
        public var end: Date
        public var allDay: Bool
        public var location: String?
        public var notes: String?
        public var externalContentReadInTurn: Bool

        public init(title: String, start: Date, end: Date, allDay: Bool = false, location: String? = nil,
                    notes: String? = nil, externalContentReadInTurn: Bool) {
            self.title = title
            self.start = start
            self.end = end
            self.allDay = allDay
            self.location = location
            self.notes = notes
            self.externalContentReadInTurn = externalContentReadInTurn
        }
    }

    public struct ReminderCreate: Hashable, Sendable {
        public var title: String
        public var due: AppleReminderDue?
        public var notes: String?
        public var repeatRule: AppleReminderRepeat?
        public var externalContentReadInTurn: Bool

        public init(title: String, due: AppleReminderDue? = nil, notes: String? = nil,
                    repeatRule: AppleReminderRepeat? = nil, externalContentReadInTurn: Bool) {
            self.title = title
            self.due = due
            self.notes = notes
            self.repeatRule = repeatRule
            self.externalContentReadInTurn = externalContentReadInTurn
        }
    }

    public var operation: AppleDeviceOperation {
        switch self {
        case .calendarEvents: .calendarEvents
        case .calendarCreate: .calendarCreate
        case .remindersList: .remindersList
        case .remindersCreate: .remindersCreate
        case .remindersComplete: .remindersComplete
        case .contactsSearch: .contactsSearch
        case .status: .status
        }
    }

    /// The OD-2 flag; nil for a read.
    public var externalContentReadInTurn: Bool? {
        switch self {
        case let .calendarCreate(value): value.externalContentReadInTurn
        case let .remindersCreate(value): value.externalContentReadInTurn
        case let .remindersComplete(_, flag): flag
        case .calendarEvents, .remindersList, .contactsSearch, .status: nil
        }
    }

    static let externalFlagKey = "external_content_read_in_turn"

    static func parse(_ operation: AppleDeviceOperation, _ value: AppleDeviceJSON?) throws -> AppleDeviceArgs {
        guard case let .object(object)? = value else { throw AppleDeviceWireError.invalidField("args") }
        let maxRows = Int64(AppleDeviceWire.maxRows)
        switch operation {
        case .calendarEvents:
            let fields = try AppleWireFields(object, required: ["start", "end"], optional: ["limit"])
            let start = try fields.instant("start"), end = try fields.instant("end")
            guard end > start, end.timeIntervalSince(start) <= AppleDeviceWire.maxWindow else {
                throw AppleDeviceWireError.invalidField("end")
            }
            let limit = try fields.optionalInteger("limit", in: 1...maxRows) ?? maxRows
            return .calendarEvents(start: start, end: end, limit: Int(limit))
        case .calendarCreate:
            let fields = try AppleWireFields(object, required: ["title", "start", "end", externalFlagKey],
                                             optional: ["all_day", "location", "notes"])
            let start = try fields.instant("start"), end = try fields.instant("end")
            guard end >= start, end.timeIntervalSince(start) <= AppleDeviceWire.maxWindow else {
                throw AppleDeviceWireError.invalidField("end")
            }
            return .calendarCreate(CalendarCreate(
                title: try fields.text("title", length: 1...AppleDeviceWire.maxTitleLength),
                start: start, end: end,
                allDay: fields.has("all_day") ? try fields.bool("all_day") : false,
                location: try fields.optionalText("location", maxLength: AppleDeviceWire.maxLocationLength),
                notes: try fields.optionalText("notes", maxLength: AppleDeviceWire.maxNotesLength),
                externalContentReadInTurn: try fields.bool(externalFlagKey)))
        case .remindersList:
            let fields = try AppleWireFields(object, required: ["scope"], optional: ["days", "limit"])
            guard let scope = AppleReminderScope(rawValue: try fields.string("scope")) else {
                throw AppleDeviceWireError.invalidField("scope")
            }
            let days = try fields.optionalInteger("days", in: 1...Int64(AppleDeviceWire.maxReminderDays))
            let limit = try fields.optionalInteger("limit", in: 1...maxRows) ?? maxRows
            return .remindersList(scope: scope, days: days.map(Int.init), limit: Int(limit))
        case .remindersCreate:
            let fields = try AppleWireFields(object, required: ["title", externalFlagKey],
                                             optional: ["due", "notes", "repeat"])
            var due: AppleReminderDue?
            if fields.has("due") {
                guard let parsed = AppleReminderDue(wire: try fields.string("due")) else {
                    throw AppleDeviceWireError.invalidField("due")
                }
                due = parsed
            }
            var repeatRule: AppleReminderRepeat?
            if fields.has("repeat") {
                guard let parsed = AppleReminderRepeat(rawValue: try fields.string("repeat")) else {
                    throw AppleDeviceWireError.invalidField("repeat")
                }
                repeatRule = parsed
            }
            return .remindersCreate(ReminderCreate(
                title: try fields.text("title", length: 1...AppleDeviceWire.maxTitleLength), due: due,
                notes: try fields.optionalText("notes", maxLength: AppleDeviceWire.maxNotesLength),
                repeatRule: repeatRule, externalContentReadInTurn: try fields.bool(externalFlagKey)))
        case .remindersComplete:
            let fields = try AppleWireFields(object, required: ["id", externalFlagKey])
            return .remindersComplete(reminderID: try fields.identifier("id"),
                                      externalContentReadInTurn: try fields.bool(externalFlagKey))
        case .contactsSearch:
            let fields = try AppleWireFields(object, required: ["query"], optional: ["limit"])
            let limit = try fields.optionalInteger("limit", in: 1...Int64(AppleDeviceWire.maxContactRows))
                ?? Int64(AppleDeviceWire.maxContactRows)
            return .contactsSearch(query: try fields.text("query", length: AppleDeviceWire.contactQueryLength),
                                   limit: Int(limit))
        case .status:
            _ = try AppleWireFields(object, required: [])
            return .status
        }
    }

    var json: AppleDeviceJSON {
        var object: [String: AppleDeviceJSON] = [:]
        switch self {
        case let .calendarEvents(start, end, limit):
            object = ["start": .string(AppleWireTime.string(start)), "end": .string(AppleWireTime.string(end)),
                      "limit": .integer(Int64(limit))]
        case let .calendarCreate(value):
            object = ["title": .string(value.title), "start": .string(AppleWireTime.string(value.start)),
                      "end": .string(AppleWireTime.string(value.end)), "all_day": .bool(value.allDay),
                      Self.externalFlagKey: .bool(value.externalContentReadInTurn)]
            if let location = value.location { object["location"] = .string(location) }
            if let notes = value.notes { object["notes"] = .string(notes) }
        case let .remindersList(scope, days, limit):
            object = ["scope": .string(scope.rawValue), "limit": .integer(Int64(limit))]
            if let days { object["days"] = .integer(Int64(days)) }
        case let .remindersCreate(value):
            object = ["title": .string(value.title), Self.externalFlagKey: .bool(value.externalContentReadInTurn)]
            if let due = value.due { object["due"] = .string(due.wire) }
            if let notes = value.notes { object["notes"] = .string(notes) }
            if let repeatRule = value.repeatRule { object["repeat"] = .string(repeatRule.rawValue) }
        case let .remindersComplete(reminderID, flag):
            object = ["id": .string(reminderID), Self.externalFlagKey: .bool(flag)]
        case let .contactsSearch(query, limit):
            object = ["query": .string(query), "limit": .integer(Int64(limit))]
        case .status:
            break
        }
        return .object(object)
    }
}

// MARK: - Event types

/// `io.atum.origin`, phone → assistant user (`"*"`), sent on `sentEvent` for
/// an assistant room. It carries flags only, and is sent even when every
/// source is off (`apple: []`, plan §7.2 P1-4) so a first-use turn can show
/// the contextual consent card. `apple_capable` is always `true`.
public struct AppleOriginHint: Hashable, Sendable {
    public var roomID: String
    public var eventID: String
    public var deviceID: String
    public var nonce: String
    /// Sources that are on and authorized, in canonical order, no repeats.
    public var sources: [AppleSource]
    public var foreground: Bool

    public init(roomID: String, eventID: String, deviceID: String, nonce: String, sources: [AppleSource],
                foreground: Bool = true) {
        self.roomID = roomID
        self.eventID = eventID
        self.deviceID = deviceID
        self.nonce = nonce
        self.sources = AppleSource.allCases.filter(sources.contains)
        self.foreground = foreground
    }

    public static let maxNonceBytes = 128

    /// 32 random bytes as lowercase hex: the echo only the assistant can read
    /// (audit G1). `SystemRandomNumberGenerator` is cryptographically secure
    /// on Apple platforms.
    public static func newNonce() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }
            .joined()
    }

    public static func parse(_ content: String) throws -> AppleOriginHint {
        let fields = try AppleWireFields(try AppleDeviceJSON.object(content, maxBytes: AppleDeviceWire.inboundByteCap),
                                         required: ["v", "room_id", "event_id", "device_id", "nonce",
                                                    "apple_capable", "apple", "fg"])
        try fields.requireVersion()
        guard try fields.bool("apple_capable") else { throw AppleDeviceWireError.invalidField("apple_capable") }
        let nonce = try fields.identifier("nonce")
        guard nonce.utf8.count <= maxNonceBytes else { throw AppleDeviceWireError.invalidField("nonce") }
        guard case let .array(values)? = fields.object["apple"], values.count <= AppleSource.allCases.count else {
            throw AppleDeviceWireError.invalidField("apple")
        }
        var sources: [AppleSource] = []
        for value in values {
            guard case let .string(raw) = value, let source = AppleSource(rawValue: raw), !sources.contains(source) else {
                throw AppleDeviceWireError.invalidField("apple")
            }
            sources.append(source)
        }
        return AppleOriginHint(roomID: try fields.identifier("room_id", prefix: "!"),
                               eventID: try fields.identifier("event_id", prefix: "$"),
                               deviceID: try fields.identifier("device_id"), nonce: nonce, sources: sources,
                               foreground: try fields.bool("fg"))
    }

    public var contentJSON: String {
        AppleDeviceJSON.object([
            "v": .integer(Int64(AppleDeviceWire.version)), "room_id": .string(roomID), "event_id": .string(eventID),
            "device_id": .string(deviceID), "nonce": .string(nonce), "apple_capable": .bool(true),
            "apple": .array(sources.map { .string($0.rawValue) }), "fg": .bool(foreground)
        ]).encodedString
    }
}

/// `io.atum.device.request`, assistant device → the exact phone device.
/// `effect_id` is required (non-empty) for a write; a read may omit it.
public struct AppleDeviceRequest: Hashable, Sendable {
    public var id: String
    public var effectID: String?
    public var args: AppleDeviceArgs
    public var roomID: String
    public var ownerEventID: String
    public var nonce: String
    /// Milliseconds since 1970, the Matrix timestamp convention.
    public var expiresAtMillis: Int64

    public init(id: String, effectID: String?, args: AppleDeviceArgs, roomID: String, ownerEventID: String,
                nonce: String, expiresAtMillis: Int64) {
        self.id = id
        self.effectID = effectID
        self.args = args
        self.roomID = roomID
        self.ownerEventID = ownerEventID
        self.nonce = nonce
        self.expiresAtMillis = expiresAtMillis
    }

    public var operation: AppleDeviceOperation { args.operation }
    public var expiresAt: Date { Date(timeIntervalSince1970: TimeInterval(expiresAtMillis) / 1_000) }

    public static func parse(_ content: String) throws -> AppleDeviceRequest {
        let fields = try AppleWireFields(try AppleDeviceJSON.object(content, maxBytes: AppleDeviceWire.inboundByteCap),
                                         required: ["v", "id", "op", "args", "room_id", "owner_event_id", "nonce",
                                                    "expires_at"],
                                         optional: ["effect_id"])
        try fields.requireVersion()
        guard let operation = AppleDeviceOperation(rawValue: try fields.string("op")) else {
            throw AppleDeviceWireError.unknownOperation
        }
        let effectID = try fields.optionalIdentifier("effect_id")
        if operation.isWrite, effectID == nil { throw AppleDeviceWireError.missingField("effect_id") }
        let nonce = try fields.identifier("nonce")
        guard nonce.utf8.count <= AppleOriginHint.maxNonceBytes else { throw AppleDeviceWireError.invalidField("nonce") }
        return AppleDeviceRequest(id: try fields.identifier("id"), effectID: effectID,
                                  args: try AppleDeviceArgs.parse(operation, fields.object["args"]),
                                  roomID: try fields.identifier("room_id", prefix: "!"),
                                  ownerEventID: try fields.identifier("owner_event_id", prefix: "$"), nonce: nonce,
                                  expiresAtMillis: try fields.integer("expires_at", in: 1...Int64.max))
    }

    public var contentJSON: String {
        var object: [String: AppleDeviceJSON] = [
            "v": .integer(Int64(AppleDeviceWire.version)), "id": .string(id), "op": .string(operation.rawValue),
            "args": args.json, "room_id": .string(roomID), "owner_event_id": .string(ownerEventID),
            "nonce": .string(nonce), "expires_at": .integer(expiresAtMillis)
        ]
        if let effectID { object["effect_id"] = .string(effectID) }
        return AppleDeviceJSON.object(object).encodedString
    }
}

/// `io.atum.device.progress`, phone → assistant device: moves the waiter
/// from the 15 s silent window to the 90 s prompt window.
public struct AppleDeviceProgress: Hashable, Sendable {
    public enum Waiting: String, CaseIterable, Hashable, Sendable {
        case consent
        case confirm
        case picker
    }

    public var id: String
    public var waiting: Waiting

    public init(id: String, waiting: Waiting) {
        self.id = id
        self.waiting = waiting
    }

    public static func parse(_ content: String) throws -> AppleDeviceProgress {
        let fields = try AppleWireFields(try AppleDeviceJSON.object(content, maxBytes: AppleDeviceWire.inboundByteCap),
                                         required: ["v", "id", "waiting"])
        try fields.requireVersion()
        guard let waiting = Waiting(rawValue: try fields.string("waiting")) else {
            throw AppleDeviceWireError.invalidField("waiting")
        }
        return AppleDeviceProgress(id: try fields.identifier("id"), waiting: waiting)
    }

    public var contentJSON: String {
        AppleDeviceJSON.object(["v": .integer(Int64(AppleDeviceWire.version)), "id": .string(id),
                                "waiting": .string(waiting.rawValue)]).encodedString
    }
}

/// `io.atum.device.response`, phone → assistant device, at most 64 KiB.
/// `result` is an object and travels only with `ok`.
public struct AppleDeviceResponse: Hashable, Sendable {
    public var id: String
    public var effectID: String?
    public var status: AppleDeviceStatus
    public var result: AppleDeviceJSON?

    public init(id: String, effectID: String? = nil, status: AppleDeviceStatus, result: AppleDeviceJSON? = nil) {
        self.id = id
        self.effectID = effectID
        self.status = status
        self.result = status == .ok ? result : nil
    }

    public static func parse(_ content: String) throws -> AppleDeviceResponse {
        let fields = try AppleWireFields(try AppleDeviceJSON.object(content, maxBytes: AppleDeviceWire.responseByteCap),
                                         required: ["v", "id", "status"], optional: ["effect_id", "result"])
        try fields.requireVersion()
        guard let status = AppleDeviceStatus(rawValue: try fields.string("status")) else {
            throw AppleDeviceWireError.invalidField("status")
        }
        var result: AppleDeviceJSON?
        if fields.has("result") {
            guard status == .ok, case .object = fields.object["result"] else {
                throw AppleDeviceWireError.invalidField("result")
            }
            result = fields.object["result"]
        }
        return AppleDeviceResponse(id: try fields.identifier("id"), effectID: try fields.optionalIdentifier("effect_id"),
                                   status: status, result: result)
    }

    /// The content to send. Over 64 KiB it becomes the same response with
    /// `status: "unavailable"` and no result: nothing partial leaves the phone.
    public var contentJSON: String {
        let full = Self.encode(id: id, effectID: effectID, status: status, result: result)
        guard full.utf8.count > AppleDeviceWire.responseByteCap else { return full }
        return Self.encode(id: id, effectID: effectID, status: .unavailable, result: nil)
    }

    private static func encode(id: String, effectID: String?, status: AppleDeviceStatus,
                               result: AppleDeviceJSON?) -> String {
        var object: [String: AppleDeviceJSON] = ["v": .integer(Int64(AppleDeviceWire.version)), "id": .string(id),
                                                 "status": .string(status.rawValue)]
        if let effectID { object["effect_id"] = .string(effectID) }
        if let result, case .object = result { object["result"] = result }
        return AppleDeviceJSON.object(object).encodedString
    }
}

/// `io.atum.device.presence`, phone → assistant devices with a turn in the
/// last 10 minutes, inside the 8 s background grace: lets the platform answer
/// `phone_not_open` before dispatch.
public struct AppleDevicePresence: Hashable, Sendable {
    public var deviceID: String

    public init(deviceID: String) {
        self.deviceID = deviceID
    }

    public static func parse(_ content: String) throws -> AppleDevicePresence {
        let fields = try AppleWireFields(try AppleDeviceJSON.object(content, maxBytes: AppleDeviceWire.inboundByteCap),
                                         required: ["v", "device_id", "state"])
        try fields.requireVersion()
        guard try fields.string("state") == "background" else { throw AppleDeviceWireError.invalidField("state") }
        return AppleDevicePresence(deviceID: try fields.identifier("device_id"))
    }

    public var contentJSON: String {
        AppleDeviceJSON.object(["v": .integer(Int64(AppleDeviceWire.version)), "device_id": .string(deviceID),
                                "state": .string("background")]).encodedString
    }
}

/// `io.atum.device.cancel`, assistant device → exact phone device, on Stop.
public struct AppleDeviceCancel: Hashable, Sendable {
    public var id: String

    public init(id: String) {
        self.id = id
    }

    public static func parse(_ content: String) throws -> AppleDeviceCancel {
        let fields = try AppleWireFields(try AppleDeviceJSON.object(content, maxBytes: AppleDeviceWire.inboundByteCap),
                                         required: ["v", "id"])
        try fields.requireVersion()
        return AppleDeviceCancel(id: try fields.identifier("id"))
    }

    public var contentJSON: String {
        AppleDeviceJSON.object(["v": .integer(Int64(AppleDeviceWire.version)), "id": .string(id)]).encodedString
    }
}
