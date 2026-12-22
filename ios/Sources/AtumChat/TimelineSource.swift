import Foundation

public protocol ChatTimelineSource: AnyObject, Sendable {
    var outputs: AsyncStream<ChatTimelineOutput> { get }
    func start() async
    func stop() async
    func send(text: String, replyTo eventID: String?) async throws
    func send(text: String, replyTo eventID: String?, mentions: OutgoingMentions) async throws
    func send(attachment: OutgoingChatAttachment, caption: String?, replyTo eventID: String?) async throws
    func edit(_ item: ChatEventRef, text: String) async throws
    func redact(_ item: ChatEventRef) async throws
    func toggleReaction(_ item: ChatEventRef, key: String) async throws
    func isSendQueueEnabled() async -> Bool
    func enableSendQueue() async
    func retrySend(_ item: ChatEventRef) async throws
    func abortSend(_ item: ChatEventRef) async throws
    func paginateBackwards(numEvents: UInt16) async throws -> Bool
    func markOutputBoundary(_ id: UUID) async -> Bool
    func sendReceipt(_ receipt: ChatReceipt) async throws
    func fetchReplyDetails(eventID: String) async
}

public enum ChatTimelineMediaError: Error, Equatable, Sendable {
    case unsupported
}

public extension ChatTimelineSource {
    func markOutputBoundary(_ id: UUID) async -> Bool { false }

    func send(text: String, replyTo eventID: String?, mentions _: OutgoingMentions) async throws {
        try await send(text: text, replyTo: eventID)
    }

    func send(attachment _: OutgoingChatAttachment, caption _: String?, replyTo _: String?) async throws {
        throw ChatTimelineMediaError.unsupported
    }
}

public enum ChatTimelineOutput: Equatable, Sendable {
    case batch(ChatTimelineBatch)
    case typing(userIDs: [String])
    case pagination(PaginationState)
    case outputBoundary(UUID)
}

public struct ChatTimelineBatch: Equatable, Sendable {
    public var diffs: [ChatDiff]
    public var replyDetails: [String: ChatReplyDetails]
    public var echoAliases: [String: String]

    public init(diffs: [ChatDiff], replyDetails: [String: ChatReplyDetails] = [:],
                echoAliases: [String: String] = [:]) {
        self.diffs = diffs
        self.replyDetails = replyDetails
        self.echoAliases = echoAliases
    }
}

public enum ChatReceipt: Equatable, Hashable, Sendable {
    case readPublic
    case readPrivate
    case readMain(eventID: String, isPrivate: Bool)
    case fullyRead(eventID: String)
}
