import ActivityKit
import AtumChat
import Foundation
import OSLog
import UIKit

struct CaptureActivityState: Equatable, Sendable {
    typealias Phase = VoiceCaptureAttributes.ContentState.Phase

    let captureID: UUID
    let startedAt: Date
    let endsAt: Date
    let phase: Phase

    static let warningLeadSeconds: TimeInterval = 30

    var staleDate: Date? {
        phase == .recording
            ? startedAt + TimeInterval(VoiceCaptureFormat.maximumMilliseconds) / 1000 - Self.warningLeadSeconds
            : nil
    }

    /// A held recording stays on the Lock Screen (system default) so its fix
    /// is one tap away; other outcomes leave after a few seconds.
    fileprivate var dismissalPolicy: ActivityUIDismissalPolicy {
        switch phase {
        case .needsAction: .default
        case .tooShort: .after(.now + 2)
        case .micBusy: .after(.now + 3)
        default: .after(.now + 4)
        }
    }
}

@MainActor
protocol CaptureActivityDriving: AnyObject {
    var isEnabled: Bool { get }
    func start(_ state: CaptureActivityState, onDismissed: @escaping @MainActor () -> Void) throws
    func update(_ state: CaptureActivityState) async
    func end(_ state: CaptureActivityState) async
    func cancel(_ captureID: UUID) async
}

extension CaptureActivityDriving {
    func cancel(_ captureID: UUID) async {}
}

@MainActor
final class CaptureActivityDriver: CaptureActivityDriving {
    private static let logger = Logger(subsystem: "com.atum.mobile", category: "capture")
    private typealias Attributes = VoiceCaptureAttributes

    private struct Running {
        let activity: Activity<Attributes>
        let dismissal: Task<Void, Never>
    }

    private var running: [UUID: Running] = [:]

    var isEnabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    func start(_ state: CaptureActivityState, onDismissed: @escaping @MainActor () -> Void) throws {
        let activity: Activity<Attributes>
        do {
            activity = try Activity.request(attributes: Attributes(captureID: state.captureID.uuidString),
                                            content: content(state))
        } catch {
            let nsError = error as NSError
            let appState = UIApplication.shared.applicationState.rawValue
            let protectedData = UIApplication.shared.isProtectedDataAvailable
            Self.logger.error(
                "LiveActivity start failed domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public) enabled=\(self.isEnabled, privacy: .public) appState=\(appState, privacy: .public) protectedData=\(protectedData, privacy: .public)"
            )
            throw error
        }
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
        await Self.end(Call(activity: entry.activity, content: content(state)), policy: state.dismissalPolicy)
    }

    func cancel(_ captureID: UUID) async {
        guard let entry = running.removeValue(forKey: captureID) else { return }
        entry.dismissal.cancel()
        await Self.end(Call(activity: entry.activity, content: nil), policy: .immediate)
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
        ActivityContent(state: .init(phase: state.phase, startedAt: state.startedAt, endsAt: state.endsAt),
                        staleDate: state.staleDate)
    }
}
