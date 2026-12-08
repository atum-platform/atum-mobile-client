import AppIntents
import Foundation
import OSLog
#if !ATUM_WIDGET_EXTENSION && canImport(UIKit)
import UIKit
#endif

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

enum VoiceCaptureToggleOutcome: Equatable, Sendable {
    case started
    case stopped
    case needsAttention
    case ignored
}

/// Decides whether `VoiceCaptureToggleIntent` should continue into the
/// foreground app UI before starting or after toggling capture.
///
/// On a locked (or locking) phone (`isUnlocked == false`), continuing in
/// foreground would trigger a Face ID / passcode unlock prompt instead of
/// staying quiet on the Lock Screen. Both foreground checks therefore require
/// `isUnlocked && canContinueInForeground`.
enum VoiceCaptureForegroundPolicy {
    static func shouldContinueInForegroundBeforeStart(
        hasActiveCapture: Bool,
        isUnlocked: Bool,
        canContinueInForeground: Bool
    ) -> Bool {
        !hasActiveCapture && isUnlocked && canContinueInForeground
    }

    static func shouldContinueInForeground(
        outcome: VoiceCaptureToggleOutcome,
        isUnlocked: Bool,
        canContinueInForeground: Bool
    ) -> Bool {
        guard isUnlocked, canContinueInForeground else { return false }
        switch outcome {
        case .started, .needsAttention:
            return true
        case .stopped, .ignored:
            return false
        }
    }
}

#if !ATUM_WIDGET_EXTENSION && canImport(UIKit)
/// Observes protected-data lock transitions so Action Button presses during
/// Apple's ~10-second grace window between pressing the lock button and
/// `UIApplication.shared.isProtectedDataAvailable` flipping to `false` are
/// immediately treated as locked and never trigger a Face ID unlock prompt.
@MainActor
final class CaptureDeviceLockState: NSObject {
    static let shared = CaptureDeviceLockState()

    private let notificationCenter: NotificationCenter
    private let isProtectedDataAvailableProvider: @MainActor () -> Bool
    private var isObserving = false

    /// True immediately on `protectedDataWillBecomeUnavailableNotification`
    /// (before the ~10-second key-discard delay) or when protected data is
    /// already unavailable. Cleared on `protectedDataDidBecomeAvailableNotification`.
    private(set) var isLocking: Bool

    var isProtectedDataUnavailableOrLocking: Bool {
        !isProtectedDataAvailableProvider() || isLocking
    }

    var isUnlocked: Bool {
        isProtectedDataAvailableProvider() && !isLocking
    }

    init(
        notificationCenter: NotificationCenter = .default,
        isProtectedDataAvailable: @escaping @MainActor () -> Bool = { UIApplication.shared.isProtectedDataAvailable }
    ) {
        self.notificationCenter = notificationCenter
        self.isProtectedDataAvailableProvider = isProtectedDataAvailable
        self.isLocking = !isProtectedDataAvailable()
        super.init()
    }

    func startObserving() {
        guard !isObserving else { return }
        isObserving = true
        isLocking = !isProtectedDataAvailableProvider()
        notificationCenter.addObserver(
            self,
            selector: #selector(onProtectedDataWillBecomeUnavailable),
            name: UIApplication.protectedDataWillBecomeUnavailableNotification,
            object: nil
        )
        notificationCenter.addObserver(
            self,
            selector: #selector(onProtectedDataDidBecomeAvailable),
            name: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil
        )
    }

    @objc private nonisolated func onProtectedDataWillBecomeUnavailable() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { self.isLocking = true }
        } else {
            Task { @MainActor in self.isLocking = true }
        }
    }

    @objc private nonisolated func onProtectedDataDidBecomeAvailable() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { self.isLocking = false }
        } else {
            Task { @MainActor in self.isLocking = false }
        }
    }

    deinit {
        notificationCenter.removeObserver(self)
    }
}
#endif

protocol VoiceCaptureControlling: Sendable {
    @MainActor var hasActiveCapture: Bool { get }
    @MainActor @discardableResult func toggle(source: CaptureSource) async -> VoiceCaptureToggleOutcome
    @MainActor func stopAndSend(captureID: UUID, trigger: StopTrigger) async
}

extension VoiceCaptureControlling {
    @MainActor var hasActiveCapture: Bool { false }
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
        #if canImport(UIKit)
        CaptureDeviceLockState.shared.startObserving()
        let isUnlocked = CaptureDeviceLockState.shared.isUnlocked
        #else
        let isUnlocked = true
        #endif
        let hasActiveCapture = controller.hasActiveCapture
        let canContinueBeforeStart = systemContext.currentMode.canContinueInForeground
        captureIntentLog.info(
            "VoiceCaptureToggleIntent.perform unlocked=\(isUnlocked, privacy: .public) active=\(hasActiveCapture, privacy: .public) canContinue=\(canContinueBeforeStart, privacy: .public)"
        )
        var continuedInForeground = false
        if VoiceCaptureForegroundPolicy.shouldContinueInForegroundBeforeStart(
            hasActiveCapture: hasActiveCapture,
            isUnlocked: isUnlocked,
            canContinueInForeground: canContinueBeforeStart
        ) {
            do {
                try await continueInForeground(alwaysConfirm: false)
                continuedInForeground = true
            } catch {
                let nsError = error as NSError
                captureIntentLog.error(
                    "VoiceCaptureToggleIntent pre-start continueInForeground failed domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public)"
                )
            }
        }
        let outcome = await controller.toggle(source: isShortcut ? .shortcut : .control)
        #if canImport(UIKit)
        let isUnlockedAfterToggle = CaptureDeviceLockState.shared.isUnlocked
        #else
        let isUnlockedAfterToggle = true
        #endif
        if !continuedInForeground && VoiceCaptureForegroundPolicy.shouldContinueInForeground(
            outcome: outcome,
            isUnlocked: isUnlockedAfterToggle,
            canContinueInForeground: systemContext.currentMode.canContinueInForeground
        ) {
            do {
                try await continueInForeground(alwaysConfirm: false)
            } catch {
                let nsError = error as NSError
                captureIntentLog.error(
                    "VoiceCaptureToggleIntent post-toggle continueInForeground failed domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public)"
                )
            }
        }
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
