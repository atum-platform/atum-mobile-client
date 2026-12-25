import Foundation
import Observation
import os
import AtumTelemetry

#if canImport(Sentry)
import Sentry
#endif

/// Build-time reporting configuration. Every value is optional: an empty DSN or
/// PostHog key disables that channel and never stops the app from launching.
struct LiveReportingConfiguration {
    let sentryDSN: String
    let postHogKey: String
    let postHogURL: URL?
    let environment: String
    let appVersion: String
    let buildNumber: String
    let osVersion: String

    init(bundle: Bundle = .main) {
        func value(_ key: String) -> String {
            let raw = (bundle.object(forInfoDictionaryKey: key) as? String) ?? ""
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            // An unexpanded build setting is not a configuration value.
            return trimmed.hasPrefix("$(") ? "" : trimmed
        }

        sentryDSN = value("AtumSentryDSN")
        postHogKey = value("AtumPostHogKey")
        let host = value("AtumPostHogHost").isEmpty ? "https://us.i.posthog.com" : value("AtumPostHogHost")
        postHogURL = LiveReportingConfiguration.captureURL(host: host)
        let configuredEnvironment = value("AtumReportingEnvironment")
        if configuredEnvironment.isEmpty {
            #if DEBUG
            environment = "development"
            #else
            environment = "production"
            #endif
        } else {
            environment = configuredEnvironment
        }
        appVersion = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "unknown"
        buildNumber = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "unknown"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        osVersion = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
    }

    private static func captureURL(host: String) -> URL? {
        guard var components = URLComponents(string: host),
              components.scheme == "https",
              let hostName = components.host, !hostName.isEmpty else {
            return nil
        }
        var path = components.path
        if !path.hasSuffix("/") { path += "/" }
        components.path = path + "capture/"
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        return components.url
    }
}

/// The app's one reporting coordinator. Crash reports go to Sentry and the
/// three audited product events go to PostHog through a plain URLSession.
/// Both channels default ON, persist their own switch, and are independent.
@MainActor
@Observable
final class LiveReporting {
    static let shared = LiveReporting()

    private(set) var crashReportsEnabled: Bool
    private(set) var usageDataEnabled: Bool

    private let configuration: LiveReportingConfiguration
    private let consent: TelemetryConsent
    private let firstEvents: TelemetryFirstEventStore
    private let defaults: UserDefaults
    private var started = false
    private var sentryStarted = false
    /// Read by Sentry's `beforeSend` and `beforeBreadcrumb`, which can run on a
    /// crash thread or a background queue (`DiagnosticReportingGate`).
    private var crashGate: DiagnosticReportingGate?
    /// At most one Sentry run per process, never restarted after an opt-out
    /// (`DiagnosticRunPolicy`).
    private var crashRuns = DiagnosticRunPolicy()
    private var diagnosticID: String?
    private var uploadSession: URLSession?
    /// Serializes a deferred launch purge against a later opt-in in the same
    /// process so `DiagnosticCacheStore.purgeAll` can never race `prepare`.
    private let purgePending = OSAllocatedUnfairLock(initialState: false)

    init(bundle: Bundle = .main, defaults: UserDefaults = .standard) {
        configuration = LiveReportingConfiguration(bundle: bundle)
        consent = TelemetryConsent(defaults: defaults)
        firstEvents = TelemetryFirstEventStore(defaults: defaults)
        self.defaults = defaults
        crashReportsEnabled = consent.crashReportsEnabled
        usageDataEnabled = consent.usageDataEnabled
    }

    /// Called once from the app's launch. A configured crash reporter starts
    /// before the first scene; non-critical disk purges and `app_opened`
    /// telemetry defer off the cold-launch critical path.
    func start() {
        guard !started else { return }
        started = true
        // With crash reports off, everything an earlier run stored is deleted
        // off the main thread while no Sentry runs in this process.
        applyCrashRun(crashRuns.launch(consented: crashReportsEnabled))
        if usageDataEnabled {
            Task(priority: .utility) { @MainActor [weak self] in
                guard let self, self.usageDataEnabled else { return }
                self.capture(.appOpened)
            }
        }
    }

    /// The switch persists at once. An opt-in after an opt-out in the same
    /// process takes effect at the next launch (`DiagnosticRunPolicy`).
    func setCrashReportsEnabled(_ enabled: Bool) {
        consent.setCrashReportsEnabled(enabled)
        crashReportsEnabled = enabled
        applyCrashRun(crashRuns.consentChanged(enabled))
    }

    private func applyCrashRun(_ action: DiagnosticRunPolicy.Action) {
        switch action {
        case .start:
            // An immediate opt-in must finish a pending purge before Sentry reads its cache.
            Self.purgeIfPending(purgePending)
            startCrashReports()
        case .stop:
            stopCrashReports()
        case .purge:
            purgePending.withLock { $0 = true }
            let pending = purgePending
            Task.detached(priority: .utility) { Self.purgeIfPending(pending) }
        case .none: break
        }
    }

    private nonisolated static func purgeIfPending(_ pending: OSAllocatedUnfairLock<Bool>) {
        pending.withLock { needed in
            guard needed else { return }
            DiagnosticCacheStore.purgeAll(caches: .cachesDirectory)
            needed = false
        }
    }

    func setUsageDataEnabled(_ enabled: Bool) {
        consent.setUsageDataEnabled(enabled)
        usageDataEnabled = enabled
        if enabled {
            ensureUploadSession()
        } else {
            // Stop in-flight captures now; bytes already delivered cannot be
            // recalled, which Settings states.
            uploadSession?.invalidateAndCancel()
            uploadSession = nil
        }
    }

    func signInCompleted() { capture(.signInFinished(.completed)) }
    func signInFailed() { capture(.signInFinished(.failed)) }
    func signInCancelled() { capture(.signInFinished(.cancelled)) }

    /// Every accepted send calls this; only the first one per installation is
    /// reported. A disabled switch does not consume the marker.
    func messageSent() {
        guard usageDataEnabled,
              configuration.postHogURL != nil,
              TelemetrySanitizer.apiKey(configuration.postHogKey) != nil,
              !firstEvents.hasClaimedFirstMessageSent,
              ensureUploadSession() else { return }
        // The one-time marker is claimed only after the capture request exists,
        // not before: a body that cannot be built must not consume the real
        // first message.
        guard capture(.firstMessageSent) else { return }
        firstEvents.claimFirstMessageSent()
    }

    @discardableResult
    private func capture(_ event: TelemetryEvent) -> Bool {
        guard usageDataEnabled,
              let key = TelemetrySanitizer.apiKey(configuration.postHogKey),
              let url = configuration.postHogURL,
              let diagnosticID = diagnosticIDForSending(),
              let body = PostHogPayload.capture(apiKey: key, event: event,
                                                 distinctID: diagnosticID,
                                                 context: context) else {
            return false
        }
        ensureUploadSession()
        guard let session = uploadSession else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("AtumMobile/\(TelemetrySanitizer.version(context.appVersion))",
                         forHTTPHeaderField: "User-Agent")
        session.dataTask(with: request).resume()
        return true
    }

    private var context: TelemetryContext {
        TelemetryContext(appVersion: configuration.appVersion,
                         buildNumber: configuration.buildNumber,
                         osVersion: configuration.osVersion,
                         environment: configuration.environment)
    }

    private func diagnosticIDForSending() -> String? {
        if let diagnosticID { return diagnosticID }
        let installation = TelemetryInstallation.loadOrCreate(in: defaults)
        let value = TelemetryInstallation.analyticsID(for: installation)
        diagnosticID = value
        return value
    }

    @discardableResult
    private func ensureUploadSession() -> Bool {
        guard usageDataEnabled else { return false }
        if uploadSession != nil { return true }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = false
        uploadSession = URLSession(configuration: configuration)
        return true
    }

    private func startCrashReports() {
        #if canImport(Sentry)
        guard !configuration.sentryDSN.isEmpty, !sentryStarted else { return }
        // This run's gate closes callbacks, the breadcrumb queue and egress
        // together; `DiagnosticEgressProtocol` fails every request to the DSN
        // host once it is revoked.
        let gate = DiagnosticReportingGate()
        crashGate = gate
        DiagnosticEgress.configure(dsn: configuration.sentryDSN, gate: gate)
        let urlSession = DiagnosticEgress.makeSession()
        // The current cache generation. Every other generation, the SDK's
        // default store and async.log are deleted here, synchronously and
        // before Sentry starts, so nothing races the SDK's writes.
        let cacheDirectory = DiagnosticCacheStore.prepare(caches: URL.cachesDirectory, defaults: defaults).path
        // Copy build values out of this @MainActor instance before installing
        // Sentry's callbacks. The configure closure, beforeSend and
        // beforeBreadcrumb are @Sendable because the SDK invokes them from a
        // background queue; capturing self or an actor-isolated member here
        // would make Swift 6 insert a main-actor check on that queue.
        let dsn = configuration.sentryDSN
        let environment = TelemetrySanitizer.environment(configuration.environment)
        let version = TelemetrySanitizer.version(configuration.appVersion)
        let release = "atum-mobile@\(version)"
            + "+\(TelemetrySanitizer.build(configuration.buildNumber))"
        let dist = TelemetrySanitizer.build(configuration.buildNumber)
        // sentry-cocoa 9.31.0 (ios/project.yml). See
        // docs/session-log/2026-12-10-mobile-extensive-logging.md for why each
        // option is set.
        SentrySDK.start { @Sendable options in
            options.dsn = dsn
            options.environment = environment
            options.releaseName = release
            options.dist = dist
            options.sendDefaultPii = false
            options.urlSession = urlSession
            options.cacheDirectoryPath = cacheDirectory
            // close() must not wait on the main thread for a flush that the
            // revoked egress gate fails anyway.
            options.shutdownTimeInterval = 0
            // Release-health sessions carry the SDK's persistent installation
            // ID as their distinct ID, so they stay off.
            options.enableAutoSessionTracking = false
            // Errors, crashes and hangs are all kept; no performance tracing
            // (tracesSampleRate stays unset).
            options.sampleRate = 1
            // Hangs: the SDK's V2 tracker (the iOS default in 9.x) reports a
            // main thread blocked for 2 s with every thread's stack, and a
            // hang the watchdog killed is sent as a fatal hang next launch.
            options.enableAppHangTracking = true
            options.appHangTimeoutInterval = 2
            // Watchdog and out-of-memory terminations, reported next launch.
            options.enableWatchdogTerminationTracking = true
            // MetricKit stays off: iOS delivers a diagnostic up to a day later,
            // so one recorded while crash reports were off could be sent after
            // an opt-in. Deferred until diagnostics can be filtered by their
            // time range against consented periods.
            options.enableMetricKit = false
            // Stack traces on any captured message, not only exceptions.
            options.attachStacktrace = true
            // App lifecycle, memory-warning and connectivity breadcrumbs. UI
            // and network breadcrumbs need swizzling, which stays off; the
            // allow-list below drops any other automatic crumb.
            options.enableAutoBreadcrumbTracking = true
            options.maxBreadcrumbs = 100
            options.enableNetworkBreadcrumbs = false
            options.enableCaptureFailedRequests = false
            options.enableUserInteractionTracing = false
            options.enableSwizzling = false
            options.beforeBreadcrumb = { @Sendable crumb in
                LiveReporting.filter(crumb, gate: gate)
            }
            options.beforeSend = { @Sendable event in
                gate.isAllowed ? LiveReporting.scrub(event) : nil
            }
        }
        sentryStarted = true
        let tags = Self.diagnosticTags(configuration: configuration)
        SentrySDK.configureScope { scope in
            for (key, value) in tags {
                scope.setTag(value: value, key: key)
            }
        }
        // Each queued block re-checks this run's gate, so a crumb or tag
        // still queued at opt-out never reaches a Sentry started later.
        DiagnosticTrail.shared.install(
            sink: { @Sendable crumb in
                LiveReporting.breadcrumbQueue.async {
                    guard gate.isAllowed else { return }
                    SentrySDK.addBreadcrumb(LiveReporting.breadcrumb(crumb))
                }
            },
            screenSink: { @Sendable screen in
                LiveReporting.breadcrumbQueue.async {
                    guard gate.isAllowed else { return }
                    SentrySDK.configureScope { $0.setTag(value: screen.token, key: "screen") }
                }
            })
        #endif
    }

    /// Opt-out. The gate closes first: from then on callbacks drop events and
    /// breadcrumbs, and every request to Sentry fails at its start. Sentry
    /// moves to a new cache generation, so the next consented launch starts
    /// empty and deletes this one. Nothing is deleted now, so nothing races
    /// the SDK's own shutdown. This process never starts Sentry again.
    private func stopCrashReports() {
        crashGate?.revoke()
        crashGate = nil
        DiagnosticTrail.shared.install(sink: nil, screenSink: nil)
        DiagnosticCacheStore.bumpGeneration(defaults)
        #if canImport(Sentry)
        if sentryStarted {
            SentrySDK.close()
            sentryStarted = false
        }
        #endif
    }

    /// Technical context for every event: build, device model, OS, locale and
    /// the screen on top. Never an account, a room or a name.
    private static func diagnosticTags(configuration: LiveReportingConfiguration) -> [String: String] {
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: &system.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
        return DiagnosticTags.make(appVersion: configuration.appVersion,
                                   build: configuration.buildNumber,
                                   machine: machine,
                                   osVersion: configuration.osVersion,
                                   localeIdentifier: Locale.current.identifier,
                                   screen: DiagnosticTrail.shared.currentScreen)
    }

    #if canImport(Sentry)
    /// Crash events keep only their type, mechanism type and shipped code
    /// frames. The rule set lives in AtumTelemetry as a plain-value function;
    /// this method is only the Sentry adapter in and out of that shape.
    nonisolated private static func scrub(_ event: Event) -> Event? {
        let snapshot = ScrubbableCrashEvent(
            message: event.message?.formatted,
            hasUser: event.user != nil,
            hasRequest: event.request != nil,
            breadcrumbCount: event.breadcrumbs?.count ?? 0,
            breadcrumbs: (event.breadcrumbs ?? []).map(raw),
            extraKeyCount: event.extra?.count ?? 0,
            transaction: event.transaction,
            tags: event.tags ?? [:],
            exceptions: (event.exceptions ?? []).map { exception in
                ScrubbableCrashEvent.Exception(
                    type: exception.type,
                    value: exception.value,
                    mechanism: exception.mechanism.map {
                        ScrubbableCrashEvent.Mechanism(type: $0.type,
                                                       hasData: $0.data?.isEmpty == false)
                    },
                    frames: exception.stacktrace?.frames.map(plain)
                )
            },
            threads: (event.threads ?? []).map { thread in
                ScrubbableCrashEvent.Thread(name: thread.name,
                                            frames: thread.stacktrace?.frames.map(plain))
            },
            debugImages: (event.debugMeta ?? []).map {
                ScrubbableCrashEvent.DebugImage(codeFile: $0.codeFile)
            },
            contexts: (event.context ?? [:]).mapValues { fields in
                fields.compactMapValues(contextValue)
            }
        )
        let clean = CrashEventScrubber.scrub(snapshot)

        // Fields outside the scrubbable shape that can carry identity or
        // content are cleared outright.
        event.error = nil
        event.serverName = nil
        event.context = clean.contexts.isEmpty ? nil : clean.contexts.mapValues { fields in
            fields.mapValues(contextObject)
        }
        if let stacktrace = event.stacktrace {
            apply(stacktrace.frames.map(plain).map(CrashEventScrubber.scrubFrame), to: stacktrace)
        }

        event.message = clean.message.map { SentryMessage(formatted: $0) }
        if !clean.hasUser { event.user = nil }
        if !clean.hasRequest { event.request = nil }
        event.breadcrumbs = clean.breadcrumbs.isEmpty ? nil : clean.breadcrumbs.map(breadcrumb)
        if clean.extraKeyCount == 0 { event.extra = nil }
        event.transaction = clean.transaction
        event.tags = clean.tags.isEmpty ? nil : clean.tags
        event.exceptions = event.exceptions?.enumerated().map { index, exception in
            guard index < clean.exceptions.count else { return exception }
            let cleanException = clean.exceptions[index]
            exception.type = cleanException.type
            exception.value = cleanException.value
            exception.module = nil
            if let mechanism = exception.mechanism {
                if let type = cleanException.mechanism?.type { mechanism.type = type }
                mechanism.desc = nil
                mechanism.helpLink = nil
            }
            exception.mechanism?.data = cleanException.mechanism?.hasData == true
                ? exception.mechanism?.data : nil
            apply(cleanException.frames, to: exception.stacktrace)
            return exception
        }
        event.threads = event.threads?.enumerated().map { index, thread in
            guard index < clean.threads.count else { return thread }
            let cleanThread = clean.threads[index]
            thread.name = cleanThread.name
            apply(cleanThread.frames, to: thread.stacktrace)
            return thread
        }
        if let images = event.debugMeta {
            event.debugMeta = images.enumerated().map { index, image in
                if index < clean.debugImages.count {
                    image.codeFile = clean.debugImages[index].codeFile
                }
                return image
            }
        }
        return event
    }

    /// Breadcrumbs reach Sentry's scope from a serial queue, so recording one
    /// never waits on the SDK's scope lock on the main thread, and a main
    /// thread stuck in a hang still gets its last crumbs in.
    nonisolated static let breadcrumbQueue = DispatchQueue(label: "com.atum.mobile.diagnostics.breadcrumbs",
                                                           qos: .utility)

    /// `beforeBreadcrumb`: the allow-list in `DiagnosticBreadcrumbPolicy`,
    /// applied to the app's own crumbs and the SDK's automatic ones alike.
    nonisolated private static func filter(_ crumb: Breadcrumb, gate: DiagnosticReportingGate) -> Breadcrumb? {
        guard let clean = gate.breadcrumb(raw(crumb)) else { return nil }
        apply(clean, to: crumb)
        return crumb
    }

    nonisolated private static func raw(_ crumb: Breadcrumb) -> DiagnosticBreadcrumb.Raw {
        var data: [String: String] = [:]
        for (key, value) in crumb.data ?? [:] {
            switch value {
            case let text as String: data[key] = text
            case let number as NSNumber: data[key] = number.stringValue
            default: continue
            }
        }
        let level: DiagnosticBreadcrumb.Level = switch crumb.level {
        case .debug: .debug
        case .warning: .warning
        case .error, .fatal: .error
        default: .info
        }
        return DiagnosticBreadcrumb.Raw(category: crumb.category, type: crumb.type, level: level,
                                        message: crumb.message, data: data, timestamp: crumb.timestamp)
    }

    nonisolated static func breadcrumb(_ clean: DiagnosticBreadcrumb.Raw) -> Breadcrumb {
        let crumb = Breadcrumb(level: .info, category: clean.category)
        apply(clean, to: crumb)
        if let timestamp = clean.timestamp { crumb.timestamp = timestamp }
        return crumb
    }

    nonisolated private static func apply(_ clean: DiagnosticBreadcrumb.Raw, to crumb: Breadcrumb) {
        crumb.category = clean.category
        crumb.type = clean.type
        crumb.message = clean.message
        crumb.origin = nil
        crumb.data = clean.data.isEmpty ? nil : clean.data
        crumb.level = switch clean.level {
        case .debug: .debug
        case .info: .info
        case .warning: .warning
        case .error: .error
        }
    }

    nonisolated private static func contextValue(_ value: Any) -> ScrubbableCrashEvent.ContextValue? {
        switch value {
        case let text as String:
            return .string(text)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            if CFNumberIsFloatType(number as CFNumber) { return .double(number.doubleValue) }
            return .int(number.int64Value)
        default:
            return nil
        }
    }

    nonisolated private static func contextObject(_ value: ScrubbableCrashEvent.ContextValue) -> Any {
        switch value {
        case let .string(text): text
        case let .int(number): NSNumber(value: number)
        case let .double(number): NSNumber(value: number)
        case let .bool(flag): NSNumber(value: flag)
        }
    }

    nonisolated private static func plain(_ frame: Frame) -> ScrubbableCrashEvent.Frame {
        ScrubbableCrashEvent.Frame(fileName: frame.fileName, package: frame.package,
                                   contextLine: frame.contextLine)
    }

    nonisolated private static func apply(_ cleanFrames: [ScrubbableCrashEvent.Frame]?,
                                         to stacktrace: SentryStacktrace?) {
        guard let cleanFrames, let stacktrace else { return }
        stacktrace.frames = zip(stacktrace.frames, cleanFrames).map { frame, cleanFrame in
            frame.fileName = cleanFrame.fileName
            frame.package = cleanFrame.package
            frame.contextLine = cleanFrame.contextLine
            return frame
        }
    }
    #endif
}
