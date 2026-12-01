import ActivityKit
import Foundation

struct CaptureActivityState: Equatable, Sendable {
    enum Phase: String, Sendable {
        case recording, saving, savedOnPhone, sent, tooShort, micBusy, failed

        fileprivate var dismissalDelay: TimeInterval {
            switch self {
            case .tooShort: 2
            case .micBusy: 3
            default: 4
            }
        }
    }

    let captureID: UUID
    let startedAt: Date
    let endsAt: Date
    let phase: Phase
}

@MainActor
protocol CaptureActivityDriving: AnyObject {
    var isEnabled: Bool { get }
    func start(_ state: CaptureActivityState, onDismissed: @escaping @MainActor () -> Void) throws
    func update(_ state: CaptureActivityState) async
    func end(_ state: CaptureActivityState) async
}

/// The app supplies the shared attributes and content mapping from its widget target.
@MainActor
final class CaptureActivityDriver<Attributes: ActivityAttributes>: CaptureActivityDriving {
    private struct Running {
        let activity: Activity<Attributes>
        let dismissal: Task<Void, Never>
    }

    private let attributes: (UUID) -> Attributes
    private let contentState: (CaptureActivityState) -> Attributes.ContentState
    private var running: [UUID: Running] = [:]

    init(attributes: @escaping (UUID) -> Attributes,
         contentState: @escaping (CaptureActivityState) -> Attributes.ContentState) {
        self.attributes = attributes
        self.contentState = contentState
    }

    var isEnabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    func start(_ state: CaptureActivityState, onDismissed: @escaping @MainActor () -> Void) throws {
        let activity = try Activity.request(attributes: attributes(state.captureID), content: content(state))
        let dismissal = Task {
            for await activityState in activity.activityStateUpdates {
                guard !Task.isCancelled else { return }
                if activityState == .dismissed || activityState == .ended {
                    onDismissed()
                    return
                }
            }
        }
        running[state.captureID] = Running(activity: activity, dismissal: dismissal)
    }

    func update(_ state: CaptureActivityState) async {
        await running[state.captureID]?.activity.update(content(state))
    }

    func end(_ state: CaptureActivityState) async {
        guard let entry = running.removeValue(forKey: state.captureID) else { return }
        entry.dismissal.cancel()
        await entry.activity.end(content(state), dismissalPolicy: .after(.now + state.phase.dismissalDelay))
    }

    /// Call at launch before enabling capture, to clear an activity left by a killed recorder.
    func endOrphanedActivities() async {
        for activity in Activity<Attributes>.activities
        where !running.values.contains(where: { $0.activity.id == activity.id }) {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func content(_ state: CaptureActivityState) -> ActivityContent<Attributes.ContentState> {
        ActivityContent(state: contentState(state), staleDate: state.phase == .recording ? state.endsAt : nil)
    }
}
