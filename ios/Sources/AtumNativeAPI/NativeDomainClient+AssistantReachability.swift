import Foundation

// REQ-AGENT-DEFAULT-REACHABILITY-01 & REQ-CONTACTS-AUTO-SIGNUP-01 Wave W4:
// Fixed-URL allowlisted client for assistant access policy, contact reachability
// blocks/unblocks, and strangers-to-bot owner routes.
//
// Fixed routes ONLY (base `https://api.atumplatform.com/api/matrix/v1`):
//   GET  /agents/{assistantId}/access-policy
//   PUT  /agents/{assistantId}/access-policy
//   GET  /agents/{assistantId}/contacts/blocks
//   POST /agents/{assistantId}/contacts/block
//   POST /agents/{assistantId}/contacts/unblock
//   GET  /agents/{assistantId}/strangers
//   POST /agents/{assistantId}/strangers/{sessionId}/approve
//   POST /agents/{assistantId}/strangers/{sessionId}/block
//   POST /agents/{assistantId}/strangers/{sessionId}/unblock
//   POST /public-agents/start
//
// All path IDs (`assistantId`, `sessionId`) are strictly validated as lowercase
// UUIDs with zero path separators or percent-encoded traversal before URL
// construction. No query parameters are ever emitted.

/// Initiator API for starting a direct chat with a contact's assistant
/// (`REQ-A-TALKS-TO-B-BOT-INITIATOR-01`, `POST /api/matrix/v1/public-agents/start`).
@MainActor public protocol PublicAgentStartAPI {
    func startContactAssistant(ownerMxid: String,
                               introNote: String?,
                               isCurrent: @escaping NativeDispatchGate) async -> PublicAgentStartResult
}

public extension PublicAgentStartAPI {
    func startContactAssistant(ownerMxid: String,
                               isCurrent: @escaping NativeDispatchGate = { true }) async -> PublicAgentStartResult {
        await startContactAssistant(ownerMxid: ownerMxid, introNote: nil, isCurrent: isCurrent)
    }
}

@MainActor public protocol AssistantReachabilityAPI {
    func readAssistantAccessPolicy(assistantID: NativeID) async throws -> AssistantAccessPolicy
    func updateAssistantAccessPolicy(assistantID: NativeID,
                                     _ request: AssistantAccessPolicyUpdateRequest,
                                     isCurrent: @escaping NativeDispatchGate) async throws -> AssistantAccessPolicy
    func listAssistantContactBlocks(assistantID: NativeID) async throws -> AssistantContactBlocksResponse
    func blockAssistantContact(assistantID: NativeID,
                               _ request: AssistantContactBlockRequest,
                               isCurrent: @escaping NativeDispatchGate) async throws -> AssistantContactBlockResponse
    func unblockAssistantContact(assistantID: NativeID,
                                 _ request: AssistantContactUnblockRequest,
                                 isCurrent: @escaping NativeDispatchGate) async throws -> AssistantContactUnblockResponse
    func listAssistantStrangers(assistantID: NativeID) async throws -> AssistantStrangersListResponse
    func approveAssistantStranger(assistantID: NativeID,
                                  sessionID: NativeID,
                                  _ request: AssistantStrangerApproveRequest,
                                  isCurrent: @escaping NativeDispatchGate) async throws -> AssistantStrangerApproveResponse
    func blockAssistantStranger(assistantID: NativeID,
                                sessionID: NativeID,
                                _ request: AssistantStrangerBlockRequest,
                                isCurrent: @escaping NativeDispatchGate) async throws -> AssistantStrangerBlockResponse
    func unblockAssistantStranger(assistantID: NativeID,
                                  sessionID: NativeID,
                                  isCurrent: @escaping NativeDispatchGate) async throws -> AssistantStrangerUnblockResponse
}

extension NativeDomainClient: AssistantReachabilityAPI {
    public func readAssistantAccessPolicy(assistantID: NativeID) async throws -> AssistantAccessPolicy {
        let result = try await assistantReachabilityHTTP(
            assistantID: assistantID,
            subpath: "access-policy",
            method: "GET",
            body: nil,
            maximumRequestBodyBytes: 0
        )
        return try decodeReachabilityAnswer(AssistantAccessPolicy.self, result: result, isFeatureRead: true)
    }

    public func readAssistantAccessPolicy(assistantID rawAssistantID: String) async throws -> AssistantAccessPolicy {
        try await readAssistantAccessPolicy(assistantID: try validatedReachabilityID(rawAssistantID))
    }

    public func updateAssistantAccessPolicy(assistantID: NativeID,
                                            _ request: AssistantAccessPolicyUpdateRequest,
                                            isCurrent: @escaping NativeDispatchGate = { true }) async throws -> AssistantAccessPolicy {
        let body = try encodeReachabilityBody(request, maxBytes: AssistantReachabilityContract.maximumPolicyRequestBodyBytes)
        let result = try await assistantReachabilityHTTP(
            assistantID: assistantID,
            subpath: "access-policy",
            method: "PUT",
            body: body,
            maximumRequestBodyBytes: AssistantReachabilityContract.maximumPolicyRequestBodyBytes,
            isCurrent: isCurrent
        )
        return try decodeReachabilityAnswer(AssistantAccessPolicy.self, result: result, isFeatureRead: false)
    }

    public func updateAssistantAccessPolicy(assistantID rawAssistantID: String,
                                            _ request: AssistantAccessPolicyUpdateRequest) async throws -> AssistantAccessPolicy {
        try await updateAssistantAccessPolicy(assistantID: try validatedReachabilityID(rawAssistantID), request)
    }

    public func listAssistantContactBlocks(assistantID: NativeID) async throws -> AssistantContactBlocksResponse {
        let result = try await assistantReachabilityHTTP(
            assistantID: assistantID,
            subpath: "contacts/blocks",
            method: "GET",
            body: nil,
            maximumRequestBodyBytes: 0
        )
        return try decodeReachabilityAnswer(AssistantContactBlocksResponse.self, result: result, isFeatureRead: true)
    }

    public func listAssistantContactBlocks(assistantID rawAssistantID: String) async throws -> AssistantContactBlocksResponse {
        try await listAssistantContactBlocks(assistantID: try validatedReachabilityID(rawAssistantID))
    }

    public func blockAssistantContact(assistantID: NativeID,
                                      _ request: AssistantContactBlockRequest,
                                      isCurrent: @escaping NativeDispatchGate = { true }) async throws -> AssistantContactBlockResponse {
        let body = try encodeReachabilityBody(request, maxBytes: AssistantReachabilityContract.maximumActionRequestBodyBytes)
        let result = try await assistantReachabilityHTTP(
            assistantID: assistantID,
            subpath: "contacts/block",
            method: "POST",
            body: body,
            maximumRequestBodyBytes: AssistantReachabilityContract.maximumActionRequestBodyBytes,
            isCurrent: isCurrent
        )
        let response = try decodeReachabilityAnswer(AssistantContactBlockResponse.self, result: result, isFeatureRead: false)
        guard response.visitorMxid == request.visitorMxid,
              response.blockAllAssistants == request.blockAllAssistants else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return response
    }

    public func blockAssistantContact(assistantID rawAssistantID: String,
                                      _ request: AssistantContactBlockRequest) async throws -> AssistantContactBlockResponse {
        try await blockAssistantContact(assistantID: try validatedReachabilityID(rawAssistantID), request)
    }

    public func unblockAssistantContact(assistantID: NativeID,
                                        _ request: AssistantContactUnblockRequest,
                                        isCurrent: @escaping NativeDispatchGate = { true }) async throws -> AssistantContactUnblockResponse {
        let body = try encodeReachabilityBody(request, maxBytes: AssistantReachabilityContract.maximumActionRequestBodyBytes)
        let result = try await assistantReachabilityHTTP(
            assistantID: assistantID,
            subpath: "contacts/unblock",
            method: "POST",
            body: body,
            maximumRequestBodyBytes: AssistantReachabilityContract.maximumActionRequestBodyBytes,
            isCurrent: isCurrent
        )
        let response = try decodeReachabilityAnswer(AssistantContactUnblockResponse.self, result: result, isFeatureRead: false)
        guard response.visitorMxid == request.visitorMxid else {
            throw NativeDomainClientFailure.invalidResponse
        }
        if request.unblockAllAssistants, (response.blocked || response.blockedAllAssistants) {
            throw NativeDomainClientFailure.invalidResponse
        }
        return response
    }

    public func unblockAssistantContact(assistantID rawAssistantID: String,
                                        _ request: AssistantContactUnblockRequest) async throws -> AssistantContactUnblockResponse {
        try await unblockAssistantContact(assistantID: try validatedReachabilityID(rawAssistantID), request)
    }

    public func listAssistantStrangers(assistantID: NativeID) async throws -> AssistantStrangersListResponse {
        let result = try await assistantReachabilityHTTP(
            assistantID: assistantID,
            subpath: "strangers",
            method: "GET",
            body: nil,
            maximumRequestBodyBytes: 0
        )
        return try decodeReachabilityAnswer(AssistantStrangersListResponse.self, result: result, isFeatureRead: true)
    }

    public func listAssistantStrangers(assistantID rawAssistantID: String) async throws -> AssistantStrangersListResponse {
        try await listAssistantStrangers(assistantID: try validatedReachabilityID(rawAssistantID))
    }

    public func approveAssistantStranger(assistantID: NativeID,
                                         sessionID: NativeID,
                                         _ request: AssistantStrangerApproveRequest,
                                         isCurrent: @escaping NativeDispatchGate = { true }) async throws -> AssistantStrangerApproveResponse {
        let body = try encodeReachabilityBody(request, maxBytes: AssistantReachabilityContract.maximumActionRequestBodyBytes)
        let result = try await assistantReachabilityHTTP(
            assistantID: assistantID,
            subpath: "strangers/" + sessionID.rawValue + "/approve",
            method: "POST",
            body: body,
            maximumRequestBodyBytes: AssistantReachabilityContract.maximumActionRequestBodyBytes,
            isCurrent: isCurrent
        )
        let response = try decodeReachabilityAnswer(AssistantStrangerApproveResponse.self, result: result, isFeatureRead: false)
        guard response.session.id == sessionID,
              response.promotedToGuest == request.promoteToGuest else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return response
    }

    public func approveAssistantStranger(assistantID rawAssistantID: String,
                                         sessionID rawSessionID: String,
                                         _ request: AssistantStrangerApproveRequest) async throws -> AssistantStrangerApproveResponse {
        try await approveAssistantStranger(
            assistantID: try validatedReachabilityID(rawAssistantID),
            sessionID: try validatedReachabilityID(rawSessionID),
            request
        )
    }

    public func blockAssistantStranger(assistantID: NativeID,
                                       sessionID: NativeID,
                                       _ request: AssistantStrangerBlockRequest,
                                       isCurrent: @escaping NativeDispatchGate = { true }) async throws -> AssistantStrangerBlockResponse {
        let body = try encodeReachabilityBody(request, maxBytes: AssistantReachabilityContract.maximumActionRequestBodyBytes)
        let result = try await assistantReachabilityHTTP(
            assistantID: assistantID,
            subpath: "strangers/" + sessionID.rawValue + "/block",
            method: "POST",
            body: body,
            maximumRequestBodyBytes: AssistantReachabilityContract.maximumActionRequestBodyBytes,
            isCurrent: isCurrent
        )
        let response = try decodeReachabilityAnswer(AssistantStrangerBlockResponse.self, result: result, isFeatureRead: false)
        guard response.session.id == sessionID,
              response.blockAllAssistants == request.blockAllAssistants else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return response
    }

    public func blockAssistantStranger(assistantID rawAssistantID: String,
                                       sessionID rawSessionID: String,
                                       _ request: AssistantStrangerBlockRequest) async throws -> AssistantStrangerBlockResponse {
        try await blockAssistantStranger(
            assistantID: try validatedReachabilityID(rawAssistantID),
            sessionID: try validatedReachabilityID(rawSessionID),
            request
        )
    }

    public func unblockAssistantStranger(assistantID: NativeID,
                                         sessionID: NativeID,
                                         isCurrent: @escaping NativeDispatchGate = { true }) async throws -> AssistantStrangerUnblockResponse {
        let body = try encodeReachabilityBody(AssistantStrangerUnblockRequest(),
                                              maxBytes: AssistantReachabilityContract.maximumActionRequestBodyBytes)
        let result = try await assistantReachabilityHTTP(
            assistantID: assistantID,
            subpath: "strangers/" + sessionID.rawValue + "/unblock",
            method: "POST",
            body: body,
            maximumRequestBodyBytes: AssistantReachabilityContract.maximumActionRequestBodyBytes,
            isCurrent: isCurrent
        )
        let response = try decodeReachabilityAnswer(AssistantStrangerUnblockResponse.self, result: result, isFeatureRead: false)
        guard response.sessionId == sessionID else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return response
    }

    public func unblockAssistantStranger(assistantID rawAssistantID: String,
                                         sessionID rawSessionID: String) async throws -> AssistantStrangerUnblockResponse {
        try await unblockAssistantStranger(
            assistantID: try validatedReachabilityID(rawAssistantID),
            sessionID: try validatedReachabilityID(rawSessionID)
        )
    }

    // MARK: - Private Helpers

    private func validatedReachabilityID(_ raw: String) throws -> NativeID {
        do {
            return try AssistantReachabilityContract.validatedPathID(raw)
        } catch {
            throw NativeDomainClientFailure.invalidRequest
        }
    }

    private func encodeReachabilityBody<T: Encodable>(_ value: T, maxBytes: Int) throws -> Data {
        do {
            let data = try AssistantReachabilityWire.encode(value)
            guard !data.isEmpty, data.count <= maxBytes else {
                throw NativeDomainClientFailure.invalidRequest
            }
            return data
        } catch let failure as NativeDomainClientFailure {
            throw failure
        } catch {
            throw NativeDomainClientFailure.invalidRequest
        }
    }

    private func decodeReachabilityAnswer<T: Decodable>(
        _ type: T.Type,
        result: (status: Int, headers: [String: String], body: Data),
        isFeatureRead: Bool
    ) throws -> T {
        if result.status == 200 {
            do {
                return try AssistantReachabilityWire.decode(type, from: result.body)
            } catch {
                throw NativeDomainClientFailure.invalidResponse
            }
        }
        do {
            throw try AssistantReachabilityWireError.decode(
                status: result.status,
                headers: result.headers,
                body: result.body,
                isFeatureRead: isFeatureRead
            )
        } catch let wireError as AssistantReachabilityWireError {
            throw wireError
        } catch {
            throw NativeDomainClientFailure.invalidResponse
        }
    }
}

extension NativeDomainClient: PublicAgentStartAPI {
    /// Starts (or reuses) a direct chat with a contact's assistant via
    /// `POST /api/matrix/v1/public-agents/start`.
    ///
    /// Fails closed before touching the network if `isCurrent()` is false or
    /// `ownerMxid` is not a valid human Matrix MXID. Maps every HTTP refusal,
    /// transport error, redirect refusal, and malformed payload onto a
    /// privacy-preserving `PublicAgentStartFailure`.
    public func startContactAssistant(ownerMxid: String,
                                      introNote: String? = nil,
                                      isCurrent: @escaping NativeDispatchGate = { true }) async -> PublicAgentStartResult {
        guard !Task.isCancelled, isCurrent() else {
            return .failed(.cancelled)
        }
        let request: PublicAgentStartRequest
        let body: Data
        do {
            request = try PublicAgentStartRequest(ownerMxid: ownerMxid, introNote: introNote)
            body = try encodeReachabilityBody(
                request,
                maxBytes: AssistantReachabilityContract.maximumPublicAgentStartRequestBodyBytes
            )
        } catch {
            return .failed(.invalidOwnerMxid)
        }

        do {
            let result = try await publicAgentStartHTTP(body: body, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else {
                return .failed(.cancelled)
            }
            guard result.status == 200 else {
                return .failed(PublicAgentStartFailure.fromHTTPStatus(result.status, headers: result.headers))
            }
            do {
                let decoded = try AssistantReachabilityWire.decode(PublicAgentStartResponse.self, from: result.body)
                // The room can be auto-joined only for the person the caller selected.
                guard decoded.attribution.ownerMxid == request.ownerMxid else { return .failed(.malformed) }
                return .started(decoded)
            } catch {
                return .failed(.malformed)
            }
        } catch let failure as NativeDomainClientFailure {
            switch failure {
            case .cancelled:
                return .failed(.cancelled)
            case .authenticationRefused:
                return .failed(.unauthorized)
            case .transportUnavailable:
                return .failed(.network)
            case .invalidRequest:
                return .failed(.invalidOwnerMxid)
            case .invalidResponse, .responseTooLarge, .redirectRefused, .http, .assistantName:
                return .failed(.malformed)
            }
        } catch is CancellationError, is NativeDispatchBlocked {
            return .failed(.cancelled)
        } catch {
            return .failed(.unavailable)
        }
    }
}
