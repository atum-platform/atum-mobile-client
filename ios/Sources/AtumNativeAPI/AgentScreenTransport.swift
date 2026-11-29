import Foundation

struct AgentScreenDisconnected: Error {
    let code: Int
}

@MainActor
protocol AgentScreenStream: AnyObject {
    func nextFrame() async throws -> AgentScreenFrame
    func send(_ input: AgentScreenInput) throws
    func close(clean: Bool)
}

@MainActor
protocol AgentScreenTransport {
    func status(session: NativeID?) async throws -> AgentScreenStatus
    func open(_ request: AgentScreenRequest) async throws -> AgentScreenOpenReply
    func release(_ request: AgentScreenRequest) async throws -> AgentScreenReleaseReply
    func redeem(_ grant: AgentScreenGrant) async throws -> any AgentScreenStream
}

@MainActor
struct AgentScreenWebSocketTransport: AgentScreenTransport {
    let scope: AgentScreenScope
    let accessToken: @MainActor () async throws -> String

    func status(session: NativeID?) async throws -> AgentScreenStatus {
        try await request(.status(session: session), as: AgentScreenStatus.self)
    }

    func open(_ request: AgentScreenRequest) async throws -> AgentScreenOpenReply {
        try await self.request(request, as: AgentScreenOpenReply.self)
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
        do {
            try await socket.withDeadline { try await socket.task.send(.string(envelope)) }
            return AgentScreenLiveStream(socket: socket)
        } catch {
            socket.close(clean: false)
            throw socket.failure(error)
        }
    }

    private func request<T: Decodable & Sendable>(_ request: AgentScreenRequest, as: T.Type) async throws -> T {
        let token = try await accessToken()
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
    private var pendingInput = 0
    private var closed = false

    init(socket: AgentScreenSocket) {
        self.socket = socket
        rfb = AgentScreenRFB(wire: socket)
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
        guard connected, !closed, socket.task.closeCode.rawValue == 0, pendingInput < 32 else {
            throw AgentScreenFailure.unavailable
        }
        pendingInput += 1
        socket.task.send(.data(input.bytes)) { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                self.pendingInput -= 1
                if error != nil { self.close(clean: false) }
            }
        }
    }

    func close(clean: Bool) {
        guard !closed else { return }
        closed = true
        socket.close(clean: clean)
    }
}
