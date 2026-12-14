import Foundation

// Crash and hang breadcrumbs: the "where" of a crash report. Every crumb is a
// closed kind from code (an enum case or a fixed snake_case token), never a
// message, a name, an ID or a URL. The app maps Sentry's `Breadcrumb` in and
// out of `DiagnosticBreadcrumb.Raw`; every allow-list decision lives here so it
// is unit-testable without the vendor SDK.

/// The categories the app writes. Anything else from the app is dropped.
public enum DiagnosticCategory: String, CaseIterable, Sendable {
    /// The screen kind on top (`home`, `chat:agent`, `settings`, ...).
    case nav
    /// Send taps, transcript follow changes, scroll-to-bottom requests and
    /// assistant replies starting or ending. No text.
    case chat
    /// Scene phase changes.
    case scene
    /// Matrix sync service state changes.
    case sync
    /// Request failure classes (closed codes such as `http_server_status`).
    case net
    /// Sign-in, resume and session-continuity stages with closed outcomes.
    case session
    /// Push permission, APNs and pusher stages.
    case push
    /// Key recovery stages.
    case recovery
}

/// The kind of chat on screen. Never the room or the other person.
public enum DiagnosticChatKind: String, CaseIterable, Sendable {
    case person, agent, group, company, unknown
    case appBot = "app_bot"
}

/// The coarse screen kind on top. Never a room, an app or a page identity.
public enum DiagnosticScreen: Equatable, Hashable, Sendable {
    case launch
    case signIn
    case home
    case chat(DiagnosticChatKind)
    case settings
    case store
    case drive
    case teamSpace
    case work
    case panel
    case appPage
    case sheet

    public var token: String {
        switch self {
        case .launch: "launch"
        case .signIn: "sign_in"
        case .home: "home"
        case let .chat(kind): "chat:" + kind.rawValue
        case .settings: "settings"
        case .store: "store"
        case .drive: "drive"
        case .teamSpace: "team_space"
        case .work: "work"
        case .panel: "panel"
        case .appPage: "app_page"
        case .sheet: "sheet"
        }
    }
}

public enum DiagnosticScenePhase: String, Sendable { case active, inactive, background }

public enum DiagnosticSyncState: String, Sendable { case idle, running, terminated, error, offline }

/// Why the transcript was asked to scroll to the bottom.
public enum DiagnosticScrollReason: String, Sendable {
    /// An automatic follow command (new rows while following).
    case follow
    /// The jump pill or another explicit jump.
    case jump
    /// Opening the chat.
    case open
    /// The person's own send re-pinned the transcript.
    case send
}

/// One typed breadcrumb from app code.
public enum DiagnosticBreadcrumb: Equatable, Sendable {
    case screen(DiagnosticScreen)
    /// The person tapped send; `following` is the transcript follow state at
    /// that moment and `media` whether attachments were sent.
    case sendTapped(following: Bool?, media: Bool)
    /// The transcript started or stopped following the newest row.
    case transcriptFollow(following: Bool)
    case transcriptScrollToBottom(DiagnosticScrollReason, animated: Bool)
    case replyStreaming(started: Bool)
    case scenePhase(DiagnosticScenePhase)
    case syncState(DiagnosticSyncState)
    /// `code` must be a closed failure class (`LiveAuthDiagnostics.code`).
    case requestFailed(phase: String, code: String)
    /// A `LiveFlowLog` stage line. `category` is one of session, push,
    /// recovery, chat; `stage`, `outcome` and `code` are closed tokens.
    case flow(DiagnosticCategory, stage: String, outcome: String, code: String?)

    public var record: Raw {
        switch self {
        case let .screen(screen):
            return Raw(category: DiagnosticCategory.nav.rawValue, type: "navigation",
                       message: "screen", data: ["to": screen.token])
        case let .sendTapped(following, media):
            var data = ["media": media ? "true" : "false"]
            if let following { data["following"] = following ? "true" : "false" }
            return Raw(category: DiagnosticCategory.chat.rawValue, type: "user",
                       message: "send_tapped", data: data)
        case let .transcriptFollow(following):
            return Raw(category: DiagnosticCategory.chat.rawValue,
                       message: "follow_changed", data: ["following": following ? "true" : "false"])
        case let .transcriptScrollToBottom(reason, animated):
            return Raw(category: DiagnosticCategory.chat.rawValue, message: "scroll_to_bottom",
                       data: ["reason": reason.rawValue, "animated": animated ? "true" : "false"])
        case let .replyStreaming(started):
            return Raw(category: DiagnosticCategory.chat.rawValue,
                       message: started ? "reply_started" : "reply_ended")
        case let .scenePhase(phase):
            return Raw(category: DiagnosticCategory.scene.rawValue, type: "navigation",
                       message: "phase", data: ["to": phase.rawValue])
        case let .syncState(state):
            return Raw(category: DiagnosticCategory.sync.rawValue,
                       level: state == .error ? .warning : .info,
                       message: "state", data: ["to": state.rawValue])
        case let .requestFailed(phase, code):
            return Raw(category: DiagnosticCategory.net.rawValue, type: "error", level: .warning,
                       message: "request_failed", data: ["phase": phase, "code": code])
        case let .flow(category, stage, outcome, code):
            var data = ["outcome": outcome]
            if let code { data["code"] = code }
            return Raw(category: category.rawValue, message: stage, data: data)
        }
    }

    public enum Level: String, Sendable { case debug, info, warning, error }

    /// A breadcrumb as plain values, in either direction across the vendor
    /// boundary. Data values are already strings; the adapter drops any value
    /// that is not a string, number or boolean before it gets here.
    public struct Raw: Equatable, Sendable {
        public var category: String
        public var type: String?
        public var level: Level
        public var message: String?
        public var data: [String: String]
        public var timestamp: Date?

        public init(category: String, type: String? = nil, level: Level = .info,
                    message: String? = nil, data: [String: String] = [:], timestamp: Date? = nil) {
            self.category = category
            self.type = type
            self.level = level
            self.message = message
            self.data = data
            self.timestamp = timestamp
        }
    }
}

/// The allow-list every breadcrumb passes on its way to the scope (Sentry's
/// `beforeBreadcrumb`) and again when an event leaves the phone (`beforeSend`).
public enum DiagnosticBreadcrumbPolicy {
    public static let maxDataKeys = 6
    public static let maxTokenLength = 48

    /// Data keys each app category may carry. Everything else is stripped.
    static let allowedKeys: [DiagnosticCategory: Set<String>] = [
        .nav: ["to"],
        .chat: ["following", "media", "reason", "animated", "outcome", "code"],
        .scene: ["to"],
        .sync: ["to"],
        .net: ["phase", "code"],
        .session: ["outcome", "code"],
        .push: ["outcome", "code"],
        .recovery: ["outcome", "code"]
    ]

    /// Sentry's own automatic breadcrumbs that are kept: app lifecycle,
    /// memory warnings and the coarse connection type. Their values are
    /// closed sets too.
    static let sdkLifecycleStates: Set<String> = ["foreground", "background", "active", "inactive"]
    static let sdkDeviceActions: Set<String> = ["LOW_MEMORY"]
    static let sdkConnectivity: Set<String> = ["wifi", "cellular", "ethernet", "none", "unknown"]

    static let allowedTypes: Set<String> = ["default", "navigation", "user", "error", "system",
                                            "connectivity", "info"]

    public static func sanitize(_ crumb: DiagnosticBreadcrumb.Raw) -> DiagnosticBreadcrumb.Raw? {
        if let category = DiagnosticCategory(rawValue: crumb.category) {
            return sanitizeApp(crumb, category: category)
        }
        return sanitizeSDK(crumb)
    }

    private static func sanitizeApp(_ crumb: DiagnosticBreadcrumb.Raw,
                                    category: DiagnosticCategory) -> DiagnosticBreadcrumb.Raw? {
        // An app crumb's message is its kind: a fixed token. Anything that
        // looks like free text drops the whole crumb rather than a guess at
        // a safe part of it.
        guard let message = crumb.message.flatMap(token) else { return nil }
        let keys = allowedKeys[category] ?? []
        var data: [String: String] = [:]
        for key in crumb.data.keys.sorted() where keys.contains(key) {
            guard data.count < maxDataKeys, let value = crumb.data[key].flatMap(token) else { continue }
            data[key] = value
        }
        return DiagnosticBreadcrumb.Raw(category: category.rawValue, type: type(crumb.type),
                                        level: crumb.level, message: message, data: data,
                                        timestamp: crumb.timestamp)
    }

    private static func sanitizeSDK(_ crumb: DiagnosticBreadcrumb.Raw) -> DiagnosticBreadcrumb.Raw? {
        let kept: (key: String, value: String)
        switch crumb.category {
        case "app.lifecycle":
            guard let state = crumb.data["state"], sdkLifecycleStates.contains(state) else { return nil }
            kept = ("state", state)
        case "device.event":
            guard let action = crumb.data["action"], sdkDeviceActions.contains(action) else { return nil }
            kept = ("action", action)
        case "device.connectivity":
            guard let value = crumb.data["connectivity"]?.lowercased(),
                  sdkConnectivity.contains(value) else { return nil }
            kept = ("connectivity", value)
        default:
            return nil
        }
        return DiagnosticBreadcrumb.Raw(category: crumb.category, type: type(crumb.type),
                                        level: crumb.level, message: nil,
                                        data: [kept.key: kept.value], timestamp: crumb.timestamp)
    }

    /// A closed token: lower-case ASCII letters, digits and `_ . : -`, at
    /// most `maxTokenLength` characters. IDs (`!`, `@`, `$`), URLs (`/`),
    /// e-mail addresses, spaces and non-ASCII text never match.
    static func token(_ value: String) -> String? {
        guard !value.isEmpty, value.utf8.count <= maxTokenLength else { return nil }
        for byte in value.utf8 {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "_"), UInt8(ascii: "."), UInt8(ascii: ":"), UInt8(ascii: "-"):
                continue
            default:
                return nil
            }
        }
        return value
    }

    private static func type(_ value: String?) -> String? {
        guard let value, allowedTypes.contains(value) else { return nil }
        return value
    }
}

/// Keeps a runaway loop from flooding the breadcrumb buffer (Sentry keeps
/// the newest `maxBreadcrumbs`). The same crumb repeated within
/// `duplicateWindow` is dropped, and each category gets at most
/// `perCategoryLimit` crumbs per `window`. The first crumbs of a loop still
/// land, which is the evidence we want.
public struct DiagnosticThrottle: Sendable {
    public let window: TimeInterval
    public let perCategoryLimit: Int
    public let duplicateWindow: TimeInterval

    private var windowStart: [String: TimeInterval] = [:]
    private var windowCount: [String: Int] = [:]
    private var last: (crumb: DiagnosticBreadcrumb.Raw, at: TimeInterval)?

    public init(window: TimeInterval = 10, perCategoryLimit: Int = 25, duplicateWindow: TimeInterval = 1) {
        self.window = window
        self.perCategoryLimit = perCategoryLimit
        self.duplicateWindow = duplicateWindow
    }

    public mutating func admit(_ crumb: DiagnosticBreadcrumb.Raw, now: TimeInterval) -> Bool {
        var comparable = crumb
        comparable.timestamp = nil
        if let last, last.crumb == comparable, now - last.at < duplicateWindow {
            return false
        }
        let category = crumb.category
        if let start = windowStart[category], now - start < window {
            guard (windowCount[category] ?? 0) < perCategoryLimit else { return false }
            windowCount[category, default: 0] += 1
        } else {
            windowStart[category] = now
            windowCount[category] = 1
        }
        last = (comparable, now)
        return true
    }
}

/// The screen on top: the base screen the shell shows (tab, chat, Settings)
/// with any panel or app page presented over it.
public struct DiagnosticScreenTracker: Sendable {
    public private(set) var base: DiagnosticScreen = .launch
    public private(set) var overlays: [DiagnosticScreen] = []

    public init() {}

    public var current: DiagnosticScreen { overlays.last ?? base }

    /// Returns the new current screen when it changed.
    public mutating func setBase(_ screen: DiagnosticScreen) -> DiagnosticScreen? {
        let before = current
        base = screen
        return current == before ? nil : current
    }

    public mutating func push(_ overlay: DiagnosticScreen) -> DiagnosticScreen? {
        let before = current
        overlays.append(overlay)
        return current == before ? nil : current
    }

    /// Removes the newest matching overlay; an unmatched pop changes nothing.
    public mutating func pop(_ overlay: DiagnosticScreen) -> DiagnosticScreen? {
        guard let index = overlays.lastIndex(of: overlay) else { return nil }
        let before = current
        overlays.remove(at: index)
        return current == before ? nil : current
    }
}

/// Searchable event tags: technical context, never identity.
public enum DiagnosticTags {
    public static let allowedKeys: Set<String> = ["app.version", "app.build", "device.family",
                                                  "device.model", "os.version", "locale", "screen"]

    public static func make(appVersion: String, build: String, machine: String, osVersion: String,
                            localeIdentifier: String, screen: DiagnosticScreen?) -> [String: String] {
        var tags = ["app.version": TelemetrySanitizer.version(appVersion),
                    "app.build": TelemetrySanitizer.build(build),
                    "device.family": deviceFamily(machine),
                    "device.model": deviceModel(machine),
                    "os.version": TelemetrySanitizer.osVersion(osVersion),
                    "locale": locale(localeIdentifier)]
        if let screen { tags["screen"] = screen.token }
        return tags
    }

    /// Keeps only allow-listed keys whose values are short and safe.
    public static func sanitize(_ tags: [String: String]) -> [String: String] {
        var clean: [String: String] = [:]
        for (key, value) in tags where allowedKeys.contains(key) {
            if let safe = safeValue(value) { clean[key] = safe }
        }
        return clean
    }

    /// `iPhone17,1` → `iPhone`. Simulators report their host architecture.
    public static func deviceFamily(_ machine: String) -> String {
        for family in ["iPhone", "iPad", "iPod", "Watch", "AppleTV", "RealityDevice", "Mac"]
        where machine.hasPrefix(family) {
            return family
        }
        if machine == "arm64" || machine == "x86_64" { return "simulator" }
        return "unknown"
    }

    /// The hardware model identifier (`iPhone17,1`): a model, not a device.
    public static func deviceModel(_ machine: String) -> String {
        let allowed = machine.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == ","
        }
        return allowed && !machine.isEmpty && machine.count <= 24 ? machine : "unknown"
    }

    /// Language and region only (`vi_VN`); any script, calendar or other
    /// extension is dropped.
    public static func locale(_ identifier: String) -> String {
        let base = identifier.split(separator: "@").first.map(String.init) ?? ""
        let parts = base.split(whereSeparator: { $0 == "_" || $0 == "-" }).map(String.init)
        guard let language = parts.first, (2...3).contains(language.count),
              language.allSatisfy({ $0.isASCII && $0.isLetter }) else { return "unknown" }
        let region = parts.dropFirst().last.flatMap { part -> String? in
            guard part.count == 2 || part.count == 3,
                  part.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
            return part.uppercased()
        }
        return region.map { language.lowercased() + "_" + $0 } ?? language.lowercased()
    }

    private static func safeValue(_ value: String) -> String? {
        guard !value.isEmpty, value.utf8.count <= 32 else { return nil }
        let ok = value.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "._:,-+".unicodeScalars.contains(scalar))
        }
        return ok ? value : nil
    }
}

/// The crash-report switch for one consented Sentry run, read from Sentry's
/// callbacks on any thread. It is one-way: `revoke()` closes it for good, and
/// the next opt-in starts Sentry with a new gate, so callbacks, queued events
/// and breadcrumbs from an earlier run can never pass a later consent.
public final class DiagnosticReportingGate: @unchecked Sendable {
    private let lock = NSLock()
    private var allowed = true

    public init() {}

    public var isAllowed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return allowed
    }

    public func revoke() {
        lock.lock()
        allowed = false
        lock.unlock()
    }

    /// `beforeBreadcrumb`: nothing while crash reports are off, otherwise the
    /// allow-listed, sanitized crumb or nothing.
    public func breadcrumb(_ crumb: DiagnosticBreadcrumb.Raw) -> DiagnosticBreadcrumb.Raw? {
        isAllowed ? DiagnosticBreadcrumbPolicy.sanitize(crumb) : nil
    }

    /// `beforeSend`: nothing while crash reports are off, otherwise the
    /// scrubbed event.
    public func event(_ event: ScrubbableCrashEvent) -> ScrubbableCrashEvent? {
        isAllowed ? CrashEventScrubber.scrub(event) : nil
    }
}

/// The app-wide trail. App code records typed breadcrumbs from any thread;
/// the trail throttles them, tracks the screen on top and hands each
/// admitted crumb to the installed sink (Sentry), which is nil while crash
/// reports are off or unconfigured.
public final class DiagnosticTrail: @unchecked Sendable {
    public typealias Sink = @Sendable (DiagnosticBreadcrumb.Raw) -> Void
    public typealias ScreenSink = @Sendable (DiagnosticScreen) -> Void

    public static let shared = DiagnosticTrail()

    private let lock = NSLock()
    private let clock: @Sendable () -> TimeInterval
    private var throttle = DiagnosticThrottle()
    private var screens = DiagnosticScreenTracker()
    private var following: Bool?
    private var sink: Sink?
    private var screenSink: ScreenSink?

    public init(clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
    }

    public func install(sink: Sink?, screenSink: ScreenSink?) {
        lock.lock()
        self.sink = sink
        self.screenSink = screenSink
        let screen = screens.current
        lock.unlock()
        if sink != nil { screenSink?(screen) }
    }

    public var currentScreen: DiagnosticScreen {
        lock.lock()
        defer { lock.unlock() }
        return screens.current
    }

    /// The last transcript follow state recorded, for the send crumb.
    public var lastFollowing: Bool? {
        lock.lock()
        defer { lock.unlock() }
        return following
    }

    public func record(_ crumb: DiagnosticBreadcrumb) {
        if case let .transcriptFollow(value) = crumb {
            lock.lock()
            let changed = following != value
            following = value
            lock.unlock()
            guard changed else { return }
        }
        forward(crumb.record)
    }

    /// A new base screen also forgets the transcript follow state: the next
    /// chat reports its own.
    public func setBaseScreen(_ screen: DiagnosticScreen) {
        lock.lock()
        let baseChanged = screens.base != screen
        let changed = screens.setBase(screen)
        if baseChanged { following = nil }
        lock.unlock()
        if let changed { screenChanged(changed) }
    }

    public func pushOverlay(_ screen: DiagnosticScreen) {
        lock.lock()
        let changed = screens.push(screen)
        lock.unlock()
        if let changed { screenChanged(changed) }
    }

    public func popOverlay(_ screen: DiagnosticScreen) {
        lock.lock()
        let changed = screens.pop(screen)
        lock.unlock()
        if let changed { screenChanged(changed) }
    }

    private func screenChanged(_ screen: DiagnosticScreen) {
        lock.lock()
        let screenSink = sink == nil ? nil : self.screenSink
        lock.unlock()
        screenSink?(screen)
        forward(DiagnosticBreadcrumb.screen(screen).record)
    }

    private func forward(_ crumb: DiagnosticBreadcrumb.Raw) {
        var stamped = crumb
        stamped.timestamp = Date()
        let now = clock()
        lock.lock()
        guard let sink, throttle.admit(stamped, now: now) else {
            lock.unlock()
            return
        }
        lock.unlock()
        sink(stamped)
    }
}
