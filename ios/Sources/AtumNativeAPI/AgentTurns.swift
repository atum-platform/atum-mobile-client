import Foundation

/// Frozen contract c. All correlations are display-only, never turn authority.
public enum AgentTurns {
    private static let agentForbidden: Set<String> = ["leaseToken", "accessToken", "token", "credential"]
    public static func answer(_ data: Data) throws -> AgentAnswer {
        try NativeAPI.decode(AgentAnswer.self, from: data, forbidden: agentForbidden)
    }
    public static func notice(_ data: Data) throws -> AgentStatusNotice {
        try NativeAPI.decode(AgentStatusNotice.self, from: data, forbidden: agentForbidden.union(["io.atum.result"]))
    }
}

private struct RichReplyRelation: Decodable {
    struct Reply: Decodable {
        let eventID: MatrixEventID
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self); try c.closed(["event_id"])
            eventID = try c.value("event_id")
        }
    }
    let reply: Reply
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self); try c.closed(["m.in_reply_to"])
        reply = try c.value("m.in_reply_to")
    }
}

public struct AgentAnswer: Decodable, Equatable, Sendable {
    public struct Result: Decodable, Equatable, Sendable {
        public enum ProposedStatus: String, Decodable, Sendable {
            case stopped, failed, deadline, unfunded
            case couldntConfirm = "couldnt_confirm", trialExpired = "trial_expired", queueFull = "queue_full", memoryNotSaved = "memory_not_saved"
            case couldntVerifyMac = "couldnt_verify_mac", resumingOnDevice = "resuming_on_device", attachmentUnsupported = "attachment_unsupported"
            case threadUnsupported = "thread_unsupported", savedToDrive = "saved_to_drive", savedAsCopy = "saved_as_copy", saveUnconfirmed = "save_unconfirmed"
        }
        public let invocation: NativeID
        public let transaction: String
        /// Proposed/unshipped. M1 never requires or infers authority from this.
        public let status: ProposedStatus?
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self); try c.closed(["invocation", "transaction", "status"])
            invocation = try c.value("invocation")
            transaction = try c.string("transaction", minimum: 1, maximum: 255, pattern: "[!-~]+")
            status = try c.optional("status")
        }
    }
    public let body: String
    public let replyTo: MatrixEventID
    public let result: Result
    public let localTurn: NativeID?
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        guard try c.value("msgtype", as: String.self) == "m.text" else { throw ContractViolation.invalidValue }
        body = try c.string("body", minimum: 1, maximum: 65_536)
        replyTo = try c.value("m.relates_to", as: RichReplyRelation.self).reply.eventID
        result = try c.value("io.atum.result"); localTurn = try c.optional("io.atum.turn")
        if let localTurn {
            _ = try checkedString(localTurn.rawValue, minimum: 36, maximum: 36, pattern: "[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}")
        }
    }
}
public struct AgentStatusNotice: Decodable, Equatable, Sendable {
    public let body: String
    public let replyTo: MatrixEventID
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        guard try c.value("msgtype", as: String.self) == "m.notice" else { throw ContractViolation.invalidValue }
        body = try c.string("body", minimum: 1, maximum: 1000)
        replyTo = try c.value("m.relates_to", as: RichReplyRelation.self).reply.eventID
    }
}
