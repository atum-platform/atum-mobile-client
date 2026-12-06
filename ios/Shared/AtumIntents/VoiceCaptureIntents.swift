import AppIntents
import Foundation
import OSLog

#if !ATUM_WIDGET_EXTENSION
private let captureIntentLog = Logger(subsystem: "com.atum.mobile", category: "capture")
#endif

enum CaptureSource: String, Codable, Sendable {
    case actionButton = "action_button"
    case control
    case shortcut
    case inApp = "in_app"
}

enum StopTrigger: String, Codable, Sendable {
    case actionButton, lockScreenCard, islandExpanded, islandCompactTap
    case inAppOverlay, timeout, audioInterruption, activityDismissed
}

protocol VoiceCaptureControlling: Sendable {
    @MainActor func toggle(source: CaptureSource) async
    @MainActor func stopAndSend(captureID: UUID, trigger: StopTrigger) async
}

struct VoiceCaptureToggleIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title = LocalizedStringResource("capture.intent.title", table: "CaptureLocalizable")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "Shortcut", default: false)
    var isShortcut: Bool

    #if !ATUM_WIDGET_EXTENSION
    @Dependency private var controller: any VoiceCaptureControlling
    #endif

    init() {
        isShortcut = false
    }

    init(isShortcut: Bool) {
        self.isShortcut = isShortcut
    }

    @MainActor func perform() async throws -> some IntentResult {
        #if !ATUM_WIDGET_EXTENSION
        captureIntentLog.info("VoiceCaptureToggleIntent.perform")
        await controller.toggle(source: isShortcut ? .shortcut : .control)
        #endif
        return .result()
    }
}

struct VoiceCaptureStopIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title = LocalizedStringResource("capture.la.stopSend", table: "CaptureLocalizable")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
    static let isDiscoverable = false

    @Parameter(title: "Capture ID")
    var captureID: String

    @Parameter(title: "Dynamic Island", default: false)
    var fromDynamicIsland: Bool

    #if !ATUM_WIDGET_EXTENSION
    @Dependency private var controller: any VoiceCaptureControlling
    #endif

    init() {}

    init(captureID: String, fromDynamicIsland: Bool = false) {
        self.captureID = captureID
        self.fromDynamicIsland = fromDynamicIsland
    }

    @MainActor func perform() async throws -> some IntentResult {
        #if !ATUM_WIDGET_EXTENSION
        if let id = UUID(uuidString: captureID) {
            captureIntentLog.info("VoiceCaptureStopIntent.perform")
            await controller.stopAndSend(captureID: id, trigger: fromDynamicIsland ? .islandExpanded : .lockScreenCard)
        }
        #endif
        return .result()
    }
}

#if !ATUM_WIDGET_EXTENSION
struct AtumAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: VoiceCaptureToggleIntent(isShortcut: true),
            phrases: ["Record with \(.applicationName)", "Ghi âm bằng \(.applicationName)"],
            shortTitle: LocalizedStringResource("capture.intent.title", table: "CaptureLocalizable"),
            systemImageName: "mic"
        )
    }
}
#endif
