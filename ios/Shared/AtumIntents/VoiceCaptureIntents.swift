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

enum VoiceCaptureIntentPrecheck: String, Equatable, Sendable {
    case start
    case stop
    case ignore
}

/// Decides whether `VoiceCaptureToggleIntent` should continue into the
/// foreground app UI before starting or after toggling capture.
///
/// On a locked, locking, or cold-launched-in-background phone
/// (`isConfirmedUnlocked == false`), continuing in foreground would trigger a
/// Face ID / passcode unlock prompt instead of staying quiet on the Lock
/// Screen. Both foreground checks therefore require
/// `isConfirmedUnlocked && canContinueInForeground`.
enum VoiceCaptureForegroundPolicy {
    static func shouldContinueInForegroundBeforeStart(
        precheck: VoiceCaptureIntentPrecheck,
        isConfirmedUnlocked: Bool,
        canContinueInForeground: Bool
    ) -> Bool {
        precheck == .start && isConfirmedUnlocked && canContinueInForeground
    }

    static func shouldContinueInForeground(
        outcome: VoiceCaptureToggleOutcome,
        isConfirmedUnlocked: Bool,
        canContinueInForeground: Bool
    ) -> Bool {
        guard isConfirmedUnlocked, canContinueInForeground else { return false }
        switch outcome {
        case .started, .needsAttention:
            return true
        case .stopped, .ignored:
            return false
        }
    }
}

#if !ATUM_WIDGET_EXTENSION && canImport(UIKit)
/// Observes protected-data lock transitions and foreground activation so
/// Action Button presses during Apple's ~10-second grace window between
/// pressing the lock button and `UIApplication.shared.isProtectedDataAvailable`
/// flipping to `false` (including cold background launches during that grace
/// window) never trigger a Face ID unlock prompt.
@MainActor
final class CaptureDeviceLockState: NSObject {
    static let shared = CaptureDeviceLockState()

    private let notificationCenter: NotificationCenter
    private let isProtectedDataAvailableProvider: @MainActor () -> Bool
    private let applicationStateProvider: @MainActor () -> UIApplication.State
    private var isObserving = false

    /// True immediately on `protectedDataWillBecomeUnavailableNotification`
    /// (before the ~10-second key-discard delay) or when protected data is
    /// already unavailable. Cleared on `protectedDataDidBecomeAvailableNotification`.
    private(set) var isLocking: Bool

    /// True only once this process has confirmed an unlocked state (initialized
    /// while active with protected data available, or observed
    /// `protectedDataDidBecomeAvailableNotification` / `didBecomeActiveNotification`
    /// while unlocked). Cleared immediately on `protectedDataWillBecomeUnavailableNotification`.
    private(set) var hasConfirmedUnlockedInProcess: Bool

    var isProtectedDataUnavailableOrLocking: Bool {
        !isProtectedDataAvailableProvider() || isLocking
    }

    var isUnlocked: Bool {
        isProtectedDataAvailableProvider() && !isLocking
    }

    var isConfirmedUnlockedForForeground: Bool {
        isUnlocked && hasConfirmedUnlockedInProcess
    }

    init(
        notificationCenter: NotificationCenter = .default,
        isProtectedDataAvailable: @escaping @MainActor () -> Bool = { UIApplication.shared.isProtectedDataAvailable },
        applicationState: @escaping @MainActor () -> UIApplication.State = { UIApplication.shared.applicationState }
    ) {
        self.notificationCenter = notificationCenter
        self.isProtectedDataAvailableProvider = isProtectedDataAvailable
        self.applicationStateProvider = applicationState
        let protectedDataAvailable = isProtectedDataAvailable()
        self.isLocking = !protectedDataAvailable
        self.hasConfirmedUnlockedInProcess = protectedDataAvailable && applicationState() == .active
        super.init()
    }

    func startObserving() {
        guard !isObserving else { return }
        isObserving = true
        let protectedDataAvailable = isProtectedDataAvailableProvider()
        isLocking = !protectedDataAvailable
        if !protectedDataAvailable {
            hasConfirmedUnlockedInProcess = false
        } else if applicationStateProvider() == .active {
            hasConfirmedUnlockedInProcess = true
        }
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
        notificationCenter.addObserver(
            self,
            selector: #selector(onDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    private func handleProtectedDataWillBecomeUnavailable() {
        isLocking = true
        hasConfirmedUnlockedInProcess = false
    }

    private func handleProtectedDataDidBecomeAvailable() {
        isLocking = false
        if isProtectedDataAvailableProvider() && !isLocking {
            hasConfirmedUnlockedInProcess = true
        }
    }

    private func handleDidBecomeActive() {
        if isProtectedDataAvailableProvider() && !isLocking {
            hasConfirmedUnlockedInProcess = true
        }
    }

    @objc private nonisolated func onProtectedDataWillBecomeUnavailable() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { self.handleProtectedDataWillBecomeUnavailable() }
        } else {
            Task { @MainActor in self.handleProtectedDataWillBecomeUnavailable() }
        }
    }

    @objc private nonisolated func onProtectedDataDidBecomeAvailable() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { self.handleProtectedDataDidBecomeAvailable() }
        } else {
            Task { @MainActor in self.handleProtectedDataDidBecomeAvailable() }
        }
    }

    @objc private nonisolated func onDidBecomeActive() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { self.handleDidBecomeActive() }
        } else {
            Task { @MainActor in self.handleDidBecomeActive() }
        }
    }

    deinit {
        notificationCenter.removeObserver(self)
    }
}
#endif

protocol VoiceCaptureControlling: Sendable {
    @MainActor var intentPrecheck: VoiceCaptureIntentPrecheck { get }
    @MainActor @discardableResult func toggle(source: CaptureSource) async -> VoiceCaptureToggleOutcome
    @MainActor func stopAndSend(captureID: UUID, trigger: StopTrigger) async
}

extension VoiceCaptureControlling {
    @MainActor var intentPrecheck: VoiceCaptureIntentPrecheck { .start }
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
        let precheck = controller.intentPrecheck
        if precheck == .ignore {
            captureIntentLog.info("VoiceCaptureToggleIntent.perform ignored precheck=ignore")
            return .result()
        }
        #if canImport(UIKit)
        CaptureDeviceLockState.shared.startObserving()
        let isConfirmedUnlocked = CaptureDeviceLockState.shared.isConfirmedUnlockedForForeground
        #else
        let isConfirmedUnlocked = true
        #endif
        let canContinueBeforeStart = systemContext.currentMode.canContinueInForeground
        captureIntentLog.info(
            "VoiceCaptureToggleIntent.perform precheck=\(precheck.rawValue, privacy: .public) confirmedUnlocked=\(isConfirmedUnlocked, privacy: .public) canContinue=\(canContinueBeforeStart, privacy: .public)"
        )
        var continuedInForeground = false
        if VoiceCaptureForegroundPolicy.shouldContinueInForegroundBeforeStart(
            precheck: precheck,
            isConfirmedUnlocked: isConfirmedUnlocked,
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
        let isConfirmedUnlockedAfterToggle = CaptureDeviceLockState.shared.isConfirmedUnlockedForForeground
        #else
        let isConfirmedUnlockedAfterToggle = true
        #endif
        if !continuedInForeground && VoiceCaptureForegroundPolicy.shouldContinueInForeground(
            outcome: outcome,
            isConfirmedUnlocked: isConfirmedUnlockedAfterToggle,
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
