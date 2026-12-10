import Foundation

/// The URL session Sentry uploads through (`Options.urlSession`), owned by the
/// app so an opt-out can stop uploads the SDK would otherwise still make:
/// sentry-cocoa's `close()` flushes cached envelopes through the transport.
///
/// `close()` is one-way. It cancels every task in flight, and the delegate
/// cancels any task the SDK creates afterwards (`didCreateTask`), so nothing
/// leaves the phone. The session is deliberately never invalidated: the SDK
/// may still ask it for a task, and creating a task on an invalidated session
/// raises. Each consented run gets a new instance.
public final class DiagnosticUploadSession: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var open = true
    private var storedSession: URLSession?

    public override init() {
        super.init()
    }

    public var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return open
    }

    /// An ephemeral session: no cookies, credentials or URL cache.
    public var session: URLSession {
        lock.lock()
        defer { lock.unlock() }
        if let storedSession { return storedSession }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let created = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        storedSession = created
        return created
    }

    /// Stops every upload, now and later, for this run.
    public func close() {
        lock.lock()
        open = false
        let session = storedSession
        lock.unlock()
        session?.getAllTasks { tasks in
            for task in tasks { task.cancel() }
        }
    }

    public func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        if !isOpen { task.cancel() }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willBeginDelayedRequest request: URLRequest,
                           completionHandler: @escaping @Sendable (URLSession.DelayedRequestDisposition, URLRequest?) -> Void) {
        completionHandler(isOpen ? .continueLoading : .cancel, nil)
    }
}

/// Where Sentry keeps its on-disk state (`Options.cacheDirectoryPath`): the
/// envelope cache, crash reports, the stored fatal-hang event, watchdog and
/// session state, breadcrumb files and its installation ID all live under
/// this directory in sentry-cocoa 9.31.0. The app owns a versioned directory
/// so a policy change starts empty and an opt-out can delete all of it.
public enum DiagnosticCacheStore {
    /// Bump when the reporting policy changes so stored state from an older
    /// policy is never sent under the new one.
    public static let policyVersion = "sentry-v2"
    static let root = "AtumDiagnostics"

    /// Paths the SDK used under its default cache directory (the app's
    /// Caches folder) before the app owned one.
    static let legacyComponents = ["io.sentry", "SentryCrash", "KSCrash", "INSTALLATION"]

    public static func directory(caches: URL) -> URL {
        caches.appending(path: root, directoryHint: .isDirectory)
            .appending(path: policyVersion, directoryHint: .isDirectory)
    }

    /// Creates the current directory and deletes every older one (legacy
    /// default paths and other policy versions).
    @discardableResult
    public static func prepare(caches: URL, fileManager: FileManager = .default) -> URL {
        let current = directory(caches: caches)
        for component in legacyComponents {
            try? fileManager.removeItem(at: caches.appending(path: component))
        }
        let rootURL = caches.appending(path: root, directoryHint: .isDirectory)
        if let entries = try? fileManager.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil) {
            for entry in entries where entry.lastPathComponent != policyVersion {
                try? fileManager.removeItem(at: entry)
            }
        }
        try? fileManager.createDirectory(at: current, withIntermediateDirectories: true)
        return current
    }

    /// Deletes everything Sentry stored, current and legacy.
    public static func purge(caches: URL, fileManager: FileManager = .default) {
        for component in legacyComponents {
            try? fileManager.removeItem(at: caches.appending(path: component))
        }
        try? fileManager.removeItem(at: caches.appending(path: root, directoryHint: .isDirectory))
    }
}
