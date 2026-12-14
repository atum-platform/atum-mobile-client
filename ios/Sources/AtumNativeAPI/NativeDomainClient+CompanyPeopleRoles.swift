import Foundation

// REQ-CONTACT-MANAGEMENT-01 Slice 3A: fixed-URL client for Team Space
// `company-people-roles` v1 (`Wave P3` Part 1).
//
// Fixed routes ONLY (base `https://api.atumplatform.com/api/matrix/v1`):
//   GET   /companies/{companyId}/people-roles
//   PATCH /companies/{companyId}/people/{memberRef}/description
//
// Never emits forbidden headers (`cookie`, `origin`, `x-atum-principal`,
// `x-atum-controller`, `x-atum-runtime-credential`, `x-atum-executor`).

@MainActor public protocol CompanyPeopleRolesAPI {
    func companyPeopleRoles(companyID: NativeID,
                            isCurrent: @escaping NativeDispatchGate) async throws -> CompanyPeopleRolesResponse
    func updateCompanyMemberDescription(companyID: NativeID,
                                        memberRef: String,
                                        _ request: CompanyMemberDescriptionPatchRequest,
                                        isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyMemberDescriptionPatchResponse
}

public extension CompanyPeopleRolesAPI {
    func companyPeopleRoles(companyID: NativeID) async throws -> CompanyPeopleRolesResponse {
        try await companyPeopleRoles(companyID: companyID, isCurrent: { true })
    }

    func updateCompanyMemberDescription(companyID: NativeID,
                                        memberRef: String,
                                        _ request: CompanyMemberDescriptionPatchRequest) async throws
        -> CompanyMemberDescriptionPatchResponse {
        try await updateCompanyMemberDescription(companyID: companyID,
                                                 memberRef: memberRef,
                                                 request,
                                                 isCurrent: { true })
    }
}

extension NativeDomainClient: CompanyPeopleRolesAPI {
    public func companyPeopleRoles(companyID: NativeID,
                                   isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyPeopleRolesResponse {
        let result = try await companyPeopleRolesHTTP(companyID: companyID,
                                                      memberRef: nil,
                                                      method: "GET",
                                                      body: nil,
                                                      isCurrent: isCurrent)
        let response = try decodeCompanyPeopleRolesAnswer(CompanyPeopleRolesResponse.self,
                                                          expectedMemberRef: nil,
                                                          result: result)
        guard response.companyId == companyID else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return response
    }

    public func companyPeopleRoles(companyID rawCompanyID: String,
                                   isCurrent: @escaping NativeDispatchGate = { true }) async throws
        -> CompanyPeopleRolesResponse {
        try await companyPeopleRoles(companyID: try validatedCompanyID(rawCompanyID),
                                     isCurrent: isCurrent)
    }

    public func updateCompanyMemberDescription(companyID: NativeID,
                                               memberRef: String,
                                               _ request: CompanyMemberDescriptionPatchRequest,
                                               isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyMemberDescriptionPatchResponse {
        let validatedMemberRef = try validatedMemberRef(memberRef)
        let body = try encodeCompanyPeopleRolesBody(request)
        let result = try await companyPeopleRolesHTTP(companyID: companyID,
                                                      memberRef: validatedMemberRef,
                                                      method: "PATCH",
                                                      body: body,
                                                      isCurrent: isCurrent)
        let response = try decodeCompanyPeopleRolesAnswer(CompanyMemberDescriptionPatchResponse.self,
                                                          expectedMemberRef: validatedMemberRef,
                                                          result: result)
        guard response.companyId == companyID, response.description.memberRef == validatedMemberRef else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return response
    }

    public func updateCompanyMemberDescription(companyID rawCompanyID: String,
                                               memberRef: String,
                                               _ request: CompanyMemberDescriptionPatchRequest,
                                               isCurrent: @escaping NativeDispatchGate = { true }) async throws
        -> CompanyMemberDescriptionPatchResponse {
        try await updateCompanyMemberDescription(companyID: try validatedCompanyID(rawCompanyID),
                                                 memberRef: memberRef,
                                                 request,
                                                 isCurrent: isCurrent)
    }

    private func validatedCompanyID(_ raw: String) throws -> NativeID {
        do {
            return try NativeID(raw)
        } catch {
            throw NativeDomainClientFailure.invalidRequest
        }
    }

    private func validatedMemberRef(_ raw: String) throws -> String {
        do {
            return try CompanyPeopleRolesContract.validateMemberRef(raw)
        } catch {
            throw NativeDomainClientFailure.invalidRequest
        }
    }

    private func encodeCompanyPeopleRolesBody<T: Encodable>(_ value: T) throws -> Data {
        do {
            let data = try CompanyPeopleRolesWire.encode(value)
            guard !data.isEmpty, data.count <= CompanyPeopleRolesContract.maximumRequestBodyBytes else {
                throw NativeDomainClientFailure.invalidRequest
            }
            return data
        } catch let failure as NativeDomainClientFailure {
            throw failure
        } catch {
            throw NativeDomainClientFailure.invalidRequest
        }
    }

    private func decodeCompanyPeopleRolesAnswer<T: Decodable>(
        _ type: T.Type,
        expectedMemberRef: String?,
        result: (status: Int, headers: [String: String], body: Data)
    ) throws -> T {
        if result.status == 200 {
            do {
                return try CompanyPeopleRolesWire.decodePlatform(type, from: result.body)
            } catch {
                throw NativeDomainClientFailure.invalidResponse
            }
        }
        do {
            let wireError = try CompanyPeopleRolesWireError.decode(status: result.status,
                                                                   headers: result.headers,
                                                                   body: result.body)
            if case let .conflict(conflict) = wireError {
                guard let expectedMemberRef, conflict.current.memberRef == expectedMemberRef else {
                    throw NativeDomainClientFailure.invalidResponse
                }
            }
            throw wireError
        } catch let failure as NativeDomainClientFailure {
            throw failure
        } catch let wireError as CompanyPeopleRolesWireError {
            throw wireError
        } catch {
            throw NativeDomainClientFailure.invalidResponse
        }
    }
}
