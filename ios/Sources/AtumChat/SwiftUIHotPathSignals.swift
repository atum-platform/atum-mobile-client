import Foundation

/// Preserve Swift String equality (including equivalent Unicode spellings).
/// Home caches this array on mutation. Copies share storage between renders.
public struct HomeRosterOrderSignature: Equatable, Sendable {
    private let roomIDs: [String]
    public var count: Int { roomIDs.count }
    public static let empty = HomeRosterOrderSignature(roomIDs: [])

    public init<C: Collection>(_ items: C, id: (C.Element) -> String) {
        roomIDs = items.map(id)
    }

    public init(roomIDs: [String]) {
        self.roomIDs = roomIDs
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
    /// Visibility refreshes are already owned by onModelPickerRefresh.
    /// Consent grants must retry even if the scope and visibility stay fixed.
    public struct ReadKey: Equatable, Sendable {
        let scope: String?
        let allowed: Bool
    }

    public var readKey: ReadKey { ReadKey(scope: workHoldKey, allowed: aiConsentAllowed) }

    public struct Effects: Equatable, Sendable {
        public let resetScope: Bool
        public let revokeConsent: Bool
        public let releaseRetryInterest: Bool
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
        let scopeChanged = previous != nil && previous?.workHoldKey != current.workHoldKey
        let revoked = !current.aiConsentAllowed && (previous?.aiConsentAllowed != false || scopeChanged)
        let hidden = previous?.isVisible == true && !current.isVisible
        return Effects(resetScope: scopeChanged, revokeConsent: revoked,
                       releaseRetryInterest: scopeChanged || revoked || hidden)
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
