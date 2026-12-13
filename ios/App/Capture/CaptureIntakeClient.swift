import AtumNativeAPI
import Foundation

struct CaptureIntake: Codable, Sendable {
    struct Media: Codable, Equatable, Sendable {
        let mxc: String
        let key: VoiceNoteMatrixSend.Descriptor.Key
        let iv: String
        let sha256: String
        let bytes: Int

        init(mxc: String, descriptor: VoiceNoteMatrixSend.Descriptor) {
            self.mxc = mxc
            key = descriptor.key
            iv = descriptor.iv
            sha256 = descriptor.sha256
            bytes = descriptor.bytes
        }
    }

    private(set) var v = 1
    let captureId: String
    let roomId: String
    let eventId: String
    let startDeviceId: String
    let media: Media
    let durationMs: Int
    let recordedAt: String
    let tz: String
    let source: CaptureSource
    let locale: String
    let routingConsent: Int
}

struct CaptureJob: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case received, transcribing, routing, delivering, command, done, failed
        case needsConfirmation = "needs_confirmation"
    }

    enum Route: String, Codable, Sendable {
        case inbox, drive, command, failed
        case inboxUntranscribed = "inbox_untranscribed"
    }

    struct Destination: Codable, Equatable, Sendable {
        struct Offer: Codable, Equatable, Sendable {
            let agentUserId: String
            let expiresAt: String
        }

        let code: String
        let route: Route
        let title: String
        let path: String
        let agentUserId: String?
        let offer: Offer?
    }

    struct Command: Codable, Equatable, Sendable {
        enum State: String, Codable, Sendable {
            case queued, cancelled, dispatched, completed, stopped, failed, uncertain
            case replyPublished = "reply_published"
        }

        let state: State
        let agentUserId: String
        let dispatchAfter: String?
        let roomId: String?
        let eventId: String?
        let reason: String?
    }

    let jobId: String
    let captureId: String
    let roomId: String
    let eventId: String
    let postingDeviceId: String
    let deviceBound: Bool
    let statusRevision: Int64
    let state: State
    let receipt: Destination?
    let command: Command?
    let reason: String?
    let transcript: String?
    let transcriptSha256: String?
    let candidateAgentUserIds: [String]?
    let expiresAt: String?

    var captureID: UUID? {
        guard captureId.wholeMatch(of: #/[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}/#) != nil else {
            return nil
        }
        return UUID(uuidString: captureId)
    }
}

/// Shell capture routes require the native binding's two bearer headers on
/// every operation. The generic NativeDomainClient transport admits a closed
/// route list and a single bearer, so this adapter uses the same custody
/// boundary and dispatch gate with the narrower capture URL space.
@MainActor
final class CaptureIntakeClient {
    struct Binding: Sendable {
        let accountBearer: String
        let matrixBearer: String
    }

    struct Failure: Error, Equatable, Sendable {
        let status: Int
        let code: String?
    }

    struct Decision: Encodable, Sendable {
        enum Action: String, Encodable, Sendable { case send, inbox }
        let action: Action
        let agentUserId: String?
        let transcriptSha256: String
    }

    enum Cancellation: String, Decodable, Sendable {
        case cancelled
        case stopRequested = "stop_requested"
    }

    private struct Registration: Encodable { let roomId: String }
    private struct Aliases: Encodable { let agentUserId: String; let aliases: [String] }
    private struct Empty: Encodable {}
    private struct JobResponse: Decodable { let job: CaptureJob }
    private struct StatusList: Decodable { let jobs: [CaptureJob] }
    private struct ErrorResponse: Decodable { let error: String }
    private struct CancelResponse: Decodable { let state: Cancellation }

    private static let base = URL(string: "https://api.atumplatform.com/api/matrix/v1/captures")!
    private let binding: @MainActor () async throws -> Binding
    private let isCurrent: NativeDispatchGate
    private let transport: @MainActor (URLRequest) async throws -> (Data, Int)

    init(isCurrent: @escaping NativeDispatchGate,
         binding: @escaping @MainActor () async throws -> Binding,
         transport: @escaping @MainActor (URLRequest) async throws -> (Data, Int) = { try await CaptureIntakeClient.perform($0) }) {
        self.isCurrent = isCurrent
        self.binding = binding
        self.transport = transport
    }

    convenience init(matrix: LiveMatrixSession, isCurrent: @escaping NativeDispatchGate,
                     separateAccountBearer: (@MainActor () async throws -> String)? = nil) {
        self.init(isCurrent: isCurrent) {
            try matrix.runtime.requireCurrent()
            let ticket = matrix.runtime.ticket
            let accountBearer: String?
            if ticket.usesCombinedGrant {
                accountBearer = nil
            } else {
                guard let separateAccountBearer else { throw NativeDomainClientFailure.authenticationRefused }
                accountBearer = try await separateAccountBearer()
            }
            try matrix.runtime.requireCurrent()
            let session = try matrix.runtime.client.session()
            guard session.userId == ticket.session.userID, session.deviceId == ticket.session.deviceID else {
                throw NativeDomainClientFailure.authenticationRefused
            }
            return Binding(accountBearer: accountBearer ?? session.accessToken, matrixBearer: session.accessToken)
        }
    }

    func register(roomID: String) async throws {
        _ = try await request(path: "room", method: "PUT", body: encode(Registration(roomId: roomID)), success: [204])
    }

    func intake(_ intake: CaptureIntake) async throws -> CaptureJob {
        let (data, _) = try await request(method: "POST", body: encode(intake), success: [200])
        let job = try JSONDecoder().decode(JobResponse.self, from: data).job
        guard job.captureId == intake.captureId, job.eventId == intake.eventId, job.roomId == intake.roomId else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return job
    }

    func status(since: Int64) async throws -> [CaptureJob] {
        guard since >= 0 else { throw NativeDomainClientFailure.invalidRequest }
        let query = URLQueryItem(name: "since", value: String(since))
        let (data, _) = try await request(query: query, method: "GET", success: [200])
        return try JSONDecoder().decode(StatusList.self, from: data).jobs
    }

    func decide(captureID: UUID, _ decision: Decision) async throws -> CaptureJob {
        let id = captureID.uuidString.lowercased()
        let (data, _) = try await request(path: id + "/decision", method: "POST", body: encode(decision), success: [200])
        let job = try JSONDecoder().decode(JobResponse.self, from: data).job
        guard job.captureId == id else { throw NativeDomainClientFailure.invalidResponse }
        return job
    }

    func cancel(captureID: UUID) async throws -> Cancellation {
        let (data, status) = try await request(path: captureID.uuidString.lowercased() + "/cancel",
                                               method: "POST", body: encode(Empty()), success: [200, 202])
        let result = try JSONDecoder().decode(CancelResponse.self, from: data).state
        guard result == (status == 200 ? .cancelled : .stopRequested) else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return result
    }

    func revokeGrant(captureID: UUID) async throws {
        _ = try await request(path: captureID.uuidString.lowercased() + "/grant", method: "DELETE", success: [204])
    }

    func setAliases(agentUserID: String, aliases: [String]) async throws {
        _ = try await request(path: "aliases", method: "PUT",
                              body: encode(Aliases(agentUserId: agentUserID, aliases: aliases)), success: [204])
    }

    private func encode(_ body: some Encodable) throws -> Data {
        try JSONEncoder().encode(body)
    }

    private func request(path: String = "", query: URLQueryItem? = nil, method: String,
                         body: Data? = nil, success: Set<Int>) async throws -> (Data, Int) {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        let binding = try await binding()
        try Task.checkCancellation()
        guard isCurrent() else { throw NativeDispatchBlocked() }
        guard [binding.accountBearer, binding.matrixBearer].allSatisfy(Self.isBearer) else {
            throw NativeDomainClientFailure.authenticationRefused
        }
        let url = path.isEmpty ? Self.base : Self.base.appendingPathComponent(path)
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        if let query { components.queryItems = [query] }
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.setValue("Bearer " + binding.accountBearer, forHTTPHeaderField: "Authorization")
        request.setValue("Bearer " + binding.matrixBearer, forHTTPHeaderField: "X-Atum-Matrix-Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, status) = try await transport(request)
        try Task.checkCancellation()
        guard isCurrent() else { throw NativeDispatchBlocked() }
        guard success.contains(status) else {
            let code = (try? JSONDecoder().decode(ErrorResponse.self, from: data))?.error
            throw Failure(status: status, code: code)
        }
        return (data, status)
    }

    nonisolated private static func isBearer(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 16_384 && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    static func perform(_ request: URLRequest,
                        resourceTimeout: TimeInterval = 15,
                        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws -> (Data, Int) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = resourceTimeout
        let delegate = CaptureNoRedirect(onProgress: onProgress)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw NativeDomainClientFailure.invalidResponse }
        guard !(300..<400).contains(http.statusCode) else { throw NativeDomainClientFailure.redirectRefused }
        let limit = 4 * 1024 * 1024
        guard response.expectedContentLength <= limit else { throw NativeDomainClientFailure.responseTooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw NativeDomainClientFailure.responseTooLarge }
            data.append(byte)
        }
        return (data, http.statusCode)
    }
}

final class CaptureNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let onProgress: (@Sendable (Int64, Int64) -> Void)?

    init(onProgress: (@Sendable (Int64, Int64) -> Void)? = nil) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        onProgress?(totalBytesSent, totalBytesExpectedToSend)
    }
}
