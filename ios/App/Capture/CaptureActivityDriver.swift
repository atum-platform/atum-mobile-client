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
        guard let activity = running[state.captureID]?.activity else { return }
        await Self.update(Call(activity: activity, content: content(state)))
    }

    func end(_ state: CaptureActivityState) async {
        guard let entry = running.removeValue(forKey: state.captureID) else { return }
        entry.dismissal.cancel()
        await Self.end(Call(activity: entry.activity, content: content(state)),
                       policy: .after(.now + state.phase.dismissalDelay))
    }

    /// Call at launch before enabling capture, to clear an activity left by a killed recorder.
    func endOrphanedActivities() async {
        for activity in Activity<Attributes>.activities
        where !running.values.contains(where: { $0.activity.id == activity.id }) {
            await Self.end(Call(activity: activity, content: nil), policy: .immediate)
        }
    }

    /// ActivityKit's `Activity` is not `Sendable`, so its async `update`/`end`
    /// can't be called straight from the main actor under Swift 6. Each call
    /// hands the activity to one nonisolated hop and nothing else touches it
    /// meanwhile, so the unchecked box is sound.
    private struct Call: @unchecked Sendable {
        let activity: Activity<Attributes>
        let content: ActivityContent<Attributes.ContentState>?
    }

    nonisolated private static func update(_ call: Call) async {
        guard let content = call.content else { return }
        await call.activity.update(content)
    }

    nonisolated private static func end(_ call: Call, policy: ActivityUIDismissalPolicy) async {
        await call.activity.end(call.content, dismissalPolicy: policy)
    }

    private func content(_ state: CaptureActivityState) -> ActivityContent<Attributes.ContentState> {
        ActivityContent(state: contentState(state), staleDate: state.phase == .recording ? state.endsAt : nil)
    }
}
