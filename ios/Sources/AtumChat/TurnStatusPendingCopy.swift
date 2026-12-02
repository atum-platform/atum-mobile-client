import Foundation

/// The status descriptor carries categories and a bounded elapsed time.
public enum ChatProgressPresentation: Equatable, Hashable, Sendable {
    public enum Activity: String, CaseIterable, Hashable, Sendable {
        case web, read, write, run, delegate, look, draw
    }

    case toolActivity(Activity)
    case heartbeat(minutes: Int)
    case approvalWait
    case videoConsentRequired

    private static let prefix = "shared.matrix-status-line-copy."

    public var exportKey: String {
        let suffix: String
        switch self {
        case let .toolActivity(activity): suffix = "matrixToolActivityCopy." + activity.rawValue
        case .heartbeat: suffix = "matrixProgressCopy.heartbeat"
        case .approvalWait: suffix = "matrixApprovalWaitCopy"
        case .videoConsentRequired: suffix = "matrixVideoConsentWaitCopy"
        }
        return Self.prefix + suffix
    }

    public var minutes: Int? {
        if case let .heartbeat(minutes) = self { return minutes }
        return nil
    }
}

/// Missing export keys fall back to the publisher body or the typing atom.
public enum TurnStatusPendingCopy {
    public static func text(_ status: ChatProgressPresentation,
                            exported: (String, Int?) -> String?) -> String? {
        exported(status.exportKey, status.minutes)
    }
}
