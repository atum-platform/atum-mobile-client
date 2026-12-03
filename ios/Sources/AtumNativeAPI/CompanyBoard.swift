import Foundation

// The company board on the phone (`atum.company-board/1` and its `1.1`
// extension): display-safe values, strict decoding and the routes, nothing
// else. No transport, persistence or authority lives here.
//
// The shapes are the desktop's (atum-desktop `apps/desktop/shared/
// matrix-company-board.ts` and `matrix-company-board-v11.ts`) and the Shell's
// (atum-platform `apps/shell/src/lib/company-board-native.ts`). The phone
// decodes only what it draws and refuses any answer whose card names another
// company or board, as the desktop parser does.

/// The board contract a read or command is spoken in. `1.1` adds priority,
/// checklists, attachments and activity; `1` is the narrow fallback the desktop
/// also keeps for a Shell that does not serve `1.1` yet.
public enum CompanyBoardProfile: String, Sendable, Equatable {
    case v1 = "1"
    case v1_1 = "1.1"

    /// The Shell reads `X-Atum-Company-Board`; absent means `1`.
    public static let headerName = "X-Atum-Company-Board"
}

/// The five fixed columns, in board order.
public enum CompanyBoardStatus: String, CaseIterable, Sendable, Equatable, Hashable, Codable {
    case suggested
    case toDo = "to_do"
    case inProgress = "in_progress"
    case blocked
    case done
}

public enum CompanyBoardPriority: String, CaseIterable, Sendable, Equatable, Decodable {
    case low, normal, high, urgent
}

/// Who changed something: a human member or the company's Chief of Staff.
public enum CompanyBoardActor: Equatable, Sendable, Decodable {
    case human(memberRef: String)
    case chiefOfStaff

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        let kind = try c.string("kind", minimum: 1, maximum: 16)
        switch kind {
        case "human":
            try c.closed(["kind", "memberRef"])
            self = .human(memberRef: try CompanyMemberRef.checked(try c.value("memberRef")))
        case "cos":
            try c.closed(["kind", "agentPrincipal"])
            _ = try c.value("agentPrincipal", as: NativeID.self)
            self = .chiefOfStaff
        default:
            throw ContractViolation.invalidValue
        }
    }
}

/// A due date as the person wrote it: a whole day in a zone, or an instant.
public enum CompanyBoardDue: Equatable, Sendable, Decodable {
    case date(String, timeZone: String)
    case instant(Date, timeZone: String)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        let kind = try c.string("kind", minimum: 1, maximum: 16)
        let zone = try c.string("timeZone", minimum: 3, maximum: 64)
        _ = try c.string("originalText", minimum: 1, maximum: 160)
        guard TimeZone(identifier: zone) != nil else { throw ContractViolation.invalidValue }
        switch kind {
        case "date":
            try c.closed(["kind", "date", "timeZone", "originalText"])
            let day = try c.string("date", minimum: 10, maximum: 10, pattern: "\\d{4}-\\d{2}-\\d{2}")
            guard CompanyBoardTime.day(day, timeZone: zone) != nil else { throw ContractViolation.invalidValue }
            self = .date(day, timeZone: zone)
        case "instant":
            try c.closed(["kind", "at", "timeZone", "originalText"])
            self = .instant(try CompanyBoardTime.instant(try c.value("at")), timeZone: zone)
        default:
            throw ContractViolation.invalidValue
        }
    }
}

/// A card's discussion: the company channel thread it points back to.
public struct CompanyBoardConversation: Equatable, Sendable, Decodable {
    public let channelID: String
    public let threadRootEventID: String

    public init(channelID: String, threadRootEventID: String) {
        self.channelID = channelID
        self.threadRootEventID = threadRootEventID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["channelId", "threadRootEventId"])
        channelID = try c.value("channelId", as: NativeID.self).rawValue
        threadRootEventID = try c.string("threadRootEventId", minimum: 2, maximum: 512, pattern: "\\$[!-~]+")
    }
}

public struct CompanyBoardChecklistItem: Equatable, Sendable, Decodable, Identifiable {
    public let id: String
    public let text: String
    public let done: Bool
    public let order: Int

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["itemId", "text", "done", "order", "completedBy", "completedAt"])
        id = try c.value("itemId", as: NativeID.self).rawValue
        text = try c.string("text", minimum: 1, maximum: 240)
        done = try c.value("done")
        order = Int(try c.integer("order"))
        let completedBy = try c.nullable("completedBy", as: CompanyBoardActor.self)
        let completedAt = try c.nullable("completedAt", as: String.self)
        guard order < 50, done == (completedBy != nil && completedAt != nil) else {
            throw ContractViolation.invariant
        }
    }
}

/// A Company Drive file attached to a card. The phone lists it by name.
public struct CompanyBoardAttachment: Equatable, Sendable, Decodable, Identifiable {
    public let id: String
    public let name: String
    public let contentType: String
    public let size: Int64
    let fileCompanyID: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["attachmentId", "file", "addedBy", "addedAt"])
        id = try c.value("attachmentId", as: NativeID.self).rawValue
        _ = try c.value("addedBy", as: CompanyBoardActor.self)
        _ = try CompanyBoardTime.instant(try c.value("addedAt"))
        let file = try c.nestedContainer(keyedBy: Field.self, forKey: Field("file"))
        let version = try file.integer("v", minimum: 1)
        switch version {
        case 1:
            try file.closed(["v", "company_id", "channel_id", "file_id", "revision", "name", "content_type",
                             "size", "sha256"])
            _ = try file.value("channel_id", as: NativeID.self)
        case 2:
            try file.closed(["v", "company_id", "audience", "file_id", "revision", "name", "content_type",
                             "size", "sha256"])
        default:
            throw ContractViolation.invalidValue
        }
        fileCompanyID = try file.value("company_id", as: NativeID.self).rawValue
        _ = try file.value("file_id", as: NativeID.self)
        name = try file.string("name", minimum: 1, maximum: 255)
        contentType = try file.string("content_type", minimum: 1, maximum: 255)
        size = try file.integer("size")
        guard size <= 20 * 1024 * 1024 else { throw ContractViolation.invalidValue }
    }
}

/// One card as this viewer may see it. The `can…` flags are the platform's own
/// answer for this viewer; the phone never widens them.
public struct CompanyBoardCard: Equatable, Sendable, Decodable, Identifiable {
    public let companyID: String
    public let boardID: String
    public let id: String
    public let displayKey: String
    public let revision: Int64
    public let title: String
    public let description: String?
    public let status: CompanyBoardStatus
    public let owners: [String]
    public let primaryOwner: String?
    public let participants: [String]
    public let due: CompanyBoardDue?
    public let projectID: String?
    public let conversation: CompanyBoardConversation?
    public let origin: CompanyBoardOrigin
    public let updatedAt: Date
    public let archived: Bool
    public let canEdit: Bool
    public let canAccept: Bool
    public let canArchive: Bool
    /// `1.1` only: nil when the Shell answered in `1`.
    public let priority: CompanyBoardPriority?
    public let checklist: [CompanyBoardChecklistItem]?
    public let attachments: [CompanyBoardAttachment]?

    public enum CompanyBoardOrigin: String, Equatable, Sendable, Decodable {
        case human, cos
    }

    private static let v1Fields: Set<String> = [
        "schemaVersion", "companyId", "boardId", "cardId", "displayKey", "revision", "title", "description",
        "status", "accepted", "owners", "primaryOwner", "participants", "due", "projectId", "citations",
        "conversation", "publicationScope", "fieldProvenance", "origin", "createdBy", "createdAt", "updatedBy",
        "updatedAt", "archived", "canEdit", "canPropose", "canAccept", "canArchive", "canUndo"
    ]
    private static let v11Fields: Set<String> = ["priority", "checklist", "attachments", "extensionProvenance"]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(Self.v1Fields.union(Self.v11Fields))
        guard try c.integer("schemaVersion", minimum: 1) == 1 else { throw ContractViolation.invalidValue }
        companyID = try c.value("companyId", as: NativeID.self).rawValue
        boardID = try c.value("boardId", as: NativeID.self).rawValue
        id = try c.value("cardId", as: NativeID.self).rawValue
        displayKey = try c.string("displayKey", minimum: 12, maximum: 36, pattern: "tsk_[A-Za-z0-9_-]{8,32}")
        revision = try c.integer("revision", minimum: 1)
        title = try c.string("title", minimum: 1, maximum: 160)
        description = try c.nullable("description", as: String.self)
            .map { try checkedString($0, minimum: 1, maximum: 2_000) }
        status = try c.value("status")
        let accepted: Bool = try c.value("accepted")
        owners = try c.boardArray("owners", maximum: 20).map { try CompanyMemberRef.checked($0) }
        primaryOwner = try c.nullable("primaryOwner", as: String.self).map { try CompanyMemberRef.checked($0) }
        participants = try c.boardArray("participants", maximum: 100).map { try CompanyMemberRef.checked($0) }
        due = try c.nullable("due", as: CompanyBoardDue.self)
        projectID = try c.nullable("projectId", as: NativeID.self)?.rawValue
        // Present and shaped by the platform; the phone does not draw citations, scope or provenance yet.
        _ = try c.value("citations", as: [CompanyBoardOpaque].self)
        _ = try c.value("publicationScope", as: CompanyBoardOpaque.self)
        _ = try c.value("fieldProvenance", as: CompanyBoardOpaque.self)
        conversation = try c.nullable("conversation", as: CompanyBoardConversation.self)
        origin = try c.value("origin")
        let createdBy: CompanyBoardActor = try c.value("createdBy")
        _ = try c.value("updatedBy", as: CompanyBoardActor.self)
        _ = try CompanyBoardTime.instant(try c.value("createdAt"))
        updatedAt = try CompanyBoardTime.instant(try c.value("updatedAt"))
        archived = try c.value("archived")
        canEdit = try c.value("canEdit")
        let _: Bool = try c.value("canPropose")
        canAccept = try c.value("canAccept")
        canArchive = try c.value("canArchive")
        let _: Bool = try c.value("canUndo")

        let present = Self.v11Fields.filter { c.contains(Field($0)) }
        if present.isEmpty {
            priority = nil
            checklist = nil
            attachments = nil
        } else {
            guard present == Self.v11Fields else { throw ContractViolation.missingField }
            priority = try c.value("priority")
            let items: [CompanyBoardChecklistItem] = try c.boardArray("checklist", maximum: 50)
            checklist = items
            let files: [CompanyBoardAttachment] = try c.boardArray("attachments", maximum: 20)
            attachments = files
            _ = try c.value("extensionProvenance", as: CompanyBoardOpaque.self)
            guard Set(items.map(\.id)).count == items.count,
                  items.enumerated().allSatisfy({ $0.offset == $0.element.order }),
                  Set(files.map(\.id)).count == files.count,
                  files.allSatisfy({ $0.fileCompanyID == companyID }) else {
                throw ContractViolation.invariant
            }
        }

        let createdKind: CompanyBoardOrigin
        if case .human = createdBy { createdKind = .human } else { createdKind = .cos }
        guard Set(owners).count == owners.count, Set(participants).count == participants.count,
              primaryOwner.map(owners.contains) ?? true,
              accepted == (status != .suggested),
              createdKind == origin else {
            throw ContractViolation.invariant
        }
    }

    /// The card a viewer may adopt names the company (and board) it was asked for.
    public func belongs(toCompany companyID: String, board boardID: String? = nil, card cardID: String? = nil) -> Bool {
        self.companyID == companyID && (boardID.map { $0 == self.boardID } ?? true)
            && (cardID.map { $0 == id } ?? true)
    }
}

/// A board page: the board and every card on it that this viewer may see.
public struct CompanyBoardListPage: Equatable, Sendable, Decodable {
    public let companyID: String
    public let boardID: String
    public let revision: Int64
    public let cards: [CompanyBoardCard]
    public let nextCursor: String?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "board", "cards", "nextCursor"])
        guard try c.integer("schemaVersion", minimum: 1) == 1 else { throw ContractViolation.invalidValue }
        let board = try c.nestedContainer(keyedBy: Field.self, forKey: Field("board"))
        try board.closed(["schemaVersion", "companyId", "boardId", "revision", "columns"])
        guard try board.integer("schemaVersion", minimum: 1) == 1,
              try board.value("columns", as: [CompanyBoardStatus].self) == CompanyBoardStatus.allCases else {
            throw ContractViolation.invalidValue
        }
        companyID = try board.value("companyId", as: NativeID.self).rawValue
        boardID = try board.value("boardId", as: NativeID.self).rawValue
        revision = try board.integer("revision", minimum: 1)
        cards = try c.boardArray("cards", maximum: 100)
        nextCursor = try c.nullable("nextCursor", as: String.self)
            .map { try checkedString($0, minimum: 1, maximum: 512, pattern: "[A-Za-z0-9_-]+") }
        guard Set(cards.map(\.id)).count == cards.count else { throw ContractViolation.invariant }
    }
}

/// One entry of a card's history (`1.1`).
public struct CompanyBoardActivityEvent: Equatable, Sendable, Decodable, Identifiable {
    public enum Operation: String, Equatable, Sendable, Decodable {
        case create, patch, checklist, attachment, accept, archive, undo, derive, remind
    }

    public let id: String
    public let operation: Operation
    public let actor: CompanyBoardActor
    /// The fields this event changed, in the platform's order (`status`, `owners`, …).
    public let fields: [String]
    public let at: Date
    let companyID: String
    let cardID: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "eventId", "companyId", "boardId", "cardId", "cardRevision", "requestId",
                      "operation", "origin", "actor", "sourceCitations", "changes", "compensatesEventId",
                      "completionAuthority", "undo", "at"])
        guard try c.integer("schemaVersion", minimum: 1) == 1 else { throw ContractViolation.invalidValue }
        id = try c.value("eventId", as: NativeID.self).rawValue
        companyID = try c.value("companyId", as: NativeID.self).rawValue
        _ = try c.value("boardId", as: NativeID.self)
        cardID = try c.value("cardId", as: NativeID.self).rawValue
        _ = try c.integer("cardRevision", minimum: 1)
        _ = try c.value("requestId", as: NativeID.self)
        operation = try c.value("operation")
        let origin = try c.value("origin", as: CompanyBoardCard.CompanyBoardOrigin.self)
        actor = try c.value("actor")
        _ = try c.value("sourceCitations", as: [CompanyBoardOpaque].self)
        let changes = try c.value("changes", as: [CompanyBoardFieldChange].self)
        fields = changes.map(\.field)
        _ = try c.nullable("compensatesEventId", as: NativeID.self)
        _ = try c.nullable("completionAuthority", as: CompanyBoardOpaque.self)
        _ = try c.value("undo", as: CompanyBoardOpaque.self)
        at = try CompanyBoardTime.instant(try c.value("at"))
        let actorKind: CompanyBoardCard.CompanyBoardOrigin
        if case .human = actor { actorKind = .human } else { actorKind = .cos }
        guard (1...12).contains(changes.count), actorKind == origin else { throw ContractViolation.invariant }
    }
}

public struct CompanyBoardActivityPage: Equatable, Sendable, Decodable {
    public let cardID: String
    public let events: [CompanyBoardActivityEvent]
    public let nextCursor: String?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "cardId", "events", "nextCursor"])
        guard try c.integer("schemaVersion", minimum: 1) == 1 else { throw ContractViolation.invalidValue }
        cardID = try c.value("cardId", as: NativeID.self).rawValue
        events = try c.boardArray("events", maximum: 100)
        nextCursor = try c.nullable("nextCursor", as: String.self)
            .map { try checkedString($0, minimum: 1, maximum: 512, pattern: "[A-Za-z0-9_-]+") }
        guard Set(events.map(\.id)).count == events.count, events.allSatisfy({ $0.cardID == cardID }) else {
            throw ContractViolation.invariant
        }
    }

    /// Every event names the company and card that were asked for.
    func belongs(toCompany companyID: String, card cardID: String) -> Bool {
        self.cardID == cardID && events.allSatisfy { $0.companyID == companyID }
    }
}

struct CompanyBoardFieldChange: Decodable {
    let field: String

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["field", "before", "after", "provenance"])
        field = try c.string("field", minimum: 1, maximum: 32)
        guard ["title", "description", "owners", "due", "status", "project_tag", "archived", "priority",
               "checklist", "attachments"].contains(field) else { throw ContractViolation.invalidValue }
        _ = try c.nullable("before", as: CompanyBoardOpaque.self)
        _ = try c.nullable("after", as: CompanyBoardOpaque.self)
        _ = try c.value("provenance", as: CompanyBoardOpaque.self)
    }
}

/// A value the platform shapes and the phone carries without drawing (provenance,
/// citations, publication scope). Its presence is required; its contents are not read.
struct CompanyBoardOpaque: Decodable {
    init(from decoder: Decoder) throws {}
}

// MARK: Commands

/// The commands this phone sends: a status change (or accepting a Suggested card)
/// and the owner change behind "Assign to me". Each carries the card revision it
/// was decided on and one request id; the exact command replays under that id.
public struct CompanyBoardCommand: Equatable, Sendable, Encodable {
    public enum Change: Equatable, Sendable {
        case status(CompanyBoardStatus)
        case accept(CompanyBoardStatus)
        case owners(owners: [String], primaryOwner: String?, participants: [String])
    }

    public let requestID: String
    public let cardID: String
    public let expectedRevision: Int64
    public let change: Change

    public init(requestID: String, cardID: String, expectedRevision: Int64, change: Change) {
        self.requestID = requestID
        self.cardID = cardID
        self.expectedRevision = expectedRevision
        self.change = change
    }

    private enum Key: String, CodingKey {
        case schemaVersion, requestId, operation, cardId, expectedCardRevision, patch, status
        case owners, primaryOwner, participants
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(1, forKey: .schemaVersion)
        try c.encode(requestID, forKey: .requestId)
        try c.encode(cardID, forKey: .cardId)
        try c.encode(expectedRevision, forKey: .expectedCardRevision)
        switch change {
        case let .accept(status):
            try c.encode("accept", forKey: .operation)
            try c.encode(status, forKey: .status)
        case let .status(status):
            try c.encode("patch", forKey: .operation)
            var patch = c.nestedContainer(keyedBy: Key.self, forKey: .patch)
            try patch.encode(status, forKey: .status)
        case let .owners(owners, primaryOwner, participants):
            // The platform takes owners, primary owner and participants together, or refuses.
            try c.encode("patch", forKey: .operation)
            var patch = c.nestedContainer(keyedBy: Key.self, forKey: .patch)
            try patch.encode(owners, forKey: .owners)
            if let primaryOwner { try patch.encode(primaryOwner, forKey: .primaryOwner) }
            else { try patch.encodeNil(forKey: .primaryOwner) }
            try patch.encode(participants, forKey: .participants)
        }
    }
}

/// What a command came to.
public enum CompanyBoardCommandOutcome: Equatable, Sendable {
    /// Applied (or replayed): the card as it now stands.
    case applied(CompanyBoardCard)
    /// Someone changed the card first. `current` is the card as it now stands
    /// when the Shell sent it (`1.1`); nil asks the caller to read it again (`1`).
    case conflict(current: CompanyBoardCard?)
}

/// `1.1`: `applied` with the card, or a stale-revision `conflict` with the current card.
/// `1`: `{ duplicate, card }`; a stale revision is an HTTP 409.
struct CompanyBoardCommandAnswer: Decodable {
    let outcome: CompanyBoardCommandOutcome

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        guard try c.integer("schemaVersion", minimum: 1) == 1 else { throw ContractViolation.invalidValue }
        guard let state = try c.optional("state", as: String.self) else {
            try c.closed(["schemaVersion", "duplicate", "card"])
            let _: Bool = try c.value("duplicate")
            outcome = .applied(try c.value("card"))
            return
        }
        switch state {
        case "applied":
            try c.closed(["schemaVersion", "state", "duplicate", "eventId", "card"])
            let _: Bool = try c.value("duplicate")
            _ = try c.value("eventId", as: NativeID.self)
            outcome = .applied(try c.value("card"))
        case "conflict":
            try c.closed(["schemaVersion", "state", "reason", "cardId", "expectedCardRevision",
                          "currentCardRevision", "currentCard"])
            guard try c.string("reason", minimum: 1, maximum: 64) == "stale_card_revision" else {
                throw ContractViolation.invalidValue
            }
            let cardID = try c.value("cardId", as: NativeID.self).rawValue
            let expected = try c.integer("expectedCardRevision", minimum: 1)
            let current = try c.integer("currentCardRevision", minimum: 1)
            let card: CompanyBoardCard = try c.value("currentCard")
            guard expected != current, card.revision == current, card.id == cardID else {
                throw ContractViolation.invariant
            }
            outcome = .conflict(current: card)
        default:
            throw ContractViolation.invalidValue
        }
    }
}

// MARK: Failures

/// A board call that did not answer with data. No server text is carried.
public enum CompanyBoardFailure: Error, Equatable, Sendable {
    /// No connection, or the answer was lost: the same call may be tried again.
    case offline
    /// This viewer may not see or change it (403).
    case denied
    /// Not on this board for this viewer, or gone (404).
    case missing
    /// The board is off or a dependency is down (503 and anything unexpected).
    case unavailable
    /// The request was refused as malformed, or the answer was not the contract.
    case invalid
    /// Too many requests; try again later.
    case limited

    /// A definitive answer that this viewer may not see it (403/404, or a refused
    /// sign-in): what it names is removed, never kept for offline reading. Every
    /// other failure is transient and leaves what is shown in place.
    public var isRefusal: Bool { self == .denied || self == .missing }

    /// The Shell's board errors by status (`company-board-native.ts` `failure`).
    init(status: Int) {
        switch status {
        case 400, 406, 426: self = .invalid
        case 403: self = .denied
        case 404: self = .missing
        case 429: self = .limited
        default: self = .unavailable
        }
    }

    init(_ failure: NativeDomainClientFailure) {
        switch failure {
        case .transportUnavailable, .cancelled: self = .offline
        case .invalidResponse, .responseTooLarge, .invalidRequest, .redirectRefused: self = .invalid
        case .authenticationRefused: self = .denied
        case let .http(http):
            switch http.response.error {
            case .unauthenticated, .denied: self = .denied
            case .notFound: self = .missing
            case .rateLimited: self = .limited
            case .badRequest: self = .invalid
            default: self = .unavailable
            }
        default: self = .unavailable
        }
    }
}

// MARK: Routes

/// The Shell's board routes under `/api/matrix/v1/companies/{companyId}/board`
/// (atum-platform `matrix-company-workspace.ts` board dispatch; desktop
/// `matrixCompanyBoardNegotiatedRoute`):
///
///     GET  /board?due=all&includeArchived=false&limit=100[&cursor][&ownerMemberRef]   list
///     GET  /board/cards/{cardId}                                                     one card
///     GET  /board/cards/{cardId}/activity?limit=100[&cursor]                         history (1.1)
///     POST /board/commands                                                           a command
public enum CompanyBoardRoute: Equatable, Sendable {
    case list(cursor: String?, ownerMemberRef: String?)
    case card(cardID: String)
    case activity(cardID: String, cursor: String?)
    case command

    public var method: String { self == .command ? "POST" : "GET" }

    /// The path after `/companies/{companyId}/` and its query.
    func suffix(profile: CompanyBoardProfile) -> (path: String, query: [URLQueryItem]) {
        switch self {
        case let .list(cursor, owner):
            var query = [URLQueryItem(name: "due", value: "all"),
                         URLQueryItem(name: "includeArchived", value: "false")]
            if profile == .v1_1 { query.append(URLQueryItem(name: "limit", value: "100")) }
            if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
            if let owner { query.append(URLQueryItem(name: "ownerMemberRef", value: owner)) }
            return ("board", query)
        case let .card(cardID):
            return ("board/cards/" + cardID, [])
        case let .activity(cardID, cursor):
            var query = [URLQueryItem(name: "limit", value: "100")]
            if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
            return ("board/cards/" + cardID + "/activity", query)
        case .command:
            return ("board/commands", [])
        }
    }

    /// True for exactly the board URLs this phone builds: the path shape after the
    /// companies root, and only the query names and values each route takes. The
    /// client's approved-URL check asks this before anything is sent.
    static func admits(path: String, query: String?, companiesPath: String) -> Bool {
        let prefix = companiesPath + "/"
        guard path.hasPrefix(prefix) else { return false }
        let parts = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        guard parts.count >= 2, (try? NativeID(parts[0])) != nil, parts[1] == "board" else { return false }
        let items = query.map { URLComponents(string: "?" + $0)?.queryItems ?? [URLQueryItem(name: "", value: nil)] }
            ?? []
        func only(_ allowed: [String: (String) -> Bool]) -> Bool {
            guard Set(items.map(\.name)).count == items.count else { return false }
            return items.allSatisfy { item in
                guard let check = allowed[item.name], let value = item.value else { return false }
                return check(value)
            }
        }
        let cursor: (String) -> Bool = { (try? checkedString($0, minimum: 1, maximum: 512,
                                                              pattern: "[A-Za-z0-9_-]+")) != nil }
        switch parts.count {
        case 2:
            let needed: Set<String> = ["due", "includeArchived"]
            return needed.isSubset(of: Set(items.map(\.name))) && only([
                "due": { $0 == "all" },
                "includeArchived": { $0 == "false" },
                "limit": { $0 == "100" },
                "cursor": cursor,
                "ownerMemberRef": { (try? CompanyMemberRef.checked($0)) != nil }
            ])
        case 3:
            return parts[2] == "commands" && query == nil
        case 4:
            return parts[2] == "cards" && (try? NativeID(parts[3])) != nil && query == nil
        case 5:
            return parts[2] == "cards" && (try? NativeID(parts[3])) != nil && parts[4] == "activity"
                && items.contains(where: { $0.name == "limit" })
                && only(["limit": { $0 == "100" }, "cursor": cursor])
        default:
            return false
        }
    }
}

/// The company board calls. `NativeDomainClient` is the one production
/// implementation (`NativeDomainClient+Board.swift`); tests use a fake.
@MainActor
public protocol CompanyBoardAPI: AnyObject {
    /// One page of the board in the profile the caller asks for. The client falls
    /// back to `1` when the Shell refuses `1.1` and says which one answered.
    func companyBoardPage(companyID: String, cursor: String?, ownerMemberRef: String?,
                          profile: CompanyBoardProfile) async throws -> (CompanyBoardListPage, CompanyBoardProfile)
    func companyBoardCard(companyID: String, cardID: String,
                          profile: CompanyBoardProfile) async throws -> CompanyBoardCard
    /// One page of a card's history (`1.1`), newest first; `cursor` continues to older events.
    func companyBoardActivity(companyID: String, cardID: String, cursor: String?) async throws -> CompanyBoardActivityPage
    func companyBoardCommand(companyID: String, command: CompanyBoardCommand,
                             profile: CompanyBoardProfile) async throws -> CompanyBoardCommandOutcome
}

// MARK: Time

public enum CompanyBoardTime {
    private static func formatter(fractional: Bool) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }

    /// A UTC RFC 3339 instant (`…Z`, optional fraction), else a contract violation.
    /// The fraction may have 1–9 digits (the platform's Postgres instants carry 6), which
    /// `ISO8601DateFormatter` does not parse reliably, so it is read separately.
    static func instant(_ value: String) throws -> Date {
        guard value.hasSuffix("Z"), value.count <= 40 else { throw ContractViolation.invalidValue }
        let parts = value.dropLast().split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard let base = formatter(fractional: false).date(from: String(parts[0]) + "Z") else {
            throw ContractViolation.invalidValue
        }
        guard parts.count == 2 else { return base }
        let digits = parts[1]
        guard (1...9).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let fraction = Double("0." + digits) else { throw ContractViolation.invalidValue }
        return base.addingTimeInterval(fraction)
    }

    /// The last moment of a due day in its zone (a date is due through its whole day).
    public static func day(_ value: String, timeZone: String) -> Date? {
        let parts = value.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, let zone = TimeZone(identifier: timeZone) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let components = DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 23, minute: 59, second: 59)
        guard let date = calendar.date(from: components),
              calendar.component(.day, from: date) == parts[2] else { return nil }
        return date
    }
}

private extension KeyedDecodingContainer where Key == Field {
    /// A list with the platform's upper bound.
    func boardArray<Value: Decodable>(_ key: String, maximum: Int) throws -> [Value] {
        let values = try value(key, as: [Value].self)
        guard values.count <= maximum else { throw ContractViolation.invalidValue }
        return values
    }
}
