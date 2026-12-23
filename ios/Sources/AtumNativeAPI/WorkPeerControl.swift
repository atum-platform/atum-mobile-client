import AtumChat

/// What controlling Work on one Mac is waiting for, in the copy lock's own
/// states. Three of them must never stand in for each other: access that was
/// confirmed removed, a session that ran out, and a check nobody could answer
/// right now.
public enum WorkPeerControlState: Equatable, Sendable, CaseIterable {
    case pairing, reconnecting, sessionExpired, accessRevoked, updateRequired, temporarilyUnavailable

    /// The state an error proves, or nil for one the lock has no words for
    /// (a company-only Mac, a Mac that is off, a rate limit, ...).
    public init?(_ error: WorkMobileSyncError) {
        switch error {
        case .server(.unauthenticated):
            self = .sessionExpired
        case .server(.targetUnknown), .server(.bindingRevoked):
            self = .accessRevoked
        case .peerUpdateRequired:
            self = .updateRequired
        case .server(.unavailable), .server(.signerUnavailable), .transportUnavailable:
            self = .temporarilyUnavailable
        default:
            return nil
        }
    }

    /// The short status on the Mac's pill.
    public var badge: MultiMacCopy.Key {
        switch self {
        case .pairing: .controlPairing
        case .reconnecting: .controlReconnecting
        case .sessionExpired: .controlSessionExpired
        case .accessRevoked: .controlAccessRevoked
        case .updateRequired: .controlUpdateRequired
        case .temporarilyUnavailable: .controlTemporarilyUnavailable
        }
    }

    /// The card's title, or the one line under the spinner. Where the lock has
    /// no title without a name, the short status stands in.
    public func title(named: Bool) -> MultiMacCopy.Key {
        switch self {
        case .pairing: named ? .controlPairingDetail : .controlPairingDetailUnnamed
        case .reconnecting: named ? .controlReconnectingDetail : .controlReconnectingDetailUnnamed
        case .sessionExpired: named ? .controlSessionExpiredTitle : .controlSessionExpiredTitleUnnamed
        case .accessRevoked: named ? .controlAccessRevokedTitle : .controlAccessRevokedTitleUnnamed
        case .updateRequired: named ? .controlUpdateRequiredTitle : .controlUpdateRequired
        case .temporarilyUnavailable: named ? .controlTemporarilyUnavailableTitle : .controlTemporarilyUnavailable
        }
    }

    public func body(named: Bool) -> MultiMacCopy.Key? {
        switch self {
        case .pairing, .reconnecting: nil
        case .sessionExpired: .controlSessionExpiredBody
        case .accessRevoked: .controlAccessRevokedBody
        case .updateRequired: named ? .controlUpdateRequiredBody : .controlUpdateRequiredBodyUnnamed
        case .temporarilyUnavailable: .controlTemporarilyUnavailableBody
        }
    }

    /// The one button the lock gives this state. Removed access and an old
    /// version are settled on the Mac, so they offer none.
    public var action: MultiMacCopy.Key? {
        switch self {
        case .sessionExpired: .controlReconnectAction
        case .temporarilyUnavailable: .controlTryAgainAction
        case .pairing, .reconnecting, .accessRevoked, .updateRequired: nil
        }
    }
}
