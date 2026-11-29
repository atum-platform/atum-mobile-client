import Foundation

struct AgentScreenDisconnected: Error {
    let code: Int
}

@MainActor
protocol AgentScreenStream: AnyObject {
    func nextFrame() async throws -> AgentScreenFrame
    func send(_ input: AgentScreenInput) throws
    func sendKeys(_ keysyms: [UInt32]) throws
    func close(clean: Bool)
}

/// One FIFO for RFB input. Pointer motion may be dropped during congestion,
/// but an accepted press reserves space for its release.
struct AgentScreenInputQueue {
    private struct Packet {
        let bytes: Data
        let isPointer: Bool
    }

    private var packets: [Packet] = []
    private var pendingPointers = 0
    private var buttons: UInt8 = 0

    mutating func enqueue(_ input: AgentScreenInput) throws {
        let isPointer: Bool
        if case let .pointer(_, _, nextButtons) = input {
            let releasesPress = buttons != 0 && nextButtons == 0
            guard releasesPress || pendingPointers < 31 else { throw AgentScreenFailure.unavailable }
            buttons = nextButtons
            pendingPointers += 1
            isPointer = true
        } else {
            isPointer = false
        }
        packets.append(Packet(bytes: input.bytes, isPointer: isPointer))
    }

    mutating func enqueueKeys(_ keysyms: [UInt32]) {
        // Each wire message is at most 4 KiB and ends on a complete key pair.
        for start in stride(from: 0, to: keysyms.count, by: 256) {
            var bytes = Data()
            for keysym in keysyms[start..<min(start + 256, keysyms.count)] {
                bytes.append(AgentScreenInput.key(keysym: keysym, down: true).bytes)
                bytes.append(AgentScreenInput.key(keysym: keysym, down: false).bytes)
            }
            packets.append(Packet(bytes: bytes, isPointer: false))
        }
    }

    mutating func dequeue() -> Data? {
        guard !packets.isEmpty else { return nil }
        let packet = packets.removeFirst()
        if packet.isPointer { pendingPointers -= 1 }
        return packet.bytes
    }
}

@MainActor
protocol AgentScreenTransport {
    func status(session: NativeID?) async throws -> AgentScreenStatus
    func openWatch(session: NativeID?) async throws -> AgentScreenOpenReply
    func prepareControl(session: NativeID, revision: UInt64) async throws -> AgentScreenControlAttempt
    func release(_ request: AgentScreenRequest) async throws -> AgentScreenReleaseReply
    func redeem(_ grant: AgentScreenGrant) async throws -> any AgentScreenStream
}

@MainActor
struct AgentScreenControlAttempt {
    let open: @MainActor () async throws -> AgentScreenOpenReply
    let status: @MainActor () async throws -> AgentScreenStatus
    let release: @MainActor (UInt64) async throws -> AgentScreenReleaseReply

    func rollback(revision: UInt64) async {
        guard let current = try? await status(), current.isValid, current.viewerHasControl,
              current.controlRevision == revision else { return }
        _ = try? await release(revision)
    }
}

@MainActor
struct AgentScreenWebSocketTransport: AgentScreenTransport {
    let scope: AgentScreenScope
    let accessToken: @MainActor () async throws -> String

    func status(session: NativeID?) async throws -> AgentScreenStatus {
        try await request(.status(session: session), as: AgentScreenStatus.self)
    }

    func openWatch(session: NativeID?) async throws -> AgentScreenOpenReply {
        try await request(.watch(session: session), as: AgentScreenOpenReply.self)
    }

    func prepareControl(session: NativeID, revision: UInt64) async throws -> AgentScreenControlAttempt {
        // The foreground-authorized device token is scoped here to this open
        // and its compensating status/release, even if UI custody ends.
        let token = try await accessToken()
        return AgentScreenControlAttempt(
            open: { try await request(.control(session: session, revision: revision),
                                      as: AgentScreenOpenReply.self, token: token) },
            status: { try await request(.status(session: session), as: AgentScreenStatus.self, token: token) },
            release: { confirmed in
                try await request(.release(session: session, revision: confirmed),
                                  as: AgentScreenReleaseReply.self, token: token)
            })
    }

    func release(_ request: AgentScreenRequest) async throws -> AgentScreenReleaseReply {
        try await self.request(request, as: AgentScreenReleaseReply.self)
    }

    func redeem(_ grant: AgentScreenGrant) async throws -> any AgentScreenStream {
        let token = try await accessToken()
        try Task.checkCancellation()
        guard grant.matches(scope, mode: grant.mode, session: grant.sessionId, computer: nil)
        else { throw AgentScreenFailure.forbidden }
        guard grant.isUsable(at: Self.timeMillis()) else { throw AgentScreenFailure.unavailable }
        let envelope = try AgentScreenRequest.redeem(ticket: grant.ticket, token: token)
        let socket = AgentScreenSocket(maxMessageSize: 256 * 1024)
        let rfb = AgentScreenRFB(wire: socket)
        do {
            try await socket.withDeadline {
                try await socket.task.send(.string(envelope))
                try await rfb.connect()
            }
            return AgentScreenLiveStream(socket: socket, rfb: rfb)
        } catch {
            socket.close(clean: false)
            throw socket.failure(error)
        }
    }

    private func request<T: Decodable & Sendable>(_ request: AgentScreenRequest, as: T.Type) async throws -> T {
        let token = try await accessToken()
        return try await self.request(request, as: T.self, token: token)
    }

    private func request<T: Decodable & Sendable>(_ request: AgentScreenRequest, as: T.Type, token: String) async throws -> T {
        try Task.checkCancellation()
        let envelope = try request.encode(scope: scope, token: token)
        let socket = AgentScreenSocket(maxMessageSize: 8192)
        defer { socket.close(clean: true) }
        do {
            return try await socket.withDeadline {
                try await socket.task.send(.string(envelope))
                guard case let .string(text) = try await socket.task.receive() else {
                    throw AgentScreenFailure.unavailable
                }
                return try AgentScreenWire.decode(T.self, text: text)
            }
        } catch {
            if socket.task.closeCode.rawValue == 4401 { throw AgentScreenFailure.forbidden }
            if let failure = error as? AgentScreenFailure { throw failure }
            throw AgentScreenFailure.unavailable
        }
    }

    static func timeMillis() -> UInt64 { UInt64(Date().timeIntervalSince1970 * 1000) }
}

private final class AgentScreenNoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct AgentScreenSocket: AgentScreenRFBWire {
    private static let endpoint = URL(string: "wss://devices.atumplatform.com/v1/display")!

    let task: URLSessionWebSocketTask
    private let session: URLSession

    init(maxMessageSize: Int) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration, delegate: AgentScreenNoRedirects(), delegateQueue: nil)
        task = session.webSocketTask(with: Self.endpoint)
        task.maximumMessageSize = maxMessageSize
        task.resume()
    }

    func withDeadline<T: Sendable>(_ action: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: T.self) { group in
                group.addTask(operation: action)
                group.addTask {
                    try await Task.sleep(for: .seconds(27))
                    close(clean: false)
                    throw AgentScreenFailure.unavailable
                }
                defer { group.cancelAll() }
                guard let result = try await group.next() else { throw AgentScreenFailure.unavailable }
                return result
            }
        } onCancel: {
            close(clean: false)
        }
    }

    func receiveBytes() async throws -> Data {
        do {
            guard case let .data(bytes) = try await task.receive() else { throw AgentScreenFailure.unavailable }
            return bytes
        } catch { throw failure(error) }
    }

    func sendBytes(_ data: Data) async throws {
        do { try await task.send(.data(data)) }
        catch { throw failure(error) }
    }

    func close(clean: Bool) {
        let abnormal = URLSessionWebSocketTask.CloseCode(rawValue: 4001) ?? .goingAway
        let code = clean ? .normalClosure : abnormal
        task.cancel(with: code, reason: nil)
        session.finishTasksAndInvalidate()
    }

    func failure(_ error: Error) -> Error {
        let code = task.closeCode.rawValue
        return code == 0 ? error : AgentScreenDisconnected(code: code)
    }
}

@MainActor
private final class AgentScreenLiveStream: AgentScreenStream {
    private let socket: AgentScreenSocket
    private let rfb: AgentScreenRFB
    private var connected = false
    private var closed = false
    private var input = AgentScreenInputQueue()
    private var sender: Task<Void, Never>?

    init(socket: AgentScreenSocket, rfb: AgentScreenRFB) {
        self.socket = socket
        self.rfb = rfb
    }

    func nextFrame() async throws -> AgentScreenFrame {
        let rfb = rfb
        let socket = socket
        if connected {
            return try await withTaskCancellationHandler { try await rfb.nextFrame() } onCancel: {
                socket.close(clean: false)
            }
        }
        let frame = try await socket.withDeadline { try await rfb.nextFrame() }
        connected = true
        return frame
    }

    func send(_ input: AgentScreenInput) throws {
        try requireWritable()
        try self.input.enqueue(input)
        drainInput()
    }

    func sendKeys(_ keysyms: [UInt32]) throws {
        try requireWritable()
        input.enqueueKeys(keysyms)
        drainInput()
    }

    private func requireWritable() throws {
        guard connected, !closed, socket.task.closeCode.rawValue == 0 else {
            throw AgentScreenFailure.unavailable
        }
    }

    private func drainInput() {
        guard sender == nil else { return }
        sender = Task { [weak self] in
            guard let self else { return }
            defer { self.sender = nil }
            do {
                while !self.closed, let bytes = self.input.dequeue() {
                    try await self.socket.sendBytes(bytes)
                }
            } catch {
                self.close(clean: false)
            }
        }
    }

    func close(clean: Bool) {
        guard !closed else { return }
        closed = true
        sender?.cancel()
        input = AgentScreenInputQueue()
        socket.close(clean: clean)
    }
}
