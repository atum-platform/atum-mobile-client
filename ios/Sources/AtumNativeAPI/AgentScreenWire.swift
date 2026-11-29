import Foundation

public struct AgentScreenScope: Equatable, Sendable {
    public let ownerPrincipal: NativeID
    public let ownerUserID: String
    public let deviceID: String
    public let roomID: String
    public let agentPrincipal: NativeID

    public init(ownerPrincipal: NativeID, ownerUserID: String, deviceID: String,
                roomID: String, agentPrincipal: NativeID) {
        self.ownerPrincipal = ownerPrincipal
        self.ownerUserID = ownerUserID
        self.deviceID = deviceID
        self.roomID = roomID
        self.agentPrincipal = agentPrincipal
    }
}

public enum AgentScreenMode: String, Codable, Sendable { case watch, control }

public struct AgentScreenStatus: Decodable, Equatable, Sendable {
    public enum Holder: String, Decodable, Sendable { case agent, human }

    public let running: Bool
    public let holder: Holder
    public let controlRevision: UInt64
    public let viewerHasControl: Bool

    var isValid: Bool {
        controlRevision <= AgentScreenWire.maxInteger && (holder == .human || !viewerHasControl)
    }
}

struct AgentScreenGrant: Decodable, Sendable {
    struct Binding: Decodable, Sendable {
        let ownerUserId: String
        let agentPrincipal: NativeID
        let computerId: NativeID
    }

    let ticket: String
    let sessionId: NativeID
    let mode: AgentScreenMode
    let binding: Binding
    let viewerDeviceId: String
    let issuedAt: UInt64
    let expiresAt: UInt64

    func matches(_ scope: AgentScreenScope, mode: AgentScreenMode, session: NativeID?,
                 computer: NativeID?) -> Bool {
        binding.ownerUserId == scope.ownerUserID && binding.agentPrincipal == scope.agentPrincipal
            && (computer == nil || binding.computerId == computer)
            && viewerDeviceId == scope.deviceID && self.mode == mode
            && (session == nil || sessionId == session)
            && AgentScreenWire.isToken(ticket)
    }

    func isUsable(at now: UInt64) -> Bool {
        issuedAt <= now && now < expiresAt && expiresAt <= AgentScreenWire.maxInteger
            && expiresAt - issuedAt <= 30_000
    }
}

struct AgentScreenOpenReply: Decodable {
    let viewer: AgentScreenGrant
    let status: AgentScreenStatus
}

struct AgentScreenReleaseReply: Decodable {
    struct Continuation: Decodable, Equatable, Sendable {
        let askEventId: String
        let roomId: String
        let transactionId: String
    }

    let released: Bool
    let status: AgentScreenStatus
    let continuation: Continuation?
}

enum AgentScreenRequest: Equatable {
    case status(session: NativeID?)
    case watch(session: NativeID?)
    case control(session: NativeID, revision: UInt64)
    case release(session: NativeID, revision: UInt64)
    case handback(session: NativeID, revision: UInt64, ask: String)
    case forceRelease(revision: UInt64)

    private struct Envelope: Encodable {
        var op: String
        let accessToken: String
        var ownerPrincipal: NativeID?
        var agentPrincipal: NativeID?
        var mode: AgentScreenMode?
        var sessionId: NativeID?
        var expectedControlRevision: UInt64?
        var askEventId: String?
        var ticket: String?
    }

    func encode(scope: AgentScreenScope, token: String) throws -> String {
        var envelope = Envelope(op: "status", accessToken: token, ownerPrincipal: scope.ownerPrincipal,
                                agentPrincipal: scope.agentPrincipal)
        switch self {
        case let .status(session):
            envelope.sessionId = session
        case let .watch(session):
            envelope.op = "open"
            envelope.mode = .watch
            envelope.sessionId = session
        case let .control(session, revision):
            envelope.op = "open"
            envelope.mode = .control
            envelope.sessionId = session
            envelope.expectedControlRevision = revision
        case let .release(session, revision):
            envelope.op = "release"
            envelope.sessionId = session
            envelope.expectedControlRevision = revision
        case let .handback(session, revision, ask):
            envelope.op = "handback"
            envelope.sessionId = session
            envelope.expectedControlRevision = revision
            envelope.askEventId = ask
        case let .forceRelease(revision):
            envelope.op = "force_release"
            envelope.expectedControlRevision = revision
        }
        return try Self.encode(envelope)
    }

    static func redeem(ticket: String, token: String) throws -> String {
        try encode(Envelope(op: "redeem", accessToken: token, ticket: ticket))
    }

    private static func encode(_ envelope: Envelope) throws -> String {
        guard (1...4096).contains(envelope.accessToken.utf16.count) else { throw AgentScreenFailure.forbidden }
        return try String(decoding: JSONEncoder().encode(envelope), as: UTF8.self)
    }
}

public enum AgentScreenFailure: String, Error, Decodable, Equatable, Sendable {
    case forbidden, unavailable, staleRevision = "stale_revision", invalidRequest = "invalid_request"
}

enum AgentScreenWire {
    static let maxInteger: UInt64 = 9_007_199_254_740_991

    private struct Refusal: Decodable { let error: AgentScreenFailure }

    static func decode<T: Decodable>(_ type: T.Type, text: String) throws -> T {
        let bytes = Data(text.utf8)
        guard bytes.count <= 8192 else { throw AgentScreenFailure.unavailable }
        let decoder = JSONDecoder()
        if let refusal = try? decoder.decode(Refusal.self, from: bytes) { throw refusal.error }
        guard let result = try? decoder.decode(type, from: bytes) else { throw AgentScreenFailure.unavailable }
        return result
    }

    static func isToken(_ value: String) -> Bool {
        value.utf8.count == 43 && value.utf8.allSatisfy { byte in
            (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
                || byte == 45 || byte == 95
        }
    }
}
