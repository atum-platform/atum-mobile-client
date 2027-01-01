import AtumChat
import CryptoKit
import Darwin
import Foundation

// REQ-T3-MOBILE-LITERAL-GRAFT-01 P1-D2 / WH5: the native half of the host bridge.
// Pure Foundation so SwiftPM tests cover every rule. The app links the
// `expo-brownfield` transport and runtime behind `canImport(AtumWorkMobile)`
// (`ios/App/Work/AtumWorkHostBridge.swift`).
//
// Wire contract, matching `apps/mobile/src/atum/hostBridge.ts`:
//   JS → native requests  {id, op, generation, …}   peers.get (optional forceRefresh),
//                                                   peers.issueCredential (optional probeOutcome)
//   native → JS replies   {replyTo, generation, payload}
//   native → JS pushes    peers.snapshot {generation, payload}, account.teardown {id, generation},
//                         chrome.update, chrome.search {generation, query, active},
//                         chrome.action {generation, action}
//   JS → native events    peers.requireReconnect, transport.failed, account.cleanupRequired,
//                         account.teardown.ack, link.open, chrome.state, chrome.rootState
// Every message carries the native account generation; anything else is dropped.

/// One expo-brownfield message: JSON-compatible values only.
public typealias WorkGraftMessage = [String: Any]

@MainActor
public protocol WorkGraftMessageTransport: AnyObject {
    func send(_ message: WorkGraftMessage)
}

// MARK: - Chrome (tab bar and root header)

/// What T3's navigation-state seam reports (`chrome.ts`, P1-D1). The host hides
/// Atum's tab bar while T3 has pushed a screen or the keyboard is up, and
/// Atum's root header only while T3 has pushed a screen.
public struct WorkGraftChromeState: Equatable, Sendable {
    public var depth: Int
    public var keyboardVisible: Bool

    public static let root = WorkGraftChromeState(depth: 0, keyboardVisible: false)

    public init(depth: Int, keyboardVisible: Bool) {
        self.depth = depth
        self.keyboardVisible = keyboardVisible
    }

    init?(message: WorkGraftMessage) {
        guard let depth = WorkGraftWire.integer(message["depth"]), (0...1_000).contains(depth),
              let keyboard = WorkGraftWire.boolean(message["keyboardVisible"]) else { return nil }
        self.init(depth: Int(depth), keyboardVisible: keyboard)
    }

    public var hidesTabBar: Bool { depth > 0 || keyboardVisible }

    /// Hidden only while the Work tab is selected and a ready runtime reported
    /// it. Switching away, a teardown or an unmounted runtime always restores it.
    public static func hidesTabBar(_ state: WorkGraftChromeState, workSelected: Bool, mounted: Bool) -> Bool {
        workSelected && mounted && state.hidesTabBar
    }

    /// Atum's `PhoneRootHeader` stands over T3's root screen only. The keyboard
    /// never hides it: the header's own search field may be what raised it.
    public static func showsRootHeader(_ state: WorkGraftChromeState, workSelected: Bool, mounted: Bool) -> Bool {
        workSelected && mounted && state.depth == 0
    }
}

/// What T3's root screen reports for the native header's "+" menu
/// (`chrome.rootState`). Absent or null fields take the default; a field of the
/// wrong type makes the whole message malformed, and it is ignored.
public struct WorkGraftRootState: Equatable, Sendable {
    public static let maxBannerLength = 200

    public var canNewTask: Bool
    public var canNewProject: Bool
    public var activeTab: String
    /// T3's own line about the connection ("Reconnecting…"), nil when connected.
    public var connectionBanner: String?

    /// Before T3 reports, and after any teardown: nothing can be created.
    public static let initial = WorkGraftRootState()

    public init(canNewTask: Bool = false, canNewProject: Bool = false, activeTab: String = "",
                connectionBanner: String? = nil) {
        self.canNewTask = canNewTask
        self.canNewProject = canNewProject
        self.activeTab = activeTab
        self.connectionBanner = connectionBanner
    }

    init?(message: WorkGraftMessage) {
        func present(_ key: String) -> Any? { message[key].flatMap { $0 is NSNull ? nil : $0 } }
        for key in ["canNewTask", "canNewProject"] where present(key) != nil {
            guard WorkGraftWire.boolean(message[key]) != nil else { return nil }
        }
        for key in ["activeTab", "connectionBanner"] where present(key) != nil {
            guard message[key] is String else { return nil }
        }
        let banner = WorkGraftWire.line(message["connectionBanner"] as? String ?? "", max: Self.maxBannerLength)
            .trimmingCharacters(in: .whitespaces)
        self.init(canNewTask: WorkGraftWire.boolean(message["canNewTask"]) ?? false,
                  canNewProject: WorkGraftWire.boolean(message["canNewProject"]) ?? false,
                  activeTab: WorkGraftWire.string(message["activeTab"], max: 64) ?? "",
                  connectionBanner: banner.isEmpty ? nil : banner)
    }
}

/// What the native header asks T3's root screen to do (`chrome.action`).
public enum WorkGraftChromeAction: String, CaseIterable, Sendable {
    case newTask, newProject, openEnvironments, openSettings
}

/// The native header's search as T3 receives it (`chrome.search`).
public struct WorkGraftSearch: Equatable, Sendable {
    /// UTF-16 units, so JS `query.length` never exceeds it.
    public static let maxLength = 512
    public static let cleared = WorkGraftSearch(query: "", active: false)

    public let query: String
    public let active: Bool

    public init(query: String, active: Bool) {
        self.query = WorkGraftWire.line(query, max: Self.maxLength)
        self.active = active
    }
}

// MARK: - Links

/// What the host does with a `link.open` from T3 (plan §4.2 "Links"). Every
/// link goes through `LinkPolicy`; nothing opens the Safari app directly.
public enum WorkGraftLinkAction: Equatable, Sendable {
    /// `SFSafariViewController` inside Atum.
    case openInApp(URL)
    /// A purchase host or commerce path: the reused `linkHeld` line.
    case held
    /// Loopback or private network: "Previews open on your Mac".
    case previewOnMac
    /// Not a web link: nothing happens.
    case refuse
}

public enum WorkGraftLinkPolicy {
    public static let maxLength = 8_192

    public static func classify(_ raw: String) -> WorkGraftLinkAction {
        guard !raw.isEmpty, raw.count <= maxLength,
              let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              var host = url.host?.lowercased(), !host.isEmpty else { return .refuse }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        while host.hasSuffix(".") { host.removeLast() }
        switch LinkPolicy.decision(for: url) {
        case .refuse: return .refuse
        case .hold: return .held
        case .openInApp(let target):
            if isLocal(host) { return .previewOnMac }
            // Graft links also hold a provider's pricing, upgrade or billing page.
            let segments = target.path.split(separator: "/").map(String.init)
            return segments.contains(where: LinkPolicy.isCommerceRoute) ? .held : .openInApp(target)
        }
    }

    /// Loopback, link-local, private and carrier-grade NAT ranges, `.local`,
    /// `.localhost` and single-label hosts all live on the person's network.
    static func isLocal(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local")
            || host.hasSuffix(".internal") || host.hasSuffix(".lan") || host.hasSuffix(".home.arpa") {
            return true
        }
        if host.contains(":") {
            let v6 = host.split(separator: "%").first.map(String.init) ?? host
            var address = in6_addr()
            guard inet_pton(AF_INET6, v6, &address) == 1 else { return true }
            return withUnsafeBytes(of: address) { bytes in
                bytes.prefix(12).allSatisfy { $0 == 0 }
                    || (bytes.prefix(10).allSatisfy { $0 == 0 } && bytes[10] == 255 && bytes[11] == 255)
                    || bytes[0] & 0xfe == 0xfc || (bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80)
            }
        }
        // WebKit also recognizes abbreviated, hexadecimal and octal IPv4.
        var address = in_addr()
        if inet_aton(host, &address) == 1 {
            let value = UInt32(bigEndian: address.s_addr)
            let a = value >> 24, b = (value >> 16) & 255
            return a == 0 || a == 10 || a == 127 || (a == 169 && b == 254) || (a == 172 && (16...31).contains(b))
                || (a == 192 && b == 168) || (a == 100 && (64...127).contains(b))
        }
        if host.allSatisfy({ $0.isNumber || $0 == "." }) { return true }
        return !host.contains(".")
    }
}

// MARK: - Owner token

public extension WorkGraftAccess {
    /// The graft's owner token for one account installation. The installation
    /// generation is a random UUID minted at each sign-in and restored from the
    /// account's private session, so the token changes on every new binding.
    /// Hashed, so the value JS stores is never an identifier used elsewhere.
    static func ownerToken(installationGeneration: UUID) -> UUID {
        let digest = SHA256.hash(data: Data(("atum.work.graft.owner.v1/" + installationGeneration.uuidString).utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

// MARK: - Wire helpers

enum WorkGraftWire {
    static let maxSafeInteger: Int64 = 9_007_199_254_740_991

    /// A non-negative JS safe integer. Booleans and fractions are refused.
    static func integer(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double >= 0, double <= Double(maxSafeInteger), double.rounded() == double else {
            return nil
        }
        return Int64(double)
    }

    static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    static func string(_ value: Any?, max: Int = 512) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.count > max ? nil : trimmed
    }

    /// Host chrome points, as `chrome.ts` sanitizes them: 0...200, to the half point.
    static func inset(_ value: Double) -> NSNumber {
        guard value.isFinite, value > 0 else { return 0 }
        return NSNumber(value: min(200, (value * 2).rounded() / 2))
    }

    /// One line of text: no line breaks or control characters, at most `max`
    /// UTF-16 units, never cutting a character in half.
    static func line(_ text: String, max: Int) -> String {
        var result = "", units = 0
        for character in text {
            let kept = character.unicodeScalars.filter {
                ![.control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
            }
            let piece = String(String.UnicodeScalarView(kept))
            units += piece.utf16.count
            guard units <= max else { break }
            result += piece
        }
        return result
    }

    static func object<T: Encodable>(_ value: T) -> Any? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    static func normalized(_ raw: [String: Any?]) -> WorkGraftMessage {
        raw.compactMapValues { $0 }
    }
}

// MARK: - Host bridge

/// The native end of the graft's message bridge for one process. The lifecycle
/// owns it as its `WorkGraftBridge`; a ready generation binds a `WorkPeerBridge`.
@MainActor
public final class WorkGraftHostBridge: WorkGraftBridge {
    public struct Hooks {
        /// Record a tunnel origin for the wipe (`WorkGraftLifecycle.recordTunnelOrigin`).
        /// Returning false keeps the snapshot or credential away from JS.
        public var recordOrigin: @MainActor (_ origin: String, _ generation: UInt64) -> Bool
        /// JS refused to start under a foreign owner token (`accountFence.ts`).
        public var cleanupRequired: @MainActor () -> Void
        /// Native user confirmation gate for every `user_reconnect` request.
        /// Fails closed (`false`) unless explicitly confirmed by the user in native UI.
        public var confirmReconnect: @MainActor (String) async -> Bool = { _ in false }
        public var dismissReconnect: @MainActor () -> Void = {}
        public var openLink: @MainActor (WorkGraftLinkAction) -> Void
        public var chromeChanged: @MainActor (WorkGraftChromeState) -> Void
        public var rootStateChanged: @MainActor (WorkGraftRootState) -> Void = { _ in }
        /// The bound generation was invalidated (teardown has begun).
        public var invalidated: @MainActor () -> Void

        public init(recordOrigin: @escaping @MainActor (String, UInt64) -> Bool,
                    cleanupRequired: @escaping @MainActor () -> Void = {},
                    openLink: @escaping @MainActor (WorkGraftLinkAction) -> Void = { _ in },
                    chromeChanged: @escaping @MainActor (WorkGraftChromeState) -> Void = { _ in },
                    invalidated: @escaping @MainActor () -> Void = {}) {
            self.recordOrigin = recordOrigin
            self.cleanupRequired = cleanupRequired
            self.openLink = openLink
            self.chromeChanged = chromeChanged
            self.invalidated = invalidated
        }
    }

    public enum TransportError: Error, Sendable { case notConnected }

    public static let contract = "atum.work.host/1"

    public private(set) var generation: UInt64?
    public private(set) var chrome: WorkGraftChromeState = .root
    /// T3's last root report for the bound generation; nil until its first one,
    /// when nothing in JS is listening for `chrome.action` yet.
    public private(set) var rootState: WorkGraftRootState?
    public var hooks: Hooks

    private weak var transport: (any WorkGraftMessageTransport)?
    private var peers: WorkPeerBridge?
    private var recorded: Set<String> = []
    private var reconnectRevision: UInt64 = 0
    private var teardown: (id: String, generation: UInt64, complete: @Sendable () -> Void)?
    private var requests: [UUID: Task<Void, Never>] = [:]
    private var sequence: UInt64 = 0
    /// What JS was last told, per generation: sent again at its first root report.
    private var insets: (bottom: NSNumber, top: NSNumber)?
    private var search = WorkGraftSearch.cleared

    public init(hooks: Hooks) {
        self.hooks = hooks
    }

    /// Attach the runtime's transport. Messages are only sent while attached.
    public func connect(_ transport: any WorkGraftMessageTransport) { self.transport = transport }

    /// Bind the ready generation before the React Native view loads.
    public func bind(generation: UInt64, peers: WorkPeerBridge) {
        if let bound = self.generation, bound != generation { invalidateGeneration(bound) }
        teardown = nil
        cancelReconnect()
        self.generation = generation
        self.peers = peers
        recorded.removeAll()
        insets = nil
        search = .cleared
    }

    /// The `initialProps` of the React Native root view: no secret, no account
    /// identifier. `nativeRootHeader` tells JS to draw no header, logo or title
    /// of its own at its root. `topHeaderInset` is the height of Atum's header
    /// below the system's top safe area; JS adds it to its own `insets.top`.
    public static func initialProps(generation: UInt64, ownerToken: String, bottomTabBarInset: Double,
                                    topHeaderInset: Double) -> [String: Any] {
        ["contract": contract, "generation": NSNumber(value: generation), "ownerToken": ownerToken,
         "bottomTabBarInset": WorkGraftWire.inset(bottomTabBarInset),
         "topHeaderInset": WorkGraftWire.inset(topHeaderInset), "nativeRootHeader": true]
    }

    /// The peer bridge's snapshot sink: origins are recorded first, then pushed.
    public func publish(_ snapshot: WorkPeerBridge.Snapshot) {
        guard snapshot.generation == generation, deliverable(snapshot),
              let payload = WorkGraftWire.object(snapshot) else { return }
        send(["op": "peers.snapshot", "generation": NSNumber(value: snapshot.generation), "payload": payload])
    }

    /// Retires any in-flight `user_reconnect` confirmation (tab switch, revocation, teardown).
    public func cancelReconnect() {
        reconnectRevision &+= 1
        hooks.dismissReconnect()
        peers?.cancelUserReconnects()
    }

    public func refresh(_ reason: WorkPeerBridge.RefreshReason) {
        guard let peers else { return }
        track { _ = try? await peers.refreshHosts(reason: reason) }
    }

    public func enterBackground() { peers?.enterBackground() }

    public func sendHostChrome(bottomTabBarInset: Double, topHeaderInset: Double) {
        guard generation != nil else { return }
        insets = (WorkGraftWire.inset(bottomTabBarInset), WorkGraftWire.inset(topHeaderInset))
        sendInsets()
    }

    private func sendInsets() {
        guard let generation, let insets else { return }
        send(["op": "chrome.update", "generation": NSNumber(value: generation),
              "bottomTabBarInset": insets.bottom, "topHeaderInset": insets.top])
    }

    /// The native header's search changed. The same value is sent once.
    public func sendSearch(_ next: WorkGraftSearch) {
        guard generation != nil, next != search else { return }
        search = next
        sendSearch()
    }

    private func sendSearch() {
        guard let generation else { return }
        send(["op": "chrome.search", "generation": NSNumber(value: generation), "query": search.query,
              "active": search.active])
    }

    /// False when nothing in JS can act on it: no runtime, or its root screen
    /// has not reported yet. The caller then falls back to a native screen.
    @discardableResult
    public func sendAction(_ action: WorkGraftChromeAction) -> Bool {
        guard let generation, transport != nil, rootState != nil else { return false }
        send(["op": "chrome.action", "generation": NSNumber(value: generation), "action": action.rawValue])
        return true
    }

    // MARK: Incoming

    public func receive(_ raw: [String: Any?]) { receive(WorkGraftWire.normalized(raw)) }

    public func receive(_ message: WorkGraftMessage) {
        guard let op = message["op"] as? String, let stamped = WorkGraftWire.integer(message["generation"]) else {
            return
        }
        if op == "account.teardown.ack" {
            // Acknowledges the outgoing generation, which is no longer bound.
            guard let pending = teardown, pending.generation == stamped,
                  message["id"] as? String == pending.id else { return }
            teardown = nil
            pending.complete()
            return
        }
        let id = message["id"] as? String
        guard let generation, stamped == Int64(generation), let peers else {
            if let id { reply(id, generation: stamped, payload: WorkPeerBridge.Failure(.staleGeneration)) }
            return
        }
        switch op {
        case "peers.get":
            guard let id else { return }
            let rawForce = message["forceRefresh"].flatMap { $0 is NSNull ? nil : $0 }
            let forceRefresh: Bool
            if let rawForce {
                guard let parsed = WorkGraftWire.boolean(rawForce) else {
                    return reply(id, generation: Int64(generation), payload: WorkPeerBridge.Failure(.unavailable))
                }
                forceRefresh = parsed
            } else {
                forceRefresh = false
            }
            track { [weak self] in await self?.peersGet(id, generation, peers, forceRefresh: forceRefresh) }
        case "peers.issueCredential":
            guard let id else { return }
            issue(id, generation, peers, message)
        case "peers.requireReconnect":
            guard let device = WorkGraftWire.string(message["deviceServiceId"]),
                  let environment = WorkGraftWire.string(message["environmentId"]) else { return }
            cancelReconnect()
            try? peers.requireReconnect(generation: generation, deviceServiceId: device, environmentId: environment)
        case "transport.failed":
            let codes: Set<String> = ["timeout", "dns", "tls", "connection_lost", "tunnel_5xx",
                                      "socket_closed", "unreachable", "dpop_required"]
            guard WorkGraftWire.string(message["environmentId"]) != nil,
                  let code = message["code"] as? String, codes.contains(code) else { return }
            refresh(.transportFailed)
        case "account.cleanupRequired":
            guard message["reason"] as? String == "owner_mismatch" else { return }
            hooks.cleanupRequired()
        case "link.open":
            guard let url = message["url"] as? String else { return }
            hooks.openLink(WorkGraftLinkPolicy.classify(url))
        case "chrome.state":
            guard let state = WorkGraftChromeState(message: message), state != chrome else { return }
            chrome = state
            hooks.chromeChanged(state)
        case "chrome.rootState":
            guard let state = WorkGraftRootState(message: message), state != rootState else { return }
            let first = rootState == nil
            rootState = state
            if first {
                // The bundle was still loading: repeat what it may have missed.
                sendInsets()
                if search != .cleared { sendSearch() }
            }
            hooks.rootStateChanged(state)
        default:
            return
        }
    }

    private func peersGet(_ id: String, _ generation: UInt64, _ peers: WorkPeerBridge, forceRefresh: Bool) async {
        do {
            let snapshot: WorkPeerBridge.Snapshot
            if !forceRefresh, let current = peers.snapshot {
                snapshot = current
            } else {
                snapshot = try await peers.refreshHosts(reason: .discovery)
            }
            guard self.generation == generation, deliverable(snapshot) else {
                return reply(id, generation: Int64(generation), payload: WorkPeerBridge.Failure(.unavailable))
            }
            reply(id, generation: Int64(generation), payload: snapshot)
        } catch {
            reply(id, generation: Int64(generation),
                  payload: error as? WorkPeerBridge.Failure ?? WorkPeerBridge.Failure(.unavailable))
        }
    }

    private func issue(_ id: String, _ generation: UInt64, _ peers: WorkPeerBridge, _ message: WorkGraftMessage) {
        guard let device = WorkGraftWire.string(message["deviceServiceId"]),
              let environment = WorkGraftWire.string(message["environmentId"]),
              let reason = (message["reason"] as? String).flatMap(WorkPeerBridge.Reason.init(rawValue:)) else {
            return reply(id, generation: Int64(generation), payload: WorkPeerBridge.Failure(.unavailable))
        }
        let rawProbe = message["probeOutcome"].flatMap { $0 is NSNull ? nil : $0 }
        let probeOutcome = rawProbe.map(Self.verdict)
        let revision = reconnectRevision
        track { [weak self] in
            do {
                var approved = false
                if reason == .userReconnect, self?.generation == generation, self?.reconnectRevision == revision,
                   let peer = peers.snapshot?.peers.first(where: {
                       $0.deviceServiceId == device && $0.environmentId == environment && $0.status == .ready
                   }) {
                    approved = await self?.hooks.confirmReconnect(peer.displayName) == true
                }
                // Revocation or leaving Work retires confirmations that have
                // not started an exchange yet.
                if reason == .userReconnect, self?.reconnectRevision != revision { approved = false }
                let issued = try await peers.issueCredential(
                    generation: generation, deviceServiceId: device, environmentId: environment, reason: reason,
                    probeOutcome: probeOutcome, nativeReconnectTap: approved)
                guard let self else { return }
                guard self.generation == generation,
                      reason != .userReconnect || self.reconnectRevision == revision,
                      self.hooks.recordOrigin(issued.credential.httpBaseUrl, generation) else {
                    return self.reply(id, generation: Int64(generation), payload: WorkPeerBridge.Failure(.unavailable))
                }
                self.recorded.insert(issued.credential.httpBaseUrl)
                self.reply(id, generation: Int64(generation), payload: issued)
            } catch {
                self?.reply(id, generation: Int64(generation),
                            payload: error as? WorkPeerBridge.Failure ?? WorkPeerBridge.Failure(.unavailable))
            }
        }
    }

    /// Every origin a snapshot hands JS is recorded for the wipe first.
    private func deliverable(_ snapshot: WorkPeerBridge.Snapshot) -> Bool {
        guard let generation else { return false }
        for origin in Set(snapshot.peers.compactMap(\.httpBaseUrl)) where !recorded.contains(origin) {
            guard hooks.recordOrigin(origin, generation) else { return false }
            recorded.insert(origin)
        }
        return true
    }

    private func reply<T: Encodable>(_ id: String, generation: Int64, payload: T) {
        // A late completion for an outgoing generation never carries a credential.
        let body: Any? = Int64(exactly: self.generation ?? .max) == generation
            ? WorkGraftWire.object(payload) : WorkGraftWire.object(WorkPeerBridge.Failure(.staleGeneration))
        guard let body else { return }
        send(["replyTo": id, "generation": NSNumber(value: generation), "payload": body])
    }

    private func send(_ message: WorkGraftMessage) { transport?.send(message) }

    private func track(_ work: @escaping @MainActor () async -> Void) {
        let key = UUID()
        requests[key] = Task { [weak self] in
            await work()
            self?.requests[key] = nil
        }
    }

    static func verdict(_ payload: Any?) -> WorkPeerBridge.Probe {
        guard let body = payload as? [String: Any], let kind = body["kind"] as? String else { return .ambiguous }
        let event = WorkGraftWire.integer(body["eventId"]).map { UInt64($0) }
        switch kind {
        case "session_expired": return event.map { .expired(event: $0) } ?? .ambiguous
        case "credential_unusable": return event.map { .credentialUnusable(event: $0) } ?? .ambiguous
        case "session_revoked": return .revoked
        case "clock_skew": return .clockSkew
        case "needs_update": return .needsUpdate
        case "restricted": return .restricted
        case "denied": return .denied
        // Healthy or a transient transport failure: no exchange, credentials kept.
        case "valid", "transient_transport": return .healthy
        default: return .ambiguous
        }
    }

    // MARK: WorkGraftBridge

    public func invalidateGeneration(_ outgoing: UInt64) {
        guard generation == outgoing else { return }
        sendSearch(.cleared)
        generation = nil
        insets = nil
        peers?.invalidate()
        peers = nil
        recorded.removeAll()
        cancelReconnect()
        for task in requests.values { task.cancel() }
        requests.removeAll()
        if chrome != .root {
            chrome = .root
            hooks.chromeChanged(.root)
        }
        if rootState != nil {
            rootState = nil
            hooks.rootStateChanged(.initial)
        }
        hooks.invalidated()
    }

    public func requestTeardown(generation outgoing: UInt64, completion: @escaping @Sendable () -> Void) throws {
        guard transport != nil else { throw TransportError.notConnected }
        sequence += 1
        let id = "atum-teardown-\(outgoing)-\(sequence)"
        teardown = (id, outgoing, completion)
        send(["id": id, "op": "account.teardown", "generation": NSNumber(value: outgoing)])
    }
}
