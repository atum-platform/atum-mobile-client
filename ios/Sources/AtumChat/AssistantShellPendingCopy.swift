import Foundation

/// Export key identifiers for retiring an assistant and for a name the
/// platform refuses. All 6 keys are pinned under
/// `src.matrix.mobile-copy.mobileScreensCopy.shell.*` in
/// `ios/Vendor/AtumDesign/Localizable.xcstrings`.
public enum AssistantShellPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        /// "Delete {name} permanently?"
        case agentRetireTitle
        /// What deleting does, with the name twice.
        case agentRetireBody
        case agentRetireConfirm
        case agentRetireFailed
        case agentCancel
        /// The platform refused a new assistant's name for a reason the
        /// card's own problem lines do not cover.
        case agentNameRefused

        public var exportKey: String { "src.matrix.mobile-copy.mobileScreensCopy.shell." + rawValue }
    }
}

/// Whether the phone offers "Delete {name}…" for an assistant: desktop draws
/// it only for a non-primary assistant (`assistant-card.tsx:445-461`), and
/// only where the host can reach the platform's retire route. The primary is
/// never retired; the platform refuses it too.
public enum AssistantRetirePolicy {
    public static func offersDelete(isPrimary: Bool, canRetire: Bool) -> Bool {
        !isPrimary && canRetire
    }
}
