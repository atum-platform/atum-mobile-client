import Foundation

/// Row actions passed to row views as one stable value.
public struct ChatActions: Sendable {
    public var retrySend: @MainActor @Sendable (_ itemID: String) -> Void
    public var deleteSend: @MainActor @Sendable (_ itemID: String) -> Void
    public var copy: @MainActor @Sendable (_ itemID: String) -> Void
    public var reply: @MainActor @Sendable (_ itemID: String) -> Void
    public var toggleReaction: @MainActor @Sendable (_ itemID: String, _ key: String) -> Void
    public var openLink: @MainActor @Sendable (_ url: String) -> Void
    public var delete: @MainActor @Sendable (_ itemID: String) -> Void
    public var edit: @MainActor @Sendable (_ itemID: String) -> Void
    public var report: @MainActor @Sendable (_ itemID: String, _ reason: String?) async -> Bool
    public var sendBotReply: @MainActor @Sendable (_ text: String) -> Void

    public init(retrySend: @escaping @MainActor @Sendable (String) -> Void = { _ in },
                deleteSend: @escaping @MainActor @Sendable (String) -> Void = { _ in },
                copy: @escaping @MainActor @Sendable (String) -> Void = { _ in },
                reply: @escaping @MainActor @Sendable (String) -> Void = { _ in },
                toggleReaction: @escaping @MainActor @Sendable (String, String) -> Void = { _, _ in },
                openLink: @escaping @MainActor @Sendable (String) -> Void = { _ in },
                delete: @escaping @MainActor @Sendable (String) -> Void = { _ in },
                edit: @escaping @MainActor @Sendable (String) -> Void = { _ in },
                report: @escaping @MainActor @Sendable (String, String?) async -> Bool = { _, _ in false },
                sendBotReply: @escaping @MainActor @Sendable (String) -> Void = { _ in }) {
        self.retrySend = retrySend
        self.deleteSend = deleteSend
        self.copy = copy
        self.reply = reply
        self.toggleReaction = toggleReaction
        self.openLink = openLink
        self.delete = delete
        self.edit = edit
        self.report = report
        self.sendBotReply = sendBotReply
    }

    public static let none = ChatActions()
}

public enum PaginationState: Equatable, Hashable, Sendable {
    case idle(hitTimelineStart: Bool)
    case paginating
}

public struct ScrollRequest: Equatable, Hashable, Sendable {
    public var sequence: UInt64
    public var command: FollowCommand

    public init(sequence: UInt64, command: FollowCommand) {
        self.sequence = sequence
        self.command = command
    }

    public static let initial = ScrollRequest(sequence: 0, command: .none)
}

@MainActor
public protocol ConversationStore: AnyObject {
    var roomID: String { get }
    var kind: RoomKind { get }
    var ownUserID: String { get }
    var title: String { get }
    var snapshot: Snapshot { get }
    var follow: FollowPolicy { get }
    var scrollRequest: ScrollRequest { get }
    var typingNames: [String] { get }
    var pagination: PaginationState { get }
    var draft: String { get set }
    var replyTarget: String? { get set }
    var editTarget: String? { get }
    var actions: ChatActions { get }
    var bottomVisible: Bool { get set }
    func handle(_ input: FollowInput)
    func send()
    func beginEdit(_ itemID: String)
    func cancelEdit()
    func cancelReply()
    func parsedBody(for row: ChatRow) -> AttributedString?
}
