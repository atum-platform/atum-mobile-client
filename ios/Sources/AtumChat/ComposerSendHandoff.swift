import Foundation

/// Bridges the tap → transcript gap. The SDK queues sends in order, but
/// publication can precede the return from send, skip an echo entirely, or
/// replace one echo with a remote row before the next appears.
public struct ComposerSendHandoff: Sendable {
    private var pending = Set<UUID>()
    private var dispatched = [UUID]()
    private var seen = Set<String>()
    private var rawEvents = [UUID: String]()

    public init() {}

    public var isPending: Bool { !pending.isEmpty }

    /// Fence waits count as sending, but cannot consume an earlier echo.
    public mutating func began() -> UUID {
        let token = UUID()
        pending.insert(token)
        return token
    }

    /// Called just before each SDK send, including each file of a batch.
    public mutating func dispatch(_ token: UUID, rows: [ChatRow]) {
        guard pending.contains(token) else { return }
        if dispatched.isEmpty { seen = Self.localIDs(rows) }
        dispatched.append(token)
    }

    /// Voice notes use sendRaw. They have an exact event ID, no local echo.
    public mutating func sentRaw(eventID: String, rows: [ChatRow]) -> UUID {
        let token = began()
        rawEvents[token] = eventID
        observe(rows)
        return token
    }

    public mutating func observe(_ rows: [ChatRow]) {
        for (token, eventID) in rawEvents where rows.contains(where: { $0.item.eventID == eventID }) {
            finish(token)
        }
        guard !dispatched.isEmpty else { return }
        let fresh = Self.localIDs(rows).subtracting(seen)
        seen.formUnion(fresh)
        for token in dispatched.prefix(fresh.count) { finish(token) }
    }

    public func contains(_ token: UUID) -> Bool { pending.contains(token) }

    /// A refusal, timeout or late completion can release only its own send.
    public mutating func finish(_ token: UUID) {
        guard pending.remove(token) != nil else { return }
        rawEvents[token] = nil
        dispatched.removeAll { $0 == token }
        if dispatched.isEmpty { seen.removeAll() }
    }

    private static func localIDs(_ rows: [ChatRow]) -> Set<String> {
        Set(rows.lazy.filter {
            $0.item.isOwn && $0.item.isLocalEcho && $0.item.kind.isEventContent
                && !$0.id.hasPrefix(ConversationCore.heldRowPrefix)
        }.map(\.id))
    }
}
