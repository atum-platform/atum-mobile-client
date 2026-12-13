import Foundation

// REQ-CONTACT-MANAGEMENT-01 Slice 1: fixed-URL client for `atum.contacts/1`.
//
// Fixed routes ONLY (base `https://api.atumplatform.com/api/matrix/v1`):
//   GET    /contacts
//   GET    /contacts/{contactId}
//   POST   /contacts
//   PATCH  /contacts/{contactId}
//   DELETE /contacts/{contactId}
//
// Never reuses legacy `/api/contacts`; never emits forbidden headers
// (`cookie`, `origin`, `x-atum-principal`, `x-atum-controller`,
// `x-atum-runtime-credential`, `x-atum-executor`).

@MainActor public protocol PersonalContactsAPI {
    func listPersonalContacts() async throws -> PersonalContactsListResponse
    func readPersonalContact(contactId: NativeID) async throws -> PersonalContactReadResponse
    func savePersonalContact(_ request: PersonalContactSaveRequest) async throws -> PersonalContactSaveResponse
    func updatePersonalContact(contactId: NativeID,
                               _ request: PersonalContactUpdateRequest) async throws -> PersonalContactUpdateResponse
    func removePersonalContact(contactId: NativeID,
                               _ request: PersonalContactRemoveRequest) async throws -> PersonalContactRemoveResponse
}

extension NativeDomainClient: PersonalContactsAPI {
    public func listPersonalContacts() async throws -> PersonalContactsListResponse {
        let result = try await personalContactsHTTP(contactId: nil, method: "GET", body: nil)
        return try decodePersonalContactsAnswer(PersonalContactsListResponse.self,
                                                expectedStatus: 200,
                                                result: result)
    }

    public func readPersonalContact(contactId: NativeID) async throws -> PersonalContactReadResponse {
        let result = try await personalContactsHTTP(contactId: contactId, method: "GET", body: nil)
        let response = try decodePersonalContactsAnswer(PersonalContactReadResponse.self,
                                                        expectedStatus: 200,
                                                        result: result)
        guard response.contact.contactId == contactId else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return response
    }

    public func readPersonalContact(contactId rawContactId: String) async throws -> PersonalContactReadResponse {
        try await readPersonalContact(contactId: try validatedContactID(rawContactId))
    }

    public func savePersonalContact(_ request: PersonalContactSaveRequest) async throws -> PersonalContactSaveResponse {
        let body = try encodePersonalContactsBody(request)
        let result = try await personalContactsHTTP(contactId: nil, method: "POST", body: body)
        return try decodePersonalContactsAnswer(PersonalContactSaveResponse.self,
                                                expectedStatus: 201,
                                                result: result)
    }

    public func updatePersonalContact(contactId: NativeID,
                                      _ request: PersonalContactUpdateRequest) async throws
        -> PersonalContactUpdateResponse {
        let body = try encodePersonalContactsBody(request)
        let result = try await personalContactsHTTP(contactId: contactId, method: "PATCH", body: body)
        let response = try decodePersonalContactsAnswer(PersonalContactUpdateResponse.self,
                                                        expectedStatus: 200,
                                                        result: result)
        guard response.contact.contactId == contactId else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return response
    }

    public func updatePersonalContact(contactId rawContactId: String,
                                      _ request: PersonalContactUpdateRequest) async throws
        -> PersonalContactUpdateResponse {
        try await updatePersonalContact(contactId: try validatedContactID(rawContactId), request)
    }

    public func removePersonalContact(contactId: NativeID,
                                      _ request: PersonalContactRemoveRequest) async throws
        -> PersonalContactRemoveResponse {
        let body = try encodePersonalContactsBody(request)
        let result = try await personalContactsHTTP(contactId: contactId, method: "DELETE", body: body)
        let response = try decodePersonalContactsAnswer(PersonalContactRemoveResponse.self,
                                                        expectedStatus: 200,
                                                        result: result)
        guard response.contactId == contactId, response.removed else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return response
    }

    public func removePersonalContact(contactId rawContactId: String,
                                      _ request: PersonalContactRemoveRequest) async throws
        -> PersonalContactRemoveResponse {
        try await removePersonalContact(contactId: try validatedContactID(rawContactId), request)
    }

    private func validatedContactID(_ raw: String) throws -> NativeID {
        do {
            return try NativeID(raw)
        } catch {
            throw NativeDomainClientFailure.invalidRequest
        }
    }

    private func encodePersonalContactsBody<T: Encodable>(_ value: T) throws -> Data {
        do {
            let data = try PersonalContactsWire.encode(value)
            guard !data.isEmpty, data.count <= PersonalContactsContract.maximumRequestBodyBytes else {
                throw NativeDomainClientFailure.invalidRequest
            }
            return data
        } catch let failure as NativeDomainClientFailure {
            throw failure
        } catch {
            throw NativeDomainClientFailure.invalidRequest
        }
    }

    private func decodePersonalContactsAnswer<T: Decodable>(
        _ type: T.Type,
        expectedStatus: Int,
        result: (status: Int, headers: [String: String], body: Data)
    ) throws -> T {
        if result.status == expectedStatus {
            do {
                return try PersonalContactsWire.decodePlatform(type, from: result.body)
            } catch {
                throw NativeDomainClientFailure.invalidResponse
            }
        }
        do {
            throw try PersonalContactsWireError.decode(status: result.status,
                                                       headers: result.headers,
                                                       body: result.body)
        } catch let wireError as PersonalContactsWireError {
            throw wireError
        } catch {
            throw NativeDomainClientFailure.invalidResponse
        }
    }
}
