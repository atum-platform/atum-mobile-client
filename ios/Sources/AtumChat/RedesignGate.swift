import Foundation

/// The redesign's features (plan `docs/plans/2026-12-12-ios-redesign-plan.md`,
/// A1). Each one is drawn, routed, badged or mutated only where
/// `RedesignGate.availability` says it is available.
public enum RedesignFeature: String, CaseIterable, Sendable {
    /// RD-2: the root bar's destinations show their name under the icon,
    /// icon-only below `RootBarLayout.compactWidth`.
    case labelledBar
    /// RD-3: the voice capture mark alone on the bar's trailing edge, as the
    /// system's prominent tab (`VoiceMarkPlacement.trailing`) where the OS
    /// draws that role, with its hold-to-pick destination list and its
    /// waiting / upload badge. Elsewhere today's hero carries the same hold
    /// and badge.
    case floatingMark
    /// RD-4: the root bar's bottom status accessory showing voice capture
    /// transfer state, personal space only.
    case statusAccessory
    /// RD-5: the avatar space switch that re-scopes the root bar between
    /// personal and confirmed company spaces.
    case spaceSwitch
    /// RD-7: the Personal Work destination (T3 Code mobile graft). Strictly
    /// gated by server-negotiated `work_relay` contract v1 + entitlement and
    /// personal space only (A3: never drawn alongside the legacy Team Space tab).
    case work

    /// Which server contract the feature needs before it can turn on.
    public var contract: RedesignContract {
        switch self {
        case .labelledBar, .floatingMark, .statusAccessory, .spaceSwitch: .clientOnly
        // P-1: requires server-negotiated `work_relay` contract v1 + entitlement.
        case .work: .server(supported: [1])
        }
    }

    /// The spaces in which the feature may appear. Company Work waits on
    /// P-4 and RD-5.
    public var spaces: Set<RedesignSpace> {
        switch self {
        case .labelledBar, .spaceSwitch: [.personal, .company]
        // A10: a company space offers no way to record until OC-1 settles,
        // and RD-4 personal capture status stays scoped to personal space.
        case .floatingMark, .statusAccessory, .work: [.personal]
        }
    }
}

/// What the server must have negotiated for a feature.
public enum RedesignContract: Equatable, Sendable {
    /// Presentation only: nothing on the server is read or changed.
    case clientOnly
    /// The negotiated version must be one this client implements.
    case server(supported: Set<Int>)
}

/// The space the shell is showing (A8). RD-5 introduces the switch; until
/// then the root bar is the personal one.
public enum RedesignSpace: Hashable, Sendable {
    case personal
    case company
}

/// One input as the shell knows it. Only `.yes` counts: a fact the shell
/// does not know, or knew too long ago, is off.
public enum RedesignFact: Equatable, Sendable {
    case yes
    case no
    case unknown
    case stale
}

/// Why a feature is off, in the order the conditions are checked.
public enum RedesignOffReason: Equatable, Sendable {
    /// (1) Not implemented and switched live in this release build.
    case notInThisBuild
    /// (2) The server negotiated no contract version this client implements.
    case contract
    /// (3) The current account is not (known to be) eligible.
    case account
    /// (3) The current space is unknown or not one the feature appears in.
    case space
    /// (4) The rollout entitlement does not (known to) allow it.
    case entitlement
}

public enum RedesignAvailability: Equatable, Sendable {
    case available
    case off(RedesignOffReason)

    public var isAvailable: Bool { self == .available }
}

/// A1: the one availability check for every redesign feature, modelled on
/// `TeamSpaceBetaGate`. A feature is available only when all four hold:
/// (1) it is in this build's compiled-in list, (2) the client supports the
/// contract version the server negotiated, (3) the current account and space
/// are eligible, (4) the rollout entitlement allows it. Anything unknown,
/// missing, stale or undecodable is off. The gate is presentation only; the
/// platform still authorizes every server action.
public struct RedesignGate: Equatable, Sendable {
    /// The features implemented and available in this release build (T2 + RD-7).
    /// Work (RD-7) remains fail-closed behind server-negotiated `work_relay`
    /// contract v1 (`negotiatedContract == 1`) + internal entitlement.
    public static let releaseFeatures: Set<RedesignFeature> = [.labelledBar, .floatingMark, .statusAccessory,
                                                                .spaceSwitch, .work]

    public var entitlement: RedesignFact
    public var account: RedesignFact
    /// The redesign contract version the server negotiated (P-0); nil when
    /// none was negotiated or it could not be decoded.
    public var negotiatedContract: Int?
    public var compiledIn: Set<RedesignFeature>

    public init(entitlement: RedesignFact, account: RedesignFact, negotiatedContract: Int? = nil,
                compiledIn: Set<RedesignFeature> = RedesignGate.releaseFeatures) {
        self.entitlement = entitlement
        self.account = account
        self.negotiatedContract = negotiatedContract
        self.compiledIn = compiledIn
    }

    /// T1/RD-7 wiring: the signed-in account's native `/me` `betaFeatures`
    /// gates client-only redesign features, and `negotiatedContract` (set to `1`
    /// only when `/me` `capabilities.account.work_relay` matches the supported
    /// contract and `entitled == true`) gates `.work`.
    public init(signedIn: Bool, betaFeatures: Bool, negotiatedContract: Int? = nil) {
        self.init(entitlement: betaFeatures ? .yes : .no, account: signedIn ? .yes : .unknown,
                  negotiatedContract: negotiatedContract)
    }

    /// Nothing is available: the gate for a shell that knows nothing yet.
    public static let off = RedesignGate(entitlement: .unknown, account: .unknown)

    public func availability(_ feature: RedesignFeature, space: RedesignSpace?) -> RedesignAvailability {
        guard compiledIn.contains(feature) else { return .off(.notInThisBuild) }
        if case let .server(supported) = feature.contract {
            guard let negotiatedContract, supported.contains(negotiatedContract) else { return .off(.contract) }
        }
        guard account == .yes else { return .off(.account) }
        guard let space, feature.spaces.contains(space) else { return .off(.space) }
        guard entitlement == .yes else { return .off(.entitlement) }
        return .available
    }

    public func isAvailable(_ feature: RedesignFeature, space: RedesignSpace?) -> Bool {
        availability(feature, space: space).isAvailable
    }

    /// A3: five destinations are never drawn. Work is drawn only where the
    /// Team space tab is gone (RD-5) or the account has none, and only when
    /// Work itself is available.
    public func drawsWorkTab(teamSpaceTabShown: Bool, space: RedesignSpace?) -> Bool {
        !teamSpaceTabShown && isAvailable(.work, space: space)
    }
}

/// RD-2: when the root bar shows its destinations' names.
public enum RootBarLayout {
    /// Below this width (points) the bar is icon-only, so its slots keep
    /// their 44 pt targets at 320 pt (iPhone SE, Display Zoom).
    public static let compactWidth: Double = 350

    /// Names show only with the labelled bar available and a measured width
    /// at or above `compactWidth`. An unmeasured bar is icon-only, as today.
    public static func showsTitles(labelledBar: Bool, width: Double?) -> Bool {
        guard labelledBar, let width else { return false }
        return width >= compactWidth
    }
}

/// RD-3 (plan A4): where the root bar draws the voice capture mark.
public enum VoiceMarkPlacement: Equatable, Sendable {
    /// Today's hero, a plain tab inside the bar: the centre of four
    /// destinations, the trailing end-cap of three.
    case hero
    /// The system's prominent tab: a detached circle after the bar's
    /// destinations, on the trailing edge (the left one in right-to-left).
    case trailing

    /// Trailing only with `floatingMark` available and the prominent role
    /// both compiled (SDK 27) and running (iOS 27). The search role is not a
    /// substitute: on iOS 27 it stays inline and does not mirror (spike S1),
    /// and on 26.x nothing is verified, so those keep today's hero.
    public init(floatingMark: Bool, prominentRole: Bool) {
        self = floatingMark && prominentRole ? .trailing : .hero
    }

    /// The mark's slot among `destinationCount` destinations.
    public func index(destinationCount count: Int) -> Int {
        switch self {
        case .hero: count.isMultiple(of: 2) ? count / 2 : count
        case .trailing: count
        }
    }
}
