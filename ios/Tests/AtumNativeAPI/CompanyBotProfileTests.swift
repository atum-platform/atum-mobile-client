import CryptoKit
import Foundation
import XCTest
@testable import AtumNativeAPI

final class CompanyBotProfileTests: XCTestCase {
    private static let skinexaCompanyID = "d6e07954-be2e-42d0-bcda-7b9efe7e02ce"
    private static let otherCompanyID = "a1b2c3d4-e5f6-4a7b-8c9d-0e1f2a3b4c5d"
    private static let sampleRequestID = "11111111-1111-4111-8111-111111111111"
    private static let sampleAgentPrincipal = "22222222-2222-4222-8222-222222222222"

    override func tearDown() {
        CompanyBotProfileURLProtocol.state.reset()
        super.tearDown()
    }

    // MARK: - Pack Helpers

    private func packURL() throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: "company-bot-profile-v1", withExtension: nil),
                      "Missing company-bot-profile-v1 resource pack")
    }

    private func packData(_ relativePath: String) throws -> Data {
        try Data(contentsOf: packURL().appendingPathComponent(relativePath))
    }

    private func packJSONObject(_ relativePath: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: packData(relativePath)) as? [String: Any])
    }

    private func bigEndian<T: FixedWidthInteger>(_ value: T) -> Data {
        var be = value.bigEndian
        return withUnsafeBytes(of: &be) { Data($0) }
    }

    @MainActor
    private func makeClient(
        tokens: [String] = ["bearer-token-1"],
        onAuthFailure: @escaping NativeDomainClient.AuthenticationFailureObserver = { _ in }
    ) -> NativeDomainClient {
        var index = 0
        return NativeDomainClient(
            testAuthorization: { forceRefresh in
                if forceRefresh, index + 1 < tokens.count {
                    index += 1
                }
                return tokens[index]
            },
            protocolClasses: [CompanyBotProfileURLProtocol.self],
            onAuthenticationFailure: onAuthFailure
        )
    }

    // MARK: - 1. Canonical SHA-256 Digest Pin (`PINNED-SHA256`)

    func testVendoredContractPackMatchesPinnedSHA256ByteForByte() throws {
        let pinned = String(decoding: try packData("PINNED-SHA256"), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(pinned, CompanyBotProfileContract.pinnedSHA256)

        let contract = try packJSONObject("contract.json")
        XCTAssertEqual(contract["contract_id"] as? String, CompanyBotProfileContract.contractID)
        XCTAssertEqual(contract["version"] as? String, CompanyBotProfileContract.version)
        XCTAssertEqual(contract["status"] as? String, "frozen")

        let packFiles = try XCTUnwrap(contract["pack_files"] as? [String])
        XCTAssertEqual(packFiles.count, 19, "Expected README.md + contract.json + 17 fixtures")

        var hash = SHA256()
        for file in packFiles {
            let name = Data(file.utf8)
            let body = try packData(file)
            hash.update(data: bigEndian(UInt32(name.count)))
            hash.update(data: name)
            hash.update(data: bigEndian(UInt64(body.count)))
            hash.update(data: body)
        }
        let computed = hash.finalize().map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(computed, CompanyBotProfileContract.pinnedSHA256,
                       "Canonical SHA-256 over company-bot-profile/v1 pack_files must match PINNED-SHA256")
    }

    // MARK: - 2. All 17 Frozen Fixtures (Accept + Reject)

    func testAll17FrozenFixturesMatchContractExpectationsAndRoundTrip() throws {
        let contract = try packJSONObject("contract.json")
        let fixtures = try XCTUnwrap(contract["fixtures"] as? [[String: Any]])
        XCTAssertEqual(fixtures.count, 17, "Contract pack must contain exactly 17 fixtures")

        var acceptedCount = 0
        var rejectedCount = 0

        for entry in fixtures {
            let file = try XCTUnwrap(entry["file"] as? String)
            let message = try XCTUnwrap(entry["message"] as? String)
            let expect = try XCTUnwrap(entry["expect"] as? String)
            let data = try packData(file)

            if expect == "accept" {
                acceptedCount += 1
                try assertFixtureAccepted(message: message, file: file, data: data)
            } else {
                rejectedCount += 1
                let violation = entry["violation"] as? String
                assertFixtureRejected(message: message, file: file, violation: violation, data: data)
            }
        }

        XCTAssertEqual(acceptedCount, 13)
        XCTAssertEqual(rejectedCount, 4)
    }

    private func assertFixtureAccepted(message: String, file: String, data: Data) throws {
        switch message {
        case "profile.view.response":
            let decoded = try CompanyBotProfileWire.decodePlatformToNative(CompanyBotProfileView.self, from: data)
            let reencoded = try CompanyBotProfileWire.encode(decoded)
            let roundTripped = try CompanyBotProfileWire.decodePlatformToNative(CompanyBotProfileView.self, from: reencoded)
            XCTAssertEqual(decoded, roundTripped, "Round-trip mismatch for \(file)")
            if decoded.canEdit {
                XCTAssertNotNil(decoded.definition, "Owner view must include definition: \(file)")
            } else {
                XCTAssertNil(decoded.definition, "Member view must not include definition: \(file)")
            }
        case "profile.write.request":
            let decoded = try CompanyBotProfileWire.decodeNativeToPlatform(CompanyBotProfileWriteRequest.self, from: data)
            let reencoded = try CompanyBotProfileWire.encode(decoded)
            let roundTripped = try CompanyBotProfileWire.decodeNativeToPlatform(CompanyBotProfileWriteRequest.self, from: reencoded)
            XCTAssertEqual(decoded, roundTripped, "Round-trip mismatch for \(file)")
        case "handle.write.request":
            let decoded = try CompanyBotProfileWire.decodeNativeToPlatform(CompanyBotHandleWriteRequest.self, from: data)
            let reencoded = try CompanyBotProfileWire.encode(decoded)
            let roundTripped = try CompanyBotProfileWire.decodeNativeToPlatform(CompanyBotHandleWriteRequest.self, from: reencoded)
            XCTAssertEqual(decoded, roundTripped, "Round-trip mismatch for \(file)")
        case "handle.write.response":
            let decoded = try CompanyBotProfileWire.decodePlatformToNative(CompanyBotHandleWriteResponse.self, from: data)
            let reencoded = try CompanyBotProfileWire.encode(decoded)
            let roundTripped = try CompanyBotProfileWire.decodePlatformToNative(CompanyBotHandleWriteResponse.self, from: reencoded)
            XCTAssertEqual(decoded, roundTripped, "Round-trip mismatch for \(file)")
        case "handle.check.response":
            let decoded = try CompanyBotProfileWire.decodePlatformToNative(CompanyBotHandleCheckResponse.self, from: data)
            let reencoded = try CompanyBotProfileWire.encode(decoded)
            let roundTripped = try CompanyBotProfileWire.decodePlatformToNative(CompanyBotHandleCheckResponse.self, from: reencoded)
            XCTAssertEqual(decoded, roundTripped, "Round-trip mismatch for \(file)")
        case "definition.read.request":
            let decoded = try CompanyBotProfileWire.decodeControllerToPlatform(CompanyBotDefinitionReadRequest.self, from: data)
            let reencoded = try CompanyBotProfileWire.encode(decoded)
            let roundTripped = try CompanyBotProfileWire.decodeControllerToPlatform(CompanyBotDefinitionReadRequest.self, from: reencoded)
            XCTAssertEqual(decoded, roundTripped, "Round-trip mismatch for \(file)")
        case "definition.read.response":
            let decoded = try CompanyBotProfileWire.decodePlatformToController(CompanyBotDefinitionReadResponse.self, from: data)
            let reencoded = try CompanyBotProfileWire.encode(decoded)
            let roundTripped = try CompanyBotProfileWire.decodePlatformToController(CompanyBotDefinitionReadResponse.self, from: reencoded)
            XCTAssertEqual(decoded, roundTripped, "Round-trip mismatch for \(file)")
        case "reconcile.request":
            let decoded = try CompanyBotProfileWire.decodeControllerToPlatform(CompanyBotReconcileRequest.self, from: data)
            let reencoded = try CompanyBotProfileWire.encode(decoded)
            let roundTripped = try CompanyBotProfileWire.decodeControllerToPlatform(CompanyBotReconcileRequest.self, from: reencoded)
            XCTAssertEqual(decoded, roundTripped, "Round-trip mismatch for \(file)")
        case "reconcile.response":
            let decoded = try CompanyBotProfileWire.decodePlatformToController(CompanyBotReconcileResponse.self, from: data)
            let reencoded = try CompanyBotProfileWire.encode(decoded)
            let roundTripped = try CompanyBotProfileWire.decodePlatformToController(CompanyBotReconcileResponse.self, from: reencoded)
            XCTAssertEqual(decoded, roundTripped, "Round-trip mismatch for \(file)")
        case "error.response":
            let decoded = try CompanyBotProfileWire.decodePlatformToNative(CompanyBotProfileErrorResponse.self, from: data)
            let reencoded = try CompanyBotProfileWire.encode(decoded)
            let roundTripped = try CompanyBotProfileWire.decodePlatformToNative(CompanyBotProfileErrorResponse.self, from: reencoded)
            XCTAssertEqual(decoded, roundTripped, "Round-trip mismatch for \(file)")
        default:
            XCTFail("Unhandled fixture message type: \(message) for \(file)")
        }
    }

    private func assertFixtureRejected(message: String, file: String, violation: String?, data: Data) {
        do {
            switch message {
            case "profile.view.response":
                _ = try CompanyBotProfileWire.decodePlatformToNative(CompanyBotProfileView.self, from: data)
            case "profile.write.request":
                _ = try CompanyBotProfileWire.decodeNativeToPlatform(CompanyBotProfileWriteRequest.self, from: data)
            case "handle.write.request":
                _ = try CompanyBotProfileWire.decodeNativeToPlatform(CompanyBotHandleWriteRequest.self, from: data)
            default:
                XCTFail("Unhandled reject fixture message type: \(message) for \(file)")
                return
            }
            XCTFail("Expected reject fixture \(file) (\(violation ?? "unknown")) to throw")
        } catch let error as ContractViolation {
            if violation == "forbidden_field" {
                XCTAssertEqual(error, .forbiddenField, "Expected forbiddenField for \(file)")
            }
        } catch {
            // Any strict decoding rejection is acceptable when not specifically testing forbidden_field.
            XCTAssertNotEqual(violation, "forbidden_field", "Expected ContractViolation.forbiddenField for \(file)")
        }
    }

    // MARK: - 3. Additional Strict Validator Tests

    func testStrictValidatorsRejectMalformedInputs() throws {
        // Avatar MXC strictly rejects HTTPS/HTTP/data URLs.
        XCTAssertTrue(CompanyBotProfileContract.isValidMxc("mxc://atumplatform.com/EvelynPortrait01"))
        XCTAssertTrue(CompanyBotProfileContract.isValidMxc("mxc://matrix.example.org:8448/abc_123-XYZ"))
        XCTAssertFalse(CompanyBotProfileContract.isValidMxc("https://storage.example/avatar.png"))
        XCTAssertFalse(CompanyBotProfileContract.isValidMxc("http://atumplatform.com/avatar.png"))
        XCTAssertFalse(CompanyBotProfileContract.isValidMxc("mxc://atumplatform.com/../escape"))
        XCTAssertFalse(CompanyBotProfileContract.isValidMxc(""))

        // Handle validation enforces `_bot` suffix.
        XCTAssertTrue(CompanyBotProfileContract.isValidBotHandle("evelyn_bot"))
        XCTAssertFalse(CompanyBotProfileContract.isValidBotHandle("evelyn"))
        XCTAssertFalse(CompanyBotProfileContract.isValidBotHandle("Evelyn_bot"))
        XCTAssertTrue(CompanyBotProfileContract.isValidBotHandleInput("@evelyn_bot"))
        XCTAssertTrue(CompanyBotProfileContract.isValidBotHandleInput("@Evelyn_BOT"))
        XCTAssertFalse(CompanyBotProfileContract.isValidBotHandleInput("evelyn"))
        XCTAssertFalse(CompanyBotProfileContract.isValidBotHandleInput("@evelyn"))

        // Profile write request requires at least one mutation field and rejects HTTPS avatar.
        let reqID = try NativeID(Self.sampleRequestID)
        XCTAssertThrowsError(try CompanyBotProfileWriteRequest(requestId: reqID, expectedProfileRevision: 1))
        XCTAssertThrowsError(try CompanyBotProfileWriteRequest(
            requestId: reqID,
            expectedProfileRevision: 1,
            avatarMxc: .set("https://cdn.example/avatar.png")
        ))

        // Avatar patch encodes null on `.clear` and omits key on `.unchanged`.
        let clearReq = try CompanyBotProfileWriteRequest(requestId: reqID, expectedProfileRevision: 1, avatarMxc: .clear)
        let clearJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: try CompanyBotProfileWire.encode(clearReq)) as? [String: Any])
        XCTAssertTrue(clearJSON.keys.contains("avatarMxc"))
        XCTAssertTrue(clearJSON["avatarMxc"] is NSNull)

        let nameOnlyReq = try CompanyBotProfileWriteRequest(requestId: reqID, expectedProfileRevision: 1, displayName: "Evelyn")
        let nameOnlyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: try CompanyBotProfileWire.encode(nameOnlyReq)) as? [String: Any])
        XCTAssertFalse(nameOnlyJSON.keys.contains("avatarMxc"))

        // Owner view missing definition is rejected.
        let ownerMissingDefJSON = """
        {
          "schemaVersion": 1,
          "companyId": "\(Self.skinexaCompanyID)",
          "displayName": "Evelyn",
          "customDisplayName": "Evelyn",
          "isNamed": true,
          "handle": "evelyn_bot",
          "handleState": "assigned",
          "avatarMxc": null,
          "modelAlias": "openai/gpt-6-luna",
          "profileRevision": 1,
          "definitionRevision": 1,
          "canEdit": true,
          "enabled": true,
          "agentState": "ready",
          "agentUserId": null
        }
        """
        XCTAssertThrowsError(try CompanyBotProfileWire.decodePlatformToNative(
            CompanyBotProfileView.self,
            from: Data(ownerMissingDefJSON.utf8)
        ))

        // Platform-to-native rejects forbidden credential / masUser fields at any nesting level.
        let leakedTokenJSON = """
        {
          "schemaVersion": 1,
          "handle": "evelyn_bot",
          "available": true,
          "code": null,
          "accessToken": "secret-leak"
        }
        """
        XCTAssertThrowsError(try CompanyBotProfileWire.decodePlatformToNative(
            CompanyBotHandleCheckResponse.self,
            from: Data(leakedTokenJSON.utf8)
        )) { error in
            XCTAssertEqual(error as? ContractViolation, .forbiddenField)
        }
    }

    // MARK: - 4. NativeDomainClient All 4 Routes, Path Validation & Transport Security

    @MainActor
    func testNativeDomainClientAllFourRoutes() async throws {
        let companyID = try NativeID(Self.skinexaCompanyID)
        let ownerData = try packData("fixtures/profile-view-owner.response.json")
        let handleAssignedData = try packData("fixtures/handle-write-assigned.response.json")
        let handleCheckData = try packData("fixtures/handle-check.response.json")

        CompanyBotProfileURLProtocol.state.handler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer bearer-token-1")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            switch (request.httpMethod, url.path, url.query) {
            case ("GET", "/api/matrix/v1/companies/\(Self.skinexaCompanyID)/bot-profile", nil):
                return (200, ["Content-Type": "application/json"], ownerData)
            case ("POST", "/api/matrix/v1/companies/\(Self.skinexaCompanyID)/bot-profile", nil):
                return (200, ["Content-Type": "application/json"], ownerData)
            case ("POST", "/api/matrix/v1/companies/\(Self.skinexaCompanyID)/bot-profile/handle", nil):
                return (200, ["Content-Type": "application/json"], handleAssignedData)
            case ("GET", "/api/matrix/v1/companies/\(Self.skinexaCompanyID)/bot-profile/handle/check", "handle=%40evelyn_bot"):
                return (200, ["Content-Type": "application/json"], handleCheckData)
            default:
                XCTFail("Unexpected request: \(request.httpMethod ?? "?") \(url.absoluteString)")
                return (500, ["Content-Type": "application/json"], Data())
            }
        }

        let client = makeClient()

        // 1. GET .../bot-profile
        let fetched = try await client.companyBotProfile(companyID: companyID)
        XCTAssertEqual(fetched.displayName, "Evelyn")
        XCTAssertEqual(fetched.handle, "evelyn_bot")
        XCTAssertTrue(fetched.canEdit)
        XCTAssertNotNil(fetched.definition)

        // 2. POST .../bot-profile
        let writeReq = try CompanyBotProfileWriteRequest(
            requestId: NativeID(Self.sampleRequestID),
            expectedProfileRevision: 1,
            displayName: "Evelyn",
            avatarMxc: .set("mxc://atumplatform.com/EvelynPortrait01")
        )
        let saved = try await client.updateCompanyBotProfile(companyID: companyID, writeReq)
        XCTAssertEqual(saved.profileRevision, 3)

        // 3. POST .../bot-profile/handle
        let handleReq = try CompanyBotHandleWriteRequest(
            requestId: NativeID(Self.sampleRequestID),
            handle: "@evelyn_bot"
        )
        let handleRes = try await client.updateCompanyBotHandle(companyID: companyID, handleReq)
        XCTAssertEqual(handleRes.state, .assigned)
        XCTAssertEqual(handleRes.handle, "evelyn_bot")

        // 4. GET .../bot-profile/handle/check?handle=@evelyn_bot
        let checkRes = try await client.checkCompanyBotHandle(companyID: companyID, handle: "@evelyn_bot")
        XCTAssertTrue(checkRes.available)
        XCTAssertEqual(checkRes.handle, "evelyn_bot")
        XCTAssertEqual(CompanyBotProfileURLProtocol.state.requestCount, 4)
    }

    @MainActor
    func testPathTraversalAndInjectionRejectedBeforeTransport() async throws {
        CompanyBotProfileURLProtocol.state.handler = { _ in
            XCTFail("Transport MUST NOT be invoked for invalid companyId")
            return (500, [:], Data())
        }

        let client = makeClient()
        let badIDs = [
            "../other",
            "\(Self.skinexaCompanyID)/../\(Self.otherCompanyID)",
            "D6E07954-BE2E-42D0-BCDA-7B9EFE7E02CE",
            "not-a-uuid",
            "%2e%2e",
            "",
        ]
        for badID in badIDs {
            do {
                _ = try await client.companyBotProfile(companyID: badID)
                XCTFail("Expected invalidRequest for \(badID)")
            } catch let error as NativeDomainClientFailure {
                XCTAssertEqual(error, .invalidRequest)
            }
        }
        XCTAssertEqual(CompanyBotProfileURLProtocol.state.requestCount, 0)
    }

    @MainActor
    func testNativeDomainClientFailsClosedOn404And403And429AndMemberLeak() async throws {
        let companyID = try NativeID(Self.skinexaCompanyID)
        let client = makeClient()

        // 404 bare HTML from older Shell -> `.disabled`
        CompanyBotProfileURLProtocol.state.handler = { _ in
            (404, ["Content-Type": "text/html"], Data("<html>Not Found</html>".utf8))
        }
        do {
            _ = try await client.companyBotProfile(companyID: companyID)
            XCTFail("Expected disabled on 404")
        } catch let error as CompanyBotProfileWireError {
            XCTAssertEqual(error, .disabled)
        }

        // 403 denied -> `.forbidden`
        let deniedJSON = Data(#"{"schemaVersion":1,"error":{"code":"denied"}}"#.utf8)
        CompanyBotProfileURLProtocol.state.handler = { _ in
            (403, ["Content-Type": "application/json"], deniedJSON)
        }
        do {
            _ = try await client.companyBotProfile(companyID: companyID)
            XCTFail("Expected forbidden on 403")
        } catch let error as CompanyBotProfileWireError {
            XCTAssertEqual(error, .forbidden)
        }

        CompanyBotProfileURLProtocol.state.handler = { _ in
            (403, ["Content-Type": "text/html"], Data("Denied".utf8))
        }
        do {
            _ = try await client.checkCompanyBotHandle(companyID: companyID, handle: "example_bot")
            XCTFail("A non-JSON refusal must still revoke access")
        } catch let error as CompanyBotProfileWireError {
            XCTAssertEqual(error, .forbidden)
        }

        // 429 rename_too_soon -> `.renameTooSoon(retryAfterSeconds: 2592000)`
        let renameTooSoonData = try packData("fixtures/error-rename-too-soon.response.json")
        CompanyBotProfileURLProtocol.state.handler = { _ in
            (429, ["Content-Type": "application/json", "Retry-After": "2592000"], renameTooSoonData)
        }
        let handleReq = try CompanyBotHandleWriteRequest(requestId: NativeID(Self.sampleRequestID), handle: "@evelyn_bot")
        do {
            _ = try await client.updateCompanyBotHandle(companyID: companyID, handleReq)
            XCTFail("Expected renameTooSoon on 429")
        } catch let error as CompanyBotProfileWireError {
            XCTAssertEqual(error, .renameTooSoon(retryAfterSeconds: 2_592_000))
        }

        // Buggy server leaking definition on member view -> `.invalidResponse`
        let memberLeakData = try packData("fixtures/profile-view-member-leaks-definition.reject.json")
        CompanyBotProfileURLProtocol.state.handler = { _ in
            (200, ["Content-Type": "application/json"], memberLeakData)
        }
        do {
            _ = try await client.companyBotProfile(companyID: companyID)
            XCTFail("Expected invalidResponse on member-leaks-definition")
        } catch let error as NativeDomainClientFailure {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    @MainActor
    func testNativeDomainClient401SingleFlightRefreshAndDispatchGateAndRedirectRefusal() async throws {
        let companyID = try NativeID(Self.skinexaCompanyID)
        let memberData = try packData("fixtures/profile-view-member.response.json")

        // 1. 401 refresh -> succeeds on retry with refreshed token.
        var attempts = 0
        CompanyBotProfileURLProtocol.state.handler = { request in
            attempts += 1
            if attempts == 1 {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer stale-token")
                return (401, ["Content-Type": "application/json"], Data(#"{"error":"unauthenticated"}"#.utf8))
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fresh-token")
            return (200, ["Content-Type": "application/json"], memberData)
        }
        let client = makeClient(tokens: ["stale-token", "fresh-token"])
        let view = try await client.companyBotProfile(companyID: companyID)
        XCTAssertEqual(view.displayName, "Trợ lý SKINEXA")
        XCTAssertEqual(attempts, 2)

        // 2. Dispatch gate returning false blocks transport completely.
        CompanyBotProfileURLProtocol.state.reset()
        CompanyBotProfileURLProtocol.state.handler = { _ in
            XCTFail("Dispatch gate should prevent transport")
            return (200, ["Content-Type": "application/json"], memberData)
        }
        do {
            _ = try await client.companyBotProfile(companyID: companyID, isCurrent: { false })
            XCTFail("Expected NativeDispatchBlocked")
        } catch is NativeDispatchBlocked {
            XCTAssertEqual(CompanyBotProfileURLProtocol.state.requestCount, 0)
        }

        // 3. Redirect is refused.
        CompanyBotProfileURLProtocol.state.reset()
        CompanyBotProfileURLProtocol.state.handler = { _ in
            (302, ["Location": "https://evil.example/steal"], Data())
        }
        do {
            _ = try await client.companyBotProfile(companyID: companyID)
            XCTFail("Expected redirectRefused")
        } catch let error as NativeDomainClientFailure {
            XCTAssertEqual(error, .redirectRefused)
        }
    }

    // MARK: - 5. CompanyBotProfileStore Tests

    @MainActor
    func testStoreNonOwnerCannotEditOrRetainDefinition() async throws {
        let companyID = try NativeID(Self.skinexaCompanyID)
        let memberView = try CompanyBotProfileWire.decodePlatformToNative(
            CompanyBotProfileView.self,
            from: try packData("fixtures/profile-view-member.response.json")
        )
        let fakeAPI = FakeCompanyBotProfileAPI()
        fakeAPI.onFetch = { _ in memberView }

        let store = CompanyBotProfileStore()
        store.bind(accountID: "acct-member", api: fakeAPI)
        store.selectCompany(companyID)
        await store.refresh()

        XCTAssertEqual(store.state, .loaded(memberView))
        XCTAssertFalse(store.canEdit)
        XCTAssertNil(store.ownerDefinition)

        // Draft setting is ignored for non-owner.
        store.setUnsavedDraft(CompanyBotProfileDraft(displayName: "Sneaky"))
        XCTAssertNil(store.unsavedDraft)

        // Save, handle update, and handle check are refused locally with ZERO network calls.
        do {
            _ = try await store.saveProfile(displayName: "Sneaky")
            XCTFail("Non-owner saveProfile must throw forbidden")
        } catch let error as CompanyBotProfileFailure {
            XCTAssertEqual(error, .forbidden)
        }
        do {
            _ = try await store.updateHandle("@sneaky_bot")
            XCTFail("Non-owner updateHandle must throw forbidden")
        } catch let error as CompanyBotProfileFailure {
            XCTAssertEqual(error, .forbidden)
        }
        let checkResult = await store.checkHandle("@sneaky_bot")
        XCTAssertEqual(checkResult, .failed(.forbidden))
        XCTAssertEqual(fakeAPI.writeCount, 0)
        XCTAssertEqual(fakeAPI.handleWriteCount, 0)
        XCTAssertEqual(fakeAPI.handleCheckCount, 0)
    }

    @MainActor
    func testStoreCASRevisionConflictPreservesUnsavedDraftAndRefetchesLatestRevision() async throws {
        let companyID = try NativeID(Self.skinexaCompanyID)
        let rev1 = try makeOwnerView(companyID: companyID, displayName: "Draft 1", profileRevision: 1)
        let rev2 = try makeOwnerView(companyID: companyID, displayName: "Saved Elsewhere", profileRevision: 2)
        let rev3 = try makeOwnerView(companyID: companyID, displayName: "Evelyn", profileRevision: 3)

        let fakeAPI = FakeCompanyBotProfileAPI()
        var fetchCalls = 0
        fakeAPI.onFetch = { _ in
            fetchCalls += 1
            return fetchCalls == 1 ? rev1 : rev2
        }
        var writeCalls = 0
        fakeAPI.onWrite = { _, req in
            writeCalls += 1
            if writeCalls == 1 {
                XCTAssertEqual(req.expectedProfileRevision, 1)
                throw CompanyBotProfileWireError.revisionConflict
            }
            XCTAssertEqual(req.expectedProfileRevision, 2)
            XCTAssertEqual(req.displayName, "Evelyn")
            return rev3
        }

        let store = CompanyBotProfileStore()
        store.bind(accountID: "acct-owner", api: fakeAPI)
        store.selectCompany(companyID)
        await store.refresh()
        XCTAssertEqual(store.profile?.profileRevision, 1)

        // User edits draft locally.
        let userDraft = CompanyBotProfileDraft(displayName: "Evelyn", soul: "Prioritize Skinexa.")
        store.setUnsavedDraft(userDraft)

        // First save hits 409 revision_conflict.
        do {
            _ = try await store.saveProfile(displayName: "Evelyn")
            XCTFail("Expected revisionConflict")
        } catch let error as CompanyBotProfileFailure {
            XCTAssertEqual(error, .revisionConflict)
        }

        // Draft MUST survive intact while profile advanced to latest server revision 2!
        XCTAssertEqual(store.unsavedDraft, userDraft)
        XCTAssertTrue(store.hasConflictNeedingReview)
        XCTAssertEqual(store.profile?.profileRevision, 2)
        XCTAssertEqual(store.profile?.displayName, "Saved Elsewhere")
        XCTAssertEqual(fetchCalls, 2)

        // Retrying save now uses revision 2, succeeds, and clears draft + conflict notice.
        let finalView = try await store.saveProfile(displayName: "Evelyn")
        XCTAssertEqual(finalView.profileRevision, 3)
        XCTAssertEqual(store.profile?.displayName, "Evelyn")
        XCTAssertNil(store.unsavedDraft)
        XCTAssertFalse(store.hasConflictNeedingReview)
        XCTAssertNil(store.lastError)
    }

    @MainActor
    func testStoreRenameTooSoonSurfaces30DayCooldownAndPendingHandleHold() async throws {
        let companyID = try NativeID(Self.skinexaCompanyID)
        let fixedNow = Date(timeIntervalSince1970: 1_796_900_000)
        let rev1 = try makeOwnerView(companyID: companyID, displayName: "Evelyn", profileRevision: 1)
        let pendingRes = try CompanyBotProfileWire.decodePlatformToNative(
            CompanyBotHandleWriteResponse.self,
            from: try packData("fixtures/handle-write-pending.response.json")
        )

        let fakeAPI = FakeCompanyBotProfileAPI()
        fakeAPI.onFetch = { _ in rev1 }
        var callIndex = 0
        fakeAPI.onHandleWrite = { _, _ in
            callIndex += 1
            if callIndex == 1 {
                return pendingRes
            }
            throw CompanyBotProfileWireError.renameTooSoon(retryAfterSeconds: 2_592_000)
        }

        let store = CompanyBotProfileStore(now: { fixedNow })
        store.bind(accountID: "acct-owner", api: fakeAPI)
        store.selectCompany(companyID)
        await store.refresh()

        // 1. Pre-binding hold returns held_unassigned -> store updates handleState to `.pending`.
        let hold = try await store.updateHandle("@evelyn_bot")
        XCTAssertEqual(hold.state, .heldUnassigned)
        XCTAssertEqual(store.profile?.handle, "evelyn_bot")
        XCTAssertEqual(store.profile?.handleState, .pending)
        XCTAssertEqual(store.profile?.profileRevision, 2)

        // 2. Second rename inside 30 days hits 429 rename_too_soon.
        do {
            _ = try await store.updateHandle("@evelyn2_bot")
            XCTFail("Expected renameTooSoon")
        } catch let error as CompanyBotProfileFailure {
            let expectedRetryAt = fixedNow.addingTimeInterval(2_592_000)
            XCTAssertEqual(error, .renameTooSoon(retryAfterSeconds: 2_592_000, retryAt: expectedRetryAt))
            XCTAssertEqual(store.renameCooldownSeconds, 2_592_000)
            XCTAssertEqual(store.renameCooldownUntil, expectedRetryAt)
        }
    }

    @MainActor
    func testStoreFencesAccountSwitchCompanySwitchPersonalSpaceAndSignOut() async throws {
        let companyA = try NativeID(Self.skinexaCompanyID)
        let companyB = try NativeID(Self.otherCompanyID)
        let viewA = try makeOwnerView(companyID: companyA, displayName: "Evelyn", profileRevision: 2)

        let fakeAPI = FakeCompanyBotProfileAPI()
        var resumeSlowFetch: CheckedContinuation<CompanyBotProfileView, Error>?
        fakeAPI.onFetch = { requestedID in
            if requestedID == companyA {
                return try await withCheckedThrowingContinuation { continuation in
                    resumeSlowFetch = continuation
                }
            }
            return try self.makeOwnerView(companyID: requestedID, displayName: "OtherBot", profileRevision: 1)
        }

        let store = CompanyBotProfileStore()
        store.bind(accountID: "acct-1", api: fakeAPI)
        store.selectCompany(companyA)

        // Start a slow refresh for company A.
        let refreshTask = Task { await store.refresh() }
        await waitUntil { resumeSlowFetch != nil }
        let suspendedFetch = try XCTUnwrap(resumeSlowFetch)
        XCTAssertEqual(store.state, .loading)

        // Switch to company B before company A responds -> wipes and fences A!
        store.selectCompany(companyB)
        XCTAssertEqual(store.state, .idle)
        XCTAssertNil(store.profile)
        suspendedFetch.resume(returning: viewA)
        await refreshTask.value

        // Late company A response MUST be discarded.
        XCTAssertNil(store.profile)
        XCTAssertEqual(store.companyID, companyB)

        // Load company B, then enter Personal space -> full wipe.
        await store.refresh()
        XCTAssertEqual(store.profile?.displayName, "OtherBot")
        store.setUnsavedDraft(CompanyBotProfileDraft(displayName: "DraftB"))
        store.enterPersonalSpace()
        XCTAssertNil(store.companyID)
        XCTAssertNil(store.profile)
        XCTAssertNil(store.unsavedDraft)
        XCTAssertEqual(store.state, .idle)

        // Reload company B, then switch accounts -> full wipe.
        store.selectCompany(companyB)
        await store.refresh()
        XCTAssertNotNil(store.profile)
        let genBeforeAccountSwitch = store.currentGeneration
        store.bind(accountID: "acct-2", api: fakeAPI)
        XCTAssertGreaterThan(store.currentGeneration, genBeforeAccountSwitch)
        XCTAssertNil(store.companyID)
        XCTAssertNil(store.profile)

        // Sign out -> full wipe + generation advance.
        store.selectCompany(companyB)
        await store.refresh()
        XCTAssertNotNil(store.profile)
        let genBeforeSignOut = store.currentGeneration
        store.signOut()
        XCTAssertGreaterThan(store.currentGeneration, genBeforeSignOut)
        XCTAssertNil(store.accountID)
        XCTAssertNil(store.companyID)
        XCTAssertNil(store.profile)
        XCTAssertEqual(store.state, .idle)
    }

    @MainActor
    func testStoreSingleFlightRefreshAndFencedHandleCheck() async throws {
        let companyID = try NativeID(Self.skinexaCompanyID)
        let ownerView = try makeOwnerView(companyID: companyID, displayName: "Evelyn", profileRevision: 1)

        let fakeAPI = FakeCompanyBotProfileAPI()
        var resumeFetch: CheckedContinuation<CompanyBotProfileView, Error>?
        fakeAPI.onFetch = { _ in
            try await withCheckedThrowingContinuation { continuation in
                resumeFetch = continuation
            }
        }
        var firstCheckContinuation: CheckedContinuation<CompanyBotHandleCheckResponse, Error>?
        fakeAPI.onHandleCheck = { _, handle in
            if handle == "@slow_bot" {
                return try await withCheckedThrowingContinuation { continuation in
                    firstCheckContinuation = continuation
                }
            }
            return try CompanyBotHandleCheckResponse(handle: "evelyn_bot", available: true, code: nil)
        }

        let store = CompanyBotProfileStore()
        store.bind(accountID: "acct-1", api: fakeAPI)
        store.selectCompany(companyID)

        // Single-flight refresh: two concurrent calls result in 1 network fetch.
        var entered = 0
        let r1 = Task { entered += 1; await store.refresh() }
        let r2 = Task { entered += 1; await store.refresh() }
        await waitUntil { entered == 2 && resumeFetch != nil }
        try XCTUnwrap(resumeFetch).resume(returning: ownerView)
        await r1.value
        await r2.value
        XCTAssertEqual(fakeAPI.fetchCount, 1)
        XCTAssertEqual(store.profile?.displayName, "Evelyn")

        // Local check catches missing `_bot` suffix with 0 network calls.
        let localRefusal = await store.checkHandle("evelyn")
        XCTAssertEqual(
            localRefusal,
            .result(try CompanyBotHandleCheckResponse(handle: nil, available: false, code: .aliasBotSuffixRequired))
        )
        XCTAssertEqual(fakeAPI.handleCheckCount, 0)

        // Fenced handle check: second check supersedes slow first check.
        let slowTask = store.scheduleHandleCheck("@slow_bot", debounceNanoseconds: 0)
        await waitUntil { firstCheckContinuation != nil }
        let suspendedCheck = try XCTUnwrap(firstCheckContinuation)
        let fastResult = await store.checkHandle("@evelyn_bot")
        XCTAssertEqual(
            fastResult,
            .result(try CompanyBotHandleCheckResponse(handle: "evelyn_bot", available: true, code: nil))
        )
        // Complete the stale slow check late: MUST NOT overwrite `evelyn_bot` result!
        suspendedCheck.resume(returning: try CompanyBotHandleCheckResponse(
            handle: "slow_bot",
            available: false,
            code: .aliasUnavailable
        ))
        _ = await slowTask.value
        XCTAssertEqual(
            store.handleCheckState,
            .result(try CompanyBotHandleCheckResponse(handle: "evelyn_bot", available: true, code: nil))
        )
    }

    @MainActor
    func testDemotionRetiresSuspendedOwnerWriteAndHandleCheck() async throws {
        let company = try NativeID(Self.skinexaCompanyID)
        let owner = try makeOwnerView(companyID: company, displayName: "Before", profileRevision: 1)
        let member = try CompanyBotProfileWire.decodePlatformToNative(
            CompanyBotProfileView.self, from: packData("fixtures/profile-view-member.response.json"))
        let api = FakeCompanyBotProfileAPI()
        api.onFetch = { _ in owner }
        let store = CompanyBotProfileStore()
        store.bind(accountID: "account", api: api)
        store.selectCompany(company)
        await store.refresh()
        var write: CheckedContinuation<CompanyBotProfileView, Error>?
        var check: CheckedContinuation<CompanyBotHandleCheckResponse, Error>?
        api.onWrite = { _, _ in try await withCheckedThrowingContinuation { write = $0 } }
        api.onHandleCheck = { _, _ in try await withCheckedThrowingContinuation { check = $0 } }
        let checking = store.scheduleHandleCheck("nova_bot", debounceNanoseconds: 0)
        let saving = Task { try await store.saveProfile(displayName: "Nova") }
        await waitUntil { write != nil && check != nil }
        let suspendedWrite = try XCTUnwrap(write)
        let suspendedCheck = try XCTUnwrap(check)
        api.onFetch = { _ in member }
        await store.refresh()
        suspendedCheck.resume(returning: try CompanyBotHandleCheckResponse(handle: "nova_bot", available: true, code: nil))
        suspendedWrite.resume(returning: try makeOwnerView(companyID: company, displayName: "Nova", profileRevision: 2))
        _ = await checking.value
        do {
            _ = try await saving.value
            XCTFail("A demoted owner cannot adopt a late save")
        } catch let failure as CompanyBotProfileFailure { XCTAssertEqual(failure, .cancelled) }
        XCTAssertEqual(store.state, .loaded(member))
        XCTAssertNil(store.ownerDefinition)
        XCTAssertNil(store.unsavedDraft)
        XCTAssertFalse(store.isSaving)
        XCTAssertEqual(store.handleCheckState, .idle)
    }

    @MainActor
    func testDenialsInvalidateOwnerAcrossCheckSaveAndConflictRefetch() async throws {
        let company = try NativeID(Self.skinexaCompanyID)
        let owner = try makeOwnerView(companyID: company, displayName: "Before", profileRevision: 1)
        let api = FakeCompanyBotProfileAPI()
        let store = CompanyBotProfileStore()
        store.bind(accountID: "account", api: api)
        store.selectCompany(company)
        api.onFetch = { _ in owner }
        await store.refresh()
        api.onHandleCheck = { _, _ in throw CompanyBotProfileWireError.forbidden }
        _ = await store.checkHandle("nova_bot")
        XCTAssertEqual(store.state, .forbidden)
        XCTAssertNil(store.profile)
        await store.refresh()
        api.onHandleWrite = { _, _ in throw CompanyBotProfileWireError.disabled }
        _ = try? await store.updateHandle("nova_bot")
        XCTAssertEqual(store.state, .disabled)
        XCTAssertNil(store.profile)
        await store.refresh()
        api.onWrite = { _, _ in throw CompanyBotProfileWireError.revisionConflict }
        api.onFetch = { _ in throw CompanyBotProfileWireError.forbidden }
        _ = try? await store.saveProfile(displayName: "Nova")
        XCTAssertEqual(store.state, .forbidden)
        XCTAssertNil(store.profile)
        XCTAssertNil(store.unsavedDraft)
        XCTAssertFalse(store.hasConflictNeedingReview)
        _ = try? await store.saveProfile(expectedProfileRevision: 1, displayName: "Retry")
        XCTAssertEqual(api.writeCount, 1)
    }

    @MainActor
    func testLateReadCannotReopenEditorAfterWriteRefusal() async throws {
        let company = try NativeID(Self.skinexaCompanyID)
        let api = FakeCompanyBotProfileAPI()
        let owner = try makeOwnerView(companyID: company, displayName: "Before", profileRevision: 1)
        api.onFetch = { _ in owner }
        let store = CompanyBotProfileStore()
        store.bind(accountID: "account", api: api)
        store.selectCompany(company)
        await store.refresh()
        var read: CheckedContinuation<CompanyBotProfileView, Error>?
        api.onFetch = { _ in try await withCheckedThrowingContinuation { read = $0 } }
        let reading = Task { await store.refresh() }
        await waitUntil { read != nil }
        let suspendedRead = try XCTUnwrap(read)
        api.onWrite = { _, _ in throw CompanyBotProfileWireError.forbidden }
        _ = try? await store.saveProfile(displayName: "Nova")
        suspendedRead.resume(returning: owner)
        await reading.value
        XCTAssertEqual(store.state, .forbidden)
        XCTAssertNil(store.profile)
        XCTAssertNil(store.unsavedDraft)
        XCTAssertFalse(store.canEdit)
    }

    @MainActor
    func testReschedulingSameHandleSynchronouslyRetiresAvailability() async throws {
        let company = try NativeID(Self.skinexaCompanyID)
        let api = FakeCompanyBotProfileAPI()
        let owner = try makeOwnerView(companyID: company, displayName: "Before", profileRevision: 1)
        api.onFetch = { _ in owner }
        api.onHandleCheck = { _, handle in
            try CompanyBotHandleCheckResponse(handle: handle, available: true, code: nil)
        }
        let store = CompanyBotProfileStore()
        store.bind(accountID: "account", api: api)
        store.selectCompany(company)
        await store.refresh()
        _ = await store.checkHandle("nova_bot")
        var draft = CompanyBotProfileEditorDraft(profile: owner)
        draft.handle = "nova_bot"
        XCTAssertTrue(draft.canSave(check: store.handleCheckState, cooldownUntil: nil, now: Date(), isSaving: false))
        let superseded = store.scheduleHandleCheck("other_bot")
        let current = store.scheduleHandleCheck("nova_bot")
        XCTAssertFalse(draft.canSave(check: store.handleCheckState, cooldownUntil: nil, now: Date(), isSaving: false))
        store.enterPersonalSpace()
        store.selectCompany(company)
        await store.refresh()
        _ = await (superseded.value, current.value)
        XCTAssertEqual(api.handleCheckCount, 1)
        XCTAssertEqual(store.handleCheckState, .idle)
    }

    // MARK: - Helpers

    @MainActor
    private func waitUntil(timeoutMilliseconds: Int = 2_000, _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .milliseconds(timeoutMilliseconds)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertTrue(condition(), "Timed out waiting for a test continuation")
    }

    private func makeOwnerView(companyID: NativeID,
                               displayName: String,
                               profileRevision: Int64) throws -> CompanyBotProfileView {
        try CompanyBotProfileView(
            companyId: companyID,
            displayName: displayName,
            customDisplayName: displayName,
            isNamed: true,
            handle: nil,
            handleState: .unset,
            avatarMxc: nil,
            modelAlias: "openai/gpt-6-luna",
            profileRevision: profileRevision,
            definitionRevision: 1,
            canEdit: true,
            enabled: true,
            agentState: .ready,
            agentUserId: "@agent-0123456789abcdef0123:atumplatform.com",
            definition: try CompanyBotDefinition(
                soul: "Help the team clearly.",
                modelAlias: .gpt6Luna,
                reasoning: nil,
                skills: []
            )
        )
    }
}

// MARK: - Test Doubles

@MainActor
private final class FakeCompanyBotProfileAPI: CompanyBotProfileAPI {
    var fetchCount = 0
    var writeCount = 0
    var handleWriteCount = 0
    var handleCheckCount = 0

    var onFetch: ((NativeID) async throws -> CompanyBotProfileView)?
    var onWrite: ((NativeID, CompanyBotProfileWriteRequest) async throws -> CompanyBotProfileView)?
    var onHandleWrite: ((NativeID, CompanyBotHandleWriteRequest) async throws -> CompanyBotHandleWriteResponse)?
    var onHandleCheck: ((NativeID, String) async throws -> CompanyBotHandleCheckResponse)?

    func companyBotProfile(companyID: NativeID,
                           isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBotProfileView {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        fetchCount += 1
        guard let onFetch else { throw CompanyBotProfileWireError.unavailable }
        return try await onFetch(companyID)
    }

    func updateCompanyBotProfile(companyID: NativeID,
                                 _ request: CompanyBotProfileWriteRequest,
                                 isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBotProfileView {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        writeCount += 1
        guard let onWrite else { throw CompanyBotProfileWireError.unavailable }
        return try await onWrite(companyID, request)
    }

    func updateCompanyBotHandle(companyID: NativeID,
                                _ request: CompanyBotHandleWriteRequest,
                                isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBotHandleWriteResponse {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        handleWriteCount += 1
        guard let onHandleWrite else { throw CompanyBotProfileWireError.unavailable }
        return try await onHandleWrite(companyID, request)
    }

    func checkCompanyBotHandle(companyID: NativeID,
                               handle: String,
                               isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBotHandleCheckResponse {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        handleCheckCount += 1
        guard let onHandleCheck else { throw CompanyBotProfileWireError.unavailable }
        return try await onHandleCheck(companyID, handle)
    }
}

private final class CompanyBotProfileURLProtocolState: @unchecked Sendable {
    private let lock = NSLock()
    private var _handler: ((URLRequest) throws -> (Int, [String: String], Data))?
    private var _requestCount = 0

    var handler: ((URLRequest) throws -> (Int, [String: String], Data))? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    var requestCount: Int {
        lock.withLock { _requestCount }
    }

    func recordAndHandle(_ request: URLRequest) throws -> (Int, [String: String], Data) {
        let activeHandler: ((URLRequest) throws -> (Int, [String: String], Data))? = lock.withLock {
            _requestCount += 1
            return _handler
        }
        guard let activeHandler else {
            return (500, ["Content-Type": "application/json"], Data())
        }
        return try activeHandler(request)
    }

    func reset() {
        lock.withLock {
            _handler = nil
            _requestCount = 0
        }
    }
}

private final class CompanyBotProfileURLProtocol: URLProtocol {
    static let state = CompanyBotProfileURLProtocolState()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let (status, headers, body) = try Self.state.recordAndHandle(request)
            let url = request.url ?? URL(string: "https://api.atumplatform.com")!
            if (300..<400).contains(status), let location = headers["Location"], let target = URL(string: location) {
                let redirectResponse = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
                client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: redirectResponse)
                return
            }
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty {
                client?.urlProtocol(self, didLoad: body)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
