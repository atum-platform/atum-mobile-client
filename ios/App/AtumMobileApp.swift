import AppIntents
import BackgroundTasks
import SwiftUI
import UIKit
import UserNotifications
import AtumChat
import AtumVoiceNote

@main
struct AtumMobileApp: App {
    @UIApplicationDelegateAdaptor(AtumAppDelegate.self) private var appDelegate
    /// `-AtumUITestNoAnimations` (Debug only, plan §2.10).
    private let disablesAnimations: Bool

    init() {
        let environment = ProcessInfo.processInfo.environment
        let arguments = ProcessInfo.processInfo.arguments
        let isPreview = environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
        #if DEBUG
        let isScripted = arguments.contains("-AtumScripted")
        #else
        let isScripted = false
        #endif
        CaptureDeviceLockState.shared.startObserving()
        if !isPreview && !isScripted {
            LiveCaptureRuntime.shared.registerAppDependencies()
        }
        LiveReporting.shared.start()
        Task(priority: .utility) {
            VoiceNoteFile.cleanForLaunch()
            await AttachmentPreparer.shared.cleanForLaunch()
        }
        #if DEBUG
        disablesAnimations = AtumDebugLaunch.configure(arguments: arguments)
        AtumDebugLaunch.configureS6(arguments: arguments)
        AtumScriptedLaunch.configure(arguments: arguments)
        ScrollEdgeProbe.start(arguments: arguments)
        #if targetEnvironment(simulator)
        // Simulator proof of communication notifications only: `simctl` cannot
        // grant notification permission, so a UI test passes this flag and
        // taps Allow (CommunicationNotificationCaptureUITests).
        if arguments.contains("-AtumRequestNotificationAuthorization") {
            Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) }
        }
        ScriptedNotificationPoster.configure(arguments: arguments)
        #endif
        #else
        disablesAnimations = false
        #endif
    }

    var body: some Scene {
        WindowGroup {
            root
                .background { LiveScenePhaseReader() }
                .background { LiveAppearanceApplier() }
            #if DEBUG
                .transaction { [disablesAnimations] transaction in
                    guard disablesAnimations else { return }
                    transaction.disablesAnimations = true
                    transaction.animation = nil
                }
            #endif
        }
    }

    /// The live app. Debug only: `-AtumScripted <chat scenario>` opens the
    /// scripted chat on the real `ChatScreen`, and a roster scenario shows
    /// today's Home on the scripted rooms; neither signs in (plan §2.10).
    @ViewBuilder private var root: some View {
        #if DEBUG
        if AtumDebugLaunch.showsExpiredSessionPreview {
            ExpiredSessionPreviewHost()
        } else if let scenario = ScriptedSecurityLaunch.scenario {
            ScriptedSecurityHost(scenario: scenario)
        } else if let scenario = AtumDebugLaunch.s6Scenario {
            S6ScriptedHost(scenario: scenario)
                .environment(\.atumBetaFeatures, AtumDebugLaunch.scriptedBetaFeatures)
        } else if let script = AtumScriptedLaunch.selection?.chat {
            ScriptedChatHost(script: script)
        } else if let roster = AtumScriptedLaunch.selection?.roster {
            ScriptedHomeHost(roster: roster)
        } else if AtumScriptedLaunch.selection?.voiceCapture == true {
            ScriptedCaptureHost()
        } else if ScriptedWidgetRouteHost.isSelected {
            ScriptedWidgetRouteHost()
        } else {
            AppRoot()
        }
        #else
        AppRoot()
        #endif
    }
}

#if DEBUG
/// HDR2, Debug only (`-AtumUITestScrollEdgeProbe` with
/// `-AtumUITestProbeDir`): twice a second, the resolved top and bottom scroll
/// edges of every vertical scroll view that sits under a bar (its top or bottom
/// safe area is not zero, plus the chat transcript even if its safe area
/// regresses to zero), written to `scroll-edges.txt` as one line whenever it
/// changes:
/// `n=<count> | top=<soft|hard|automatic>[/hidden]
/// bottom=<soft|hard|automatic>[/hidden] <class> [transcript=1] y=<window y> h=<height>
/// safeTop=<top inset> safeBottom=<bottom inset> | …`. `automatic` is what
/// iOS 26 resolved to the hard edge under a bar (the ledge); the UI tests
/// require `soft`. Text views, keyboards and scroll views under 200 pt are left
/// out.
@MainActor
enum ScrollEdgeProbe {
    static let file = "scroll-edges.txt"
    private static var timer: Timer?
    private static var last = ""

    static func start(arguments: [String]) {
        guard arguments.contains("-AtumUITestScrollEdgeProbe"), UITestProbe.folder != nil, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            Task { @MainActor in write() }
        }
    }

    private static func write() {
        let entries = snapshot()
        let line = (["n=\(entries.count)"] + entries).joined(separator: " | ")
        guard line != last else { return }
        last = line
        UITestProbe.append(line, to: file)
    }

    static func snapshot() -> [String] {
        var entries: [String] = []
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        for window in windows where !window.isHidden {
            let name = String(describing: type(of: window))
            if name.contains("Keyboard") || name.contains("TextEffects") { continue }
            visit(window, in: window, into: &entries)
        }
        return entries
    }

    private static func visit(_ view: UIView, in window: UIWindow, into entries: inout [String]) {
        guard !view.isHidden, view.alpha > 0.01 else { return }
        if let scroll = view as? UIScrollView, !(scroll is UITextView),
           scroll.bounds.width >= 200, scroll.bounds.height >= 200,
           scroll.alwaysBounceVertical || scroll.contentSize.height > scroll.bounds.height + 1,
           scroll.safeAreaInsets.top > 0 || scroll.safeAreaInsets.bottom > 0
               || scroll.accessibilityIdentifier == AccessibilityID.transcript {
            let top = scroll.topEdgeEffect
            let bottom = scroll.bottomEdgeEffect
            let frame = scroll.convert(scroll.bounds, to: window)
            let marker = scroll.accessibilityIdentifier == AccessibilityID.transcript ? "transcript=1 " : ""
            entries.append("top=\(describe(top.style))\(top.isHidden ? "/hidden" : "") "
                           + "bottom=\(describe(bottom.style))\(bottom.isHidden ? "/hidden" : "") "
                           + "\(String(describing: type(of: scroll))) \(marker)y=\(Int(frame.minY)) "
                           + "h=\(Int(frame.height)) "
                           + "safeTop=\(Int(scroll.safeAreaInsets.top)) "
                           + "safeBottom=\(Int(scroll.safeAreaInsets.bottom))")
        }
        for subview in view.subviews { visit(subview, in: window, into: &entries) }
    }

    static func describe(_ style: UIScrollEdgeEffect.Style) -> String {
        if style == .soft { return "soft" }
        if style == .hard { return "hard" }
        return "automatic"
    }
}
#endif

/// Feeds `LiveScenePhaseRelay` from a leaf view. Reading `scenePhase` in
/// `AtumMobileApp` would make the app's body depend on it and rebuild
/// `AppRoot` (its initialisers: the model, the design files, the fonts)
/// on every phase change; here only this empty view re-renders. The iPhone
/// app has one scene, so its phase is the app's.
private struct LiveScenePhaseReader: View {
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: scenePhase, initial: true) { _, phase in
                LiveScenePhaseRelay.shared.deliver(phase)
            }
    }
}

/// The app's scene phase for objects no view owns (revamp plan §2.8): one
/// `SessionLifecycle` per Matrix runtime, replaced on every token renewal.
/// `LiveScenePhaseReader` delivers every change; an observer that attaches
/// later is told the latest phase at once.
@MainActor
final class LiveScenePhaseRelay {
    static let shared = LiveScenePhaseRelay()

    struct Token: Hashable {
        fileprivate let id: UInt64
    }

    private(set) var phase: ScenePhase?
    private var observers: [UInt64: @MainActor (ScenePhase) -> Void] = [:]
    private var foregroundObservers: [UInt64: @MainActor () -> Void] = [:]
    private var nextID: UInt64 = 0
    private var willEnterForegroundToken: (any NSObjectProtocol)?

    init() {
        willEnterForegroundToken = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.deliverWillEnterForeground() }
        }
    }

    /// Calls `handler` now with the latest phase, if one arrived, and then on
    /// every change until the token is removed.
    func observe(_ handler: @escaping @MainActor (ScenePhase) -> Void) -> Token {
        nextID &+= 1
        observers[nextID] = handler
        if let phase { handler(phase) }
        return Token(id: nextID)
    }

    /// Runs `handler` as soon as iOS begins returning the app to the
    /// foreground (`UIApplication.willEnterForegroundNotification`), ~300–500 ms
    /// before SwiftUI's `scenePhase` reaches `.active`.
    func observeWillEnterForeground(_ handler: @escaping @MainActor () -> Void) -> Token {
        nextID &+= 1
        foregroundObservers[nextID] = handler
        return Token(id: nextID)
    }

    func remove(_ token: Token) {
        observers[token.id] = nil
        foregroundObservers[token.id] = nil
    }

    func deliverWillEnterForeground() {
        // If the transition is interrupted, the next background event must
        // reach observers even when SwiftUI skipped the inactive phase.
        if phase == .background { deliver(.inactive) }
        for id in foregroundObservers.keys.sorted() {
            foregroundObservers[id]?()
        }
    }

    func deliver(_ newPhase: ScenePhase) {
        guard newPhase != phase else { return }
        phase = newPhase
        AtumDiagnostics.scenePhase(newPhase)
        for id in observers.keys.sorted() {
            observers[id]?(newPhase)
        }
    }
}

/// APNs reports the device token to the app delegate. The relay hands it to
/// whichever signed-in model is listening, keeping the latest value for a
/// listener that attaches later. It holds no other state.
@MainActor
final class LiveRemoteNotificationRelay {
    static let shared = LiveRemoteNotificationRelay()

    private var pendingToken: Data?
    private var pendingRoomIntent: String?
    private var onToken: ((Data) -> Void)?
    private var onFailure: ((any Error) -> Void)?
    private var onRoomIntent: ((String) -> Void)?
    private var screen: PushPresentation.Screen = .other
    /// Whether a room's notification may show in the foreground (a room that only claims the
    /// company conversation type has no directory record behind it).
    var presents: (String) -> Bool = { _ in true }

    func attach(onToken: @escaping (Data) -> Void,
                onFailure: @escaping (any Error) -> Void,
                onRoomIntent: @escaping (String) -> Void) {
        self.onToken = onToken
        self.onFailure = onFailure
        self.onRoomIntent = onRoomIntent
        if let pendingToken { onToken(pendingToken) }
        if let pendingRoomIntent {
            self.pendingRoomIntent = nil
            onRoomIntent(pendingRoomIntent)
        }
    }

    func update(screen: PushPresentation.Screen) {
        self.screen = screen
    }

    func deliver(token: Data) {
        pendingToken = token
        onToken?(token)
    }

    func deliver(failure: any Error) {
        onFailure?(failure)
    }

    func deliver(userInfo: [AnyHashable: Any]) {
        guard let roomID = LivePushRouting.roomID(from: userInfo) else { return }
        deliver(roomID: roomID)
    }

    func deliver(roomID: String) {
        guard let onRoomIntent else {
            pendingRoomIntent = roomID
            return
        }
        onRoomIntent(roomID)
    }

    func foregroundOptions(userInfo: [AnyHashable: Any]) -> UNNotificationPresentationOptions {
        guard let roomID = LivePushRouting.roomID(from: userInfo) else { return [] }
        return foregroundOptions(roomID: roomID)
    }

    func foregroundOptions(roomID: String) -> UNNotificationPresentationOptions {
        guard presents(roomID) else { return [] }
        return LivePushRouting.options(for: PushPresentation.decide(
            screen: screen, notificationRoomID: roomID
        ))
    }
}

final class AtumAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private weak var storedWindow: UIWindow?

    /// React Native's `RCTKeyWindow()` sends `-window` to `UIApplication.shared.delegate`
    /// when orientation changes without a foreground-active scene (for example right after
    /// backgrounding or locking) on pure SwiftUI apps without `UIApplicationSceneManifest`.
    /// Implementing `UIApplicationDelegate.window` satisfies both `-window` and `-setWindow:`.
    var window: UIWindow? {
        get {
            if let storedWindow { return storedWindow }
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let preferred = scenes.first(where: { $0.activationState == .foregroundActive })
                ?? scenes.first(where: { $0.activationState == .foregroundInactive })
                ?? scenes.first
            return preferred?.keyWindow ?? preferred?.windows.first
        }
        set {
            storedWindow = newValue
        }
    }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" { return true }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-AtumScripted") { return true }
        #endif
        LiveCaptureRuntime.shared.register()
        return true
    }

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        MainActor.assumeIsolated { LiveRemoteNotificationRelay.shared.deliver(token: deviceToken) }
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        MainActor.assumeIsolated { LiveRemoteNotificationRelay.shared.deliver(failure: error) }
    }

    // Both notification callbacks are the completion-handler form on purpose. The `async` form
    // returns on the cooperative pool and calls UIKit's handler from there, which aborts the app:
    // UIKit updates the snapshot inside that handler and asserts the main thread.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let content = notification.request.content
        Self.willPresent(identifier: notification.request.identifier,
                         userInfo: content.userInfo,
                         threadIdentifier: content.threadIdentifier,
                         completionHandler: completionHandler)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let content = response.notification.request.content
        Self.didReceive(actionIdentifier: response.actionIdentifier,
                        categoryIdentifier: content.categoryIdentifier,
                        userInfo: content.userInfo,
                        threadIdentifier: content.threadIdentifier,
                        completionHandler: completionHandler)
    }

    /// Decides the foreground presentation and calls `completionHandler` once, on the main thread.
    nonisolated static func willPresent(
        identifier: String,
        userInfo: [AnyHashable: Any],
        threadIdentifier: String? = nil,
        foregroundOptions: @escaping @MainActor @Sendable (String) -> UNNotificationPresentationOptions
            = { LiveRemoteNotificationRelay.shared.foregroundOptions(roomID: $0) },
        completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let completion = MainThreadCompletion(completionHandler)
        #if DEBUG && targetEnvironment(simulator)
        if ScriptedNotificationPoster.owns(identifier) {
            onMainThread { completion.invoke([.banner, .list]) }
            return
        }
        #endif
        let roomID = LivePushRouting.roomID(from: userInfo, threadIdentifier: threadIdentifier)
        onMainThread { completion.invoke(roomID.map(foregroundOptions) ?? []) }
    }

    /// Routes a notification response and calls `completionHandler` once, on the main thread.
    /// A queued-capture stop completes only after `stop` has finished.
    nonisolated static func didReceive(
        actionIdentifier: String,
        categoryIdentifier: String,
        userInfo: [AnyHashable: Any],
        threadIdentifier: String? = nil,
        deliver: @escaping @MainActor @Sendable (String) -> Void
            = { LiveRemoteNotificationRelay.shared.deliver(roomID: $0) },
        stop: @escaping @MainActor @Sendable (UUID) async -> Void
            = { await LiveCaptureRuntime.shared.model.stopQueuedCaptureFromNotification($0) },
        completionHandler: @escaping () -> Void
    ) {
        let completion = MainThreadCompletion<Void> { completionHandler() }
        if actionIdentifier == CaptureQueuedCategory.stopIdentifier {
            guard let id = CaptureNotificationStop.captureID(category: categoryIdentifier,
                                                             userInfo: userInfo) else {
                onMainThread { completion.invoke() }
                return
            }
            Task { @MainActor in
                await stop(id)
                completion.invoke()
            }
            return
        }
        guard actionIdentifier == UNNotificationDefaultActionIdentifier else {
            onMainThread { completion.invoke() }
            return
        }
        let roomID = LivePushRouting.roomID(from: userInfo, threadIdentifier: threadIdentifier)
        onMainThread {
            if let roomID { deliver(roomID) }
            completion.invoke()
        }
    }

    /// Runs `work` now when already on the main thread, otherwise on the next main-queue turn.
    private nonisolated static func onMainThread(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated(work) }
        }
    }
}

/// Carries UIKit's non-Sendable completion block to the main actor, the only place it may run.
private struct MainThreadCompletion<Value>: @unchecked Sendable {
    private let handler: (Value) -> Void

    init(_ handler: @escaping (Value) -> Void) { self.handler = handler }

    @MainActor func invoke(_ value: Value) { handler(value) }
}

extension MainThreadCompletion where Value == Void {
    @MainActor func invoke() { invoke(()) }
}


/// The app scene, background tasks and intents all use the same model and recorder.
@MainActor
final class LiveCaptureRuntime: VoiceCaptureControlling {
    static let shared = LiveCaptureRuntime()
    private static let deliveryTaskID = "com.atum.mobile.capture.deliver"

    let model: LiveAppModel
    let design: LiveDesign
    private var dependenciesRegistered = false
    private var runtimeRegistered = false

    private init() {
        design = try! LiveDesign()
        model = LiveAppModel(copyCatalog: design.copy, appLanguage: design.locale)
        model.configureWidgetPublisher(design: design)
    }

    func registerAppDependencies() {
        guard !dependenciesRegistered else { return }
        dependenciesRegistered = true
        CaptureDeviceLockState.shared.startObserving()
        let navigation: any AtumWidgetNavigating = LiveWidgetNavigation(model: model)
        let controller: any VoiceCaptureControlling = self
        AppDependencyManager.shared.add(dependency: navigation)
        AppDependencyManager.shared.add(dependency: controller)
    }

    func register() {
        registerAppDependencies()
        guard !runtimeRegistered else { return }
        runtimeRegistered = true
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.deliveryTaskID, using: .main) { task in
            MainActor.assumeIsolated {
                let completion = DeliveryTaskCompletion(task)
                let work = Task {
                    let success = await self.model.runBackgroundCaptureDelivery()
                    completion.finish(success: success && !Task.isCancelled)
                }
                task.expirationHandler = {
                    work.cancel()
                    Task { @MainActor in completion.finish(success: false) }
                }
            }
        }
        Task {
            let center = UNUserNotificationCenter.current()
            var categories = await center.notificationCategories()
            let stop = UNNotificationAction(identifier: CaptureQueuedCategory.stopIdentifier,
                                            title: CaptureCopy(design: design).notifyStop, options: .destructive)
            categories = categories.filter { $0.identifier != CaptureQueuedCategory.identifier }
            categories.insert(UNNotificationCategory(identifier: CaptureQueuedCategory.identifier,
                                                     actions: [stop], intentIdentifiers: []))
            center.setNotificationCategories(categories)
        }
        Task { await model.recoverCaptureAtLaunch() }
    }

    private final class DeliveryTaskCompletion {
        private var task: BGTask?

        init(_ task: BGTask) { self.task = task }

        @MainActor func finish(success: Bool) {
            guard let task else { return }
            self.task = nil
            task.setTaskCompleted(success: success)
        }
    }

    static func scheduleDelivery(at date: Date?) {
        let scheduler = BGTaskScheduler.shared
        guard let date else {
            scheduler.cancel(taskRequestWithIdentifier: deliveryTaskID)
            return
        }
        // Submitting the same identifier replaces the previous pending request.
        let request = BGProcessingTaskRequest(identifier: deliveryTaskID)
        request.earliestBeginDate = date
        request.requiresNetworkConnectivity = true
        do { try scheduler.submit(request) }
        catch { LiveAuthDiagnostics.record(phase: "capture_background_schedule", error: error) }
    }

    var intentPrecheck: VoiceCaptureIntentPrecheck {
        model.captureController?.intentPrecheck ?? .start
    }

    @discardableResult
    func toggle(source: CaptureSource) async -> VoiceCaptureToggleOutcome {
        await model.prepareForCaptureIntent()
        guard let controller = model.captureController else { return .ignored }
        return await controller.toggle(source: source)
    }

    func stopAndSend(captureID: UUID, trigger: StopTrigger) async {
        await model.captureController?.stopAndSend(captureID: captureID, trigger: trigger)
    }
}

enum CaptureStopURL {
    static func captureID(from url: URL) -> UUID? {
        id(from: url, prefix: "atum-capture://stop?id=")
    }

    /// A finished Live Activity's tap: open that recording's status.
    static func statusCaptureID(from url: URL) -> UUID? {
        id(from: url, prefix: "atum-capture://status?id=")
    }

    private static func id(from url: URL, prefix: String) -> UUID? {
        let raw = url.absoluteString
        guard raw.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(raw.dropFirst(prefix.count)))
    }
}

@MainActor
final class CaptureNotificationStop {
    private var dispatched = Set<UUID>()

    nonisolated static func captureID(category: String, userInfo: [AnyHashable: Any]) -> UUID? {
        guard category == CaptureQueuedCategory.identifier,
              let id = userInfo[CaptureQueuedCategory.captureIDKey] as? String else { return nil }
        return UUID(uuidString: id)
    }

    func perform(_ id: UUID, cancel: @MainActor (UUID) async throws -> Void) async throws {
        // Claim before suspension. The server's cancellation is idempotent
        // across process restarts with the same capture ID.
        guard dispatched.insert(id).inserted else { return }
        do {
            try await cancel(id)
        } catch {
            dispatched.remove(id)
            throw error
        }
    }
}
