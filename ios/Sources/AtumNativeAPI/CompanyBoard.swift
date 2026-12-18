import Foundation

// Team Space › Board on the phone, the negotiated `atum.company-board/1.1`
// profile (Platform `spec/company-board/v1.1`, schemas in
// `packages/protocol/src/company-board.ts`). Every request carries
// `X-Atum-Company-Board: 1.1`; the phone speaks exactly three routes:
//
//   GET  /api/matrix/v1/companies/{companyId}/board                 (a page of cards)
//   GET  /api/matrix/v1/companies/{companyId}/board/cards/{cardId}  (one card)
//   POST /api/matrix/v1/companies/{companyId}/board/commands        (create, patch, accept,
//                                                                    checklist, archive)
//
// It never reads activity, search, revision or the execution routes (Board
// execution is off in production). Every object is closed, as the server's
// zod schemas are strict: anything unexpected fails the whole answer, which
// keeps the board's honest unavailable state rather than a half-read board.

public enum CompanyBoardContract {
    public static let headerName = "X-Atum-Company-Board"
    public static let headerValue = "1.1"
    public static let profile = "atum.company-board/1.1"
    public static let schemaVersion: Int64 = 1
    /// One page of cards (`COMPANY_BOARD_LIMITS.pageCards`).
    public static let pageLimit = 100
    /// Pages one refresh follows before it stops (1,000 cards).
    public static let maximumPages = 10
    public static let maximumPageBodyBytes = 4_194_304
    public static let maximumCardBodyBytes = 524_288
    /// The server refuses a command body over 32 KiB.
    public static let maximumRequestBodyBytes = 32_768
    public static let titleLimit = 160
    public static let descriptionLimit = 2_000
    public static let checklistTextLimit = 240
    public static let checklistLimit = 50

    /// Credential and lease keys, refused at every depth of a Board answer.
    static let forbiddenFields: Set<String> = [
        "accessToken", "access_token", "refreshToken", "refresh_token", "idToken", "id_token",
        "clientSecret", "client_secret", "token", "credential", "password", "leaseToken", "recoveryKey",
        "humanBearer", "apiKey", "privateKey", "serviceKey", "claimToken",
    ]

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try NativeAPI.decode(type, from: data, forbidden: forbiddenFields)
    }

    static let uuidPattern = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
    static let memberRefPattern = "[A-Za-z0-9_-]{43}"
    static let cursorPattern = "[A-Za-z0-9_-]{1,512}"

    /// A string bounded in UTF-16 code units, as the protocol's zod bounds count.
    static func text(_ value: String, minimum: Int, maximum: Int, pattern: String? = nil) throws -> String {
        guard (minimum...maximum).contains(value.utf16.count) else { throw ContractViolation.invalidValue }
        if let pattern, value.range(of: "\\A(?:" + pattern + ")\\z", options: .regularExpression) == nil {
            throw ContractViolation.invalidValue
        }
        return value
    }

    static func isMemberRef(_ value: String) -> Bool {
        (try? text(value, minimum: 43, maximum: 43, pattern: memberRefPattern)) != nil
    }

    static func isCursor(_ value: String) -> Bool {
        (try? text(value, minimum: 1, maximum: 512, pattern: cursorPattern)) != nil
    }

    /// `YYYY-MM-DDTHH:MM:SS[.f{1,9}]Z` naming a real instant (whole seconds round-trip).
    static func utc(_ value: String) throws -> String {
        _ = try text(value, minimum: 20, maximum: 30,
                     pattern: "[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:[.][0-9]{1,9})?Z")
        let seconds = String(value.prefix(19)) + "Z"
        guard let date = try? Date(seconds, strategy: .iso8601), date.formatted(.iso8601) == seconds else {
            throw ContractViolation.invalidValue
        }
        return value
    }

    /// A calendar date (`z.iso.date()`): `YYYY-MM-DD` that exists.
    static func calendarDate(_ value: String) throws -> String {
        _ = try text(value, minimum: 10, maximum: 10, pattern: "[0-9]{4}-[0-9]{2}-[0-9]{2}")
        _ = try utc(value + "T00:00:00Z")
        return value
    }
}

extension KeyedDecodingContainer where Key == Field {
    fileprivate func boardID(_ key: String) throws -> NativeID { try NativeID(value(key, as: String.self)) }
    fileprivate func boardText(_ key: String, minimum: Int, maximum: Int, pattern: String? = nil) throws -> String {
        try CompanyBoardContract.text(value(key), minimum: minimum, maximum: maximum, pattern: pattern)
    }
    fileprivate func boardUTC(_ key: String) throws -> String { try CompanyBoardContract.utc(value(key)) }
    fileprivate func memberRef(_ key: String) throws -> String {
        try boardText(key, minimum: 43, maximum: 43, pattern: CompanyBoardContract.memberRefPattern)
    }
    fileprivate func nullableMemberRef(_ key: String) throws -> String? {
        let value: String? = try nullable(key)
        return try value.map {
            try CompanyBoardContract.text($0, minimum: 43, maximum: 43, pattern: CompanyBoardContract.memberRefPattern)
        }
    }
    fileprivate func memberRefs(_ key: String, maximum: Int) throws -> [String] {
        let values: [String] = try value(key)
        guard values.count <= maximum, Set(values).count == values.count,
              values.allSatisfy(CompanyBoardContract.isMemberRef) else { throw ContractViolation.invalidValue }
        return values
    }
    fileprivate func literal(_ key: String, _ expected: String) throws {
        guard try value(key, as: String.self) == expected else { throw ContractViolation.invalidValue }
    }
    fileprivate func schemaVersion() throws {
        guard try integer("schemaVersion") == CompanyBoardContract.schemaVersion else {
            throw ContractViolation.invalidValue
        }
    }
    fileprivate func eventID(_ key: String) throws -> String {
        try boardText(key, minimum: 2, maximum: 512, pattern: "[$][!-~]+")
    }
}

// MARK: - Enums

/// The five frozen columns, in board order.
public enum CompanyBoardColumn: String, CaseIterable, Decodable, Encodable, Sendable {
    case suggested
    case toDo = "to_do"
    case inProgress = "in_progress"
    case blocked
    case done

    /// The statuses an accepted card can move between.
    public static let accepted: [CompanyBoardColumn] = [.toDo, .inProgress, .blocked, .done]
}

/// Priority, most pressing first (the picker's order).
public enum CompanyBoardPriority: String, CaseIterable, Decodable, Encodable, Sendable {
    case urgent, high, normal, low
}

// MARK: - Parts

/// Who did something: a company member or the Chief of Staff.
public enum CompanyBoardActor: Decodable, Equatable, Sendable {
    case human(memberRef: String)
    case cos(agentPrincipal: NativeID)

    var kind: String {
        switch self {
        case .human: "human"
        case .cos: "cos"
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        switch try c.value("kind", as: String.self) {
        case "human":
            try c.closed(["kind", "memberRef"])
            self = .human(memberRef: try c.memberRef("memberRef"))
        case "cos":
            try c.closed(["kind", "agentPrincipal"])
            self = .cos(agentPrincipal: try c.boardID("agentPrincipal"))
        default:
            throw ContractViolation.invalidValue
        }
    }
}

/// A due date or instant; the phone draws only the words it was set with.
public struct CompanyBoardDue: Decodable, Equatable, Sendable {
    public enum Kind: String, Sendable { case date, instant }
    public let kind: Kind
    /// `YYYY-MM-DD` for a date, a UTC instant for an instant.
    public let value: String
    public let timeZone: String
    public let originalText: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        switch try c.value("kind", as: String.self) {
        case "date":
            try c.closed(["kind", "date", "timeZone", "originalText"])
            kind = .date
            value = try CompanyBoardContract.calendarDate(c.value("date"))
        case "instant":
            try c.closed(["kind", "at", "timeZone", "originalText"])
            kind = .instant
            value = try c.boardUTC("at")
        default:
            throw ContractViolation.invalidValue
        }
        timeZone = try c.boardText("timeZone", minimum: 3, maximum: 64)
        guard TimeZone(identifier: timeZone) != nil else { throw ContractViolation.invalidValue }
        originalText = try c.boardText("originalText", minimum: 1, maximum: 160)
    }
}

/// A protected Company Drive reference (`CompanyAIFileRef` v1 or v2). Read only:
/// the phone shows its name and size and never opens it from the Board.
public struct CompanyBoardFileRef: Decodable, Equatable, Sendable {
    public let version: Int64
    public let fileID: NativeID
    public let revision: Int64
    public let name: String
    public let contentType: String
    public let size: Int64

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        version = try c.integer("v")
        let common: Set<String> = ["v", "company_id", "file_id", "revision", "name", "content_type", "size", "sha256"]
        switch version {
        case 1:
            try c.closed(common.union(["channel_id"]))
            _ = try c.boardID("channel_id")
        case 2:
            try c.closed(common.union(["audience"]))
            let audience = try c.nestedContainer(keyedBy: Field.self, forKey: Field("audience"))
            try audience.closed(["kind", "channel_id", "visibility"])
            try audience.literal("kind", "channel")
            _ = try audience.boardID("channel_id")
            guard ["public", "private"].contains(try audience.value("visibility", as: String.self)) else {
                throw ContractViolation.invalidValue
            }
        default:
            throw ContractViolation.invalidValue
        }
        _ = try c.boardID("company_id")
        fileID = try c.boardID("file_id")
        revision = try c.integer("revision")
        guard revision == 1 else { throw ContractViolation.invalidValue }
        name = try c.boardText("name", minimum: 1, maximum: 255)
        contentType = try c.boardText("content_type", minimum: 3, maximum: 128,
                                      pattern: "[A-Za-z0-9!#$&^_.+-]{1,64}/[A-Za-z0-9!#$&^_.+-]{1,63}")
        size = try c.integer("size")
        guard size <= 20 * 1_024 * 1_024 else { throw ContractViolation.invalidValue }
        _ = try c.boardText("sha256", minimum: 64, maximum: 64, pattern: "[0-9a-f]{64}")
    }
}

/// A cited source (`CompanyAICitation`), validated and never drawn.
struct CompanyBoardCitation: Decodable, Equatable, Sendable {
    let channelID: NativeID

    init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        switch try c.value("kind", as: String.self) {
        case "channel":
            try c.closed(["kind", "sourceId", "channelId", "eventId", "revisionEventId", "at"])
            _ = try c.eventID("eventId")
            if c.contains(Field("revisionEventId")) { _ = try c.eventID("revisionEventId") }
            _ = try c.boardUTC("at")
        case "company_file":
            try c.closed(["kind", "sourceId", "channelId", "file"])
            _ = try c.value("file", as: CompanyBoardFileRef.self)
        default:
            throw ContractViolation.invalidValue
        }
        _ = try c.boardID("sourceId")
        channelID = try c.boardID("channelId")
    }
}

/// A provenance reference: a citation or a board event.
private struct CompanyBoardProvenanceRef: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        if try c.value("kind", as: String.self) == "board_event" {
            try c.closed(["kind", "eventId", "at"])
            _ = try c.boardID("eventId")
            _ = try c.boardUTC("at")
        } else {
            _ = try CompanyBoardCitation(from: decoder)
        }
    }
}

/// Who set a field and from what, validated and never drawn.
private struct CompanyBoardFieldProvenance: Decodable {
    init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        try c.closed(["origin", "actor", "at", "references"])
        let origin: String = try c.value("origin")
        let actor: CompanyBoardActor = try c.value("actor")
        guard origin == actor.kind else { throw ContractViolation.invariant }
        _ = try c.boardUTC("at")
        let references: [CompanyBoardProvenanceRef] = try c.value("references")
        guard (1...20).contains(references.count) else { throw ContractViolation.invalidValue }
    }
}

public struct CompanyBoardChecklistItem: Decodable, Equatable, Identifiable, Sendable {
    public let itemID: NativeID
    public let text: String
    public let done: Bool
    public let order: Int64
    public let completedBy: CompanyBoardActor?
    public let completedAt: String?

    public var id: String { itemID.rawValue }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        try c.closed(["itemId", "text", "done", "order", "completedBy", "completedAt"])
        itemID = try c.boardID("itemId")
        text = try c.boardText("text", minimum: 1, maximum: CompanyBoardContract.checklistTextLimit)
        done = try c.value("done")
        order = try c.integer("order")
        guard order < Int64(CompanyBoardContract.checklistLimit) else { throw ContractViolation.invalidValue }
        completedBy = try c.nullable("completedBy")
        let at: String? = try c.nullable("completedAt")
        completedAt = try at.map(CompanyBoardContract.utc)
        guard done == (completedBy != nil && completedAt != nil) else { throw ContractViolation.invariant }
    }
}

public struct CompanyBoardAttachment: Decodable, Equatable, Identifiable, Sendable {
    public let attachmentID: NativeID
    public let file: CompanyBoardFileRef

    public var id: String { attachmentID.rawValue }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        try c.closed(["attachmentId", "file", "addedBy", "addedAt"])
        attachmentID = try c.boardID("attachmentId")
        file = try c.value("file")
        _ = try c.value("addedBy", as: CompanyBoardActor.self)
        _ = try c.boardUTC("addedAt")
    }
}

// MARK: - Card

/// One Board card (`CompanyBoardCardV11`).
public struct CompanyBoardCard: Decodable, Equatable, Identifiable, Sendable {
    public let companyID: NativeID
    public let boardID: NativeID
    public let cardID: NativeID
    public let displayKey: String
    public let revision: Int64
    public let title: String
    public let description: String?
    public let status: CompanyBoardColumn
    public let accepted: Bool
    public let owners: [String]
    public let primaryOwner: String?
    public let due: CompanyBoardDue?
    public let priority: CompanyBoardPriority
    public let checklist: [CompanyBoardChecklistItem]
    public let attachments: [CompanyBoardAttachment]
    public let archived: Bool
    public let canEdit: Bool
    public let canAccept: Bool
    public let canArchive: Bool
    public let updatedAt: String

    public var id: String { cardID.rawValue }

    /// Completed and total checklist items.
    public var checklistProgress: (done: Int, total: Int) {
        (checklist.filter(\.done).count, checklist.count)
    }

    /// The viewer owns this card (Mine).
    public func isOwned(by memberRef: String) -> Bool {
        owners.contains(memberRef) || primaryOwner == memberRef
    }

    private static let keys: Set<String> = [
        "schemaVersion", "companyId", "boardId", "cardId", "displayKey", "revision", "title", "description",
        "status", "accepted", "owners", "primaryOwner", "participants", "due", "projectId", "citations",
        "conversation", "publicationScope", "fieldProvenance", "origin", "createdBy", "createdAt", "updatedBy",
        "updatedAt", "archived", "canEdit", "canPropose", "canAccept", "canArchive", "canUndo",
        "priority", "checklist", "attachments", "extensionProvenance",
    ]

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        try c.closed(Self.keys)
        try c.schemaVersion()
        companyID = try c.boardID("companyId")
        boardID = try c.boardID("boardId")
        cardID = try c.boardID("cardId")
        displayKey = try c.boardText("displayKey", minimum: 12, maximum: 36, pattern: "tsk_[A-Za-z0-9_-]{8,32}")
        revision = try c.integer("revision", minimum: 1)
        title = try c.boardText("title", minimum: 1, maximum: CompanyBoardContract.titleLimit)
        let description: String? = try c.nullable("description")
        self.description = try description.map {
            try CompanyBoardContract.text($0, minimum: 1, maximum: CompanyBoardContract.descriptionLimit)
        }
        status = try c.value("status")
        accepted = try c.value("accepted")
        guard accepted == (status != .suggested) else { throw ContractViolation.invariant }
        owners = try c.memberRefs("owners", maximum: 20)
        primaryOwner = try c.nullableMemberRef("primaryOwner")
        if let primaryOwner, !owners.contains(primaryOwner) { throw ContractViolation.invariant }
        _ = try c.memberRefs("participants", maximum: 100)
        due = try c.nullable("due")
        let project: String? = try c.nullable("projectId")
        _ = try project.map { try NativeID($0) }
        let citations: [CompanyBoardCitation] = try c.value("citations")
        guard citations.count <= 20 else { throw ContractViolation.invalidValue }

        // Publication scope and its discussion target stay inside one audience.
        let conversation = try Self.conversation(c)
        let scope = try c.nestedContainer(keyedBy: Field.self, forKey: Field("publicationScope"))
        switch try scope.value("kind", as: String.self) {
        case "company":
            try scope.closed(["kind"])
            guard conversation == nil else { throw ContractViolation.invariant }
        case "channel":
            try scope.closed(["kind", "channelId", "historyScope", "admissionGeneration", "scopeDigest"])
            let channelID = try scope.boardID("channelId")
            try scope.literal("historyScope", "shared")
            _ = try scope.integer("admissionGeneration", minimum: 1)
            _ = try scope.boardText("scopeDigest", minimum: 64, maximum: 64, pattern: "[0-9a-f]{64}")
            guard conversation == channelID, citations.allSatisfy({ $0.channelID == channelID }) else {
                throw ContractViolation.invariant
            }
        default:
            throw ContractViolation.invalidValue
        }

        let provenance = try c.nestedContainer(keyedBy: Field.self, forKey: Field("fieldProvenance"))
        try provenance.closed(["title", "description", "owners", "due", "status", "projectTag"])
        for key in ["title", "owners", "due", "status"] {
            _ = try provenance.value(key, as: CompanyBoardFieldProvenance.self)
        }
        for key in ["description", "projectTag"] {
            _ = try provenance.nullable(key, as: CompanyBoardFieldProvenance.self)
        }
        let origin: String = try c.value("origin")
        let createdBy: CompanyBoardActor = try c.value("createdBy")
        guard origin == createdBy.kind else { throw ContractViolation.invariant }
        _ = try c.boardUTC("createdAt")
        _ = try c.value("updatedBy", as: CompanyBoardActor.self)
        updatedAt = try c.boardUTC("updatedAt")
        archived = try c.value("archived")
        canEdit = try c.value("canEdit")
        _ = try c.value("canPropose", as: Bool.self)
        canAccept = try c.value("canAccept")
        canArchive = try c.value("canArchive")
        _ = try c.value("canUndo", as: Bool.self)

        priority = try c.value("priority")
        checklist = try c.value("checklist")
        guard checklist.count <= CompanyBoardContract.checklistLimit,
              Set(checklist.map(\.itemID)).count == checklist.count,
              checklist.enumerated().allSatisfy({ $0.element.order == Int64($0.offset) }) else {
            throw ContractViolation.invariant
        }
        attachments = try c.value("attachments")
        let fileKeys = attachments.map { "\($0.file.version):\($0.file.fileID.rawValue):\($0.file.revision)" }
        guard attachments.count <= 20, Set(attachments.map(\.attachmentID)).count == attachments.count,
              Set(fileKeys).count == fileKeys.count else { throw ContractViolation.invariant }
        let extensions = try c.nestedContainer(keyedBy: Field.self, forKey: Field("extensionProvenance"))
        try extensions.closed(["priority", "checklist", "attachments"])
        for key in ["priority", "checklist", "attachments"] {
            _ = try extensions.value(key, as: CompanyBoardFieldProvenance.self)
        }
    }

    /// The discussion's channel, or nil for a source-less company card.
    private static func conversation(_ c: KeyedDecodingContainer<Field>) throws -> NativeID? {
        guard c.contains(Field("conversation")) else { throw ContractViolation.missingField }
        guard try !c.decodeNil(forKey: Field("conversation")) else { return nil }
        let conversation = try c.nestedContainer(keyedBy: Field.self, forKey: Field("conversation"))
        try conversation.closed(["channelId", "threadRootEventId"])
        _ = try conversation.eventID("threadRootEventId")
        return try conversation.boardID("channelId")
    }

    public static func decode(_ data: Data) throws -> Self {
        try CompanyBoardContract.decode(Self.self, from: data)
    }
}

// MARK: - Page

/// The board itself (`CompanyBoardView`: identity, revision, frozen columns).
public struct CompanyBoardSummary: Decodable, Equatable, Sendable {
    public let companyID: NativeID
    public let boardID: NativeID
    public let revision: Int64

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        try c.closed(["schemaVersion", "companyId", "boardId", "revision", "columns"])
        try c.schemaVersion()
        companyID = try c.boardID("companyId")
        boardID = try c.boardID("boardId")
        revision = try c.integer("revision", minimum: 1)
        guard try c.value("columns", as: [String].self) == CompanyBoardColumn.allCases.map(\.rawValue) else {
            throw ContractViolation.invalidValue
        }
    }
}

/// `GET /companies/{companyId}/board` answer (`CompanyBoardPageV11`).
public struct CompanyBoardPage: Decodable, Equatable, Sendable {
    public let board: CompanyBoardSummary
    public let cards: [CompanyBoardCard]
    public let nextCursor: String?

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        try c.closed(["schemaVersion", "board", "cards", "nextCursor"])
        try c.schemaVersion()
        board = try c.value("board")
        cards = try c.value("cards")
        guard cards.count <= CompanyBoardContract.pageLimit,
              Set(cards.map(\.cardID)).count == cards.count else { throw ContractViolation.invariant }
        let cursor: String? = try c.nullable("nextCursor")
        if let cursor, !CompanyBoardContract.isCursor(cursor) { throw ContractViolation.invalidValue }
        nextCursor = cursor
    }

    public static func decode(_ data: Data) throws -> Self {
        try CompanyBoardContract.decode(Self.self, from: data)
    }
}

// MARK: - Commands

/// Fields a patch changes. `description` set to `.some(nil)` clears it.
public struct CompanyBoardPatch: Equatable, Sendable {
    public var title: String?
    public var description: String??
    public var status: CompanyBoardColumn?
    public var priority: CompanyBoardPriority?

    public init(title: String? = nil, description: String?? = nil,
                status: CompanyBoardColumn? = nil, priority: CompanyBoardPriority? = nil) {
        self.title = title
        self.description = description
        self.status = status
        self.priority = priority
    }

    public var isEmpty: Bool { title == nil && description == nil && status == nil && priority == nil }
}

/// One checklist change: tick or untick an item, or add one at an order.
public enum CompanyBoardChecklistMutation: Equatable, Sendable {
    case setDone(itemID: NativeID, done: Bool)
    case add(itemID: NativeID, text: String, order: Int)
}

/// A native Board command (`CompanyBoardCommandV11`), only the five the phone sends.
public struct CompanyBoardCommand: Encodable, Equatable, Sendable {
    public enum Operation: Equatable, Sendable {
        case create(title: String)
        case patch(expectedRevision: Int64, CompanyBoardPatch)
        case accept(expectedRevision: Int64, status: CompanyBoardColumn)
        case checklist(expectedRevision: Int64, CompanyBoardChecklistMutation)
        case archive(expectedRevision: Int64)
    }

    public let requestID: NativeID
    public let cardID: NativeID
    public let operation: Operation

    /// Builds a command, refusing one the server would refuse (blank or long
    /// text, an empty patch, an accept outside To do · In progress · Blocked).
    public init(requestID: NativeID = CompanyBoardCommand.newID(), cardID: NativeID, operation: Operation) throws {
        switch operation {
        case let .create(title):
            _ = try CompanyBoardContract.text(title, minimum: 1, maximum: CompanyBoardContract.titleLimit)
        case let .patch(revision, patch):
            guard (1...NativeAPI.maximumInteger).contains(revision), !patch.isEmpty else { throw ContractViolation.invalidValue }
            if let title = patch.title {
                _ = try CompanyBoardContract.text(title, minimum: 1, maximum: CompanyBoardContract.titleLimit)
            }
            if case let .some(.some(description)) = patch.description {
                _ = try CompanyBoardContract.text(description, minimum: 1,
                                                  maximum: CompanyBoardContract.descriptionLimit)
            }
        case let .accept(revision, status):
            guard (1...NativeAPI.maximumInteger).contains(revision), [.toDo, .inProgress, .blocked].contains(status) else {
                throw ContractViolation.invalidValue
            }
        case let .checklist(revision, mutation):
            guard (1...NativeAPI.maximumInteger).contains(revision) else { throw ContractViolation.invalidValue }
            if case let .add(_, text, order) = mutation {
                _ = try CompanyBoardContract.text(text, minimum: 1, maximum: CompanyBoardContract.checklistTextLimit)
                guard (0..<CompanyBoardContract.checklistLimit).contains(order) else {
                    throw ContractViolation.invalidValue
                }
            }
        case let .archive(revision):
            guard (1...NativeAPI.maximumInteger).contains(revision) else { throw ContractViolation.invalidValue }
        }
        self.requestID = requestID
        self.cardID = cardID
        self.operation = operation
    }

    /// A fresh lowercase UUID, as the protocol's `uuid` requires.
    public static func newID() -> NativeID {
        // `UUID().uuidString` is uppercase hex; the lowercased form always passes.
        try! NativeID(UUID().uuidString.lowercased())
    }

    public var expectedRevision: Int64? {
        switch operation {
        case .create: nil
        case let .patch(revision, _), let .accept(revision, _), let .checklist(revision, _),
             let .archive(revision): revision
        }
    }

    private enum Keys: String, CodingKey {
        case schemaVersion, requestId, operation, cardId, expectedCardRevision, title, patch, status
        case mutation, archived
    }

    private enum PatchKeys: String, CodingKey { case title, description, status, priority }
    private enum MutationKeys: String, CodingKey { case action, itemId, patch, item }
    private enum ItemKeys: String, CodingKey { case itemId, text, order, done }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(CompanyBoardContract.schemaVersion, forKey: .schemaVersion)
        try c.encode(requestID, forKey: .requestId)
        try c.encode(cardID, forKey: .cardId)
        if let expectedRevision { try c.encode(expectedRevision, forKey: .expectedCardRevision) }
        switch operation {
        case let .create(title):
            try c.encode("create", forKey: .operation)
            try c.encode(title, forKey: .title)
        case let .patch(_, patch):
            try c.encode("patch", forKey: .operation)
            var p = c.nestedContainer(keyedBy: PatchKeys.self, forKey: .patch)
            try p.encodeIfPresent(patch.title, forKey: .title)
            switch patch.description {
            case .none: break
            case .some(.none): try p.encodeNil(forKey: .description)
            case let .some(.some(text)): try p.encode(text, forKey: .description)
            }
            try p.encodeIfPresent(patch.status, forKey: .status)
            try p.encodeIfPresent(patch.priority, forKey: .priority)
        case let .accept(_, status):
            try c.encode("accept", forKey: .operation)
            try c.encode(status, forKey: .status)
        case let .checklist(_, mutation):
            try c.encode("checklist", forKey: .operation)
            var m = c.nestedContainer(keyedBy: MutationKeys.self, forKey: .mutation)
            switch mutation {
            case let .setDone(itemID, done):
                try m.encode("update", forKey: .action)
                try m.encode(itemID, forKey: .itemId)
                var patch = m.nestedContainer(keyedBy: ItemKeys.self, forKey: .patch)
                try patch.encode(done, forKey: .done)
            case let .add(itemID, text, order):
                try m.encode("add", forKey: .action)
                var item = m.nestedContainer(keyedBy: ItemKeys.self, forKey: .item)
                try item.encode(itemID, forKey: .itemId)
                try item.encode(text, forKey: .text)
                try item.encode(order, forKey: .order)
            }
        case .archive:
            try c.encode("archive", forKey: .operation)
            try c.encode(true, forKey: .archived)
        }
    }

    public func body() throws -> Data {
        let data = try JSONEncoder().encode(self)
        guard data.count <= CompanyBoardContract.maximumRequestBodyBytes else { throw ContractViolation.invalidValue }
        return data
    }
}

/// `POST /board/commands` answer (`CompanyBoardCommandResultV11`).
public enum CompanyBoardCommandResult: Decodable, Equatable, Sendable {
    case applied(CompanyBoardCard, duplicate: Bool)
    /// The card moved on; `currentCard` is its authorized current projection.
    case conflict(currentCard: CompanyBoardCard, expectedRevision: Int64, currentRevision: Int64)

    public var card: CompanyBoardCard {
        switch self {
        case let .applied(card, _): card
        case let .conflict(card, _, _): card
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        try c.schemaVersion()
        switch try c.value("state", as: String.self) {
        case "applied":
            try c.closed(["schemaVersion", "state", "duplicate", "eventId", "card"])
            _ = try c.boardID("eventId")
            self = .applied(try c.value("card"), duplicate: try c.value("duplicate"))
        case "conflict":
            try c.closed(["schemaVersion", "state", "reason", "cardId", "expectedCardRevision",
                          "currentCardRevision", "currentCard"])
            try c.literal("reason", "stale_card_revision")
            let cardID = try c.boardID("cardId")
            let expected = try c.integer("expectedCardRevision", minimum: 1)
            let current = try c.integer("currentCardRevision", minimum: 1)
            let card: CompanyBoardCard = try c.value("currentCard")
            guard expected != current, card.revision == current, card.cardID == cardID else {
                throw ContractViolation.invariant
            }
            self = .conflict(currentCard: card, expectedRevision: expected, currentRevision: current)
        default:
            throw ContractViolation.invalidValue
        }
    }

    public static func decode(_ data: Data) throws -> Self {
        try CompanyBoardContract.decode(Self.self, from: data)
    }
}

// MARK: - Client

/// The Board answered something other than a usable 200: 403, 404, 400, a
/// malformed body, or one for another company or card. It shows the board's
/// unavailable state (a read) or a failed action (a command).
public struct CompanyBoardRefused: Error, Equatable {
    /// Only an explicit HTTP 403/404 revokes a cached board on a card or command route.
    let accessDenied: Bool
    init(accessDenied: Bool = false) { self.accessDenied = accessDenied }
}

/// The three Board routes the phone may reach.
public enum CompanyBoardRoute: Equatable, Sendable {
    case page(cursor: String?)
    case card(NativeID)
    case commands

    var suffix: String {
        switch self {
        case .page: "board"
        case let .card(cardID): "board/cards/" + cardID.rawValue
        case .commands: "board/commands"
        }
    }

    var method: String { self == .commands ? "POST" : "GET" }

    var maximumResponseBodyBytes: Int {
        if case .page = self { return CompanyBoardContract.maximumPageBodyBytes }
        return CompanyBoardContract.maximumCardBodyBytes
    }

    /// The page's fixed query: open cards only, a full page, then the cursor.
    var queryItems: [URLQueryItem]? {
        guard case let .page(cursor) = self else { return nil }
        var items = [URLQueryItem(name: "includeArchived", value: "false"),
                     URLQueryItem(name: "limit", value: String(CompanyBoardContract.pageLimit))]
        if let cursor { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        return items
    }
}

@MainActor public protocol CompanyBoardAPI: AnyObject {
    func companyBoardPage(companyID: NativeID, cursor: String?,
                          isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBoardPage
    func companyBoardCard(companyID: NativeID, cardID: NativeID,
                          isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBoardCard
    func companyBoardCommand(companyID: NativeID, command: CompanyBoardCommand,
                             isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBoardCommandResult
}

extension NativeDomainClient: CompanyBoardAPI {
    public func companyBoardPage(companyID: NativeID, cursor: String?,
                                 isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBoardPage {
        if let cursor, !CompanyBoardContract.isCursor(cursor) { throw NativeDomainClientFailure.invalidRequest }
        let result = try await companyBoardHTTP(companyID: companyID, route: .page(cursor: cursor), body: nil,
                                                isCurrent: isCurrent)
        guard result.status == 200, let page = try? CompanyBoardPage.decode(result.body),
              page.board.companyID == companyID,
              page.cards.allSatisfy({ $0.companyID == companyID && $0.boardID == page.board.boardID }) else {
            throw CompanyBoardRefused()
        }
        return page
    }

    public func companyBoardCard(companyID: NativeID, cardID: NativeID,
                                 isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBoardCard {
        let result = try await companyBoardHTTP(companyID: companyID, route: .card(cardID), body: nil,
                                                isCurrent: isCurrent)
        guard result.status == 200, let card = try? CompanyBoardCard.decode(result.body),
              card.companyID == companyID, card.cardID == cardID else {
            throw CompanyBoardRefused()
        }
        return card
    }

    public func companyBoardCommand(companyID: NativeID, command: CompanyBoardCommand,
                                    isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBoardCommandResult {
        let body: Data
        do { body = try command.body() } catch { throw NativeDomainClientFailure.invalidRequest }
        let result = try await companyBoardHTTP(companyID: companyID, route: .commands, body: body,
                                                isCurrent: isCurrent)
        guard [200, 409].contains(result.status), let answer = try? CompanyBoardCommandResult.decode(result.body),
              answer.card.companyID == companyID, answer.card.cardID == command.cardID else {
            throw CompanyBoardRefused()
        }
        // A plain 409 error has no projection. Never treat a 409 as applied.
        switch answer {
        case .applied:
            guard result.status == 200 else { throw CompanyBoardRefused() }
        case let .conflict(_, expected, _):
            guard expected == command.expectedRevision else { throw CompanyBoardRefused() }
        }
        return answer
    }
}
