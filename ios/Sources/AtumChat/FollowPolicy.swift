/// Whether the transcript keeps the newest row in view.
public enum FollowState: Equatable, Hashable, Sendable {
    case following
    /// Scrolled away from the bottom; `newCount` messages arrived since.
    case detached(newCount: Int)
}

/// Who is moving the scroll view (`UIScrollView` drag/deceleration vs programmatic jump).
public enum ScrollMotion: Equatable, Hashable, Sendable {
    case idle
    case user
    case animating
}

/// Inputs reported by `TranscriptView` and `ConversationCore`.
public enum FollowInput: Equatable, Sendable {
    case opened
    case geometry(distanceFromBottom: Double, distanceFromTop: Double, viewportHeight: Double,
                  motion: ScrollMotion)
    case searchPlacementReleased(distanceFromBottom: Double, viewportHeight: Double)
    case appended(count: Int, localEcho: Bool)
    case prepended
    case typingShown
    case inPlaceEdit
    case keyboardWillShow
    case composerGrew
    case reset
    case jumpTapped

    public static func from(_ change: SnapshotChange) -> FollowInput {
        switch change {
        case .reset: .reset
        case let .appendedAtEnd(count, localEcho): .appended(count: count, localEcho: localEcho)
        case .prependedAtStart: .prepended
        case .inPlace: .inPlaceEdit
        case let .mixed(count, localEcho):
            count > 0 || localEcho ? .appended(count: count, localEcho: localEcho) : .inPlaceEdit
        }
    }
}

/// What the store asks the transcript to do.
public enum FollowCommand: Equatable, Hashable, Sendable {
    case none
    case scrollToBottom(animated: Bool)
}

/// The jump pill: hidden while following, arrow past one screen up, count from 1 new message.
public enum JumpPill: Equatable, Hashable, Sendable {
    case hidden
    case arrow
    case count(Int)
}

/// Minimal near-bottom follow state machine for the native `UICollectionView` transcript.
public struct FollowPolicy: Equatable, Sendable {
    public static let nearBottomPoints: Double = 24

    public private(set) var state: FollowState = .following
    public private(set) var distanceFromBottom: Double = 0
    public private(set) var viewportHeight: Double = 0
    private var jumpInFlight = false

    public init() {}

    public var isFollowing: Bool { state == .following }

    public var pill: JumpPill {
        switch state {
        case .following: .hidden
        case .detached(0): viewportHeight > 0 && distanceFromBottom > viewportHeight ? .arrow : .hidden
        case let .detached(count): .count(count)
        }
    }

    public var accessibilityValue: String { AccessibilityID.transcriptValue(state) }

    @discardableResult
    public mutating func handle(_ input: FollowInput) -> FollowCommand {
        switch input {
        case .opened:
            follow()
            return .scrollToBottom(animated: false)

        case let .geometry(distance, _, height, motion):
            guard recordGeometry(distanceFromBottom: distance, viewportHeight: height),
                  distance > Self.nearBottomPoints else { return .none }
            switch motion {
            case .animating where jumpInFlight && isFollowing:
                return .none
            case .user, .animating:
                jumpInFlight = false
                if isFollowing { state = .detached(newCount: 0) }
                return .none
            case .idle:
                return isFollowing ? .scrollToBottom(animated: false) : .none
            }

        case let .searchPlacementReleased(distance, height):
            recordGeometry(distanceFromBottom: distance, viewportHeight: height)
            return .none

        case let .appended(count, localEcho):
            if localEcho {
                follow()
                return .scrollToBottom(animated: false)
            }
            if case let .detached(newCount) = state {
                state = .detached(newCount: newCount + max(0, count))
                return .none
            }
            return .scrollToBottom(animated: false)

        case .prepended:
            return .none

        case .typingShown, .inPlaceEdit, .keyboardWillShow, .composerGrew, .reset:
            return isFollowing ? .scrollToBottom(animated: false) : .none

        case .jumpTapped:
            follow()
            jumpInFlight = true
            return .scrollToBottom(animated: true)
        }
    }

    @discardableResult
    private mutating func recordGeometry(distanceFromBottom distance: Double, viewportHeight height: Double) -> Bool {
        guard distance.isFinite else { return false }
        distanceFromBottom = distance
        if height.isFinite { viewportHeight = height }
        if distance <= Self.nearBottomPoints { follow() }
        return true
    }

    private mutating func follow() {
        state = .following
        if distanceFromBottom <= Self.nearBottomPoints { jumpInFlight = false }
    }
}
