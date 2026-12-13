import Foundation

/// Typed failure for `atum.chat-memory/1` requests.
///
/// Timeouts, transport errors, unexpected 5xx, and malformed replies map to `.unknown`
/// or `.unavailable` — NEVER "did not apply" (§9.2). Descriptions never expose raw
/// server message strings or bearer tokens.
public enum ChatMemoryFailure: Error, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    case invalidRequest
    case unauthorized
    case notOwnerRoom
    case generationConflict(room: ChatMemoryRoom)
    case enforcementUnavailable
    case ineligible(reason: ChatMemoryIneligibleReason, room: ChatMemoryRoom?)
    case unavailable
    case unknown
    case cancelled

    public var description: String {
        switch self {
        case .invalidRequest: return "ChatMemoryFailure.invalidRequest"
        case .unauthorized: return "ChatMemoryFailure.unauthorized"
        case .notOwnerRoom: return "ChatMemoryFailure.notOwnerRoom"
        case let .generationConflict(room):
            return "ChatMemoryFailure.generationConflict(generation: \(room.generation), state: \(room.state.rawValue))"
        case .enforcementUnavailable: return "ChatMemoryFailure.enforcementUnavailable"
        case let .ineligible(reason, _):
            return "ChatMemoryFailure.ineligible(\(reason.rawValue))"
        case .unavailable: return "ChatMemoryFailure.unavailable"
        case .unknown: return "ChatMemoryFailure.unknown"
        case .cancelled: return "ChatMemoryFailure.cancelled"
        }
    }

    public var debugDescription: String { description }
}

/// Transport boundary for `GET/PUT /api/matrix/v1/chat-memory` (`atum.chat-memory/1`).
@MainActor
public protocol ChatMemoryClientProtocol: AnyObject, Sendable {
    func listRooms(isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryListResponse
    func fetchRoom(roomID: String, isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryRoom
    func setRoomMemory(_ request: ChatMemorySetRequest, isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryRoom
}

public extension ChatMemoryClientProtocol {
    func listRooms() async throws -> ChatMemoryListResponse {
        try await listRooms(isCurrent: { true })
    }

    func fetchRoom(roomID: String) async throws -> ChatMemoryRoom {
        try await fetchRoom(roomID: roomID, isCurrent: { true })
    }

    func setRoomMemory(_ request: ChatMemorySetRequest) async throws -> ChatMemoryRoom {
        try await setRoomMemory(request, isCurrent: { true })
    }
}

/// Concrete `atum.chat-memory/1` HTTP client backed by `NativeDomainClient`'s
/// authenticated JSON transport (single-flight 401 refresh, cookie-free ephemeral
/// URLSession, cache disabled, redirect refusal, strict same-origin validation,
/// and `NativeDispatchGate` cancellation safety).
@MainActor
public final class ChatMemoryClient: ChatMemoryClientProtocol {
    private static let queryValueAllowedCharacters: CharacterSet = {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return allowed
    }()

    private let domainClient: NativeDomainClient

    public init(domainClient: NativeDomainClient) {
        self.domainClient = domainClient
    }

    init(testAuthorization: @escaping NativeDomainClient.Authorization,
         protocolClasses: [URLProtocol.Type],
         onAuthenticationFailure: @escaping NativeDomainClient.AuthenticationFailureObserver = { _ in }) {
        self.domainClient = NativeDomainClient(testAuthorization: testAuthorization,
                                               protocolClasses: protocolClasses,
                                               onAuthenticationFailure: onAuthenticationFailure)
    }

    public func listRooms(isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryListResponse {
        let response = try await send(url: ChatMemoryContract.endpointURL,
                                      method: "GET",
                                      body: nil,
                                      isCurrent: isCurrent)
        guard response.status == 200 else {
            throw mapHTTPError(status: response.status, body: response.body, requestedRoomID: nil)
        }
        do {
            return try ChatMemoryContract.decodeListResponse(response.body)
        } catch {
            throw ChatMemoryFailure.unknown
        }
    }

    public func fetchRoom(roomID: String, isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryRoom {
        let url = try singleRoomURL(roomID: roomID)
        let response = try await send(url: url,
                                      method: "GET",
                                      body: nil,
                                      isCurrent: isCurrent)
        guard response.status == 200 else {
            throw mapHTTPError(status: response.status, body: response.body, requestedRoomID: roomID)
        }
        let room: ChatMemoryRoom
        do {
            room = try ChatMemoryContract.decodeRoom(response.body)
        } catch {
            throw ChatMemoryFailure.unknown
        }
        guard room.roomId == roomID else {
            throw ChatMemoryFailure.unknown
        }
        return room
    }

    public func setRoomMemory(_ request: ChatMemorySetRequest,
                              isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryRoom {
        guard request.v == ChatMemoryContract.version,
              ChatMemoryContract.isCanonicalRoomID(request.roomId),
              ChatMemoryContract.isCanonicalRequestID(request.requestId),
              (0...ChatMemoryContract.maxSafeInteger).contains(request.expectedGeneration) else {
            throw ChatMemoryFailure.invalidRequest
        }
        let body: Data
        do {
            body = try JSONEncoder().encode(request)
        } catch {
            throw ChatMemoryFailure.invalidRequest
        }
        let response = try await send(url: ChatMemoryContract.endpointURL,
                                      method: "PUT",
                                      body: body,
                                      isCurrent: isCurrent)
        guard response.status == 200 else {
            throw mapHTTPError(status: response.status, body: response.body, requestedRoomID: request.roomId)
        }
        let room: ChatMemoryRoom
        do {
            room = try ChatMemoryContract.decodeRoom(response.body)
        } catch {
            throw ChatMemoryFailure.unknown
        }
        guard room.roomId == request.roomId else {
            throw ChatMemoryFailure.unknown
        }
        return room
    }

    func singleRoomURL(roomID: String) throws -> URL {
        guard ChatMemoryContract.isCanonicalRoomID(roomID),
              let encodedRoomID = roomID.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowedCharacters),
              var components = URLComponents(url: ChatMemoryContract.endpointURL, resolvingAgainstBaseURL: false) else {
            throw ChatMemoryFailure.invalidRequest
        }
        components.percentEncodedQuery = "roomId=" + encodedRoomID
        guard let url = components.url else {
            throw ChatMemoryFailure.invalidRequest
        }
        return url
    }

    private func send(url: URL, method: String, body: Data?,
                      isCurrent: @escaping NativeDispatchGate) async throws
        -> (status: Int, headers: [String: String], body: Data) {
        do {
            return try await domainClient.performChatMemoryRequest(url: url,
                                                                   method: method,
                                                                   body: body,
                                                                   isCurrent: isCurrent)
        } catch {
            throw mapTransportError(error)
        }
    }

    private func mapTransportError(_ error: any Error) -> ChatMemoryFailure {
        if let failure = error as? ChatMemoryFailure { return failure }
        if error is CancellationError || error is NativeDispatchBlocked { return .cancelled }
        if error is OIDCGrantFailure { return .unauthorized }
        if let domainFailure = error as? NativeDomainClientFailure {
            switch domainFailure {
            case .cancelled:
                return .cancelled
            case .invalidRequest:
                return .invalidRequest
            case .authenticationRefused:
                return .unauthorized
            case .transportUnavailable, .invalidResponse, .responseTooLarge,
                 .redirectRefused, .http, .assistantName:
                return .unknown
            }
        }
        return .unknown
    }

    private func mapHTTPError(status: Int, body: Data, requestedRoomID: String?) -> ChatMemoryFailure {
        if status == 401 {
            return .unauthorized
        }
        if status == 503 {
            // Structured 503 or gateway/proxy 503 both surface as `.unavailable`
            // (which the store projects to `.unknown`, never "did not apply").
            return .unavailable
        }
        if (500...599).contains(status) {
            return .unknown
        }
        guard let envelope = try? ChatMemoryContract.decodeErrorResponse(body),
              envelope.expectedHTTPStatus == status else {
            return .unknown
        }
        switch envelope {
        case .invalid:
            return .invalidRequest
        case .unauthorized:
            return .unauthorized
        case .notOwnerRoom:
            return .notOwnerRoom
        case let .generationConflict(room):
            if let requestedRoomID, room.roomId != requestedRoomID {
                return .unknown
            }
            return .generationConflict(room: room)
        case .enforcementUnavailable:
            return .enforcementUnavailable
        case let .ineligible(reason, room):
            if let requestedRoomID, let room, room.roomId != requestedRoomID {
                return .unknown
            }
            return .ineligible(reason: reason, room: room)
        case .unavailable:
            return .unavailable
        }
    }
}
