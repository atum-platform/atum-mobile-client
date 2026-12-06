import Foundation

/// Keep one activation in the app process through session restoration.
public struct WidgetActivationStore: Sendable {
    public enum Destination: Equatable, Sendable {
        case route(WidgetRoute)
        case askAtum
    }

    public struct Activation: Equatable, Sendable {
        public let id: UUID
        public let generation: String
        public let destination: Destination
        public let createdAt: Date
    }

    public static let lifetime: TimeInterval = 30
    public static let maximumAge: TimeInterval = 120

    private struct Pending: Sendable {
        let id = UUID()
        let destination: Destination
        let createdAt: Date
        var generation: String?
        var readyAt: Date?
    }

    private var pending: Pending?

    public init() {}

    /// Pass the current generation on warm entry. A newer action supersedes the old one.
    public mutating func hold(_ destination: Destination, generation: String? = nil, at date: Date = Date()) {
        pending = Pending(destination: destination, createdAt: date, generation: generation)
    }

    /// Call when the session becomes ready, even if the scene cannot consume yet.
    public mutating func sessionReady(generation: String, at date: Date = Date()) {
        guard var pending, WidgetSnapshot.isGeneration(generation) else { return }
        guard date.timeIntervalSince(pending.createdAt) <= Self.maximumAge,
              pending.generation == nil || pending.generation == generation else {
            discard()
            return
        }
        pending.generation = generation
        if pending.readyAt == nil { pending.readyAt = date }
        self.pending = pending
    }

    /// Consume for the ready generation once. While booting pass nil, and on confirmed sign-out call discard().
    public mutating func bind(to generation: String?, now: Date = Date()) -> Activation? {
        guard let pending else { return nil }
        guard now.timeIntervalSince(pending.createdAt) <= Self.maximumAge else {
            discard()
            return nil
        }
        guard let generation, WidgetSnapshot.isGeneration(generation) else { return nil }
        sessionReady(generation: generation, at: now)
        guard let pending = self.pending, let readyAt = pending.readyAt else { return nil }
        discard()
        guard now.timeIntervalSince(readyAt) <= Self.lifetime else { return nil }
        return Activation(id: pending.id, generation: generation, destination: pending.destination, createdAt: pending.createdAt)
    }

    public mutating func discard() { pending = nil }
}
