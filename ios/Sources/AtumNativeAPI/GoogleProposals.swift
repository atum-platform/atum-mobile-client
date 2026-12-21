import Foundation
import Observation

/// Locked Platform contract constants and strict validators for Gmail / Google
/// Calendar write proposals (`/api/connections/google/proposals*`).
public enum GoogleProposalsContract {
    public static let baseURL = URL(string: "https://api.atumplatform.com/api/connections/google/proposals")!
    public static let contractHeader = "X-Atum-Host-Bridge-Contract"
    public static let contractVersion = "atum.s2.host-bridge/1.0.0"

    public static let maximumRequestBodyBytes = 1_024
    public static let maximumResponseBytes = 512 * 1024
    public static let maximumProposals = 200

    public enum Action: String, CaseIterable, Sendable {
        case delivered
        case approve
        case decline
    }

    /// Strict 64-character lowercase SHA-256 hex digest validator.
    public static func isValidDigest(_ value: String) -> Bool {
        value.utf8.count == 64
            && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Strict proposal path-segment validator (UUID or safe alphanumeric/dash/underscore
    /// identifier, 1..128 bytes). Rejects `.`, `..`, `/`, `\`, `%`, `?`, `#`,
    /// whitespace, and control characters so path injection is impossible.
    public static func isValidProposalID(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count)
            && value.range(of: #"\A[A-Za-z0-9][A-Za-z0-9_-]{0,127}\z"#, options: .regularExpression) != nil
    }

    /// Builds and validates `POST /api/connections/google/proposals/<proposalId>/<action>`.
    public static func actionURL(proposalId: String, action: Action) throws -> URL {
        guard isValidProposalID(proposalId) else { throw GoogleProposalsFailure.invalidProposalID }
        let expectedPath = baseURL.path + "/" + proposalId + "/" + action.rawValue
        guard let url = URL(string: baseURL.absoluteString + "/" + proposalId + "/" + action.rawValue),
              url.scheme == "https",
              url.host == "api.atumplatform.com",
              url.path == expectedPath,
              url.query == nil,
              url.fragment == nil else {
            throw GoogleProposalsFailure.invalidProposalID
        }
        return url
    }

    public static func isApprovedPath(_ path: String) -> Bool {
        if path == baseURL.path { return true }
        let prefix = baseURL.path + "/"
        guard path.hasPrefix(prefix) else { return false }
        let parts = path.dropFirst(prefix.count)
            .split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        return parts.count == 2
            && isValidProposalID(parts[0])
            && Action(rawValue: parts[1]) != nil
    }

    static func admitsMethod(path: String, method: String, body: Data?) -> Bool {
        if path == baseURL.path {
            return method == "GET" && body == nil
        }
        guard isApprovedPath(path) else { return false }
        return method == "POST" && body?.isEmpty == false
    }
}

public enum GoogleProposalStatus: Equatable, Hashable, Sendable, Decodable {
    case awaitingOwner
    case delivered
    case confirmed
    case declined
    case expired
    case superseded
    case unknown(String)

    public var rawValue: String {
        switch self {
        case .awaitingOwner: return "awaiting_owner"
        case .delivered: return "delivered"
        case .confirmed: return "confirmed"
        case .declined: return "declined"
        case .expired: return "expired"
        case .superseded: return "superseded"
        case let .unknown(value): return value
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard !raw.isEmpty, raw.utf8.count <= 64,
              raw.range(of: #"\A[a-z][a-z0-9_-]{0,63}\z"#, options: .regularExpression) != nil else {
            throw ContractViolation.invalidValue
        }
        switch raw {
        case "awaiting_owner": self = .awaitingOwner
        case "delivered": self = .delivered
        case "confirmed": self = .confirmed
        case "declined": self = .declined
        case "expired": self = .expired
        case "superseded": self = .superseded
        default: self = .unknown(raw)
        }
    }
}

public struct GoogleProposalAttachment: Equatable, Hashable, Sendable, Decodable {
    public let filename: String
    public let mimeType: String
    public let size: Int64
    public let sha256: String?

    public init(filename: String, mimeType: String, size: Int64, sha256: String? = nil) {
        self.filename = filename
        self.mimeType = mimeType
        self.size = size
        self.sha256 = sha256
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        filename = try c.value("filename")
        mimeType = try c.value("mimeType")
        size = try GoogleConnectionContract.decodeNonNegativeInt64(from: c, key: "size")
        sha256 = try c.decodeIfPresent(String.self, forKey: Field("sha256"))
    }
}

public struct GoogleProposalForwardedEmail: Equatable, Hashable, Sendable, Decodable {
    public let messageId: String
    public let from: String
    public let date: String
    public let subject: String
    public let quotePreview: String
    public let quoteLength: Int64
    public let truncated: Bool

    public init(messageId: String, from: String, date: String, subject: String,
                quotePreview: String, quoteLength: Int64, truncated: Bool = false) {
        self.messageId = messageId
        self.from = from
        self.date = date
        self.subject = subject
        self.quotePreview = quotePreview
        self.quoteLength = quoteLength
        self.truncated = truncated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        messageId = try c.value("messageId")
        from = try c.value("from")
        date = try c.value("date")
        subject = try c.value("subject")
        quotePreview = try c.value("quotePreview")
        quoteLength = try GoogleConnectionContract.decodeNonNegativeInt64(from: c, key: "quoteLength")
        truncated = try c.decodeIfPresent(Bool.self, forKey: Field("truncated")) ?? false
    }
}

public struct GoogleEmailDraftPreview: Equatable, Hashable, Sendable {
    public enum Mode: String, Equatable, Hashable, Sendable {
        case sendEmail = "send_email"
        case createDraft = "create_draft"
        case updateDraft = "update_draft"
    }

    public let mode: Mode
    public let sourceId: String?
    public let draftId: String?
    public let to: [String]
    public let cc: [String]
    public let bcc: [String]
    public let subject: String
    public let body: String
    public let quote: String?
    public let threadId: String?
    public let inReplyTo: String?
    public let forwarded: GoogleProposalForwardedEmail?
    public let attachments: [GoogleProposalAttachment]

    public init(mode: Mode = .sendEmail,
                sourceId: String? = nil,
                draftId: String? = nil,
                to: [String],
                cc: [String] = [],
                bcc: [String] = [],
                subject: String,
                body: String,
                quote: String? = nil,
                threadId: String? = nil,
                inReplyTo: String? = nil,
                forwarded: GoogleProposalForwardedEmail? = nil,
                attachments: [GoogleProposalAttachment] = []) {
        self.mode = mode
        self.sourceId = sourceId
        self.draftId = draftId
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.body = body
        self.quote = quote
        self.threadId = threadId
        self.inReplyTo = inReplyTo
        self.forwarded = forwarded
        self.attachments = attachments
    }
}

public struct GoogleCalendarEventDraftPreview: Equatable, Hashable, Sendable {
    public enum Mode: String, Equatable, Hashable, Sendable {
        case createEvent = "create_event"
        case updateEvent = "update_event"
    }

    public let mode: Mode
    public let sourceId: String?
    public let eventId: String?
    public let title: String
    public let start: String
    public let end: String
    public let location: String?
    public let description: String?

    public init(mode: Mode,
                sourceId: String? = nil,
                eventId: String? = nil,
                title: String,
                start: String,
                end: String,
                location: String? = nil,
                description: String? = nil) {
        self.mode = mode
        self.sourceId = sourceId
        self.eventId = eventId
        self.title = title
        self.start = start
        self.end = end
        self.location = location
        self.description = description
    }
}

public struct GoogleMailboxDraftPreview: Equatable, Hashable, Sendable {
    public let sourceId: String?
    public let operation: String
    public let threadId: String?
    public let messageId: String?
    public let labels: [String]

    public init(sourceId: String? = nil,
                operation: String,
                threadId: String? = nil,
                messageId: String? = nil,
                labels: [String] = []) {
        self.sourceId = sourceId
        self.operation = operation
        self.threadId = threadId
        self.messageId = messageId
        self.labels = labels
    }
}

public struct GoogleCreateLabelDraftPreview: Equatable, Hashable, Sendable {
    public let sourceId: String?
    public let name: String

    public init(sourceId: String? = nil, name: String) {
        self.sourceId = sourceId
        self.name = name
    }
}

/// Typed structured preview of a Gmail / Google Calendar write draft, paired
/// with a safe raw-field dictionary fallback so unknown draft shapes or extra
/// wire fields never crash decoding.
public struct GoogleProposalDraft: Equatable, Hashable, Sendable, Decodable,
                                   CustomStringConvertible, CustomDebugStringConvertible {
    public enum Preview: Equatable, Hashable, Sendable {
        case email(GoogleEmailDraftPreview)
        case calendarEvent(GoogleCalendarEventDraftPreview)
        case mailbox(GoogleMailboxDraftPreview)
        case createLabel(GoogleCreateLabelDraftPreview)
        case unknown(action: String?)
    }

    public let action: String?
    public let preview: Preview
    public let rawFields: [String: GoogleJSONValue]

    public init(action: String?, preview: Preview, rawFields: [String: GoogleJSONValue] = [:]) {
        self.action = action
        self.preview = preview
        self.rawFields = rawFields
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        var fields: [String: GoogleJSONValue] = [:]
        for key in c.allKeys {
            fields[key.stringValue] = try c.decode(GoogleJSONValue.self, forKey: key)
        }
        rawFields = fields
        let wireAction = fields["action"]?.stringValue
        action = wireAction
        preview = Self.parsePreview(action: wireAction, fields: fields, container: c)
    }

    public var description: String {
        "GoogleProposalDraft(action: \(action ?? "send_email"), fields: \(rawFields.count))"
    }

    public var debugDescription: String { description }

    private static func parsePreview(action: String?,
                                     fields: [String: GoogleJSONValue],
                                     container: KeyedDecodingContainer<Field>) -> Preview {
        switch action {
        case nil, "send_email", "send-email", "create_draft", "update_draft":
            guard let to = stringArray(fields["to"]),
                  let subject = fields["subject"]?.stringValue,
                  let body = fields["body"]?.stringValue else {
                return .unknown(action: action)
            }
            let mode: GoogleEmailDraftPreview.Mode = switch action {
            case "create_draft": .createDraft
            case "update_draft": .updateDraft
            default: .sendEmail
            }
            let attachments = (try? container.decodeIfPresent([GoogleProposalAttachment].self,
                                                              forKey: Field("attachments"))) ?? []
            let forwarded = try? container.decodeIfPresent(GoogleProposalForwardedEmail.self,
                                                           forKey: Field("forwarded"))
            return .email(GoogleEmailDraftPreview(
                mode: mode,
                sourceId: fields["sourceId"]?.stringValue,
                draftId: fields["draftId"]?.stringValue,
                to: to,
                cc: stringArray(fields["cc"]) ?? [],
                bcc: stringArray(fields["bcc"]) ?? [],
                subject: subject,
                body: body,
                quote: fields["quote"]?.stringValue,
                threadId: fields["threadId"]?.stringValue,
                inReplyTo: fields["inReplyTo"]?.stringValue,
                forwarded: forwarded,
                attachments: attachments
            ))
        case "create_event", "create-event", "update_event", "update-event":
            guard let title = fields["title"]?.stringValue,
                  let start = fields["start"]?.stringValue,
                  let end = fields["end"]?.stringValue else {
                return .unknown(action: action)
            }
            let mode: GoogleCalendarEventDraftPreview.Mode =
                (action == "update_event" || action == "update-event") ? .updateEvent : .createEvent
            return .calendarEvent(GoogleCalendarEventDraftPreview(
                mode: mode,
                sourceId: fields["sourceId"]?.stringValue,
                eventId: fields["eventId"]?.stringValue,
                title: title,
                start: start,
                end: end,
                location: fields["location"]?.stringValue,
                description: fields["description"]?.stringValue
            ))
        case "mailbox":
            guard let operation = fields["operation"]?.stringValue, !operation.isEmpty else {
                return .unknown(action: action)
            }
            return .mailbox(GoogleMailboxDraftPreview(
                sourceId: fields["sourceId"]?.stringValue,
                operation: operation,
                threadId: fields["threadId"]?.stringValue,
                messageId: fields["messageId"]?.stringValue,
                labels: stringArray(fields["labels"]) ?? []
            ))
        case "create_label":
            guard let name = fields["name"]?.stringValue else {
                return .unknown(action: action)
            }
            return .createLabel(GoogleCreateLabelDraftPreview(
                sourceId: fields["sourceId"]?.stringValue,
                name: name
            ))
        default:
            return .unknown(action: action)
        }
    }

    private static func stringArray(_ value: GoogleJSONValue?) -> [String]? {
        guard case let .array(items)? = value else { return nil }
        var strings: [String] = []
        strings.reserveCapacity(items.count)
        for item in items {
            guard let str = item.stringValue else { return nil }
            strings.append(str)
        }
        return strings
    }
}

/// One pending Gmail / Google Calendar write proposal from
/// `GET /api/connections/google/proposals`.
public struct GoogleWriteProposal: Identifiable, Equatable, Hashable, Sendable, Decodable {
    public var id: String { proposalId }

    public let proposalId: String
    public let operationId: String
    public let agent: String?
    public let room: String
    public let draft: GoogleProposalDraft
    public let digest: String
    public let status: GoogleProposalStatus
    public let source: String?

    public init(proposalId: String,
                operationId: String,
                agent: String? = nil,
                room: String,
                draft: GoogleProposalDraft,
                digest: String,
                status: GoogleProposalStatus = .awaitingOwner,
                source: String? = nil) {
        self.proposalId = proposalId
        self.operationId = operationId
        self.agent = agent
        self.room = room
        self.draft = draft
        self.digest = digest
        self.status = status
        self.source = source
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        let wireProposalId: String = try c.value("proposalId")
        guard GoogleProposalsContract.isValidProposalID(wireProposalId) else {
            throw ContractViolation.invalidValue
        }
        proposalId = wireProposalId
        let wireOperationId: String = try c.value("operationId")
        guard GoogleConnectionContract.isOperationID(wireOperationId) else {
            throw ContractViolation.invalidValue
        }
        operationId = wireOperationId
        source = try c.decodeIfPresent(String.self, forKey: Field("source"))
        agent = try c.decodeIfPresent(String.self, forKey: Field("agent"))
        if let wireRoom = try c.decodeIfPresent(String.self, forKey: Field("room")) {
            guard source == "work" || !wireRoom.isEmpty else { throw ContractViolation.invalidValue }
            room = wireRoom
        } else if source == "work" {
            room = ""
        } else {
            throw ContractViolation.missingField
        }
        draft = try c.value("draft")
        let wireDigest: String = try c.value("digest")
        guard GoogleProposalsContract.isValidDigest(wireDigest) else {
            throw ContractViolation.invalidValue
        }
        digest = wireDigest
        status = try c.value("status")
    }
}

/// `GET /api/connections/google/proposals` response envelope.
public struct GoogleProposalsResponse: Equatable, Sendable, Decodable {
    public let proposals: [GoogleWriteProposal]

    public init(proposals: [GoogleWriteProposal]) {
        self.proposals = proposals
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        let decoded: [GoogleWriteProposal] = try c.value("proposals")
        guard decoded.count <= GoogleProposalsContract.maximumProposals else {
            throw ContractViolation.invalidValue
        }
        var seen = Set<String>()
        proposals = decoded.filter { seen.insert($0.proposalId).inserted }
    }
}

/// Exact single-key JSON request body `{"digest":"<64-hex>"}` for
/// `/delivered`, `/approve`, and `/decline`.
public struct GoogleProposalDigestRequest: Encodable, Equatable, Sendable {
    public let digest: String

    public init(digest: String) throws {
        guard GoogleProposalsContract.isValidDigest(digest) else {
            throw GoogleProposalsFailure.invalidDigest
        }
        self.digest = digest
    }
}

/// Response receipt from `/delivered`, `/approve`, and `/decline`.
public struct GoogleProposalReceipt: Equatable, Hashable, Sendable, Decodable {
    public let proposalId: String
    public let digest: String
    public let status: GoogleProposalStatus

    public init(proposalId: String, digest: String, status: GoogleProposalStatus) {
        self.proposalId = proposalId
        self.digest = digest
        self.status = status
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        let wireProposalId: String = try c.value("proposalId")
        let wireDigest: String = try c.value("digest")
        guard GoogleProposalsContract.isValidProposalID(wireProposalId),
              GoogleProposalsContract.isValidDigest(wireDigest) else {
            throw ContractViolation.invalidValue
        }
        proposalId = wireProposalId
        digest = wireDigest
        status = try c.value("status")
    }
}

public enum GoogleProposalsFailure: Error, Equatable, Sendable {
    case invalidProposalID
    case invalidDigest
    case invalidRequest
    case invalidResponse
    case conflict(statusCode: Int, reason: String?)
    case unauthenticated
    case unavailable
    case cancelled
}

public enum GoogleProposalDecision: String, Equatable, Hashable, Sendable {
    case approve
    case decline
}

public enum GoogleProposalDeliveryOutcome: Equatable, Sendable {
    case delivered(GoogleProposalReceipt)
    case alreadyDelivered
    case conflict(statusCode: Int, reason: String?)
    case proposalNotFound
    case cancelled
    case failed(GoogleProposalsFailure)
}

public enum GoogleProposalDecisionOutcome: Equatable, Sendable {
    case confirmed(GoogleProposalReceipt)
    case declined(GoogleProposalReceipt)
    case conflict(statusCode: Int, reason: String?)
    case alreadyInFlight
    case proposalNotFound
    case cancelled
    case failed(GoogleProposalsFailure)
}

public enum GoogleProposalResolution: Equatable, Hashable, Sendable {
    case confirmed
    case declined
    case conflict(statusCode: Int, reason: String?)
}

@MainActor public protocol GoogleProposalsAPI: AnyObject {
    func googleProposals(isCurrent: @escaping NativeDispatchGate) async throws -> GoogleProposalsResponse
    func markGoogleProposalDelivered(proposalId: String,
                                     digest: String,
                                     isCurrent: @escaping NativeDispatchGate) async throws -> GoogleProposalReceipt
    func approveGoogleProposal(proposalId: String,
                               digest: String,
                               isCurrent: @escaping NativeDispatchGate) async throws -> GoogleProposalReceipt
    func declineGoogleProposal(proposalId: String,
                               digest: String,
                               isCurrent: @escaping NativeDispatchGate) async throws -> GoogleProposalReceipt
}

extension NativeDomainClient: GoogleProposalsAPI {
    public func googleProposals(
        isCurrent: @escaping NativeDispatchGate = { true }
    ) async throws -> GoogleProposalsResponse {
        let result = try await googleProposalsHTTP(url: GoogleProposalsContract.baseURL,
                                                   method: "GET",
                                                   body: nil,
                                                   isCurrent: isCurrent)
        switch result.status {
        case 200:
            do { return try NativeAPI.decode(GoogleProposalsResponse.self, from: result.body) }
            catch { throw GoogleProposalsFailure.invalidResponse }
        case 401:
            throw GoogleProposalsFailure.unauthenticated
        case 400, 422:
            throw GoogleProposalsFailure.invalidRequest
        default:
            throw GoogleProposalsFailure.unavailable
        }
    }

    public func markGoogleProposalDelivered(
        proposalId: String,
        digest: String,
        isCurrent: @escaping NativeDispatchGate = { true }
    ) async throws -> GoogleProposalReceipt {
        try await postGoogleProposalAction(proposalId: proposalId,
                                           digest: digest,
                                           action: .delivered,
                                           expectedStatus: .delivered,
                                           isCurrent: isCurrent)
    }

    public func approveGoogleProposal(
        proposalId: String,
        digest: String,
        isCurrent: @escaping NativeDispatchGate = { true }
    ) async throws -> GoogleProposalReceipt {
        try await postGoogleProposalAction(proposalId: proposalId,
                                           digest: digest,
                                           action: .approve,
                                           expectedStatus: .confirmed,
                                           isCurrent: isCurrent)
    }

    public func declineGoogleProposal(
        proposalId: String,
        digest: String,
        isCurrent: @escaping NativeDispatchGate = { true }
    ) async throws -> GoogleProposalReceipt {
        try await postGoogleProposalAction(proposalId: proposalId,
                                           digest: digest,
                                           action: .decline,
                                           expectedStatus: .declined,
                                           isCurrent: isCurrent)
    }

    private func postGoogleProposalAction(
        proposalId: String,
        digest: String,
        action: GoogleProposalsContract.Action,
        expectedStatus: GoogleProposalStatus,
        isCurrent: @escaping NativeDispatchGate
    ) async throws -> GoogleProposalReceipt {
        let url = try GoogleProposalsContract.actionURL(proposalId: proposalId, action: action)
        let payload = try GoogleProposalDigestRequest(digest: digest)
        let body: Data
        do { body = try JSONEncoder().encode(payload) }
        catch { throw GoogleProposalsFailure.invalidRequest }
        let result = try await googleProposalsHTTP(url: url, method: "POST", body: body, isCurrent: isCurrent)
        switch result.status {
        case 200:
            let receipt: GoogleProposalReceipt
            do { receipt = try NativeAPI.decode(GoogleProposalReceipt.self, from: result.body) }
            catch { throw GoogleProposalsFailure.invalidResponse }
            guard receipt.proposalId == proposalId,
                  receipt.digest == digest,
                  receipt.status == expectedStatus else {
                throw GoogleProposalsFailure.invalidResponse
            }
            return receipt
        case 404, 409:
            throw GoogleProposalsFailure.conflict(
                statusCode: result.status,
                reason: Self.extractConflictReason(from: result.body)
            )
        case 401:
            throw GoogleProposalsFailure.unauthenticated
        case 400, 422:
            throw GoogleProposalsFailure.invalidRequest
        default:
            throw GoogleProposalsFailure.unavailable
        }
    }

    private static func extractConflictReason(from body: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return nil
        }
        for key in ["reason", "code", "error", "status"] {
            if let value = object[key] as? String,
               (1...64).contains(value.utf8.count),
               value.range(of: #"\A[A-Za-z0-9_.:-]{1,64}\z"#, options: .regularExpression) != nil {
                return value
            }
        }
        return nil
    }
}

/// Account-fenced store for pending Gmail / Google Calendar write proposals,
/// with room filtering, idempotent per-`(proposalId, digest)` delivery receipts,
/// per-proposal in-flight approve/decline deduplication, and clean 404/409
/// conflict handling.
@available(macOS 14.0, *)
@MainActor @Observable
public final class GoogleProposalsStore {
    private struct DeliveryKey: Hashable, Sendable {
        let proposalId: String
        let digest: String
    }

    public private(set) var activeAccountID: String?
    public private(set) var accountGeneration: UInt64 = 0
    public private(set) var proposals: [GoogleWriteProposal] = []
    public private(set) var inFlightDecisions: [String: GoogleProposalDecision] = [:]
    public private(set) var resolvedProposals: [String: GoogleProposalResolution] = [:]
    public private(set) var isLoading = false
    public private(set) var lastError: GoogleProposalsFailure?

    @ObservationIgnored private let client: any GoogleProposalsAPI
    @ObservationIgnored private var refreshSequence: UInt64 = 0
    @ObservationIgnored private var deliveredKeys: Set<DeliveryKey> = []
    @ObservationIgnored private var inFlightDeliveries: Set<DeliveryKey> = []

    public init(client: any GoogleProposalsAPI) {
        self.client = client
    }

    /// Switches account scope; any account change wipes all proposal state and
    /// advances `accountGeneration` so late responses are discarded.
    public func bindAccount(_ accountID: String?) {
        guard let accountID, !accountID.isEmpty else {
            reset()
            return
        }
        guard activeAccountID != accountID else { return }
        reset()
        activeAccountID = accountID
    }

    /// Full wipe on sign-out, account switch, or account deletion.
    public func reset() {
        accountGeneration &+= 1
        refreshSequence &+= 1
        activeAccountID = nil
        proposals = []
        inFlightDecisions = [:]
        resolvedProposals = [:]
        deliveredKeys = []
        inFlightDeliveries = []
        isLoading = false
        lastError = nil
    }

    /// Returns proposals scoped to a specific canonical room ID, preserving server order.
    public func proposals(forRoom roomID: String) -> [GoogleWriteProposal] {
        guard !roomID.isEmpty else { return [] }
        return proposals.filter { $0.room == roomID }
    }

    /// True when a delivery receipt has already been recorded for this proposal's current digest.
    public func isDelivered(proposalId: String) -> Bool {
        guard let proposal = proposals.first(where: { $0.proposalId == proposalId }) else { return false }
        return deliveredKeys.contains(DeliveryKey(proposalId: proposal.proposalId, digest: proposal.digest))
    }

    /// Refreshes pending proposals from `GET /api/connections/google/proposals`.
    @discardableResult
    public func refresh() async -> [GoogleWriteProposal]? {
        let generation = accountGeneration
        refreshSequence &+= 1
        let sequence = refreshSequence
        isLoading = true
        lastError = nil
        let gate = dispatchGate(generation: generation)
        do {
            let response = try await client.googleProposals(isCurrent: gate)
            guard accountGeneration == generation, refreshSequence == sequence else { return nil }
            proposals = response.proposals
            isLoading = false
            return response.proposals
        } catch {
            guard accountGeneration == generation, refreshSequence == sequence else { return nil }
            isLoading = false
            lastError = Self.classify(error)
            return nil
        }
    }

    /// Idempotently marks a proposal as delivered at most once per `(proposalId, digest)`.
    @discardableResult
    public func markDelivered(proposalId: String) async -> GoogleProposalDeliveryOutcome {
        guard let proposal = proposals.first(where: { $0.proposalId == proposalId }) else {
            return .proposalNotFound
        }
        let key = DeliveryKey(proposalId: proposal.proposalId, digest: proposal.digest)
        if deliveredKeys.contains(key) || inFlightDeliveries.contains(key) {
            return .alreadyDelivered
        }
        let generation = accountGeneration
        inFlightDeliveries.insert(key)
        let gate = dispatchGate(generation: generation)
        do {
            let receipt = try await client.markGoogleProposalDelivered(
                proposalId: proposal.proposalId,
                digest: proposal.digest,
                isCurrent: gate
            )
            guard accountGeneration == generation else { return .cancelled }
            inFlightDeliveries.remove(key)
            deliveredKeys.insert(key)
            return .delivered(receipt)
        } catch {
            guard accountGeneration == generation else { return .cancelled }
            inFlightDeliveries.remove(key)
            let failure = Self.classify(error)
            if case let .conflict(statusCode, reason) = failure {
                deliveredKeys.insert(key)
                proposals.removeAll { $0.proposalId == proposal.proposalId }
                resolvedProposals[proposal.proposalId] = .conflict(statusCode: statusCode, reason: reason)
                return .conflict(statusCode: statusCode, reason: reason)
            }
            if failure == .cancelled { return .cancelled }
            return .failed(failure)
        }
    }

    /// Marks every currently visible proposal for `roomID` as delivered (idempotently).
    public func markDeliveredForRoom(_ roomID: String) async {
        let targets = proposals(forRoom: roomID)
        for proposal in targets {
            _ = await markDelivered(proposalId: proposal.proposalId)
        }
    }

    /// Approves `proposalId` with its exact digest, deduplicated per proposal while in flight.
    @discardableResult
    public func approve(proposalId: String) async -> GoogleProposalDecisionOutcome {
        await decide(proposalId: proposalId, decision: .approve)
    }

    /// Declines `proposalId` with its exact digest, deduplicated per proposal while in flight.
    @discardableResult
    public func decline(proposalId: String) async -> GoogleProposalDecisionOutcome {
        await decide(proposalId: proposalId, decision: .decline)
    }

    private func decide(proposalId: String,
                        decision: GoogleProposalDecision) async -> GoogleProposalDecisionOutcome {
        if inFlightDecisions[proposalId] != nil {
            return .alreadyInFlight
        }
        guard let proposal = proposals.first(where: { $0.proposalId == proposalId }) else {
            return .proposalNotFound
        }
        let generation = accountGeneration
        inFlightDecisions[proposalId] = decision
        lastError = nil
        let gate = dispatchGate(generation: generation)
        do {
            let receipt: GoogleProposalReceipt
            switch decision {
            case .approve:
                receipt = try await client.approveGoogleProposal(proposalId: proposal.proposalId,
                                                                 digest: proposal.digest,
                                                                 isCurrent: gate)
            case .decline:
                receipt = try await client.declineGoogleProposal(proposalId: proposal.proposalId,
                                                                 digest: proposal.digest,
                                                                 isCurrent: gate)
            }
            guard accountGeneration == generation else { return .cancelled }
            inFlightDecisions.removeValue(forKey: proposalId)
            proposals.removeAll { $0.proposalId == proposalId }
            switch decision {
            case .approve:
                resolvedProposals[proposalId] = .confirmed
                return .confirmed(receipt)
            case .decline:
                resolvedProposals[proposalId] = .declined
                return .declined(receipt)
            }
        } catch {
            guard accountGeneration == generation else { return .cancelled }
            inFlightDecisions.removeValue(forKey: proposalId)
            let failure = Self.classify(error)
            if case let .conflict(statusCode, reason) = failure {
                proposals.removeAll { $0.proposalId == proposalId }
                resolvedProposals[proposalId] = .conflict(statusCode: statusCode, reason: reason)
                return .conflict(statusCode: statusCode, reason: reason)
            }
            if failure == .cancelled { return .cancelled }
            lastError = failure
            return .failed(failure)
        }
    }

    private func dispatchGate(generation: UInt64) -> NativeDispatchGate {
        { [weak self] in
            guard let self else { return false }
            return self.accountGeneration == generation
        }
    }

    private static func classify(_ error: any Error) -> GoogleProposalsFailure {
        if let failure = error as? GoogleProposalsFailure { return failure }
        if error is NativeDispatchBlocked || error is CancellationError { return .cancelled }
        if let domain = error as? NativeDomainClientFailure {
            switch domain {
            case .cancelled: return .cancelled
            case .invalidRequest: return .invalidRequest
            case .invalidResponse, .responseTooLarge, .redirectRefused: return .invalidResponse
            case .authenticationRefused: return .unauthenticated
            case .transportUnavailable, .http, .assistantName: return .unavailable
            }
        }
        return .unavailable
    }
}
