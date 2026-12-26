import Foundation

/// Shared thread-safe `URLProtocol` test double for `AtumDesignTests`.
/// Tests that use `StubURLProtocol` should call `StubURLProtocol.state.reset()` in `tearDown()`.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: @unchecked Sendable {
        var status = 200
        var headers: [String: String] = ["Content-Type": "application/json"]
        var chunks: [Data] = []
        var responseURL: URL? = nil
        var error: (any Error)? = nil
        var redirect: URL? = nil
        var redirectStatus = 302
        var redirectMethod: String? = nil
        var held = false
        var deferSend: ((@escaping @Sendable () -> Void) -> Void)? = nil

        init(status: Int = 200, headers: [String: String] = ["Content-Type": "application/json"],
             chunks: [Data] = [], responseURL: URL? = nil, error: (any Error)? = nil,
             redirect: URL? = nil, redirectStatus: Int = 302, redirectMethod: String? = nil,
             held: Bool = false, deferSend: ((@escaping @Sendable () -> Void) -> Void)? = nil) {
            self.status = status
            self.headers = headers
            self.chunks = chunks
            self.responseURL = responseURL
            self.error = error
            self.redirect = redirect
            self.redirectStatus = redirectStatus
            self.redirectMethod = redirectMethod
            self.held = held
            self.deferSend = deferSend
        }

        init(status: Int, headers: [String: String] = [:], body: Data) {
            var merged = headers
            if merged.keys.allSatisfy({ $0.caseInsensitiveCompare("Content-Type") != .orderedSame }) {
                merged["Content-Type"] = "application/json"
            }
            self.init(status: status, headers: merged, chunks: body.isEmpty ? [] : [body])
        }

        static func json(_ data: Data, status: Int = 200,
                         headers: [String: String] = ["Content-Type": "application/json"]) -> Self {
            .init(status: status, headers: headers, chunks: data.isEmpty ? [] : [data])
        }

        static func json(_ text: String, status: Int = 200,
                         headers: [String: String] = ["Content-Type": "application/json"]) -> Self {
            .json(Data(text.utf8), status: status, headers: headers)
        }

        static func raw(_ data: Data, status: Int = 200,
                        headers: [String: String] = [:]) -> Self {
            .init(status: status, headers: headers, chunks: data.isEmpty ? [] : [data])
        }

        static func raw(_ data: Data, status: Int, contentType: String) -> Self {
            .init(status: status, headers: ["Content-Type": contentType], chunks: data.isEmpty ? [] : [data])
        }

        static func status(_ code: Int, headers: [String: String] = ["Content-Type": "application/json"]) -> Self {
            .init(status: code, headers: headers)
        }

        static func from(_ response: HTTPURLResponse, data: Data) -> Self {
            let headers = (response.allHeaderFields as? [String: String]) ?? [:]
            if (300..<400).contains(response.statusCode),
               let location = response.value(forHTTPHeaderField: "Location"),
               let target = URL(string: location, relativeTo: response.url)?.absoluteURL {
                return .init(status: response.statusCode, headers: headers,
                             redirect: target, redirectStatus: response.statusCode)
            }
            return .init(status: response.statusCode, headers: headers,
                         chunks: data.isEmpty ? [] : [data], responseURL: response.url)
        }
    }

    struct CapturedRequest: Sendable {
        let request: URLRequest
        let body: Data?

        var url: URL? { request.url }
        var method: String { request.httpMethod ?? "" }
        var httpMethod: String? { request.httpMethod }
        var path: String { request.url?.path ?? "" }
        var headers: [String: String] { request.allHTTPHeaderFields ?? [:] }
        var bodyData: Data { body ?? Data() }
        func value(forHTTPHeaderField name: String) -> String? { request.value(forHTTPHeaderField: name) }
    }

    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var block: ((URLRequest) throws -> Reply)?
        private var queued: [Reply] = []
        private var defaultReply: Reply?
        private var observed: [URLRequest] = []
        private var recorded: [CapturedRequest] = []
        private var shouldCaptureBodies = false

        var handler: ((URLRequest) -> Reply)? {
            get { lock.withLock { block.map { fn in { (try? fn($0)) ?? .init(error: URLError(.unknown)) } } } }
            set { lock.withLock { block = newValue } }
        }

        var throwingHandler: ((URLRequest) throws -> Reply)? {
            get { lock.withLock { block } }
            set { lock.withLock { block = newValue } }
        }

        var tupleHandler: ((URLRequest) throws -> (Int, [String: String], Data))? {
            get { nil }
            set {
                guard let newValue else { throwingHandler = nil; return }
                throwingHandler = { request in
                    let (status, headers, body) = try newValue(request)
                    if (300..<400).contains(status), let location = headers["Location"], let target = URL(string: location) {
                        return .init(status: status, headers: headers, redirect: target, redirectStatus: status)
                    }
                    return .init(status: status, headers: headers, chunks: body.isEmpty ? [] : [body])
                }
            }
        }

        var requests: [URLRequest] { lock.withLock { observed } }
        var captured: [CapturedRequest] { lock.withLock { recorded } }
        var requestBodies: [Data?] { lock.withLock { recorded.map(\.body) } }
        var requestCount: Int { lock.withLock { observed.count } }

        func install(_ block: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) {
            reset()
            throwingHandler = { request in
                var copy = request
                if copy.httpBody == nil { copy.httpBody = StubURLProtocol.body(of: request) }
                let (response, data) = try block(copy)
                return .from(response, data: data)
            }
        }

        func enqueue(_ replies: [Reply], defaultReply: Reply? = nil, captureBodies: Bool = true) {
            lock.withLock {
                queued.append(contentsOf: replies)
                if let defaultReply { self.defaultReply = defaultReply }
                shouldCaptureBodies = captureBodies
            }
        }

        func enqueue(_ reply: Reply, defaultReply: Reply? = nil, captureBodies: Bool = true) {
            enqueue([reply], defaultReply: defaultReply, captureBodies: captureBodies)
        }

        func captureBodies(_ enabled: Bool = true) {
            lock.withLock { shouldCaptureBodies = enabled }
        }

        func receive(_ request: URLRequest) -> Reply {
            let capturedBody: Data? = lock.withLock { shouldCaptureBodies } ? StubURLProtocol.body(of: request) : nil
            let (action, next, fallback) = lock.withLock { () -> (((URLRequest) throws -> Reply)?, Reply?, Reply?) in
                observed.append(request)
                recorded.append(CapturedRequest(request: request, body: capturedBody))
                if let block { return (block, nil, nil) }
                if !queued.isEmpty { return (nil, queued.removeFirst(), nil) }
                return (nil, nil, defaultReply)
            }
            if let action {
                do { return try action(request) } catch { return .init(error: error) }
            }
            return next ?? fallback ?? .init(error: URLError(.unsupportedURL))
        }

        func reset() {
            lock.withLock {
                block = nil
                queued = []
                defaultReply = nil
                observed = []
                recorded = []
                shouldCaptureBodies = false
            }
        }
    }

    static let state = State()

    static func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            result.append(buffer, count: count)
        }
        return result
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let reply = Self.state.receive(request)
        if reply.held { return }
        let send: @Sendable () -> Void = { [self] in
            if let error = reply.error {
                client?.urlProtocol(self, didFailWithError: error)
                return
            }
            let url = reply.responseURL ?? request.url ?? URL(string: "https://api.atumplatform.com")!
            if let target = reply.redirect {
                let response = HTTPURLResponse(url: url, statusCode: reply.redirectStatus,
                                               httpVersion: "HTTP/1.1",
                                               headerFields: ["Location": target.absoluteString])!
                var redirected = URLRequest(url: target)
                if let method = reply.redirectMethod { redirected.httpMethod = method }
                client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
                return
            }
            let response = HTTPURLResponse(url: url, statusCode: reply.status,
                                           httpVersion: "HTTP/1.1", headerFields: reply.headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in reply.chunks where !chunk.isEmpty {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocolDidFinishLoading(self)
        }
        if let deferSend = reply.deferSend { deferSend(send) } else { send() }
    }

    override func stopLoading() {}
}

typealias MASProtocol = StubURLProtocol

/// Thread-safe box for capturing values inside `@Sendable` test closures.
final class TestLockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value

    init(_ value: Value) { _value = value }

    var value: Value { lock.withLock { _value } }

    func set(_ newValue: Value) {
        lock.withLock { _value = newValue }
    }

    func mutate(_ change: (inout Value) -> Void) {
        lock.withLock { change(&_value) }
    }
}
