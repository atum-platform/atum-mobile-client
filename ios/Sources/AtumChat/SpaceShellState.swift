import CoreGraphics
import CryptoKit
import Foundation

// RD-5 shell state that has to survive SwiftUI's sheet timing and relaunch:
// the space switcher's dismissal hand-off (Sol R1 P1 #5), the account's saved
// space (P1 #6), and where the voice mark's hold lands in the bar (P1 #2).

/// What the space switcher hands on once its sheet has finished dismissing.
/// Both sheets present from the shell root, so the next one may only present
/// from the switcher's `onDismiss`.
public enum SpaceSwitcherHandoff: Equatable, Sendable {
    /// Personal: the account's Settings (the personal row's chevron).
    case settings
    /// A Team Space row's chevron: that company's settings sheet, armed on
    /// Team Space only once the switcher has dismissed, and only while the
    /// scope still names `companyID` (REQ-SPACE-SWITCHER-ENTITY-UX-01).
    case teamSpaceSettings(companyID: String)

    /// The company whose settings wait, if any.
    public var companyID: String? {
        if case let .teamSpaceSettings(companyID) = self { return companyID }
        return nil
    }

    /// Whether a company-settings hand-off may still open once the switcher
    /// has dismissed: the shown scope still names a confirmed company and its
    /// chats are on screen. A space change or navigation during the dismissal
    /// animation drops it (the router also fences account and navigation
    /// generations on its `TeamSpaceSettingsIntent`).
    public func armsTeamSpaceSettings(scopeCompanyID: String?, viewingCompanyChats: Bool,
                                      confirmedCompanyIDs: Set<String>) -> Bool {
        guard let companyID, !companyID.isEmpty, viewingCompanyChats else { return false }
        return scopeCompanyID == companyID && confirmedCompanyIDs.contains(companyID)
    }
}

/// The space switcher sheet's life: closed, up, or animating out with at most
/// one hand-off waiting for its `onDismiss`.
///
/// Every presentation and every account reset starts a new generation, so a
/// late `onDismiss` from an earlier sheet (or an earlier account) never fires
/// a hand-off: it is honoured only while the state is still dismissing under
/// the generation it was asked under.
public struct SpaceSwitcherSheetState: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case closed
        case presented
        case dismissing(generation: UInt64, next: SpaceSwitcherHandoff?)
    }

    public private(set) var phase: Phase = .closed
    public private(set) var generation: UInt64 = 0

    public init() {}

    /// The binding the sheet reads: true only while it is meant to be up.
    public var isPresented: Bool { phase == .presented }

    /// True while the sheet is up or still animating out; another sheet from
    /// the same root must wait.
    public var isActive: Bool { phase != .closed }

    /// Presents the switcher. From `.dismissing` it starts a new generation,
    /// dropping the earlier hand-off, so the earlier sheet's late `onDismiss`
    /// can never close this one or open what it asked for.
    public mutating func present() {
        guard phase != .presented else { return }
        generation &+= 1
        phase = .presented
    }

    /// Closes the switcher. `next` is what opens once it has dismissed; nil
    /// (a swipe, Close, a selection) drops any hand-off already waiting.
    public mutating func dismiss(then next: SpaceSwitcherHandoff? = nil) {
        switch phase {
        case .closed:
            return
        case .presented:
            phase = .dismissing(generation: generation, next: next)
        case let .dismissing(current, _):
            phase = .dismissing(generation: current, next: next)
        }
    }

    /// A hand-off asked for while the switcher is up or animating out: it is
    /// queued (the latest wins) and true is returned. While closed it is
    /// false and the caller presents now.
    public mutating func queue(_ next: SpaceSwitcherHandoff) -> Bool {
        switch phase {
        case .closed:
            return false
        case .presented:
            phase = .dismissing(generation: generation, next: next)
            return true
        case let .dismissing(current, _):
            phase = .dismissing(generation: current, next: next)
            return true
        }
    }

    /// The sheet's `onDismiss`. Returns the hand-off to present now, only when
    /// this state is still dismissing under `observedGeneration` (or the
    /// current one when the caller has none). A stale callback changes nothing.
    public mutating func didDismiss(observedGeneration: UInt64? = nil) -> SpaceSwitcherHandoff? {
        guard case let .dismissing(current, next) = phase,
              current == generation,
              observedGeneration.map({ $0 == current }) ?? true else { return nil }
        phase = .closed
        return next
    }

    /// The account scope ended: nothing waits, and every callback from before
    /// is stale.
    public mutating func reset() {
        generation &+= 1
        phase = .closed
    }
}

/// The account's last selected space, kept on this device across launches.
///
/// The key is a SHA-256 of a versioned seed and the account ID (as
/// `MacCompanionBridgeLatch` and `AIProviderConsentStore`), so no raw user ID
/// sits in `UserDefaults` and one account never reads another's space.
public struct SpaceScopeMemory {
    public static let keyPrefix = "atum.space-scope."

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public static func key(accountID: String) -> String {
        let seed = Data(("atum-space-scope-v1\u{0}" + accountID).utf8)
        let hex = SHA256.hash(data: seed).map { String(format: "%02x", $0) }.joined()
        return keyPrefix + String(hex.prefix(32))
    }

    /// The stored `SpaceScope.storageValue`, or nil when nothing is saved.
    public func storedValue(accountID: String) -> String? {
        guard !accountID.isEmpty else { return nil }
        return defaults.string(forKey: Self.key(accountID: accountID))
    }

    public func save(_ scope: SpaceScope, accountID: String) {
        guard !accountID.isEmpty else { return }
        defaults.set(scope.storageValue, forKey: Self.key(accountID: accountID))
    }

    /// What a launch does with the saved space once the company directory has
    /// answered.
    public enum Restore: Equatable, Sendable {
        /// The directory is still reading this company's membership.
        case wait
        /// Nothing to restore: no saved space, or Personal.
        case none
        /// Show this confirmed company space.
        case company(SpaceScope)
        /// The saved value is malformed or names a company that is not a
        /// confirmed membership: stay in Personal for this launch without
        /// overwriting the saved preference.
        case failClosed
    }

    /// Pure decision for a stored value against the directory's answer.
    public static func restore(storedValue: String?, confirmedCompanyIDs: Set<String>,
                               loadingCompanyIDs: Set<String> = []) -> Restore {
        guard let storedValue else { return .none }
        guard let scope = SpaceScope(storageValue: storedValue) else { return .failClosed }
        guard let companyID = scope.companyID else { return .none }
        if confirmedCompanyIDs.contains(companyID) { return .company(scope) }
        return loadingCompanyIDs.contains(companyID) ? .wait : .failClosed
    }
}

/// Where the voice mark's hold lands in the bar (RD-3). UIKit draws the bar's
/// items as private views, so the shell measures the bar's item controls and
/// this picks the mark's frame: the item at `heroIndex` in the bar's own
/// order, mirrored in right-to-left. Nil when the measured items do not match
/// the declared slots, so a hold never lands on another tab.
public enum VoiceMarkHoldTarget {
    public static func heroFrame(itemFrames: [CGRect], heroIndex: Int?, slotCount: Int,
                                 rightToLeft: Bool) -> CGRect? {
        guard let heroIndex, slotCount > 0, itemFrames.count == slotCount,
              itemFrames.indices.contains(heroIndex) else { return nil }
        let visual = itemFrames.sorted { $0.midX < $1.midX }
        let ordered = rightToLeft ? Array(visual.reversed()) : visual
        return ordered[heroIndex]
    }

    /// RD-3 (Sol R2 P1 #2): when UIKit draws the detached prominent trailing
    /// mark outside `UITabBar` beside its trailing edge, `barFrame` stops short
    /// of `containerBounds`'s trailing edge by at least one hit target (44 pt).
    /// Restrict the fallback hit region strictly to that trailing strip at the
    /// bar's vertical band, mirrored in right-to-left.
    public static func detachedTrailingFrame(containerBounds: CGRect, barFrame: CGRect,
                                             rightToLeft: Bool) -> CGRect? {
        guard !containerBounds.isEmpty, !barFrame.isEmpty, barFrame.height >= 20 else { return nil }
        let trailingGap = rightToLeft
            ? (barFrame.minX - containerBounds.minX)
            : (containerBounds.maxX - barFrame.maxX)
        guard trailingGap >= 44 else { return nil }
        let x = rightToLeft ? containerBounds.minX : barFrame.maxX
        return CGRect(x: x, y: barFrame.minY, width: trailingGap, height: barFrame.height)
    }
}
