/// Serializes app microphone use from the first permission request through
/// audio-session teardown. Each acquisition has its own identity.
@MainActor
public final class MicrophoneLease {
    public static let shared = MicrophoneLease()

    public final class Token {
        fileprivate init() {}
    }

    private weak var holder: Token?

    public init() {}

    public func acquire() -> Token? {
        guard holder == nil else { return nil }
        let token = Token()
        holder = token
        return token
    }

    public func release(_ token: Token, teardown: () -> Void = {}) {
        guard holder === token else { return }
        teardown()
        holder = nil
    }
}
