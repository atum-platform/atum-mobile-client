import Foundation

/// The same private Matrix room account-data record desktop writes.
public enum RoomLookSelection: Codable, Equatable, Sendable {
    public static let eventType = "io.atum.chat.look"

    case `default`
    case none
    case pack(String)

    /// A missing or future record displays the default without writing it back.
    public static func read(eventJSON: String?) -> Self {
        guard let data = eventJSON?.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .default
        }
        // Rust's raw room reader returns the event. The content-only form
        // also matches the homeserver's room account-data PUT body.
        if let type = object["type"] {
            guard type as? String == eventType, let content = object["content"],
                  let body = try? JSONSerialization.data(withJSONObject: content, options: .fragmentsAllowed)
            else { return .default }
            return (try? JSONDecoder().decode(Self.self, from: body)) ?? .default
        }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? .default
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["v", "background"])
        guard try c.value("v", as: Int.self) == 1 else { throw ContractViolation.invalidValue }
        let background = try c.nestedContainer(keyedBy: Field.self, forKey: Field("background"))
        switch try background.value("kind", as: String.self) {
        case "default":
            try background.closed(["kind"])
            self = .default
        case "none":
            try background.closed(["kind"])
            self = .none
        case "pack":
            try background.closed(["kind", "pack_id"])
            self = .pack(try validatedLookID(background.value("pack_id")))
        default:
            throw ContractViolation.invalidValue
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(1, forKey: Field("v"))
        var background = c.nestedContainer(keyedBy: Field.self, forKey: Field("background"))
        switch self {
        case .default:
            try background.encode("default", forKey: Field("kind"))
        case .none:
            try background.encode("none", forKey: Field("kind"))
        case .pack(let id):
            try background.encode("pack", forKey: Field("kind"))
            try background.encode(validatedLookID(id), forKey: Field("pack_id"))
        }
    }
}

/// The pinned SDK caches custom room account data but exposes callbacks
/// only for its built-in event types. Keep the open room in sync scope and
/// follow its cache for the lifetime of the observation.
@MainActor
public final class RoomLookObservation {
    private var roomID: String?
    private var task: Task<Void, Never>?

    public init() {}

    deinit { task?.cancel() }

    public func start(
        roomID: String,
        interval: Duration = .seconds(2),
        subscribe: @escaping @MainActor () async throws -> Void,
        release: @escaping @MainActor () -> Void,
        read: @escaping @MainActor () async throws -> String?,
        onChange: @escaping @MainActor (RoomLookSelection) -> Void
    ) {
        guard self.roomID != roomID else { return }
        stop()
        self.roomID = roomID
        let previous = task
        task = Task { @MainActor in
            // A rapid close/reopen of the same room must finish the old
            // remove before adding the subscription again.
            await previous?.value
            guard !Task.isCancelled else { return }
            defer { release() }
            do { try await subscribe() } catch { return }
            await Self.follow(interval: interval, read: read, onChange: onChange)
        }
    }

    public func stop() {
        roomID = nil
        task?.cancel()
    }

    private static func follow(
        interval: Duration = .seconds(2),
        read: @MainActor () async throws -> String?,
        onChange: @MainActor (RoomLookSelection) -> Void
    ) async {
        var previous: RoomLookSelection?
        while !Task.isCancelled {
            do {
                let value = RoomLookSelection.read(eventJSON: try await read())
                guard !Task.isCancelled else { return }
                if value != previous {
                    previous = value
                    onChange(value)
                }
            } catch is CancellationError {
                return
            } catch {
                // Keep the last selection if the local store is temporarily unreadable.
            }
            do { try await Task.sleep(for: interval) }
            catch { return }
        }
    }
}
