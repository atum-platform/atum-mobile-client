import Foundation

// REQ-TEAMSPACE-SLACK-UX-NAMED-BOT-01 Wave M2a: fixed-URL allowlisted client
// for canonical owner-managed company bot profiles (`atum.company-bot-profile/1`).
//
// Fixed routes ONLY (base `https://api.atumplatform.com/api/matrix/v1`):
//   GET  /companies/{companyId}/bot-profile
//   POST /companies/{companyId}/bot-profile
//   POST /companies/{companyId}/bot-profile/handle
//   GET  /companies/{companyId}/bot-profile/handle/check?handle=...
//
// Reuses existing OAuth bearer custody, single-flight 401 refresh, redirect refusal,
// and `NativeDispatchGate`. Fails closed on 404 (`.disabled`) and 403 (`.forbidden`).

@MainActor public protocol CompanyBotProfileAPI {
    func companyBotProfile(companyID: NativeID,
                           isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBotProfileView
    func updateCompanyBotProfile(companyID: NativeID,
                                 _ request: CompanyBotProfileWriteRequest,
                                 isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBotProfileView
    func updateCompanyBotHandle(companyID: NativeID,
                                _ request: CompanyBotHandleWriteRequest,
                                isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBotHandleWriteResponse
    func checkCompanyBotHandle(companyID: NativeID,
                               handle: String,
                               isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBotHandleCheckResponse
}

public extension CompanyBotProfileAPI {
    func companyBotProfile(companyID: NativeID) async throws -> CompanyBotProfileView {
        try await companyBotProfile(companyID: companyID, isCurrent: { true })
    }

    func updateCompanyBotProfile(companyID: NativeID,
                                 _ request: CompanyBotProfileWriteRequest) async throws -> CompanyBotProfileView {
        try await updateCompanyBotProfile(companyID: companyID, request, isCurrent: { true })
    }

    func updateCompanyBotHandle(companyID: NativeID,
                                _ request: CompanyBotHandleWriteRequest) async throws -> CompanyBotHandleWriteResponse {
        try await updateCompanyBotHandle(companyID: companyID, request, isCurrent: { true })
    }

    func checkCompanyBotHandle(companyID: NativeID,
                               handle: String) async throws -> CompanyBotHandleCheckResponse {
        try await checkCompanyBotHandle(companyID: companyID, handle: handle, isCurrent: { true })
    }
}

extension NativeDomainClient: CompanyBotProfileAPI {
    public func companyBotProfile(companyID: NativeID,
                                  isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBotProfileView {
        let result = try await companyBotProfileHTTP(companyID: companyID,
                                                     route: .profile,
                                                     method: "GET",
                                                     body: nil,
                                                     isCurrent: isCurrent)
        let view = try decodeCompanyBotProfileAnswer(CompanyBotProfileView.self, result: result)
        guard view.companyId == companyID else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return view
    }

    public func companyBotProfile(companyID rawCompanyID: String,
                                  isCurrent: @escaping NativeDispatchGate = { true }) async throws -> CompanyBotProfileView {
        try await companyBotProfile(companyID: try validatedBotProfileCompanyID(rawCompanyID),
                                    isCurrent: isCurrent)
    }

    public func updateCompanyBotProfile(companyID: NativeID,
                                        _ request: CompanyBotProfileWriteRequest,
                                        isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBotProfileView {
        let body = try encodeCompanyBotProfileBody(request, maxBytes: CompanyBotProfileContract.maximumRequestBodyBytes)
        let result = try await companyBotProfileHTTP(companyID: companyID,
                                                     route: .profile,
                                                     method: "POST",
                                                     body: body,
                                                     isCurrent: isCurrent)
        let view = try decodeCompanyBotProfileAnswer(CompanyBotProfileView.self, result: result)
        guard view.companyId == companyID else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return view
    }

    public func updateCompanyBotProfile(companyID rawCompanyID: String,
                                        _ request: CompanyBotProfileWriteRequest,
                                        isCurrent: @escaping NativeDispatchGate = { true }) async throws
        -> CompanyBotProfileView {
        try await updateCompanyBotProfile(companyID: try validatedBotProfileCompanyID(rawCompanyID),
                                          request,
                                          isCurrent: isCurrent)
    }

    public func updateCompanyBotHandle(companyID: NativeID,
                                       _ request: CompanyBotHandleWriteRequest,
                                       isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyBotHandleWriteResponse {
        let body = try encodeCompanyBotProfileBody(request,
                                                   maxBytes: CompanyBotProfileContract.maximumHandleRequestBodyBytes)
        let result = try await companyBotProfileHTTP(companyID: companyID,
                                                     route: .handle,
                                                     method: "POST",
                                                     body: body,
                                                     isCurrent: isCurrent)
        return try decodeCompanyBotProfileAnswer(CompanyBotHandleWriteResponse.self, result: result)
    }

    public func updateCompanyBotHandle(companyID rawCompanyID: String,
                                       _ request: CompanyBotHandleWriteRequest,
                                       isCurrent: @escaping NativeDispatchGate = { true }) async throws
        -> CompanyBotHandleWriteResponse {
        try await updateCompanyBotHandle(companyID: try validatedBotProfileCompanyID(rawCompanyID),
                                         request,
                                         isCurrent: isCurrent)
    }

    public func checkCompanyBotHandle(companyID: NativeID,
                                      handle: String,
                                      isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyBotHandleCheckResponse {
        guard CompanyBotProfileContract.isValidHandleCheckQuery(handle) else {
            throw NativeDomainClientFailure.invalidRequest
        }
        let result = try await companyBotProfileHTTP(companyID: companyID,
                                                     route: .handleCheck(handle: handle),
                                                     method: "GET",
                                                     body: nil,
                                                     isCurrent: isCurrent)
        return try decodeCompanyBotProfileAnswer(CompanyBotHandleCheckResponse.self, result: result)
    }

    public func checkCompanyBotHandle(companyID rawCompanyID: String,
                                      handle: String,
                                      isCurrent: @escaping NativeDispatchGate = { true }) async throws
        -> CompanyBotHandleCheckResponse {
        try await checkCompanyBotHandle(companyID: try validatedBotProfileCompanyID(rawCompanyID),
                                        handle: handle,
                                        isCurrent: isCurrent)
    }

    // MARK: - Private Helpers

    private func validatedBotProfileCompanyID(_ raw: String) throws -> NativeID {
        do {
            return try CompanyBotProfileContract.validateCompanyID(raw)
        } catch {
            throw NativeDomainClientFailure.invalidRequest
        }
    }

    private func encodeCompanyBotProfileBody<T: Encodable>(_ value: T, maxBytes: Int) throws -> Data {
        do {
            let data = try CompanyBotProfileWire.encode(value)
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

    private func decodeCompanyBotProfileAnswer<T: Decodable>(
        _ type: T.Type,
        result: (status: Int, headers: [String: String], body: Data)
    ) throws -> T {
        if result.status == 200 {
            do {
                return try CompanyBotProfileWire.decodePlatformToNative(type, from: result.body)
            } catch {
                throw NativeDomainClientFailure.invalidResponse
            }
        }
        do {
            throw try CompanyBotProfileWireError.decode(status: result.status,
                                                        headers: result.headers,
                                                        body: result.body)
        } catch let wireError as CompanyBotProfileWireError {
            throw wireError
        } catch {
            throw NativeDomainClientFailure.invalidResponse
        }
    }
}
