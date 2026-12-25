import Foundation

/// The app shell's single seam onto `AssistantReachabilityStore`
/// (`REQ-AGENT-DEFAULT-REACHABILITY-01` W4 `M3b`).
///
/// The store is bound lazily, when an owner opens one of their own
/// assistants' settings (or a person card asks about blocks), and the
/// binder keeps the three account rules in one place:
/// - a different owner or assistant wipes every snapshot (`store.bind`);
/// - the same owner and assistant over a renewed domain client keeps the
///   snapshots but retires every in-flight read (`store.setAPI`);
/// - sign-out, revocation, or an owner change seen on a client swap tears
///   the store down (`store.signOut`) so nothing leaks across accounts.
@available(macOS 14.0, *)
@MainActor
public final class AssistantReachabilityBinder {
    public typealias Client = any AssistantReachabilityAPI & AnyObject

    public let store: AssistantReachabilityStore
    private var clientID: ObjectIdentifier?

    public init(store: AssistantReachabilityStore? = nil) {
        self.store = store ?? AssistantReachabilityStore()
    }

    /// Bound to exactly this owner and assistant over this client.
    public func isBound(owner: String, assistantID: NativeID, client: Client) -> Bool {
        store.owner == owner && store.assistantID == assistantID && clientID == ObjectIdentifier(client)
    }

    /// Binds the store to `(owner, assistantID)` over `client`. Missing input
    /// tears it down (fail closed). Returns whether the store is now bound.
    @discardableResult
    public func activate(owner: String?, assistantID: NativeID?, client: Client?) -> Bool {
        guard let owner, !owner.isEmpty, let assistantID, let client else {
            teardown()
            return false
        }
        let id = ObjectIdentifier(client)
        if store.owner != owner || store.assistantID != assistantID {
            store.bind(owner: owner, assistantID: assistantID, api: client)
            clientID = id
        } else if clientID != id {
            store.setAPI(client)
            clientID = id
        }
        return true
    }

    /// The signed-in account or its domain client changed. Another owner (or
    /// none) wipes the store; the same owner on a new client keeps snapshots
    /// and retires in-flight reads.
    public func accountChanged(owner: String?, client: Client?) {
        guard let bound = store.owner else {
            clientID = nil
            return
        }
        guard let owner, owner == bound, let client else {
            teardown()
            return
        }
        let id = ObjectIdentifier(client)
        if clientID != id {
            store.setAPI(client)
            clientID = id
        }
    }

    /// Sign-out, account deletion, revocation: every snapshot is gone and every
    /// late answer from the old binding is discarded.
    public func teardown() {
        store.signOut()
        store.setSafetyHandler(nil)
        clientID = nil
    }
}
