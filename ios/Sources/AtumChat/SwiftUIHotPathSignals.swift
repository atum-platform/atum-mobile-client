import Foundation

/// Order-sensitive, allocation-free signature for Home's listed room IDs.
/// Computed once when `HomePresentation` is built (or its rows change) so
/// `HomeScreen.body` never allocates a fresh `[String]` via `rows.map(\.roomID)`
/// on every SwiftUI body evaluation.
public struct HomeRosterOrderSignature: Equatable, Hashable, Sendable {
    public let count: Int
    private let primaryHash: UInt64
    private let secondaryHash: UInt64

    public static let empty = HomeRosterOrderSignature(roomIDs: [])

    public init<C: Collection>(_ items: C, id: (C.Element) -> String) {
        var count = 0
        // Two independent 64-bit accumulators (FNV-1a + index-salted DJB2/XOR)
        // with length framing and an invalid UTF-8 separator byte (`0xFF`) so
        // element boundaries and ordering are preserved with zero heap allocation.
        var h1: UInt64 = 0xcbf2_9ce4_8422_2325
        var h2: UInt64 = 0x517c_c1b7_2722_0a95
        for item in items {
            let roomID = id(item)
            let utf8 = roomID.utf8
            let length = UInt64(utf8.count)
            let ordinal = UInt64(count) &+ 1
            h1 = (h1 ^ length) &* 0x0000_0100_0000_01b3
            h2 = ((h2 << 5) &+ h2) ^ (length &* 0x9e37_79b9_7f4a_7c15 &+ ordinal)
            for byte in utf8 {
                let value = UInt64(byte)
                h1 = (h1 ^ value) &* 0x0000_0100_0000_01b3
                h2 = ((h2 << 5) &+ h2) ^ value
            }
            h1 = (h1 ^ 0xff) &* 0x0000_0100_0000_01b3
            h2 = ((h2 << 5) &+ h2) ^ (0xff &+ ordinal)
            count += 1
        }
        self.count = count
        self.primaryHash = h1
        self.secondaryHash = h2
    }

    public init<S: Sequence>(roomIDs: S) where S.Element == String {
        var count = 0
        var h1: UInt64 = 0xcbf2_9ce4_8422_2325
        var h2: UInt64 = 0x517c_c1b7_2722_0a95
        for roomID in roomIDs {
            let utf8 = roomID.utf8
            let length = UInt64(utf8.count)
            let ordinal = UInt64(count) &+ 1
            h1 = (h1 ^ length) &* 0x0000_0100_0000_01b3
            h2 = ((h2 << 5) &+ h2) ^ (length &* 0x9e37_79b9_7f4a_7c15 &+ ordinal)
            for byte in utf8 {
                let value = UInt64(byte)
                h1 = (h1 ^ value) &* 0x0000_0100_0000_01b3
                h2 = ((h2 << 5) &+ h2) ^ value
            }
            h1 = (h1 ^ 0xff) &* 0x0000_0100_0000_01b3
            h2 = ((h2 << 5) &+ h2) ^ (0xff &+ ordinal)
            count += 1
        }
        self.count = count
        self.primaryHash = h1
        self.secondaryHash = h2
    }
}

/// Coalesced input driving `AppRoot.routePendingWidget()`.
/// Collapses the separate widget-arrival, scene-active, generation, roster-ready,
/// authoritative-list, hold-expiry, push-readiness, and classification triggers
/// into one `Equatable` signal so launch and sign-in transactions route once per
/// frame instead of firing 6–8 redundant `.onChange` passes.
public struct WidgetRouteInput: Equatable, Hashable, Sendable {
    public let widgetArrival: Date?
    public let isSceneActive: Bool
    public let widgetGeneration: String?
    public let widgetRosterReady: Bool
    public let chatListIsAuthoritative: Bool
    public let chatListHoldExpired: Bool
    public let pushRoutingReady: Bool
    public let classificationRevision: UInt64

    public init(widgetArrival: Date?,
                isSceneActive: Bool,
                widgetGeneration: String?,
                widgetRosterReady: Bool,
                chatListIsAuthoritative: Bool,
                chatListHoldExpired: Bool,
                pushRoutingReady: Bool,
                classificationRevision: UInt64) {
        self.widgetArrival = widgetArrival
        self.isSceneActive = isSceneActive
        self.widgetGeneration = widgetGeneration
        self.widgetRosterReady = widgetRosterReady
        self.chatListIsAuthoritative = chatListIsAuthoritative
        self.chatListHoldExpired = chatListHoldExpired
        self.pushRoutingReady = pushRoutingReady
        self.classificationRevision = classificationRevision
    }
}

/// Coalesced push-validation trigger shared by `pushRoutingReady` and
/// `companyWorkspace.classificationRevision` in `AppRoot`.
public struct PushValidationSignal: Equatable, Hashable, Sendable {
    public let pushRoutingReady: Bool
    public let classificationRevision: UInt64

    public init(pushRoutingReady: Bool, classificationRevision: UInt64) {
        self.pushRoutingReady = pushRoutingReady
        self.classificationRevision = classificationRevision
    }

    /// True only on the `false -> true` edge of `pushRoutingReady`.
    public func shouldPreparePushRoom(after previous: Self) -> Bool {
        pushRoutingReady && !previous.pushRoutingReady
    }
}

/// Coalesced keyboard-focus trigger for `ChatComposer`, combining reply target,
/// edit target, starter-chip focus requests, and staged-media focus requests
/// into one `.onChange` modifier.
public struct ComposerFocusSignal: Equatable, Hashable, Sendable {
    public let replyTarget: String?
    public let editTarget: String?
    public let storeFocusRequest: UInt64
    public let mediaFocusRequest: UInt64?

    public init(replyTarget: String?,
                editTarget: String?,
                storeFocusRequest: UInt64,
                mediaFocusRequest: UInt64?) {
        self.replyTarget = replyTarget
        self.editTarget = editTarget
        self.storeFocusRequest = storeFocusRequest
        self.mediaFocusRequest = mediaFocusRequest
    }

    public func shouldFocus(after previous: Self) -> Bool {
        (replyTarget != previous.replyTarget && replyTarget != nil)
            || (editTarget != previous.editTarget && editTarget != nil)
            || storeFocusRequest != previous.storeFocusRequest
            || mediaFocusRequest != previous.mediaFocusRequest
    }
}

/// Coalesced widget-focus trigger for `ChatComposer`, combining the pending
/// widget action with whether the scene is active.
public struct ComposerWidgetFocusSignal<Action: Equatable>: Equatable {
    public let action: Action?
    public let isSceneActive: Bool

    public init(action: Action?, isSceneActive: Bool) {
        self.action = action
        self.isSceneActive = isSceneActive
    }

    public var shouldAttemptFocus: Bool {
        isSceneActive && action != nil
    }
}

extension ComposerWidgetFocusSignal: Hashable where Action: Hashable {}
extension ComposerWidgetFocusSignal: Sendable where Action: Sendable {}

/// Coalesced lifecycle trigger for `ComposerModelChoiceButton`, unifying scope
/// switching (`workHoldKey`), visibility, and AI provider consent changes into
/// one deterministic transition.
public struct ComposerModelLifecycleInput: Equatable, Hashable, Sendable {
    public struct Effects: Equatable, Sendable {
        public var resetScope: Bool
        public var revokeConsent: Bool
        public var releaseRetryInterest: Bool
        public var triggerRead: Bool

        public init(resetScope: Bool = false,
                    revokeConsent: Bool = false,
                    releaseRetryInterest: Bool = false,
                    triggerRead: Bool = false) {
            self.resetScope = resetScope
            self.revokeConsent = revokeConsent
            self.releaseRetryInterest = releaseRetryInterest
            self.triggerRead = triggerRead
        }
    }

    public let workHoldKey: String?
    public let isVisible: Bool
    public let aiConsentAllowed: Bool

    public init(workHoldKey: String?, isVisible: Bool, aiConsentAllowed: Bool) {
        self.workHoldKey = workHoldKey
        self.isVisible = isVisible
        self.aiConsentAllowed = aiConsentAllowed
    }

    public static func transition(from previous: Self?, to current: Self) -> Effects {
        var effects = Effects()
        let scopeChanged = previous != nil && previous?.workHoldKey != current.workHoldKey
        if scopeChanged {
            effects.resetScope = true
            effects.releaseRetryInterest = true
        }
        if !current.aiConsentAllowed && (previous == nil || previous?.aiConsentAllowed == true || scopeChanged) {
            effects.revokeConsent = true
            effects.releaseRetryInterest = true
        }
        if previous?.isVisible == true, !current.isVisible {
            effects.releaseRetryInterest = true
        }
        if (previous == nil || scopeChanged), current.isVisible, current.aiConsentAllowed {
            effects.triggerRead = true
        }
        return effects
    }
}

/// Coalesced debug-probe snapshot for `ComposerModelChoiceButton` (`model-chip.txt`),
/// collapsing three separate `.onChange` hooks into one while preserving exact
/// probe line output.
public struct ComposerModelChipProbeSnapshot: Equatable, Hashable, Sendable {
    public let held: Bool
    public let label: String
    public let visibleName: String?

    public init(held: Bool, label: String, visibleName: String?) {
        self.held = held
        self.label = label
        self.visibleName = visibleName
    }

    public static func diffLines(from previous: Self?, to current: Self) -> [String] {
        var lines = [String]()
        if previous == nil || previous?.held != current.held {
            lines.append("chip.startup \(current.held ? "held" : "released")")
        }
        if previous == nil || previous?.label != current.label {
            lines.append("chip.label \(current.label)")
        }
        if (previous == nil || previous?.visibleName != current.visibleName),
           let name = current.visibleName {
            lines.append("chip.name \(name)")
        }
        return lines
    }
}
