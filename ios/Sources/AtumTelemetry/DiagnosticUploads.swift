import Foundation

// Opt-out has three parts, kept deliberately simple (review round 3):
// 1. Egress is gated when each request starts, by a URLProtocol in the
//    URLSession that Sentry uploads through. Once the run's gate is revoked,
//    every request to the Sentry host fails at once, so nothing leaves the
//    phone. Sentry's own request queue is untouched, which means no
//    enqueue or cancel race.
// 2. Sentry never restarts in the process that opted out
//    (`DiagnosticRunPolicy`). A later opt-in takes effect at the next launch.
// 3. Every revocation moves Sentry to a new cache generation. The next launch
//    deletes every other generation before Sentry starts.

/// The egress switch for the one Sentry run a process may have. It is
/// configured before Sentry starts. With no gate, or with a revoked one,
/// requests to the Sentry host fail.
public enum DiagnosticEgress {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var host: String?
        var gate: DiagnosticReportingGate?
        var forwarding: URLSession?
    }

    private static let state = State()

    /// Gates the DSN's host with `gate`. Call before creating `makeSession()`.
    public static func configure(dsn: String, gate: DiagnosticReportingGate) {
        let host = URLComponents(string: dsn)?.host?.lowercased()
        state.lock.lock()
        state.host = host
        state.gate = gate
        state.lock.unlock()
    }

    /// Whether `url` is the gated Sentry host.
    static func handles(_ url: URL?) -> Bool {
        guard let host = url?.host?.lowercased() else { return false }
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.host == host
    }

    /// Whether a request may leave the phone now.
    static var isOpen: Bool {
        state.lock.lock()
        let gate = state.gate
        state.lock.unlock()
        return gate?.isAllowed == true
    }

    /// The session handed to Sentry (`Options.urlSession`): ephemeral, with
    /// no cookies, credentials or URL cache, and `DiagnosticEgressProtocol`
    /// first.
    public static func makeSession() -> URLSession {
        let configuration = ephemeralConfiguration()
        configuration.protocolClasses = [DiagnosticEgressProtocol.self] + (configuration.protocolClasses ?? [])
        return URLSession(configuration: configuration)
    }

    /// The inner session that carries allowed requests. It does not include
    /// the egress protocol. Tests replace its configuration.
    static var forwardingSession: URLSession {
        state.lock.lock()
        defer { state.lock.unlock() }
        if let session = state.forwarding { return session }
        let session = URLSession(configuration: ephemeralConfiguration())
        state.forwarding = session
        return session
    }

    static func setForwardingConfiguration(_ configuration: URLSessionConfiguration?) {
        state.lock.lock()
        state.forwarding = configuration.map { URLSession(configuration: $0) }
        state.lock.unlock()
    }

    static func ephemeralConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }
}

/// Handles only requests to the Sentry DSN host. When the run's gate is
/// revoked it fails the request immediately with a URL error. Otherwise it
/// forwards the request through `DiagnosticEgress.forwardingSession` and
/// relays the response, data and error. Client callbacks run on the thread
/// that started loading, as URLProtocol requires.
public final class DiagnosticEgressProtocol: URLProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var forwarded: URLSessionDataTask?
    /// Set by `stopLoading()`. Checked on the loading thread before every
    /// client callback, so a cancellation (or an already-queued success)
    /// never reaches a load the system has stopped.
    private var stopped = false

    public override class func canInit(with request: URLRequest) -> Bool {
        DiagnosticEgress.handles(request.url)
    }

    public override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    public override func startLoading() {
        guard DiagnosticEgress.isOpen else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        var outgoing = request
        // Inside a URLProtocol a session task's body arrives as a stream.
        // Setting httpBody replaces it (assigning httpBodyStream = nil
        // afterwards would clear the body too: they share one slot).
        if outgoing.httpBody == nil, let stream = outgoing.httpBodyStream {
            outgoing.httpBody = Self.read(stream)
        }
        let loop = RunLoopBox(CFRunLoopGetCurrent())
        let task = DiagnosticEgress.forwardingSession.dataTask(with: outgoing) { [weak self] data, response, error in
            loop.perform {
                guard let self, !self.isStopped else { return }
                if let error {
                    self.client?.urlProtocol(self, didFailWithError: error)
                    return
                }
                if let response {
                    self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                }
                if let data { self.client?.urlProtocol(self, didLoad: data) }
                self.client?.urlProtocolDidFinishLoading(self)
            }
        }
        lock.lock()
        forwarded = task
        lock.unlock()
        task.resume()
    }

    public override func stopLoading() {
        lock.lock()
        stopped = true
        let task = forwarded
        forwarded = nil
        lock.unlock()
        task?.cancel()
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    static func read(_ stream: InputStream) -> Data {
        var data = Data()
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        // read() blocks until bytes arrive or the stream ends (0) or fails
        // (-1); hasBytesAvailable can be false before the first bytes land.
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    private final class RunLoopBox: @unchecked Sendable {
        let loop: CFRunLoop
        init(_ loop: CFRunLoop) { self.loop = loop }
        func perform(_ block: @escaping () -> Void) {
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue, block)
            CFRunLoopWakeUp(loop)
        }
    }
}

/// Whether to start or stop Sentry. A process starts Sentry at most once and
/// never again after an opt-out. An opt-in after that is recorded by the
/// consent switch and takes effect at the next launch, so nothing an old run
/// left in memory (a queued callback, a loaded crash report) can reach a new
/// hub.
public struct DiagnosticRunPolicy: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case start
        case stop
        /// Delete every stored report: crash reports are off at launch.
        case purge
        case none
    }

    public private(set) var running = false
    public private(set) var revokedThisProcess = false

    public init() {}

    public mutating func launch(consented: Bool) -> Action {
        guard consented else { return .purge }
        return startIfAllowed()
    }

    public mutating func consentChanged(_ enabled: Bool) -> Action {
        if enabled { return running ? .none : startIfAllowed() }
        guard running else { return .none }
        running = false
        revokedThisProcess = true
        return .stop
    }

    private mutating func startIfAllowed() -> Action {
        guard !revokedThisProcess else { return .none }
        running = true
        return .start
    }
}

/// Where Sentry keeps its on-disk state (`Options.cacheDirectoryPath`).
///
/// In sentry-cocoa 9.31.0 most of what the SDK stores lives under this path:
/// `io.sentry/<dsn-hash>/` (envelopes, session files, the stored fatal-hang
/// event, app-state and watchdog breadcrumb files), `SentryCrash/<bundle>/`
/// (crash reports) and `INSTALLATION`. Two things live outside it:
/// `Caches/async.log` (the SDK's static caches path), and envelope files
/// staged as `<UUID>.tmp` in the temporary directory, each moved into the
/// envelope folder straight after it is written.
///
/// Every revocation moves to a new generation (`sentry-v2-g<N>`). A launch
/// with consent prepares the current generation and deletes every other
/// one, the SDK's old default paths and `async.log`, before Sentry starts.
/// Nothing is deleted while the SDK may still be writing: a late callback
/// that recreates an old folder is harmless, because that folder is never
/// read and the next launch deletes it.
public enum DiagnosticCacheStore {
    public static let generationKey = "com.atum.mobile.reporting.sentry-cache-generation"
    static let root = "AtumDiagnostics"
    static let policyPrefix = "sentry-v2-g"
    /// Paths directly under Caches that the SDK writes: its default store
    /// (before the app owned one) and its async log.
    static let sdkCachesComponents = ["io.sentry", "SentryCrash", "KSCrash", "INSTALLATION", "async.log"]

    public static func generation(_ defaults: UserDefaults) -> Int {
        max(0, defaults.integer(forKey: generationKey))
    }

    /// Called on every revocation. The next start uses a new, empty folder.
    @discardableResult
    public static func bumpGeneration(_ defaults: UserDefaults) -> Int {
        let next = generation(defaults) + 1
        defaults.set(next, forKey: generationKey)
        return next
    }

    public static func directory(caches: URL, defaults: UserDefaults) -> URL {
        caches.appending(path: root, directoryHint: .isDirectory)
            .appending(path: policyPrefix + String(generation(defaults)), directoryHint: .isDirectory)
    }

    /// At a consented launch, before `SentrySDK.start`: creates the current
    /// generation and deletes everything else Sentry stored.
    @discardableResult
    public static func prepare(caches: URL, defaults: UserDefaults,
                               fileManager: FileManager = .default) -> URL {
        let current = directory(caches: caches, defaults: defaults)
        deleteSDKCachesComponents(caches: caches, fileManager: fileManager)
        let rootURL = caches.appending(path: root, directoryHint: .isDirectory)
        if let entries = try? fileManager.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil) {
            for entry in entries where entry.lastPathComponent != current.lastPathComponent {
                try? fileManager.removeItem(at: entry)
            }
        }
        try? fileManager.createDirectory(at: current, withIntermediateDirectories: true)
        return current
    }

    /// At a launch with crash reports off, when no Sentry runs: deletes
    /// everything Sentry stored.
    public static func purgeAll(caches: URL, fileManager: FileManager = .default) {
        deleteSDKCachesComponents(caches: caches, fileManager: fileManager)
        try? fileManager.removeItem(at: caches.appending(path: root, directoryHint: .isDirectory))
    }

    private static func deleteSDKCachesComponents(caches: URL, fileManager: FileManager) {
        for component in sdkCachesComponents {
            try? fileManager.removeItem(at: caches.appending(path: component))
        }
    }
}
