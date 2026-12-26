import Foundation
import XCTest
@testable import AtumNativeAPI

/// REQ-TEAMSPACE-WORKSPACE-LOGO-POLICY-01: the closed `administration`, `policy`
/// and `set-avatar` contracts, the client's fixed routes and wires, the
/// per-company admin store (scope, monotonic generations, conflicts without
/// replay, one write at a time) and the locked five-locale copy.
@available(macOS 14.0, *)
final class CompanyWorkspaceAdminTests: XCTestCase {
    private static let companyA = "0a0a0a0a-0000-4000-8000-00000000000a"
    private static let companyB = "0b0b0b0b-0000-4000-8000-00000000000b"
    private static let invitationID = "1c1c1c1c-0000-4000-8000-00000000001c"
    private static let requestID = "2d2d2d2d-0000-4000-8000-00000000002d"
    private static let ownerRef = String(repeating: "o", count: 43)
    private static let adminRef = String(repeating: "A", count: 42) + "_"
    private static let memberRef = String(repeating: "m", count: 42) + "-"
    private static let goneRef = String(repeating: "g", count: 43)
    private static let logo = "mxc://matrix.atumplatform.com/AbCdEf_123-xyz"

    override func tearDown() {
        AdminURLProtocol.state.reset()
        super.tearDown()
    }

    // MARK: - Builders

    private static func snapshotObject(companyID: String = companyA, role: String = "admin", generation: Int = 3,
                                       channelCreation: String = "members", owner: String = ownerRef,
                                       members: [[String: Any]]? = nil) -> [String: Any] {
        [
            "schemaVersion": 4,
            "company": [
                "id": companyID, "displayName": "Acme", "role": role, "ownerMemberRef": owner,
                "authorityGeneration": generation, "policy": ["channelCreation": channelCreation],
            ] as [String: Any],
            "members": members ?? [
                ["memberRef": ownerRef, "role": "owner", "state": "active", "admissionEpoch": 1],
                ["memberRef": adminRef, "role": "admin", "state": "active", "admissionEpoch": 2],
            ] as [[String: Any]],
            "invitations": [invitationObject()],
        ]
    }

    /// The owner's roster: the owner, an admin, a member and a member on the way
    /// out. `owner` names who holds ownership; a previous owner stays on as an admin.
    private static func ownerRoster(owner: String = ownerRef, memberRole: String = "member") -> [[String: Any]] {
        func row(_ ref: String, _ role: String, _ state: String = "active", epoch: Int) -> [String: Any] {
            ["memberRef": ref, "role": ref == owner ? "owner" : role, "state": state, "admissionEpoch": epoch]
        }
        return [row(ownerRef, "admin", epoch: 1), row(adminRef, "admin", epoch: 2),
                row(memberRef, memberRole, epoch: 3), row(goneRef, "member", "revoking", epoch: 4)]
    }

    private static func invitationObject() -> [String: Any] {
        [
            "id": invitationID, "companyId": companyA, "targetHandle": "casey", "role": "member",
            "state": "pending", "createdAt": 1_700_000_000, "expiresAt": 1_700_600_000,
            "inviter": ["handle": "owner_one", "displayName": "Owner"] as [String: Any],
        ]
    }

    private static func data(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    private static func snapshot(companyID: String = companyA, role: String = "admin", generation: Int = 3,
                                 channelCreation: String = "members", owner: String = ownerRef,
                                 members: [[String: Any]]? = nil) throws -> CompanyWorkspaceAdminSnapshot {
        try CompanyWorkspaceAdminSnapshot.decode(data(snapshotObject(companyID: companyID, role: role,
                                                                     generation: generation,
                                                                     channelCreation: channelCreation,
                                                                     owner: owner, members: members)))
    }

    /// `spec/company-workspace/v1.3/fixtures/role-change.request.json`.
    private static let roleChangeRequestFixture = """
        {
          "requestId": "13000000-0000-4000-8000-000000000014",
          "memberRef": "AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM",
          "role": "admin",
          "expectedAuthorityGeneration": 7
        }
        """

    /// `spec/company-workspace/v1.3/fixtures/role-change.response.json`.
    private static let roleChangeResponseFixture = """
        {
          "schemaVersion": 4,
          "companyId": "13000000-0000-4000-8000-000000000001",
          "memberRef": "AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM",
          "role": "admin",
          "ownerMemberRef": "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE",
          "authorityGeneration": 8,
          "replayed": false
        }
        """

    /// `spec/company-workspace/v1.3/fixtures/ownership-transfer.request.json`.
    private static let ownershipTransferRequestFixture = """
        {
          "requestId": "13000000-0000-4000-8000-000000000014",
          "targetMemberRef": "AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM",
          "expectedAuthorityGeneration": 8
        }
        """

    /// `spec/company-workspace/v1.3/fixtures/ownership-transfer.response.json`.
    private static let ownershipTransferResponseFixture = """
        {
          "schemaVersion": 4,
          "companyId": "13000000-0000-4000-8000-000000000001",
          "previousOwnerMemberRef": "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE",
          "ownerMemberRef": "AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM",
          "previousOwnerRole": "admin",
          "authorityGeneration": 9,
          "replayed": false
        }
        """

    private static func roleAnswerObject(companyID: String = companyA, memberRef: String = memberRef,
                                         role: String = "admin", owner: String = ownerRef, generation: Int = 4,
                                         replayed: Bool = false) -> [String: Any] {
        ["schemaVersion": 4, "companyId": companyID, "memberRef": memberRef, "role": role,
         "ownerMemberRef": owner, "authorityGeneration": generation, "replayed": replayed]
    }

    private static func roleAnswer(companyID: String = companyA, memberRef: String = memberRef,
                                   role: String = "admin", generation: Int = 4) throws -> CompanyRoleChangeResponse {
        try CompanyRoleChangeResponse.decode(data(roleAnswerObject(companyID: companyID, memberRef: memberRef,
                                                                   role: role, generation: generation)))
    }

    private static func transferAnswerObject(companyID: String = companyA, previous: String = ownerRef,
                                             owner: String = memberRef, previousRole: String = "admin",
                                             generation: Int = 4, replayed: Bool = false) -> [String: Any] {
        ["schemaVersion": 4, "companyId": companyID, "previousOwnerMemberRef": previous, "ownerMemberRef": owner,
         "previousOwnerRole": previousRole, "authorityGeneration": generation, "replayed": replayed]
    }

    private static func transferAnswer(companyID: String = companyA, owner: String = memberRef,
                                       generation: Int = 4) throws -> CompanyOwnershipTransferResponse {
        try CompanyOwnershipTransferResponse.decode(data(transferAnswerObject(companyID: companyID, owner: owner,
                                                                              generation: generation)))
    }

    private static func policyAnswerObject(companyID: String = companyA, channelCreation: String = "admins_only",
                                           generation: Int = 4, replayed: Bool = false) -> [String: Any] {
        ["schemaVersion": 4, "companyId": companyID, "policy": ["channelCreation": channelCreation],
         "authorityGeneration": generation, "replayed": replayed]
    }

    private static func policyAnswer(companyID: String = companyA, channelCreation: String = "admins_only",
                                     generation: Int = 4) throws -> CompanyPolicyUpdateResponse {
        try CompanyPolicyUpdateResponse.decode(data(policyAnswerObject(companyID: companyID,
                                                                       channelCreation: channelCreation,
                                                                       generation: generation)))
    }

    private static func avatarAnswerObject(companyID: String = companyA, uri: String = logo, revision: Int = 2,
                                           replayed: Bool = false) -> [String: Any] {
        ["schemaVersion": 8, "operation": "set_avatar", "companyId": companyID, "avatarUri": uri,
         "avatarRevision": revision, "replayed": replayed]
    }

    private static func avatarAnswer(companyID: String = companyA, uri: String = logo,
                                     revision: Int = 2) throws -> CompanyAvatarSetResponse {
        try CompanyAvatarSetResponse.decode(data(avatarAnswerObject(companyID: companyID, uri: uri, revision: revision)))
    }

    private static func jsonObject(_ data: Data) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    // MARK: - Logo contract

    func testAvatarRequestEncodesExactlyTheClosedPlatformShape() throws {
        let request = try CompanyAvatarSetRequest(requestId: Self.requestID, avatarUri: Self.logo)
        let object = try Self.jsonObject(request.encoded())
        XCTAssertEqual(object, ["requestId": Self.requestID, "operation": "set_avatar", "avatarUri": Self.logo]
            as NSDictionary)
        XCTAssertThrowsError(try CompanyAvatarSetRequest(requestId: Self.requestID.uppercased(), avatarUri: Self.logo))
        XCTAssertThrowsError(try CompanyAvatarSetRequest(requestId: "set-avatar-1", avatarUri: Self.logo))
        XCTAssertThrowsError(try CompanyAvatarSetRequest(requestId: Self.requestID, avatarUri: "https://example.com/a.png"))
        // A fresh request id is always the lowercase UUID the Platform takes.
        XCTAssertNoThrow(try CompanyAvatarSetRequest(requestId: CompanyWorkspaceAdminContract.newRequestID(),
                                                     avatarUri: Self.logo))
    }

    func testAvatarURIValidationIsStrictMXC() {
        let server = String(repeating: "s", count: 255), media = String(repeating: "m", count: 255)
        for good in [Self.logo, "mxc://a/b", "mxc://a.b-c_d/E_f-9", "mxc://\(server)/\(media)"] {
            XCTAssertTrue(CompanyWorkspaceAdminContract.isValidAvatarURI(good), good)
        }
        for bad in ["", "mxc://", "mxc:///b", "mxc://a/", "mxc://a", "mxc://a/b/c", "mxc://a/b.c", "mxc://a:8448/b",
                    "MXC://a/b", "https://a/b", "mxc://a/b\n", " mxc://a/b", "mxc://a/b ", "mxc://ä/b",
                    "mxc://\(server)s/b", "mxc://a/\(media)m", "mxc://a/b?c", "mxc://a/b#c"] {
            XCTAssertFalse(CompanyWorkspaceAdminContract.isValidAvatarURI(bad), bad)
        }
    }

    func testAvatarResponseDecodesClosedSchemaVersionEight() throws {
        let answer = try Self.avatarAnswer()
        XCTAssertEqual(answer.companyId.rawValue, Self.companyA)
        XCTAssertEqual(answer.avatarUri, Self.logo)
        XCTAssertEqual(answer.avatarRevision, 2)
        XCTAssertFalse(answer.replayed)
        let edits: [(String, (inout [String: Any]) -> Void)] = [
            ("schema 4", { $0["schemaVersion"] = 4 }),
            ("schema 9", { $0["schemaVersion"] = 9 }),
            ("operation", { $0["operation"] = "set_logo" }),
            ("unknown key", { $0["extra"] = true }),
            ("missing replayed", { $0["replayed"] = nil }),
            ("numeric replayed", { $0["replayed"] = 1 }),
            ("revision 0", { $0["avatarRevision"] = 0 }),
            ("fractional revision", { $0["avatarRevision"] = 2.5 }),
            ("http uri", { $0["avatarUri"] = "https://example.com/a.png" }),
            ("bad company", { $0["companyId"] = Self.companyA.uppercased() }),
        ]
        for (name, edit) in edits {
            var object = Self.avatarAnswerObject()
            edit(&object)
            XCTAssertThrowsError(try CompanyAvatarSetResponse.decode(Self.data(object)), name)
        }
    }

    // MARK: - Administration contract

    func testAdministrationSnapshotDecodesTheClosedWire13Answer() throws {
        let snapshot = try Self.snapshot()
        XCTAssertEqual(CompanyWorkspaceAdminContract.administrationSchemaVersion, 4)
        XCTAssertEqual(snapshot.companyId.rawValue, Self.companyA)
        XCTAssertEqual(snapshot.displayName, "Acme")
        XCTAssertEqual(snapshot.role, .admin)
        XCTAssertEqual(snapshot.ownerMemberRef, Self.ownerRef)
        XCTAssertEqual(snapshot.authorityGeneration, 3)
        XCTAssertEqual(snapshot.policy, CompanyWorkspacePolicy(channelCreation: .members))
        XCTAssertEqual(snapshot.members.count, 2)
        XCTAssertEqual(snapshot.invitations.first?.state, .pending)
        XCTAssertEqual(try Self.snapshot(channelCreation: "admins_only").policy.channelCreation, .adminsOnly)
        XCTAssertTrue(try Self.snapshot(role: "owner").role.canManage)
        XCTAssertFalse(try Self.snapshot(role: "member").role.canManage)

        // A superseded invitation names its replacement; no invitations is fine.
        var object = Self.snapshotObject()
        var superseded = Self.invitationObject()
        superseded["state"] = "superseded"
        superseded["supersededByInvitationId"] = Self.requestID
        object["invitations"] = [superseded]
        XCTAssertNoThrow(try CompanyWorkspaceAdminSnapshot.decode(Self.data(object)))
        object["invitations"] = [] as [Any]
        XCTAssertNoThrow(try CompanyWorkspaceAdminSnapshot.decode(Self.data(object)))
    }

    func testAdministrationSnapshotRejectsEveryOpenOrInconsistentAnswer() throws {
        func company(_ change: @escaping (inout [String: Any]) -> Void) -> (inout [String: Any]) -> Void {
            { object in
                var company = object["company"] as! [String: Any]
                change(&company)
                object["company"] = company
            }
        }
        func member(_ index: Int, _ change: @escaping (inout [String: Any]) -> Void) -> (inout [String: Any]) -> Void {
            { object in
                var members = object["members"] as! [[String: Any]]
                change(&members[index])
                object["members"] = members
            }
        }
        func invitation(_ change: @escaping (inout [String: Any]) -> Void) -> (inout [String: Any]) -> Void {
            { object in
                var row = Self.invitationObject()
                change(&row)
                object["invitations"] = [row]
            }
        }
        let rejects: [(String, (inout [String: Any]) -> Void)] = [
            ("schema 3", { $0["schemaVersion"] = 3 }),
            ("schema 5", { $0["schemaVersion"] = 5 }),
            ("unknown top key", { $0["wireVersion"] = "1.3" }),
            ("missing members", { $0["members"] = nil }),
            ("missing invitations", { $0["invitations"] = nil }),
            ("no members", { $0["members"] = [] as [Any] }),
            ("unknown company key", company { $0["avatarUri"] = Self.logo }),
            ("missing policy", company { $0["policy"] = nil }),
            ("open policy", company { $0["policy"] = ["channelCreation": "members", "directMemberAdd": "members"] }),
            ("unknown policy", company { $0["policy"] = ["channelCreation": "owners"] }),
            ("generation 0", company { $0["authorityGeneration"] = 0 }),
            ("fractional generation", company { $0["authorityGeneration"] = 3.5 }),
            ("unknown role", company { $0["role"] = "guest" }),
            ("empty name", company { $0["displayName"] = "" }),
            ("long name", company { $0["displayName"] = String(repeating: "n", count: 121) }),
            ("bad owner ref", company { $0["ownerMemberRef"] = "short" }),
            ("owner mismatch", company { $0["ownerMemberRef"] = Self.adminRef }),
            ("two owners", member(1) { $0["role"] = "owner" }),
            ("no active owner", member(0) { $0["state"] = "revoking" }),
            ("duplicate refs", member(1) { $0["memberRef"] = Self.ownerRef }),
            ("unknown member key", member(1) { $0["handle"] = "casey" }),
            ("member epoch 0", member(1) { $0["admissionEpoch"] = 0 }),
            ("invited member state", member(1) { $0["state"] = "invited" }),
            ("invitation unknown key", invitation { $0["memberRef"] = Self.adminRef }),
            ("invitation owner role", invitation { $0["role"] = "owner" }),
            ("invitation expires first", invitation { $0["expiresAt"] = 1_600_000_000 }),
            ("superseded without replacement", invitation { $0["state"] = "superseded" }),
            ("replacement without superseded", invitation { $0["supersededByInvitationId"] = Self.requestID }),
            ("self replacement", invitation {
                $0["state"] = "superseded"
                $0["supersededByInvitationId"] = Self.invitationID
            }),
            ("bad handle", invitation { $0["targetHandle"] = "Casey" }),
            ("open inviter", invitation { $0["inviter"] = ["handle": NSNull(), "displayName": NSNull(), "id": 1] }),
            ("duplicate invitations", { $0["invitations"] = [Self.invitationObject(), Self.invitationObject()] }),
        ]
        for (name, edit) in rejects {
            var object = Self.snapshotObject()
            edit(&object)
            XCTAssertThrowsError(try CompanyWorkspaceAdminSnapshot.decode(Self.data(object)), name)
        }
        // The snapshot's own bounds: at most 100 members.
        var crowded = Self.snapshotObject()
        crowded["members"] = [["memberRef": Self.ownerRef, "role": "owner", "state": "active", "admissionEpoch": 1]]
            + (0..<100).map { index in
                ["memberRef": String(format: "m%042d", index), "role": "member", "state": "active",
                 "admissionEpoch": 1] as [String: Any]
            }
        XCTAssertThrowsError(try CompanyWorkspaceAdminSnapshot.decode(Self.data(crowded)))
    }

    // MARK: - Policy contract

    func testPolicyRequestEncodesExactlyTheClosedPlatformShape() throws {
        let request = try CompanyPolicyUpdateRequest(requestId: Self.requestID,
                                                     policy: CompanyWorkspacePolicy(channelCreation: .adminsOnly),
                                                     expectedAuthorityGeneration: 3)
        XCTAssertEqual(try Self.jsonObject(request.encoded()),
                       ["requestId": Self.requestID, "policy": ["channelCreation": "admins_only"],
                        "expectedAuthorityGeneration": 3] as NSDictionary)
        let members = try CompanyPolicyUpdateRequest(requestId: Self.requestID,
                                                     policy: CompanyWorkspacePolicy(channelCreation: .members),
                                                     expectedAuthorityGeneration: NativeAPI.maximumInteger)
        XCTAssertEqual((try Self.jsonObject(members.encoded())["policy"] as? NSDictionary)?["channelCreation"] as? String,
                       "members")
        let policy = CompanyWorkspacePolicy(channelCreation: .members)
        for generation: Int64 in [0, -1, NativeAPI.maximumInteger + 1] {
            XCTAssertThrowsError(try CompanyPolicyUpdateRequest(requestId: Self.requestID, policy: policy,
                                                                expectedAuthorityGeneration: generation))
        }
        for id in ["", "policy-1", Self.requestID.uppercased(), Self.requestID + "0"] {
            XCTAssertThrowsError(try CompanyPolicyUpdateRequest(requestId: id, policy: policy,
                                                                expectedAuthorityGeneration: 1), id)
        }
    }

    func testPolicyResponseDecodesClosedSchemaVersionFour() throws {
        let answer = try Self.policyAnswer()
        XCTAssertEqual(answer.policy.channelCreation, .adminsOnly)
        XCTAssertEqual(answer.authorityGeneration, 4)
        XCTAssertFalse(answer.replayed)
        let edits: [(String, (inout [String: Any]) -> Void)] = [
            ("schema 8", { $0["schemaVersion"] = 8 }),
            ("unknown key", { $0["ownerMemberRef"] = Self.ownerRef }),
            ("open policy", { $0["policy"] = ["channelCreation": "members", "x": 1] }),
            ("missing replayed", { $0["replayed"] = nil }),
            ("generation 0", { $0["authorityGeneration"] = 0 }),
            ("bad company", { $0["companyId"] = "acme" }),
        ]
        for (name, edit) in edits {
            var object = Self.policyAnswerObject()
            edit(&object)
            XCTAssertThrowsError(try CompanyPolicyUpdateResponse.decode(Self.data(object)), name)
        }
    }

    // MARK: - Client

    @MainActor
    private func makeClient(rejected: AdminLockedBox<Int>? = nil) -> NativeDomainClient {
        NativeDomainClient(testAuthorization: { refresh in refresh ? "bearer-token-2" : "bearer-token-1" },
                           protocolClasses: [AdminURLProtocol.self],
                           onAuthenticationFailure: { _ in rejected?.mutate { $0 += 1 } })
    }

    private static func body(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    private func answer(_ status: Int, _ body: Data, type: String = "application/json") {
        AdminURLProtocol.state.handler = { _ in (status, ["Content-Type": type], body) }
    }

    @MainActor
    func testClientReadsAdministrationOnItsFixedRouteAndWire() async throws {
        let companyID = try NativeID(Self.companyA)
        let body = try Self.data(Self.snapshotObject())
        AdminURLProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.absoluteString,
                           "https://api.atumplatform.com/api/matrix/v1/companies/\(Self.companyA)/administration")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.3")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-atum-capabilities"))
            XCTAssertNil(Self.body(request).flatMap { $0.isEmpty ? nil : $0 })
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer bearer-token-1")
            return (200, ["Content-Type": "application/json"], body)
        }
        let client = makeClient()
        let read = try await client.companyWorkspaceAdministration(companyID: companyID, isCurrent: { true })
        XCTAssertEqual(read, .success(try Self.snapshot()))

        for (status, expected) in [(403, CompanyWorkspaceAdminResult<CompanyWorkspaceAdminSnapshot>.forbidden),
                                   (404, .unavailable), (409, .conflict)] {
            answer(status, Data(#"{"error":"matrix_\#(status)"}"#.utf8))
            let refused = try await client.companyWorkspaceAdministration(companyID: companyID, isCurrent: { true })
            XCTAssertEqual(refused, expected, "\(status)")
        }
        answer(404, Data("no".utf8), type: "text/html")
        let unavailable = try await client.companyWorkspaceAdministration(companyID: companyID, isCurrent: { true })
        XCTAssertEqual(unavailable, .unavailable)

        let rejected: [(String, Int, Data)] = [
            ("foreign company", 200, try Self.data(Self.snapshotObject(companyID: Self.companyB))),
            ("malformed", 200, Data(#"{"schemaVersion":4}"#.utf8)),
            ("administration off", 503, Data(#"{"error":"matrix_503"}"#.utf8)),
            ("bad request", 400, Data(#"{"error":"matrix_400"}"#.utf8)),
        ]
        for (name, status, body) in rejected {
            answer(status, body)
            do {
                _ = try await client.companyWorkspaceAdministration(companyID: companyID, isCurrent: { true })
                XCTFail("\(name) must fail")
            } catch {
                XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse, name)
            }
        }

        // The gate is honoured before anything is sent.
        let sent = AdminURLProtocol.state.requestCount
        do {
            _ = try await client.companyWorkspaceAdministration(companyID: companyID, isCurrent: { false })
            XCTFail("A closed gate must not dispatch")
        } catch {}
        XCTAssertEqual(AdminURLProtocol.state.requestCount, sent)
    }

    @MainActor
    func testClientPostsPolicyOnceUnderWire13AndChecksTheAnswer() async throws {
        let companyID = try NativeID(Self.companyA)
        let request = try CompanyPolicyUpdateRequest(requestId: Self.requestID,
                                                     policy: CompanyWorkspacePolicy(channelCreation: .adminsOnly),
                                                     expectedAuthorityGeneration: 3)
        let sent = AdminLockedBox<[Data]>([])
        let saved = try Self.data(Self.policyAnswerObject())
        AdminURLProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.absoluteString,
                           "https://api.atumplatform.com/api/matrix/v1/companies/\(Self.companyA)/policy")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.3")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-atum-capabilities"))
            sent.mutate { $0.append(Self.body(request) ?? Data()) }
            return (200, ["Content-Type": "application/json"], saved)
        }
        let client = makeClient()
        let result = try await client.updateCompanyWorkspacePolicy(companyID: companyID, request: request,
                                                                   isCurrent: { true })
        XCTAssertEqual(result, .success(try Self.policyAnswer()))
        XCTAssertEqual(sent.value.count, 1)
        XCTAssertEqual(try Self.jsonObject(XCTUnwrap(sent.value.first)), try Self.jsonObject(request.encoded()))

        answer(409, Data(#"{"error":"matrix_409"}"#.utf8))
        let conflict = try await client.updateCompanyWorkspacePolicy(companyID: companyID, request: request,
                                                                     isCurrent: { true })
        XCTAssertEqual(conflict, .conflict)
        answer(403, Data(#"{"error":"matrix_403"}"#.utf8))
        let forbidden = try await client.updateCompanyWorkspacePolicy(companyID: companyID, request: request,
                                                                      isCurrent: { true })
        XCTAssertEqual(forbidden, .forbidden)
        answer(404, Data(#"{"error":"matrix_404"}"#.utf8))
        let unavailable = try await client.updateCompanyWorkspacePolicy(companyID: companyID, request: request,
                                                                        isCurrent: { true })
        XCTAssertEqual(unavailable, .unavailable)

        let rejected: [(String, Int, Data)] = [
            ("other policy", 200, try Self.data(Self.policyAnswerObject(channelCreation: "members"))),
            ("older generation", 200, try Self.data(Self.policyAnswerObject(generation: 2))),
            ("foreign company", 200, try Self.data(Self.policyAnswerObject(companyID: Self.companyB))),
            ("bad request", 400, Data(#"{"error":"matrix_400"}"#.utf8)),
            ("server error", 500, Data(#"{"error":"matrix_500"}"#.utf8)),
            ("unavailable", 503, Data(#"{"error":"matrix_503"}"#.utf8)),
        ]
        for (name, status, body) in rejected {
            answer(status, body)
            let before = AdminURLProtocol.state.requestCount
            do {
                _ = try await client.updateCompanyWorkspacePolicy(companyID: companyID, request: request,
                                                                  isCurrent: { true })
                XCTFail("\(name) must fail")
            } catch {
                XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse, name)
            }
            XCTAssertEqual(AdminURLProtocol.state.requestCount, before + 1, "\(name) is never retried")
        }
        // A replayed answer for the same request is the same save.
        answer(200, try Self.data(Self.policyAnswerObject(replayed: true)))
        let replayed = try await client.updateCompanyWorkspacePolicy(companyID: companyID, request: request,
                                                                     isCurrent: { true })
        guard case let .success(value) = replayed else { return XCTFail("replayed must save") }
        XCTAssertTrue(value.replayed)
    }

    @MainActor
    func testClientSetsAvatarUnderWire18RefreshingTheBearerOnce() async throws {
        let companyID = try NativeID(Self.companyA)
        let request = try CompanyAvatarSetRequest(requestId: Self.requestID, avatarUri: Self.logo)
        let rejected = AdminLockedBox<Int>(0)
        let bodies = AdminLockedBox<[Data]>([])
        let saved = try Self.data(Self.avatarAnswerObject())
        AdminURLProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.absoluteString,
                           "https://api.atumplatform.com/api/matrix/v1/companies/\(Self.companyA)/set-avatar")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.8")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-atum-capabilities"))
            bodies.mutate { $0.append(Self.body(request) ?? Data()) }
            return request.value(forHTTPHeaderField: "Authorization") == "Bearer bearer-token-2"
                ? (200, ["Content-Type": "application/json"], saved)
                : (401, ["Content-Type": "text/plain"], Data())
        }
        let client = makeClient(rejected: rejected)
        let result = try await client.setCompanyAvatar(companyID: companyID, request: request, isCurrent: { true })
        XCTAssertEqual(result, .success(try Self.avatarAnswer()))
        XCTAssertEqual(bodies.value.count, 2)
        XCTAssertEqual(bodies.value[0], bodies.value[1], "the one replay carries the same request id")
        XCTAssertEqual(try Self.jsonObject(bodies.value[0]),
                       ["requestId": Self.requestID, "operation": "set_avatar", "avatarUri": Self.logo] as NSDictionary)
        XCTAssertEqual(rejected.value, 0)

        answer(200, try Self.data(Self.avatarAnswerObject(uri: "mxc://matrix.atumplatform.com/Other")))
        do {
            _ = try await client.setCompanyAvatar(companyID: companyID, request: request, isCurrent: { true })
            XCTFail("another URI must fail")
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse)
        }
        for (status, expected) in [(403, CompanyWorkspaceAdminResult<CompanyAvatarSetResponse>.forbidden),
                                   (404, .unavailable), (409, .conflict)] {
            answer(status, Data(#"{"error":"matrix_\#(status)"}"#.utf8))
            let refused = try await client.setCompanyAvatar(companyID: companyID, request: request, isCurrent: { true })
            XCTAssertEqual(refused, expected)
        }

        answer(401, Data(), type: "text/plain")
        let before = AdminURLProtocol.state.requestCount
        do {
            _ = try await client.setCompanyAvatar(companyID: companyID, request: request, isCurrent: { true })
            XCTFail("A terminal 401 must fail")
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse)
        }
        XCTAssertEqual(AdminURLProtocol.state.requestCount, before + 2, "exactly one refresh")
        XCTAssertEqual(rejected.value, 1, "the refreshed bearer is reported once")
    }

    // MARK: - Store

    @MainActor
    private func readyStore(role: String = "admin", generation: Int = 3, channelCreation: String = "members")
        async throws -> (CompanyWorkspaceAdminStore, DeferredAdminAPI, NativeID) {
        let a = try NativeID(Self.companyA)
        let api = DeferredAdminAPI()
        let store = CompanyWorkspaceAdminStore()
        store.bind(accountID: "account-1", api: api)
        let read = try XCTUnwrap(store.refresh(companyID: a))
        await api.waitForReads(1)
        try api.answerRead(with: .success(.success(Self.snapshot(role: role, generation: generation,
                                                                 channelCreation: channelCreation))))
        await read.value
        XCTAssertEqual(store.state(for: Self.companyA)?.authorityGeneration, Int64(generation))
        return (store, api, a)
    }

    @MainActor
    func testReadThenPolicyWritePublishesTheSavedPolicyWithoutARead() async throws {
        let (store, api, a) = try await readyStore()
        XCTAssertEqual(store.policy(for: Self.companyA)?.channelCreation, .members)
        XCTAssertTrue(store.canManagePolicy(companyID: Self.companyA))
        XCTAssertNil(store.policy(for: Self.companyB))
        XCTAssertNil(store.policy(for: "not-a-company"))

        let write = Task { await store.updateChannelCreationPolicy(companyID: a, policy: .adminsOnly,
                                                                   requestID: Self.requestID) }
        await api.waitForPolicyWrites(1)
        XCTAssertTrue(store.isMutating(companyID: Self.companyA))
        XCTAssertEqual(api.policyRequests.first?.request,
                       try CompanyPolicyUpdateRequest(requestId: Self.requestID,
                                                      policy: CompanyWorkspacePolicy(channelCreation: .adminsOnly),
                                                      expectedAuthorityGeneration: 3))
        try api.answerPolicy(with: .success(.success(Self.policyAnswer(generation: 4))))
        let outcome = await write.value
        XCTAssertEqual(outcome, .saved(CompanyWorkspacePolicy(channelCreation: .adminsOnly)))
        XCTAssertFalse(store.isMutating(companyID: Self.companyA))
        XCTAssertEqual(store.state(for: Self.companyA),
                       CompanyWorkspaceAdminState(role: .admin, policy: CompanyWorkspacePolicy(channelCreation: .adminsOnly),
                                                  authorityGeneration: 4, ownerMemberRef: Self.ownerRef,
                                                  members: try Self.snapshot().members),
                       "a policy save keeps the roster it was read with")
        XCTAssertEqual(api.reads, 1, "a saved write is published without a re-read")

        // The same policy again is already saved: nothing is sent.
        let same = await store.updateChannelCreationPolicy(companyID: a, policy: .adminsOnly)
        XCTAssertEqual(same, .saved(CompanyWorkspacePolicy(channelCreation: .adminsOnly)))
        XCTAssertEqual(api.policyRequests.count, 1)
    }

    @MainActor
    func testMembersSeeNoPolicyControlAndCannotWrite() async throws {
        let (store, api, a) = try await readyStore(role: "member")
        XCTAssertNotNil(store.policy(for: Self.companyA))
        XCTAssertFalse(store.canManagePolicy(companyID: Self.companyA))
        let logo = await store.setAvatar(companyID: a, avatarURI: Self.logo)
        XCTAssertEqual(logo, .failed)
        XCTAssertTrue(api.avatarRequests.isEmpty)
        let outcome = await store.updateChannelCreationPolicy(companyID: a, policy: .adminsOnly)
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(api.policyRequests.count, 0)
        // Nothing read yet for B: nothing to write against.
        let unread = await store.updateChannelCreationPolicy(companyID: try NativeID(Self.companyB), policy: .members)
        XCTAssertEqual(unread, .failed)
        XCTAssertEqual(api.policyRequests.count, 0)
    }

    @MainActor
    func testAuthorityGenerationOnlyMovesForwardAndARefusalNeverErasesASave() async throws {
        let (store, api, a) = try await readyStore()
        // A read in flight from before the write answers with the old generation.
        let staleRead = try XCTUnwrap(store.refresh(companyID: a))
        await api.waitForReads(2)
        let write = Task { await store.updateChannelCreationPolicy(companyID: a, policy: .adminsOnly) }
        await api.waitForPolicyWrites(1)
        try api.answerPolicy(with: .success(.success(Self.policyAnswer(generation: 4))))
        _ = await write.value
        try api.answerRead(with: .success(.success(Self.snapshot(generation: 3, channelCreation: "members"))))
        await staleRead.value
        XCTAssertEqual(store.policy(for: Self.companyA)?.channelCreation, .adminsOnly,
                       "an older generation never overwrites a newer one")
        XCTAssertEqual(store.state(for: Self.companyA)?.authorityGeneration, 4)

        // A refusal from a read that started before a saved write does not erase it.
        let refusedRead = try XCTUnwrap(store.refresh(companyID: a))
        await api.waitForReads(3)
        let second = Task { await store.updateChannelCreationPolicy(companyID: a, policy: .members) }
        await api.waitForPolicyWrites(2)
        try api.answerPolicy(1, with: .success(.success(Self.policyAnswer(channelCreation: "members", generation: 5))))
        _ = await second.value
        try api.answerRead(with: .success(.forbidden))
        await refusedRead.value
        XCTAssertEqual(store.state(for: Self.companyA)?.authorityGeneration, 5)

        // A delayed transport error keeps what is held.
        let lostRead = try XCTUnwrap(store.refresh(companyID: a))
        await api.waitForReads(4)
        try api.answerRead(with: .failure(NativeDomainClientFailure.transportUnavailable))
        await lostRead.value
        XCTAssertEqual(store.state(for: Self.companyA)?.authorityGeneration, 5)

        // A newer read is adopted; then a fresh refusal (role lost, route off) clears it.
        let newer = try XCTUnwrap(store.refresh(companyID: a))
        await api.waitForReads(5)
        try api.answerRead(with: .success(.success(Self.snapshot(generation: 9, channelCreation: "admins_only"))))
        await newer.value
        XCTAssertEqual(store.state(for: Self.companyA)?.authorityGeneration, 9)
        for refusal in [CompanyWorkspaceAdminResult<CompanyWorkspaceAdminSnapshot>.unavailable, .forbidden] {
            let expected = api.reads + 1
            let read = try XCTUnwrap(store.refresh(companyID: a))
            await api.waitForReads(expected)
            try api.answerRead(with: .success(refusal))
            await read.value
            XCTAssertNil(store.policy(for: Self.companyA))
        }
    }

    @MainActor
    func testConflictAndLostAnswersRereadWithoutReplaying() async throws {
        let (store, api, a) = try await readyStore()
        let first = Task { await store.updateChannelCreationPolicy(companyID: a, policy: .adminsOnly) }
        await api.waitForPolicyWrites(1)
        try api.answerPolicy(with: .success(.conflict))
        let conflict = await first.value
        XCTAssertEqual(conflict, .conflict)
        await api.waitForReads(2)
        try api.answerRead(with: .success(.success(Self.snapshot(generation: 6))))
        while store.state(for: Self.companyA)?.authorityGeneration != 6 { await Task.yield() }
        XCTAssertEqual(api.policyRequests.count, 1, "a conflict is never replayed")

        let lost = Task { await store.updateChannelCreationPolicy(companyID: a, policy: .adminsOnly) }
        await api.waitForPolicyWrites(2)
        XCTAssertEqual(api.policyRequests[1].request.expectedAuthorityGeneration, 6, "the next write uses the re-read")
        try api.answerPolicy(1, with: .failure(NativeDomainClientFailure.transportUnavailable))
        let failed = await lost.value
        XCTAssertEqual(failed, .failed)
        await api.waitForReads(3)
        // The lost write had committed: the re-read shows it.
        try api.answerRead(with: .success(.success(Self.snapshot(generation: 7, channelCreation: "admins_only"))))
        while store.state(for: Self.companyA)?.authorityGeneration != 7 { await Task.yield() }
        XCTAssertEqual(store.policy(for: Self.companyA)?.channelCreation, .adminsOnly)
        XCTAssertEqual(api.policyRequests.count, 2, "a lost answer is never replayed")

        // A refusal keeps the policy and does not re-read.
        let refused = Task { await store.updateChannelCreationPolicy(companyID: a, policy: .members) }
        await api.waitForPolicyWrites(3)
        try api.answerPolicy(2, with: .success(.forbidden))
        let forbidden = await refused.value
        XCTAssertEqual(forbidden, .forbidden)
        XCTAssertEqual(store.policy(for: Self.companyA)?.channelCreation, .adminsOnly)
        XCTAssertEqual(api.reads, 3)
    }

    @MainActor
    func testOneWritePerCompanyAtATime() async throws {
        let (store, api, a) = try await readyStore()
        let first = Task { await store.updateChannelCreationPolicy(companyID: a, policy: .adminsOnly) }
        await api.waitForPolicyWrites(1)
        let concurrentPolicy = await store.updateChannelCreationPolicy(companyID: a, policy: .adminsOnly)
        let concurrentLogo = await store.setAvatar(companyID: a, avatarURI: Self.logo)
        XCTAssertEqual(concurrentPolicy, .failed)
        XCTAssertEqual(concurrentLogo, .failed)
        XCTAssertEqual(api.policyRequests.count, 1)
        XCTAssertEqual(api.avatarRequests.count, 0)

        // Another company is not held up.
        let b = try NativeID(Self.companyB)
        let other = Task { await store.setAvatar(companyID: b, avatarURI: Self.logo) }
        await api.waitForAvatarWrites(1)
        try api.answerAvatar(with: .success(.success(Self.avatarAnswer(companyID: Self.companyB))))
        let otherOutcome = await other.value
        XCTAssertEqual(otherOutcome, .saved(try Self.avatarAnswer(companyID: Self.companyB)))

        try api.answerPolicy(with: .success(.success(Self.policyAnswer())))
        _ = await first.value
        let next = Task { await store.setAvatar(companyID: a, avatarURI: Self.logo) }
        await api.waitForAvatarWrites(2)
        XCTAssertEqual(api.avatarRequests.count, 2)
        try api.answerAvatar(1, with: .success(.success(Self.avatarAnswer())))
        _ = await next.value
    }

    @MainActor
    func testSavedLogoOverridesTheRoomUntilTheRoomMoves() async throws {
        let (store, api, a) = try await readyStore()
        let old = "mxc://matrix.atumplatform.com/OldLogo"
        let write = Task { await store.setAvatar(companyID: a, avatarURI: Self.logo, requestID: Self.requestID,
                                                 replacing: old) }
        await api.waitForAvatarWrites(1)
        XCTAssertEqual(api.avatarRequests.first?.request,
                       try CompanyAvatarSetRequest(requestId: Self.requestID, avatarUri: Self.logo))
        try api.answerAvatar(with: .success(.success(Self.avatarAnswer(revision: 3))))
        let outcome = await write.value
        XCTAssertEqual(outcome, .saved(try Self.avatarAnswer(revision: 3)))
        XCTAssertEqual(store.logoURI(for: Self.companyA, roomLogoURI: old), Self.logo)
        XCTAssertEqual(store.logoURI(for: Self.companyA, roomLogoURI: Self.logo), Self.logo)
        let later = "mxc://matrix.atumplatform.com/LaterLogo"
        XCTAssertEqual(store.logoURI(for: Self.companyA, roomLogoURI: later), later,
                       "a later change anywhere wins")
        XCTAssertEqual(store.logoURI(for: Self.companyB, roomLogoURI: old), old)
        XCTAssertEqual(store.logoURIs(merging: [Self.companyA: old, Self.companyB: old]),
                       [Self.companyA: Self.logo, Self.companyB: old])
        XCTAssertEqual(store.logoURIs(merging: [Self.companyB: old]), [Self.companyB: old],
                       "a logo that replaced one never shows over a room that has none")

        // Refusals and a bad URI leave the logo alone.
        for (index, refusal) in [CompanyWorkspaceAdminResult<CompanyAvatarSetResponse>.forbidden, .conflict,
                                 .unavailable].enumerated() {
            let refused = Task { await store.setAvatar(companyID: a, avatarURI: "mxc://matrix.atumplatform.com/No") }
            await api.waitForAvatarWrites(index + 2)
            try api.answerAvatar(index + 1, with: .success(refusal))
            let result = await refused.value
            XCTAssertNotEqual(result, .failed)
            XCTAssertEqual(store.logoURI(for: Self.companyA, roomLogoURI: old), Self.logo)
        }
        let invalid = await store.setAvatar(companyID: a, avatarURI: "https://example.com/logo.png")
        XCTAssertEqual(invalid, .failed)
        XCTAssertEqual(api.avatarRequests.count, 4)
    }

    @MainActor
    func testRepeatedLogoSavesStayAheadOfDelayedRoomUpdates() async throws {
        let (store, api, a) = try await readyStore()
        let second = "mxc://matrix.atumplatform.com/Second"
        let third = "mxc://matrix.atumplatform.com/Third"
        // The room still has no logo while all three changes commit.
        for (index, uri) in [Self.logo, second, third].enumerated() {
            let write = Task { await store.setAvatar(companyID: a, avatarURI: uri, replacing: nil) }
            await api.waitForAvatarWrites(index + 1)
            let answer = try Self.avatarAnswer(uri: uri, revision: index + 1)
            try api.answerAvatar(index, with: .success(.success(answer)))
            let result = await write.value
            XCTAssertEqual(result, .saved(answer))
        }
        XCTAssertEqual(store.logoURI(for: Self.companyA, roomLogoURI: nil), third)
        for delayed in [Self.logo, second] {
            store.reconcileRoomLogos([Self.companyA: delayed])
            XCTAssertEqual(store.logoURI(for: Self.companyA, roomLogoURI: delayed), third)
            XCTAssertEqual(store.logoURI(for: Self.companyB, roomLogoURI: delayed), delayed)
        }
        store.reconcileRoomLogos([Self.companyB: second])
        XCTAssertEqual(store.logoURI(for: Self.companyA, roomLogoURI: second), third)
        store.reconcileRoomLogos([Self.companyA: third])
        XCTAssertEqual(store.logoURI(for: Self.companyA, roomLogoURI: second), second,
                       "a later deliberate change back to a previous logo wins")
        let write = Task { await store.setAvatar(companyID: a, avatarURI: Self.logo, replacing: second) }
        await api.waitForAvatarWrites(4)
        try api.answerAvatar(3, with: .success(.success(Self.avatarAnswer(revision: 4))))
        _ = await write.value
        XCTAssertEqual(store.logoURI(for: Self.companyA, roomLogoURI: second), Self.logo)
        store.signOut()
        XCTAssertEqual(store.logoURI(for: Self.companyA, roomLogoURI: second), second)
    }

    @MainActor
    func testAccountClientAndSignOutDropInFlightAnswers() async throws {
        let (store, api, a) = try await readyStore()
        let generation = store.generation
        XCTAssertTrue(store.isCurrent(generation: generation))

        // A read and a write in flight; the account switches.
        let read = try XCTUnwrap(store.refresh(companyID: a))
        await api.waitForReads(2)
        let write = Task { await store.updateChannelCreationPolicy(companyID: a, policy: .adminsOnly) }
        await api.waitForPolicyWrites(1)
        let api2 = DeferredAdminAPI()
        store.bind(accountID: "account-2", api: api2)
        XCTAssertTrue(read.isCancelled)
        XCTAssertGreaterThan(store.generation, generation)
        XCTAssertFalse(store.isCurrent(generation: generation))
        XCTAssertNil(store.policy(for: Self.companyA))
        XCTAssertFalse(store.isMutating(companyID: Self.companyA))
        XCTAssertFalse(api.policyGates[0](), "the old gate is closed")
        try api.answerRead(with: .success(.success(Self.snapshot(generation: 8))))
        try api.answerPolicy(with: .success(.success(Self.policyAnswer(generation: 9))))
        await read.value
        let dropped = await write.value
        XCTAssertEqual(dropped, .failed)
        XCTAssertNil(store.state(for: Self.companyA), "a prior account's answer must not land")

        // A client swap for the same account is a new scope too.
        let logoWrite = Task { await store.setAvatar(companyID: a, avatarURI: Self.logo, replacing: nil) }
        await api2.waitForAvatarWrites(1)
        store.bind(accountID: "account-2", api: DeferredAdminAPI())
        try api2.answerAvatar(with: .success(.success(Self.avatarAnswer())))
        let swapped = await logoWrite.value
        XCTAssertEqual(swapped, .failed)
        XCTAssertNil(store.logoURI(for: Self.companyA, roomLogoURI: nil))

        // Sign-out wipes and refuses everything.
        store.signOut()
        XCTAssertNil(store.accountID)
        XCTAssertNil(store.refresh(companyID: a))
        let signedOut = await store.setAvatar(companyID: a, avatarURI: Self.logo)
        XCTAssertEqual(signedOut, .failed)
        XCTAssertFalse(store.isCurrent(generation: store.generation))
    }

    @MainActor
    func testQueuedReadCannotBorrowAReplacementClient() async throws {
        let a = try NativeID(Self.companyA)
        let store = CompanyWorkspaceAdminStore()
        store.bind(accountID: "account-1", api: makeClient())
        let read = try XCTUnwrap(store.refresh(companyID: a))
        // Rebind before the main actor yields.
        store.bind(accountID: "account-1", api: makeClient())
        await read.value
        XCTAssertTrue(read.isCancelled)
        XCTAssertEqual(AdminURLProtocol.state.requestCount, 0)
        XCTAssertNil(store.policy(for: Self.companyA))
    }

    @MainActor
    func testCompanySwitchLandsALateAnswerOnlyUnderItsOwnCompany() async throws {
        let a = try NativeID(Self.companyA), b = try NativeID(Self.companyB)
        let api = DeferredAdminAPI()
        let store = CompanyWorkspaceAdminStore()
        store.bind(accountID: "account-1", api: api)
        let aRead = try XCTUnwrap(store.refresh(companyID: a))
        await api.waitForReads(1)
        let bRead = try XCTUnwrap(store.refresh(companyID: b))
        await api.waitForReads(2)
        try api.answerRead(b, with: .success(.success(Self.snapshot(companyID: Self.companyB, generation: 2,
                                                                     channelCreation: "admins_only"))))
        await bRead.value
        // A's answer arrives late (and one answer names the wrong company).
        try api.answerRead(a, with: .success(.success(Self.snapshot(companyID: Self.companyB, generation: 99))))
        await aRead.value
        XCTAssertNil(store.policy(for: Self.companyA), "a foreign answer is never adopted")
        XCTAssertEqual(store.state(for: Self.companyB)?.authorityGeneration, 2)
        let again = try XCTUnwrap(store.refresh(companyID: a))
        await api.waitForReads(3)
        try api.answerRead(a, with: .success(.success(Self.snapshot(generation: 5))))
        await again.value
        XCTAssertEqual(store.policy(for: Self.companyA)?.channelCreation, .members)
        XCTAssertEqual(store.policy(for: Self.companyB)?.channelCreation, .adminsOnly, "B is untouched")
    }

    // MARK: - Role change and ownership transfer contracts (REQ-TEAMSPACE-ADMIN-ROLES-OWNERSHIP-01)

    func testRoleChangeRequestMatchesTheFixtureAndItsClosedShape() throws {
        let request = try CompanyRoleChangeRequest(
            requestId: "13000000-0000-4000-8000-000000000014", memberRef: "AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM",
            role: .admin, expectedAuthorityGeneration: 7)
        let object = try Self.jsonObject(request.encoded())
        XCTAssertEqual(object, try Self.jsonObject(Data(Self.roleChangeRequestFixture.utf8)))
        XCTAssertEqual(Set(object.allKeys.compactMap { $0 as? String }),
                       ["requestId", "memberRef", "role", "expectedAuthorityGeneration"])
        let demote = try CompanyRoleChangeRequest(requestId: Self.requestID, memberRef: Self.adminRef, role: .member,
                                                  expectedAuthorityGeneration: NativeAPI.maximumInteger)
        XCTAssertEqual(try Self.jsonObject(demote.encoded())["role"] as? String, "member")
        XCTAssertEqual(CompanyAssignableRole.allCases.map(\.rawValue), ["admin", "member"])
        XCTAssertEqual(CompanyAssignableRole.admin.workspaceRole, .admin)
        XCTAssertEqual(CompanyAssignableRole.member.workspaceRole, .member)
        XCTAssertThrowsError(try JSONDecoder().decode(CompanyAssignableRole.self, from: Data(#""owner""#.utf8)))
        for generation: Int64 in [0, -1, NativeAPI.maximumInteger + 1] {
            XCTAssertThrowsError(try CompanyRoleChangeRequest(requestId: Self.requestID, memberRef: Self.memberRef,
                                                              role: .admin, expectedAuthorityGeneration: generation))
        }
        for id in ["", "role-1", Self.requestID.uppercased(), Self.requestID + "0"] {
            XCTAssertThrowsError(try CompanyRoleChangeRequest(requestId: id, memberRef: Self.memberRef, role: .admin,
                                                              expectedAuthorityGeneration: 1), id)
        }
        for ref in ["", "short", Self.memberRef + "m", String(repeating: "m", count: 42) + "="] {
            XCTAssertThrowsError(try CompanyRoleChangeRequest(requestId: Self.requestID, memberRef: ref, role: .admin,
                                                              expectedAuthorityGeneration: 1), ref)
        }
    }

    func testRoleChangeResponseMatchesTheFixtureAndRejectsEveryOpenAnswer() throws {
        let answer = try CompanyRoleChangeResponse.decode(Data(Self.roleChangeResponseFixture.utf8))
        XCTAssertEqual(answer.companyId.rawValue, "13000000-0000-4000-8000-000000000001")
        XCTAssertEqual(answer.memberRef, "AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM")
        XCTAssertEqual(answer.role, .admin)
        XCTAssertEqual(answer.ownerMemberRef, "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE")
        XCTAssertEqual(answer.authorityGeneration, 8)
        XCTAssertFalse(answer.replayed)
        XCTAssertEqual(try Self.roleAnswer(role: "member").role, .member)
        let edits: [(String, (inout [String: Any]) -> Void)] = [
            ("schema 3", { $0["schemaVersion"] = 3 }),
            ("schema 8", { $0["schemaVersion"] = 8 }),
            ("unknown key", { $0["previousRole"] = "member" }),
            ("missing replayed", { $0["replayed"] = nil }),
            ("missing owner", { $0["ownerMemberRef"] = nil }),
            ("owner role", { $0["role"] = "owner" }),
            ("unknown role", { $0["role"] = "guest" }),
            ("bad member ref", { $0["memberRef"] = "short" }),
            ("bad owner ref", { $0["ownerMemberRef"] = "short" }),
            ("generation 0", { $0["authorityGeneration"] = 0 }),
            ("fractional generation", { $0["authorityGeneration"] = 4.5 }),
            ("bad company", { $0["companyId"] = "acme" }),
        ]
        for (name, edit) in edits {
            var object = Self.roleAnswerObject()
            edit(&object)
            XCTAssertThrowsError(try CompanyRoleChangeResponse.decode(Self.data(object)), name)
        }
    }

    func testOwnershipTransferRequestMatchesTheFixtureAndItsClosedShape() throws {
        let request = try CompanyOwnershipTransferRequest(
            requestId: "13000000-0000-4000-8000-000000000014",
            targetMemberRef: "AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM", expectedAuthorityGeneration: 8)
        let object = try Self.jsonObject(request.encoded())
        XCTAssertEqual(object, try Self.jsonObject(Data(Self.ownershipTransferRequestFixture.utf8)))
        XCTAssertEqual(Set(object.allKeys.compactMap { $0 as? String }),
                       ["requestId", "targetMemberRef", "expectedAuthorityGeneration"])
        for generation: Int64 in [0, -1, NativeAPI.maximumInteger + 1] {
            XCTAssertThrowsError(try CompanyOwnershipTransferRequest(requestId: Self.requestID,
                                                                     targetMemberRef: Self.memberRef,
                                                                     expectedAuthorityGeneration: generation))
        }
        XCTAssertThrowsError(try CompanyOwnershipTransferRequest(requestId: "move-1", targetMemberRef: Self.memberRef,
                                                                 expectedAuthorityGeneration: 1))
        XCTAssertThrowsError(try CompanyOwnershipTransferRequest(requestId: Self.requestID, targetMemberRef: "short",
                                                                 expectedAuthorityGeneration: 1))
    }

    func testOwnershipTransferResponseMatchesTheFixtureAndKeepsThePlatformRefine() throws {
        let answer = try CompanyOwnershipTransferResponse.decode(Data(Self.ownershipTransferResponseFixture.utf8))
        XCTAssertEqual(answer.companyId.rawValue, "13000000-0000-4000-8000-000000000001")
        XCTAssertFalse(answer.replayed)
        XCTAssertEqual(answer.previousOwnerMemberRef, "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE")
        XCTAssertEqual(answer.ownerMemberRef, "AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM")
        XCTAssertEqual(answer.previousOwnerRole, .admin)
        XCTAssertEqual(answer.authorityGeneration, 9)
        let edits: [(String, (inout [String: Any]) -> Void)] = [
            ("same refs", { $0["ownerMemberRef"] = Self.ownerRef }),
            ("previous owner a member", { $0["previousOwnerRole"] = "member" }),
            ("previous owner still owner", { $0["previousOwnerRole"] = "owner" }),
            ("missing previous role", { $0["previousOwnerRole"] = nil }),
            ("schema 3", { $0["schemaVersion"] = 3 }),
            ("schema 5", { $0["schemaVersion"] = 5 }),
            ("unknown key", { $0["role"] = "admin" }),
            ("missing replayed", { $0["replayed"] = nil }),
            ("bad previous ref", { $0["previousOwnerMemberRef"] = "short" }),
            ("bad owner ref", { $0["ownerMemberRef"] = "short" }),
            ("generation 0", { $0["authorityGeneration"] = 0 }),
            ("bad company", { $0["companyId"] = Self.companyA.uppercased() }),
        ]
        for (name, edit) in edits {
            var object = Self.transferAnswerObject()
            edit(&object)
            XCTAssertThrowsError(try CompanyOwnershipTransferResponse.decode(Self.data(object)), name)
        }
    }

    // MARK: - Role change and ownership transfer client

    func testOwnerRoutesAreFixedPostsUnderWire13() {
        XCTAssertEqual(CompanyWorkspaceAdminRoute.roleChange.rawValue, "role-change")
        XCTAssertEqual(CompanyWorkspaceAdminRoute.ownershipTransfer.rawValue, "ownership/transfer")
        for route in [CompanyWorkspaceAdminRoute.roleChange, .ownershipTransfer] {
            XCTAssertEqual(route.method, "POST")
            XCTAssertEqual(route.wire, .v1_3)
            XCTAssertEqual(route.maximumResponseBodyBytes, CompanyWorkspaceAdminContract.maximumMutationResponseBodyBytes)
        }
    }

    @MainActor
    func testClientChangesRoleOnceOnItsFixedRouteAndChecksTheAnswer() async throws {
        let companyID = try NativeID(Self.companyA)
        let request = try CompanyRoleChangeRequest(requestId: Self.requestID, memberRef: Self.memberRef, role: .admin,
                                                   expectedAuthorityGeneration: 3)
        let sent = AdminLockedBox<[Data]>([])
        let saved = try Self.data(Self.roleAnswerObject())
        AdminURLProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.absoluteString,
                           "https://api.atumplatform.com/api/matrix/v1/companies/\(Self.companyA)/role-change")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.3")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-atum-capabilities"))
            sent.mutate { $0.append(Self.body(request) ?? Data()) }
            return (200, ["Content-Type": "application/json"], saved)
        }
        let client = makeClient()
        let result = try await client.changeCompanyMemberRole(companyID: companyID, request: request, isCurrent: { true })
        XCTAssertEqual(result, .success(try Self.roleAnswer()))
        XCTAssertEqual(sent.value.count, 1)
        XCTAssertEqual(try Self.jsonObject(XCTUnwrap(sent.value.first)),
                       try Self.jsonObject(request.encoded()))

        for (status, expected) in [(403, CompanyWorkspaceAdminResult<CompanyRoleChangeResponse>.forbidden),
                                   (404, .unavailable), (409, .conflict)] {
            answer(status, Data(#"{"error":"matrix_\#(status)"}"#.utf8))
            let refused = try await client.changeCompanyMemberRole(companyID: companyID, request: request,
                                                                   isCurrent: { true })
            XCTAssertEqual(refused, expected, "\(status)")
        }
        let rejected: [(String, Int, Data)] = [
            ("other member", 200, try Self.data(Self.roleAnswerObject(memberRef: Self.adminRef))),
            ("other role", 200, try Self.data(Self.roleAnswerObject(role: "member"))),
            ("older generation", 200, try Self.data(Self.roleAnswerObject(generation: 2))),
            ("foreign company", 200, try Self.data(Self.roleAnswerObject(companyID: Self.companyB))),
            ("policy answer", 200, try Self.data(Self.policyAnswerObject())),
            ("bad request", 400, Data(#"{"error":"matrix_400"}"#.utf8)),
            ("server error", 500, Data(#"{"error":"matrix_500"}"#.utf8)),
            ("unavailable", 503, Data(#"{"error":"matrix_503"}"#.utf8)),
        ]
        for (name, status, body) in rejected {
            answer(status, body)
            let before = AdminURLProtocol.state.requestCount
            do {
                _ = try await client.changeCompanyMemberRole(companyID: companyID, request: request, isCurrent: { true })
                XCTFail("\(name) must fail")
            } catch {
                XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse, name)
            }
            XCTAssertEqual(AdminURLProtocol.state.requestCount, before + 1, "\(name) is never retried")
        }
        // The gate is honoured before anything is sent.
        let before = AdminURLProtocol.state.requestCount
        do {
            _ = try await client.changeCompanyMemberRole(companyID: companyID, request: request, isCurrent: { false })
            XCTFail("A closed gate must not dispatch")
        } catch {}
        XCTAssertEqual(AdminURLProtocol.state.requestCount, before)
    }

    @MainActor
    func testClientTransfersOwnershipOnTheSlashRouteRefreshingTheBearerOnce() async throws {
        let companyID = try NativeID(Self.companyA)
        let request = try CompanyOwnershipTransferRequest(requestId: Self.requestID, targetMemberRef: Self.memberRef,
                                                          expectedAuthorityGeneration: 3)
        let rejected = AdminLockedBox<Int>(0)
        let bodies = AdminLockedBox<[Data]>([])
        let saved = try Self.data(Self.transferAnswerObject())
        AdminURLProtocol.state.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.absoluteString,
                           "https://api.atumplatform.com/api/matrix/v1/companies/\(Self.companyA)/ownership/transfer")
            XCTAssertEqual(request.url?.path.hasSuffix("/ownership-transfer"), false)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Wire"), "1.3")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-atum-capabilities"))
            bodies.mutate { $0.append(Self.body(request) ?? Data()) }
            return request.value(forHTTPHeaderField: "Authorization") == "Bearer bearer-token-2"
                ? (200, ["Content-Type": "application/json"], saved)
                : (401, ["Content-Type": "text/plain"], Data())
        }
        let client = makeClient(rejected: rejected)
        let result = try await client.transferCompanyOwnership(companyID: companyID, request: request,
                                                               isCurrent: { true })
        XCTAssertEqual(result, .success(try Self.transferAnswer()))
        XCTAssertEqual(bodies.value.count, 2)
        XCTAssertEqual(bodies.value[0], bodies.value[1], "the one replay carries the same request id")
        XCTAssertEqual(try Self.jsonObject(bodies.value[0]),
                       try Self.jsonObject(request.encoded()))
        XCTAssertEqual(rejected.value, 0)

        for (status, expected) in [(403, CompanyWorkspaceAdminResult<CompanyOwnershipTransferResponse>.forbidden),
                                   (404, .unavailable), (409, .conflict)] {
            answer(status, Data(#"{"error":"matrix_\#(status)"}"#.utf8))
            let refused = try await client.transferCompanyOwnership(companyID: companyID, request: request,
                                                                    isCurrent: { true })
            XCTAssertEqual(refused, expected, "\(status)")
        }
        let wrong: [(String, Data)] = [
            ("other owner", try Self.data(Self.transferAnswerObject(owner: Self.adminRef))),
            ("older generation", try Self.data(Self.transferAnswerObject(generation: 2))),
            ("foreign company", try Self.data(Self.transferAnswerObject(companyID: Self.companyB))),
            ("same refs", try Self.data(Self.transferAnswerObject(previous: Self.memberRef))),
        ]
        for (name, body) in wrong {
            answer(200, body)
            do {
                _ = try await client.transferCompanyOwnership(companyID: companyID, request: request, isCurrent: { true })
                XCTFail("\(name) must fail")
            } catch {
                XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse, name)
            }
        }
        answer(401, Data(), type: "text/plain")
        let before = AdminURLProtocol.state.requestCount
        do {
            _ = try await client.transferCompanyOwnership(companyID: companyID, request: request, isCurrent: { true })
            XCTFail("A terminal 401 must fail")
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse)
        }
        XCTAssertEqual(AdminURLProtocol.state.requestCount, before + 2, "exactly one refresh")
        XCTAssertEqual(rejected.value, 1)
    }

    /// `companies/{id}/role-change` and `/ownership/transfer` (and the other
    /// administration routes) are fenced off the general company transport.
    @MainActor
    func testGeneralCompanyTransportCannotReachTheAdministrationRoutes() async throws {
        let companyID = try NativeID(Self.companyA)
        AdminURLProtocol.state.handler = { _ in (200, ["Content-Type": "application/json"], Data("{}".utf8)) }
        let client = makeClient()
        let roleBody = try CompanyRoleChangeRequest(requestId: Self.requestID, memberRef: Self.memberRef, role: .admin,
                                                    expectedAuthorityGeneration: 3).encoded()
        let transferBody = try CompanyOwnershipTransferRequest(requestId: Self.requestID,
                                                               targetMemberRef: Self.memberRef,
                                                               expectedAuthorityGeneration: 3).encoded()
        for (suffix, body) in [("role-change", roleBody), ("ownership/transfer", transferBody),
                               ("ownership-transfer", transferBody), ("ownership", transferBody),
                               ("ownership/transfer/now", transferBody), ("policy", roleBody),
                               ("set-avatar", roleBody)] {
            let url = try client.companyURL(companyID, suffix: suffix)
            for wire in [CompanyWire.v1_3, .v1_1, .v1_8] {
                do {
                    _ = try await client.companyData(url: url, method: "POST", body: body, wire: wire)
                    XCTFail("\(suffix) under \(wire.rawValue) must not leave the general transport")
                } catch {}
            }
        }
        do {
            _ = try await client.companyData(url: try client.companyURL(companyID, suffix: "administration"),
                                             method: "GET", body: nil, wire: .v1_3)
            XCTFail("administration must not leave the general transport")
        } catch {}
        XCTAssertEqual(AdminURLProtocol.state.requestCount, 0, "nothing was sent")
    }

    // MARK: - Role change and ownership transfer store

    @MainActor
    private func readyOwnerStore(role: String = "owner") async throws
        -> (CompanyWorkspaceAdminStore, DeferredAdminAPI, NativeID) {
        let a = try NativeID(Self.companyA)
        let api = DeferredAdminAPI()
        let store = CompanyWorkspaceAdminStore()
        store.bind(accountID: "account-1", api: api)
        let read = try XCTUnwrap(store.refresh(companyID: a))
        await api.waitForReads(1)
        try api.answerRead(with: .success(.success(Self.snapshot(role: role, members: Self.ownerRoster()))))
        await read.value
        XCTAssertEqual(store.state(for: Self.companyA)?.members.count, 4)
        return (store, api, a)
    }

    @MainActor
    func testRefreshCarriesTheOwnerAndTheRoster() async throws {
        let (store, _, _) = try await readyOwnerStore()
        let state = try XCTUnwrap(store.state(for: Self.companyA))
        XCTAssertEqual(state.role, .owner)
        XCTAssertEqual(state.ownerMemberRef, Self.ownerRef)
        XCTAssertEqual(state.members, try Self.snapshot(role: "owner", members: Self.ownerRoster()).members)
        XCTAssertEqual(store.memberRole(companyID: Self.companyA, memberRef: Self.ownerRef), .owner)
        XCTAssertEqual(store.memberRole(companyID: Self.companyA, memberRef: Self.adminRef), .admin)
        XCTAssertEqual(store.memberRole(companyID: Self.companyA, memberRef: Self.memberRef), .member)
        XCTAssertNil(store.memberRole(companyID: Self.companyA, memberRef: Self.goneRef), "inactive")
        XCTAssertNil(store.memberRole(companyID: Self.companyA, memberRef: String(repeating: "z", count: 43)))
        XCTAssertNil(store.memberRole(companyID: Self.companyB, memberRef: Self.memberRef))
        // Older callers still build a state without a roster.
        let bare = CompanyWorkspaceAdminState(role: .owner, policy: CompanyWorkspacePolicy(channelCreation: .members),
                                              authorityGeneration: 1)
        XCTAssertEqual(bare.ownerMemberRef, "")
        XCTAssertTrue(bare.members.isEmpty)
        XCTAssertFalse(bare.isManageableTarget(Self.memberRef))
    }

    @MainActor
    func testOwnerPromotesAMemberAndDemotesAnAdmin() async throws {
        let (store, api, a) = try await readyOwnerStore()
        XCTAssertTrue(store.canManageMemberAccess(companyID: Self.companyA, memberRef: Self.memberRef))
        XCTAssertTrue(store.canManageMemberAccess(companyID: Self.companyA, memberRef: Self.adminRef))

        let promote = Task { await store.changeMemberRole(companyID: a, memberRef: Self.memberRef, role: .admin,
                                                          requestID: Self.requestID) }
        await api.waitForRoleWrites(1)
        XCTAssertTrue(store.isMutating(companyID: Self.companyA))
        XCTAssertEqual(api.roleRequests.first?.request,
                       try CompanyRoleChangeRequest(requestId: Self.requestID, memberRef: Self.memberRef, role: .admin,
                                                    expectedAuthorityGeneration: 3))
        try api.answerRole(with: .success(.success(Self.roleAnswer(generation: 4))))
        let promoted = await promote.value
        XCTAssertEqual(promoted, .saved(try Self.roleAnswer(generation: 4)))
        XCTAssertFalse(store.isMutating(companyID: Self.companyA))
        XCTAssertEqual(store.memberRole(companyID: Self.companyA, memberRef: Self.memberRef), .admin)
        XCTAssertEqual(store.state(for: Self.companyA)?.authorityGeneration, 4)
        XCTAssertEqual(store.state(for: Self.companyA)?.role, .owner)
        XCTAssertEqual(store.state(for: Self.companyA)?.ownerMemberRef, Self.ownerRef)
        XCTAssertEqual(api.reads, 1, "a saved change is published without a re-read")

        let demote = Task { await store.changeMemberRole(companyID: a, memberRef: Self.adminRef, role: .member) }
        await api.waitForRoleWrites(2)
        XCTAssertEqual(api.roleRequests[1].request.expectedAuthorityGeneration, 4, "the next write uses the saved one")
        try api.answerRole(1, with: .success(.success(Self.roleAnswer(memberRef: Self.adminRef, role: "member",
                                                                      generation: 5))))
        let demoted = await demote.value
        guard case let .saved(answer) = demoted else { return XCTFail("the demotion must save") }
        XCTAssertEqual(answer.role, .member)
        XCTAssertEqual(store.memberRole(companyID: Self.companyA, memberRef: Self.adminRef), .member)
        XCTAssertEqual(store.memberRole(companyID: Self.companyA, memberRef: Self.memberRef), .admin)
        XCTAssertEqual(store.state(for: Self.companyA)?.authorityGeneration, 5)
        XCTAssertTrue(store.canManageMemberAccess(companyID: Self.companyA, memberRef: Self.adminRef))
        XCTAssertFalse(store.canManageMemberAccess(companyID: Self.companyB, memberRef: Self.memberRef))
        XCTAssertEqual(api.reads, 1)
    }

    @MainActor
    func testInconsistentOwnerInWriteAnswersRequiresNewRoster() async throws {
        for transfer in [false, true] {
            let (store, api, a) = try await readyOwnerStore()
            if transfer {
                let write = Task { await store.transferOwnership(companyID: a, targetMemberRef: Self.memberRef) }
                await api.waitForTransfers(1)
                let answer = try CompanyOwnershipTransferResponse.decode(
                    Self.data(Self.transferAnswerObject(previous: Self.adminRef)))
                try api.answerTransfer(with: .success(.success(answer)))
                let result = await write.value
                XCTAssertEqual(result, .failed)
            } else {
                let write = Task { await store.changeMemberRole(companyID: a, memberRef: Self.memberRef, role: .admin) }
                await api.waitForRoleWrites(1)
                let answer = try CompanyRoleChangeResponse.decode(Self.data(Self.roleAnswerObject(owner: Self.adminRef)))
                try api.answerRole(with: .success(.success(answer)))
                let result = await write.value
                XCTAssertEqual(result, .failed)
            }
            XCTAssertNil(store.state(for: Self.companyA))
            await api.waitForReads(2)
            try api.answerRead(with: .success(.success(Self.snapshot(role: "admin", generation: 5, owner: Self.adminRef,
                                                                     members: Self.ownerRoster(owner: Self.adminRef)))))
            while store.state(for: Self.companyA) == nil { await Task.yield() }
            XCTAssertEqual(store.state(for: Self.companyA)?.ownerMemberRef, Self.adminRef)
            XCTAssertFalse(store.canManageMemberAccess(companyID: Self.companyA, memberRef: Self.memberRef))
            XCTAssertEqual(api.roleRequests.count + api.transferRequests.count, 1)
        }
    }

    @MainActor
    func testEarlierReadCannotUndoRoleSaveAtSameGeneration() async throws {
        let (store, api, a) = try await readyOwnerStore()
        let stale = try XCTUnwrap(store.refresh(companyID: a))
        await api.waitForReads(2)
        let write = Task { await store.changeMemberRole(companyID: a, memberRef: Self.memberRef, role: .admin) }
        await api.waitForRoleWrites(1)
        try api.answerRole(with: .success(.success(Self.roleAnswer(generation: 4))))
        _ = await write.value
        try api.answerRead(with: .success(.success(Self.snapshot(role: "owner", generation: 4,
                                                                 members: Self.ownerRoster()))))
        await stale.value
        XCTAssertEqual(store.memberRole(companyID: Self.companyA, memberRef: Self.memberRef), .admin)
    }

    @MainActor
    func testTransferConfirmationRefusalCannotReinstateOwnerFromOlderSnapshot() async throws {
        let (store, api, a) = try await readyOwnerStore()
        let transfer = Task { await store.transferOwnership(companyID: a, targetMemberRef: Self.memberRef) }
        await api.waitForTransfers(1)
        try api.answerTransfer(with: .success(.success(Self.transferAnswer(generation: 4))))
        _ = await transfer.value
        await api.waitForReads(2)
        try api.answerRead(with: .success(.forbidden))
        while store.state(for: Self.companyA) != nil { await Task.yield() }
        let stale = try XCTUnwrap(store.refresh(companyID: a))
        await api.waitForReads(3)
        try api.answerRead(with: .success(.success(Self.snapshot(role: "owner", generation: 3,
                                                                 members: Self.ownerRoster()))))
        await stale.value
        XCTAssertNil(store.state(for: Self.companyA))
        XCTAssertFalse(store.canManageMemberAccess(companyID: Self.companyA, memberRef: Self.adminRef))
        XCTAssertEqual(api.transferRequests.count, 1)
    }

    @MainActor
    func testCompanySwitchClosesDispatchGateAndIsolatesLateAnswer() async throws {
        let (store, api, a) = try await readyOwnerStore()
        let b = try NativeID(Self.companyB)
        let selection = AdminLockedBox(a)
        let active: NativeDispatchGate = { selection.value == a }
        let change = Task { await store.changeMemberRole(companyID: a, memberRef: Self.memberRef, role: .admin,
                                                         isActive: active) }
        await api.waitForRoleWrites(1)
        XCTAssertTrue(api.roleGates[0]())
        selection.mutate { $0 = b }
        XCTAssertFalse(api.roleGates[0]())
        try api.answerRole(with: .success(.success(Self.roleAnswer())))
        _ = await change.value
        XCTAssertNil(store.state(for: Self.companyB))
        XCTAssertFalse(store.isMutating(companyID: Self.companyA))
        let transfer = await store.transferOwnership(companyID: a, targetMemberRef: Self.memberRef, isActive: active)
        XCTAssertEqual(transfer, .failed)
        XCTAssertTrue(api.transferRequests.isEmpty)
    }

    @MainActor
    func testOwnerTransfersOwnershipAndStaysOnAsAdmin() async throws {
        let (store, api, a) = try await readyOwnerStore()
        let transfer = Task { await store.transferOwnership(companyID: a, targetMemberRef: Self.memberRef,
                                                            requestID: Self.requestID) }
        await api.waitForTransfers(1)
        XCTAssertTrue(store.isMutating(companyID: Self.companyA))
        XCTAssertEqual(api.transferRequests.first?.request,
                       try CompanyOwnershipTransferRequest(requestId: Self.requestID, targetMemberRef: Self.memberRef,
                                                           expectedAuthorityGeneration: 3))
        try api.answerTransfer(with: .success(.success(Self.transferAnswer(generation: 4))))
        let outcome = await transfer.value
        XCTAssertEqual(outcome, .saved(try Self.transferAnswer(generation: 4)))
        XCTAssertFalse(store.isMutating(companyID: Self.companyA))
        let state = try XCTUnwrap(store.state(for: Self.companyA))
        XCTAssertEqual(state.role, .admin, "the previous owner stays on as an admin")
        XCTAssertEqual(state.ownerMemberRef, Self.memberRef)
        XCTAssertEqual(state.authorityGeneration, 4)
        XCTAssertEqual(store.memberRole(companyID: Self.companyA, memberRef: Self.memberRef), .owner)
        XCTAssertEqual(store.memberRole(companyID: Self.companyA, memberRef: Self.ownerRef), .admin)
        XCTAssertEqual(store.memberRole(companyID: Self.companyA, memberRef: Self.adminRef), .admin)
        XCTAssertFalse(store.canManageMemberAccess(companyID: Self.companyA, memberRef: Self.adminRef),
                       "an admin no longer manages roles")
        XCTAssertTrue(store.canManagePolicy(companyID: Self.companyA))

        // The roster is confirmed in the background.
        await api.waitForReads(2)
        try api.answerRead(with: .success(.success(Self.snapshot(role: "admin", generation: 5, owner: Self.memberRef,
                                                                 members: Self.ownerRoster(owner: Self.memberRef)))))
        while store.state(for: Self.companyA)?.authorityGeneration != 5 { await Task.yield() }
        XCTAssertEqual(store.state(for: Self.companyA)?.ownerMemberRef, Self.memberRef)
        XCTAssertEqual(store.state(for: Self.companyA)?.role, .admin)

        // As an admin, nothing more is sent.
        let again = await store.transferOwnership(companyID: a, targetMemberRef: Self.adminRef)
        let role = await store.changeMemberRole(companyID: a, memberRef: Self.adminRef, role: .member)
        XCTAssertEqual(again, .failed)
        XCTAssertEqual(role, .failed)
        XCTAssertEqual(api.transferRequests.count, 1)
        XCTAssertTrue(api.roleRequests.isEmpty)
    }

    @MainActor
    func testOnlyTheOwnerManagesActiveMembersOtherThanThemselves() async throws {
        for role in ["admin", "member"] {
            let (store, api, a) = try await readyOwnerStore(role: role)
            XCTAssertFalse(store.canManageMemberAccess(companyID: Self.companyA, memberRef: Self.memberRef), role)
            XCTAssertEqual(store.memberRole(companyID: Self.companyA, memberRef: Self.memberRef), .member)
            let change = await store.changeMemberRole(companyID: a, memberRef: Self.memberRef, role: .admin)
            let transfer = await store.transferOwnership(companyID: a, targetMemberRef: Self.memberRef)
            XCTAssertEqual(change, .failed, role)
            XCTAssertEqual(transfer, .failed, role)
            XCTAssertTrue(api.roleRequests.isEmpty, role)
            XCTAssertTrue(api.transferRequests.isEmpty, role)
        }

        let (store, api, a) = try await readyOwnerStore()
        // The owner themself, a member on the way out, a stranger and a malformed ref.
        for target in [Self.ownerRef, Self.goneRef, String(repeating: "z", count: 43), "short"] {
            XCTAssertFalse(store.canManageMemberAccess(companyID: Self.companyA, memberRef: target), target)
            let change = await store.changeMemberRole(companyID: a, memberRef: target, role: .admin)
            let transfer = await store.transferOwnership(companyID: a, targetMemberRef: target)
            XCTAssertEqual(change, .failed, target)
            XCTAssertEqual(transfer, .failed, target)
        }
        // Nothing read for B yet: nothing to write against.
        let unread = await store.changeMemberRole(companyID: try NativeID(Self.companyB), memberRef: Self.memberRef,
                                                  role: .admin)
        XCTAssertEqual(unread, .failed)
        XCTAssertFalse(store.canManageMemberAccess(companyID: nil, memberRef: Self.memberRef))
        XCTAssertFalse(store.canManageMemberAccess(companyID: "not-a-company", memberRef: Self.memberRef))
        XCTAssertTrue(api.roleRequests.isEmpty)
        XCTAssertTrue(api.transferRequests.isEmpty)
        XCTAssertFalse(store.isMutating(companyID: Self.companyA))

        store.signOut()
        XCTAssertFalse(store.canManageMemberAccess(companyID: Self.companyA, memberRef: Self.memberRef))
        XCTAssertNil(store.memberRole(companyID: Self.companyA, memberRef: Self.memberRef))
    }

    @MainActor
    func testRoleConflictRefusalAndLostAnswersRereadWithoutReplaying() async throws {
        let (store, api, a) = try await readyOwnerStore()
        // 409: someone else promoted them meanwhile.
        let first = Task { await store.changeMemberRole(companyID: a, memberRef: Self.memberRef, role: .admin) }
        await api.waitForRoleWrites(1)
        try api.answerRole(with: .success(.conflict))
        let conflict = await first.value
        XCTAssertEqual(conflict, .conflict)
        XCTAssertFalse(store.isMutating(companyID: Self.companyA))
        await api.waitForReads(2)
        try api.answerRead(with: .success(.success(Self.snapshot(role: "owner", generation: 6,
                                                                 members: Self.ownerRoster(memberRole: "admin")))))
        while store.state(for: Self.companyA)?.authorityGeneration != 6 { await Task.yield() }
        XCTAssertEqual(store.memberRole(companyID: Self.companyA, memberRef: Self.memberRef), .admin)
        XCTAssertEqual(api.roleRequests.count, 1, "a conflict is never replayed")

        // A lost answer: re-read, never replay.
        let lost = Task { await store.changeMemberRole(companyID: a, memberRef: Self.memberRef, role: .member) }
        await api.waitForRoleWrites(2)
        XCTAssertEqual(api.roleRequests[1].request.expectedAuthorityGeneration, 6, "the next write uses the re-read")
        try api.answerRole(1, with: .failure(NativeDomainClientFailure.transportUnavailable))
        let failed = await lost.value
        XCTAssertEqual(failed, .failed)
        await api.waitForReads(3)
        try api.answerRead(with: .success(.success(Self.snapshot(role: "owner", generation: 7,
                                                                 members: Self.ownerRoster()))))
        while store.state(for: Self.companyA)?.authorityGeneration != 7 { await Task.yield() }
        XCTAssertEqual(store.memberRole(companyID: Self.companyA, memberRef: Self.memberRef), .member,
                       "the lost write had committed")
        XCTAssertEqual(api.roleRequests.count, 2, "a lost answer is never replayed")

        // An answer naming another member is not adopted; the roster is re-read.
        let misnamed = Task { await store.changeMemberRole(companyID: a, memberRef: Self.memberRef, role: .admin) }
        await api.waitForRoleWrites(3)
        try api.answerRole(2, with: .success(.success(Self.roleAnswer(memberRef: Self.adminRef, role: "admin",
                                                                      generation: 8))))
        let misnamedOutcome = await misnamed.value
        XCTAssertEqual(misnamedOutcome, .failed)
        XCTAssertEqual(store.state(for: Self.companyA)?.authorityGeneration, 7)
        await api.waitForReads(4)
        try api.answerRead(with: .success(.success(Self.snapshot(role: "owner", generation: 8,
                                                                 members: Self.ownerRoster()))))
        while store.state(for: Self.companyA)?.authorityGeneration != 8 { await Task.yield() }

        // 404: nothing re-read.
        let off = Task { await store.changeMemberRole(companyID: a, memberRef: Self.memberRef, role: .admin) }
        await api.waitForRoleWrites(4)
        try api.answerRole(3, with: .success(.unavailable))
        let unavailable = await off.value
        XCTAssertEqual(unavailable, .unavailable)
        XCTAssertEqual(api.reads, 4)

        // 403: the viewer was demoted elsewhere; the re-read retires the owner controls.
        let refused = Task { await store.changeMemberRole(companyID: a, memberRef: Self.memberRef, role: .admin) }
        await api.waitForRoleWrites(5)
        try api.answerRole(4, with: .success(.forbidden))
        let forbidden = await refused.value
        XCTAssertEqual(forbidden, .forbidden)
        XCTAssertFalse(store.canManageMemberAccess(companyID: Self.companyA, memberRef: Self.memberRef))
        await api.waitForReads(5)
        try api.answerRead(with: .success(.success(Self.snapshot(role: "admin", generation: 9, owner: Self.adminRef,
                                                                 members: Self.ownerRoster(owner: Self.adminRef)))))
        while store.state(for: Self.companyA)?.authorityGeneration != 9 { await Task.yield() }
        XCTAssertFalse(store.canManageMemberAccess(companyID: Self.companyA, memberRef: Self.memberRef))
        XCTAssertEqual(api.roleRequests.count, 5)
    }

    @MainActor
    func testTransferConflictRefusalAndLostAnswersRereadWithoutReplaying() async throws {
        let (store, api, a) = try await readyOwnerStore()
        for (index, refusal) in [CompanyWorkspaceAdminResult<CompanyOwnershipTransferResponse>.conflict,
                                 .forbidden].enumerated() {
            let move = Task { await store.transferOwnership(companyID: a, targetMemberRef: Self.memberRef) }
            await api.waitForTransfers(index + 1)
            try api.answerTransfer(index, with: .success(refusal))
            let outcome = await move.value
            XCTAssertEqual(outcome, refusal == .conflict ? .conflict : .forbidden)
            XCTAssertFalse(store.isMutating(companyID: Self.companyA))
            await api.waitForReads(index + 2)
            let generation = 4 + index
            try api.answerRead(with: .success(.success(Self.snapshot(role: "owner", generation: generation,
                                                                     members: Self.ownerRoster()))))
            while store.state(for: Self.companyA)?.authorityGeneration != Int64(generation) { await Task.yield() }
            XCTAssertEqual(store.state(for: Self.companyA)?.role, .owner)
            XCTAssertEqual(store.state(for: Self.companyA)?.ownerMemberRef, Self.ownerRef)
        }

        // 404: nothing re-read, nothing moved.
        let off = Task { await store.transferOwnership(companyID: a, targetMemberRef: Self.memberRef) }
        await api.waitForTransfers(3)
        try api.answerTransfer(2, with: .success(.unavailable))
        let unavailable = await off.value
        XCTAssertEqual(unavailable, .unavailable)
        XCTAssertEqual(api.reads, 3)
        XCTAssertEqual(store.state(for: Self.companyA)?.role, .owner)

        // A lost answer: the re-read shows the transfer had committed.
        let lost = Task { await store.transferOwnership(companyID: a, targetMemberRef: Self.memberRef) }
        await api.waitForTransfers(4)
        XCTAssertEqual(api.transferRequests[3].request.expectedAuthorityGeneration, 5)
        try api.answerTransfer(3, with: .failure(NativeDomainClientFailure.transportUnavailable))
        let failed = await lost.value
        XCTAssertEqual(failed, .failed)
        await api.waitForReads(4)
        try api.answerRead(with: .success(.success(Self.snapshot(role: "admin", generation: 6, owner: Self.memberRef,
                                                                 members: Self.ownerRoster(owner: Self.memberRef)))))
        while store.state(for: Self.companyA)?.authorityGeneration != 6 { await Task.yield() }
        XCTAssertEqual(store.state(for: Self.companyA)?.role, .admin)
        XCTAssertEqual(store.state(for: Self.companyA)?.ownerMemberRef, Self.memberRef)
        XCTAssertFalse(store.canManageMemberAccess(companyID: Self.companyA, memberRef: Self.adminRef))
        XCTAssertEqual(api.transferRequests.count, 4, "never replayed")
    }

    @MainActor
    func testAccountOrClientSwitchDropsInFlightRoleAndTransferAnswers() async throws {
        let (store, api, a) = try await readyOwnerStore()
        let change = Task { await store.changeMemberRole(companyID: a, memberRef: Self.memberRef, role: .admin) }
        await api.waitForRoleWrites(1)
        XCTAssertTrue(store.isMutating(companyID: Self.companyA))
        let api2 = DeferredAdminAPI()
        store.bind(accountID: "account-2", api: api2)
        XCTAssertFalse(store.isMutating(companyID: Self.companyA), "the rebind clears the lock")
        XCTAssertFalse(api.roleGates[0](), "the old gate is closed")
        try api.answerRole(with: .success(.success(Self.roleAnswer())))
        let dropped = await change.value
        XCTAssertEqual(dropped, .failed)
        XCTAssertNil(store.state(for: Self.companyA), "a prior account's answer must not land")
        XCTAssertNil(store.memberRole(companyID: Self.companyA, memberRef: Self.memberRef))
        XCTAssertEqual(api.reads, 1)
        XCTAssertEqual(api2.reads, 0, "a dropped answer re-reads nothing")

        // A client swap for the same account mid-transfer is a new scope too.
        let read = try XCTUnwrap(store.refresh(companyID: a))
        await api2.waitForReads(1)
        try api2.answerRead(with: .success(.success(Self.snapshot(role: "owner", members: Self.ownerRoster()))))
        await read.value
        XCTAssertTrue(store.canManageMemberAccess(companyID: Self.companyA, memberRef: Self.memberRef))
        let transfer = Task { await store.transferOwnership(companyID: a, targetMemberRef: Self.memberRef) }
        await api2.waitForTransfers(1)
        store.bind(accountID: "account-2", api: DeferredAdminAPI())
        XCTAssertFalse(api2.transferGates[0]())
        try api2.answerTransfer(with: .success(.success(Self.transferAnswer())))
        let swapped = await transfer.value
        XCTAssertEqual(swapped, .failed)
        XCTAssertNil(store.state(for: Self.companyA))
        XCTAssertTrue(store.mutatingCompanyIDs.isEmpty)
        XCTAssertEqual(api2.reads, 1)
    }

    @MainActor
    func testADoubleTapSendsOneMemberAccessWrite() async throws {
        let (store, api, a) = try await readyOwnerStore()
        let first = Task { await store.changeMemberRole(companyID: a, memberRef: Self.memberRef, role: .admin) }
        await api.waitForRoleWrites(1)
        let second = await store.changeMemberRole(companyID: a, memberRef: Self.memberRef, role: .admin)
        let transfer = await store.transferOwnership(companyID: a, targetMemberRef: Self.memberRef)
        let policy = await store.updateChannelCreationPolicy(companyID: a, policy: .adminsOnly)
        XCTAssertEqual(second, .failed)
        XCTAssertEqual(transfer, .failed)
        XCTAssertEqual(policy, .failed)
        XCTAssertEqual(api.roleRequests.count, 1)
        XCTAssertTrue(api.transferRequests.isEmpty)
        XCTAssertTrue(api.policyRequests.isEmpty)
        try api.answerRole(with: .success(.success(Self.roleAnswer())))
        _ = await first.value

        // A transfer in flight holds every other write for the company.
        let move = Task { await store.transferOwnership(companyID: a, targetMemberRef: Self.memberRef) }
        await api.waitForTransfers(1)
        let blocked = await store.changeMemberRole(companyID: a, memberRef: Self.adminRef, role: .member)
        let twice = await store.transferOwnership(companyID: a, targetMemberRef: Self.adminRef)
        XCTAssertEqual(blocked, .failed)
        XCTAssertEqual(twice, .failed)
        XCTAssertEqual(api.roleRequests.count, 1)
        XCTAssertEqual(api.transferRequests.count, 1)
        try api.answerTransfer(with: .success(.success(Self.transferAnswer(generation: 5))))
        _ = await move.value
        await api.waitForReads(2)
        try api.answerRead(with: .success(.conflict))
    }

    // MARK: - Copy

    func testAllOneHundredSixtyLockedTranslationsAreVerbatim() {
        let expected: [CompanyWorkspaceAdminCopy.Key: [String]] = [
            .logoTitle: ["Company logo", "Logo công ty", "会社ロゴ", "公司徽标", "公司標誌"],
            .logoBody: ["Shown in the workspace switcher, channels, and workspace accent.",
                        "Hiển thị trong trình chuyển không gian, kênh và màu nhấn.",
                        "スペース切替、チャンネル、アクセントカラーに使われます。",
                        "用于空间切换器、频道与工作区强调色。", "用於空間切換器、頻道與工作區強調色。"],
            .chooseLogo: ["Choose logo", "Chọn logo", "ロゴを選ぶ", "选择徽标", "選擇標誌"],
            .replaceLogo: ["Change logo", "Đổi logo", "ロゴを変更", "更换徽标", "更換標誌"],
            .saveLogo: ["Save logo", "Lưu logo", "ロゴを保存", "保存徽标", "儲存標誌"],
            .logoSaved: ["Company logo updated.", "Đã cập nhật logo công ty.", "会社ロゴを更新しました。",
                         "公司徽标已更新。", "公司標誌已更新。"],
            .logoPrepareFailed: ["Couldn't read that photo. Try a different image.",
                                 "Không thể đọc ảnh này. Hãy thử ảnh khác.",
                                 "画像を読み込めませんでした。別の画像をお試しください。",
                                 "无法读取此图片，请换一张重试。", "無法讀取此圖片，請換一張重試。"],
            .logoUploadFailed: ["Couldn't upload the logo. Check your connection and try again.",
                                "Không thể tải logo lên. Kiểm tra kết nối rồi thử lại.",
                                "ロゴをアップロードできませんでした。接続を確認してもう一度お試しください。",
                                "无法上传徽标，请检查网络后重试。", "無法上傳標誌，請檢查網路後重試。"],
            .policyTitle: ["Who can create channels", "Ai có thể tạo kênh", "チャンネルを作成できる人",
                           "谁可以创建频道", "誰可以建立頻道"],
            .policyEveryone: ["Everyone", "Mọi người", "全員", "所有人", "所有人"],
            .policyAdmins: ["Owners & admins", "Chủ sở hữu & quản trị viên", "オーナーと管理者",
                            "所有者和管理员", "擁有者與管理員"],
            .policyHint: ["Applies to new channels only. Existing channels are unchanged.",
                          "Chỉ áp dụng cho kênh mới. Các kênh hiện có không thay đổi.",
                          "新しいチャンネルにのみ適用されます。既存のチャンネルは変わりません。",
                          "仅适用于新频道，现有频道不受影响。", "僅適用於新頻道，現有頻道不受影響。"],
            .policySaved: ["Channel policy updated.", "Đã cập nhật quyền tạo kênh.",
                           "チャンネル作成ルールを更新しました。", "频道创建权限已更新。", "頻道建立權限已更新。"],
            .policyConflict: ["Settings changed elsewhere. We refreshed them — try again.",
                              "Cài đặt vừa thay đổi ở nơi khác. Đã làm mới — hãy thử lại.",
                              "設定が他で変更されました。最新状態を読み込みましたので、もう一度お試しください。",
                              "设置已在其他地方更改。已刷新，请重试。", "設定已在其他位置變更。已重新整理，請再試一次。"],
            .policyForbidden: ["Only company owners and admins can change workspace settings.",
                               "Chỉ chủ sở hữu và quản trị viên mới có thể đổi cài đặt không gian.",
                               "ワークスペース設定を変更できるのはオーナーと管理者のみです。",
                               "仅公司所有者和管理员可更改工作区设置。", "僅公司擁有者與管理員可變更工作區設定。"],
            .policyFailed: ["Couldn't save workspace settings. Check your connection and try again.",
                            "Không thể lưu cài đặt không gian. Kiểm tra kết nối rồi thử lại.",
                            "ワークスペース設定を保存できませんでした。接続を確認してもう一度お試しください。",
                            "无法保存工作区设置，请检查网络后重试。", "無法儲存工作區設定，請檢查網路後重試。"],
            // REQ-TEAMSPACE-ADMIN-ROLES-OWNERSHIP-01, verbatim from the Neon lock.
            .memberAccessTitle: ["Workspace access", "Quyền trong không gian", "ワークスペース権限", "工作区权限",
                                 "工作區權限"],
            .makeAdminAction: ["Make admin", "Đặt làm quản trị viên", "管理者にする", "设为管理员", "設為管理員"],
            .removeAdminAction: ["Remove admin", "Gỡ quyền quản trị", "管理者を解除", "取消管理员", "取消管理員"],
            .transferOwnershipAction: ["Transfer ownership", "Chuyển quyền sở hữu", "オーナー権限を移譲",
                                       "转让所有权", "轉讓所有權"],
            .memberAccessHint: ["Admins can invite members, change workspace settings, and edit role details.",
                                "Quản trị viên có thể mời thành viên, đổi cài đặt không gian và sửa chi tiết vai trò.",
                                "管理者はメンバー招待、ワークスペース設定の変更、役割の詳細編集ができます。",
                                "管理员可以邀请成员、更改工作区设置和编辑角色详情。",
                                "管理員可以邀請成員、變更工作區設定與編輯角色詳情。"],
            .transferConfirmTitle: ["Transfer ownership?", "Chuyển quyền sở hữu?", "オーナー権限を移譲しますか？",
                                    "转让所有权？", "轉讓所有權？"],
            .transferConfirmBody: ["%@ will become the workspace owner, and your role will change to admin.",
                                   "%@ sẽ trở thành chủ sở hữu không gian, còn vai trò của bạn sẽ chuyển thành quản trị viên.",
                                   "%@がワークスペースのオーナーになり、あなたの役割は管理者に変わります。",
                                   "%@将成为工作区所有者，你的角色将变为管理员。",
                                   "%@將成為工作區擁有者，你的角色將變更為管理員。"],
            .transferConfirmAction: ["Transfer ownership", "Chuyển quyền sở hữu", "移譲する", "确认转让", "確認轉讓"],
            .cancelAction: ["Cancel", "Hủy", "キャンセル", "取消", "取消"],
            .rolePromotedNotice: ["Updated role to admin.", "Đã cập nhật vai trò thành quản trị viên.",
                                  "役割を管理者に更新しました。", "已将角色更新为管理员。", "已將角色更新為管理員。"],
            .roleDemotedNotice: ["Updated role to member.", "Đã cập nhật vai trò thành thành viên.",
                                 "役割をメンバーに更新しました。", "已将角色更新为成员。", "已將角色更新為成員。"],
            .ownershipTransferredNotice: ["Ownership transferred. Your role is now admin.",
                                          "Đã chuyển quyền sở hữu. Vai trò của bạn hiện là quản trị viên.",
                                          "オーナー権限を移譲しました。あなたの役割は管理者になりました。",
                                          "所有权已转让，你的角色现为管理员。", "所有權已轉讓，你的角色現為管理員。"],
            .memberRoleConflict: ["Roles changed elsewhere. We refreshed them — try again.",
                                  "Vai trò vừa thay đổi ở nơi khác. Đã làm mới — hãy thử lại.",
                                  "役割が他で変更されました。最新状態を読み込みましたので、もう一度お試しください。",
                                  "角色已在其他地方更改。已刷新，请重试。", "角色已在其他位置變更。已重新整理，請再試一次。"],
            .memberRoleForbidden: ["Only the workspace owner can change admin roles or transfer ownership.",
                                   "Chỉ chủ sở hữu không gian mới có thể đổi quyền quản trị hoặc chuyển quyền sở hữu.",
                                   "管理者ロールの変更やオーナー権限の移譲はオーナーのみ可能です。",
                                   "仅工作区所有者可更改管理员角色或转让所有权。", "僅工作區擁有者可變更管理員角色或轉讓所有權。"],
            .memberRoleFailed: ["Couldn't update that role. Check your connection and try again.",
                                "Không thể cập nhật vai trò. Kiểm tra kết nối rồi thử lại.",
                                "役割を更新できませんでした。接続を確認してもう一度お試しください。",
                                "无法更新角色，请检查网络后重试。", "無法更新角色，請檢查網路後重試。"],
            .transferFailed: ["Couldn't transfer ownership. Check your connection and try again.",
                              "Không thể chuyển quyền sở hữu. Kiểm tra kết nối rồi thử lại.",
                              "オーナー権限を移譲できませんでした。接続を確認してもう一度お試しください。",
                              "无法转让所有权，请检查网络后重试。", "無法轉讓所有權，請檢查網路後重試。"],
        ]
        XCTAssertEqual(CompanyWorkspaceAdminCopy.locales, ["en", "vi", "ja", "zh-Hans", "zh-Hant"])
        XCTAssertEqual(CompanyWorkspaceAdminCopy.Key.allCases.count, 32)
        XCTAssertEqual(Set(expected.keys), Set(CompanyWorkspaceAdminCopy.Key.allCases))
        var checked = 0
        for key in CompanyWorkspaceAdminCopy.Key.allCases {
            XCTAssertEqual(CompanyWorkspaceAdminCopy.tables[key]?.count, 5, "\(key)")
            for (offset, locale) in CompanyWorkspaceAdminCopy.locales.enumerated() {
                XCTAssertEqual(CompanyWorkspaceAdminCopy.text(key, locale: locale), expected[key]?[offset],
                               "\(locale) \(key)")
                checked += 1
            }
        }
        XCTAssertEqual(checked, 160)
    }

    func testCopyLocalesAndPolicyLabels() {
        XCTAssertEqual(CompanyWorkspaceAdminCopy.tableLocale("zh"), "zh-Hans")
        XCTAssertEqual(CompanyWorkspaceAdminCopy.tableLocale("zh-Hant-TW"), "zh-Hant")
        XCTAssertEqual(CompanyWorkspaceAdminCopy.text(.logoTitle, locale: "zh"), "公司徽标")
        XCTAssertEqual(CompanyWorkspaceAdminCopy.text(.logoTitle, locale: "fr"), "Company logo")
        XCTAssertEqual(CompanyWorkspaceAdminCopy.policy(.members, locale: "en"), "Everyone")
        XCTAssertEqual(CompanyWorkspaceAdminCopy.policy(.adminsOnly, locale: "ja"), "オーナーと管理者")
        XCTAssertEqual(CompanyChannelCreationPolicy.allCases.map(\.rawValue), ["members", "admins_only"])
    }

    /// The upload gate's own HARD_BANNED and WATCH lists, read from
    /// `scripts/verify-app-review-bundle.py` so this test never drifts from it.
    private static func reviewTerms() throws -> [String] {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/verify-app-review-bundle.py")
        let source = try String(contentsOf: script, encoding: .utf8)
        var terms: [String] = []
        for name in ["HARD_BANNED", "WATCH"] {
            let start = try XCTUnwrap(source.range(of: "\n\(name) = [")?.upperBound, name)
            let end = try XCTUnwrap(source[start...].range(of: "]")?.lowerBound, name)
            let found = source[start..<end].split(separator: "\"", omittingEmptySubsequences: false).enumerated()
                .filter { $0.offset % 2 == 1 }.map { String($0.element) }
            XCTAssertGreaterThan(found.count, 10, name)
            terms += found
        }
        return terms.map { $0.lowercased() }
    }

    func testCopyAndSourcesCarryNoAppReviewTerms() throws {
        let terms = try Self.reviewTerms()
        var texts: [(String, String)] = []
        for key in CompanyWorkspaceAdminCopy.Key.allCases {
            for locale in CompanyWorkspaceAdminCopy.locales {
                texts.append(("\(locale) \(key)", CompanyWorkspaceAdminCopy.text(key, locale: locale)))
            }
        }
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        for path in ["Sources/AtumNativeAPI/CompanyWorkspaceAdmin.swift",
                     "Sources/AtumNativeAPI/CompanyWorkspaceAdminStore.swift",
                     "Sources/AtumNativeAPI/CompanyWorkspaceAdminCopy.swift",
                     "App/Company/CompanyWorkspaceAdminSettingsSections.swift",
                     "App/Company/CompanyPeopleRolesViews.swift",
                     "Tests/AtumNativeAPI/CompanyWorkspaceAdminTests.swift"] {
            texts.append((path, try String(contentsOf: ios.appendingPathComponent(path), encoding: .utf8)))
        }
        for (name, text) in texts {
            let lowered = text.lowercased()
            for term in terms {
                XCTAssertFalse(lowered.contains(term), "\(name) contains \(term)")
            }
        }
    }
}

/// Holds every call until the test answers it, so answers can land in any order.
@MainActor
private final class DeferredAdminAPI: CompanyWorkspaceAdminAPI {
    typealias ReadResult = CompanyWorkspaceAdminResult<CompanyWorkspaceAdminSnapshot>
    typealias PolicyResult = CompanyWorkspaceAdminResult<CompanyPolicyUpdateResponse>
    typealias AvatarResult = CompanyWorkspaceAdminResult<CompanyAvatarSetResponse>
    typealias RoleResult = CompanyWorkspaceAdminResult<CompanyRoleChangeResponse>
    typealias TransferResult = CompanyWorkspaceAdminResult<CompanyOwnershipTransferResponse>

    private var pendingReads = [(companyID: NativeID, continuation: CheckedContinuation<ReadResult, any Error>?)]()
    private var pendingPolicies = [CheckedContinuation<PolicyResult, any Error>?]()
    private var pendingAvatars = [CheckedContinuation<AvatarResult, any Error>?]()
    private var pendingRoles = [CheckedContinuation<RoleResult, any Error>?]()
    private var pendingTransfers = [CheckedContinuation<TransferResult, any Error>?]()
    private(set) var reads = 0
    private(set) var policyRequests = [(companyID: NativeID, request: CompanyPolicyUpdateRequest)]()
    private(set) var policyGates = [NativeDispatchGate]()
    private(set) var avatarRequests = [(companyID: NativeID, request: CompanyAvatarSetRequest)]()
    private(set) var roleRequests = [(companyID: NativeID, request: CompanyRoleChangeRequest)]()
    private(set) var roleGates = [NativeDispatchGate]()
    private(set) var transferRequests = [(companyID: NativeID, request: CompanyOwnershipTransferRequest)]()
    private(set) var transferGates = [NativeDispatchGate]()

    func companyWorkspaceAdministration(companyID: NativeID, isCurrent: @escaping NativeDispatchGate) async throws
        -> ReadResult {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        return try await withCheckedThrowingContinuation { continuation in
            pendingReads.append((companyID, continuation))
            reads += 1
        }
    }

    func updateCompanyWorkspacePolicy(companyID: NativeID, request: CompanyPolicyUpdateRequest,
                                      isCurrent: @escaping NativeDispatchGate) async throws -> PolicyResult {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        return try await withCheckedThrowingContinuation { continuation in
            pendingPolicies.append(continuation)
            policyGates.append(isCurrent)
            policyRequests.append((companyID, request))
        }
    }

    func setCompanyAvatar(companyID: NativeID, request: CompanyAvatarSetRequest,
                          isCurrent: @escaping NativeDispatchGate) async throws -> AvatarResult {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        return try await withCheckedThrowingContinuation { continuation in
            pendingAvatars.append(continuation)
            avatarRequests.append((companyID, request))
        }
    }

    func changeCompanyMemberRole(companyID: NativeID, request: CompanyRoleChangeRequest,
                                 isCurrent: @escaping NativeDispatchGate) async throws -> RoleResult {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        return try await withCheckedThrowingContinuation { continuation in
            pendingRoles.append(continuation)
            roleGates.append(isCurrent)
            roleRequests.append((companyID, request))
        }
    }

    func transferCompanyOwnership(companyID: NativeID, request: CompanyOwnershipTransferRequest,
                                  isCurrent: @escaping NativeDispatchGate) async throws -> TransferResult {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        return try await withCheckedThrowingContinuation { continuation in
            pendingTransfers.append(continuation)
            transferGates.append(isCurrent)
            transferRequests.append((companyID, request))
        }
    }

    func waitForReads(_ count: Int) async { while reads < count { await Task.yield() } }
    func waitForPolicyWrites(_ count: Int) async { while policyRequests.count < count { await Task.yield() } }
    func waitForAvatarWrites(_ count: Int) async { while avatarRequests.count < count { await Task.yield() } }
    func waitForRoleWrites(_ count: Int) async { while roleRequests.count < count { await Task.yield() } }
    func waitForTransfers(_ count: Int) async { while transferRequests.count < count { await Task.yield() } }

    /// Answers the oldest unanswered read (for `companyID` when given).
    func answerRead(_ companyID: NativeID? = nil, with outcome: Result<ReadResult, any Error>) throws {
        let slot = try XCTUnwrap(pendingReads.indices.first {
            pendingReads[$0].continuation != nil && (companyID == nil || pendingReads[$0].companyID == companyID)
        })
        let continuation = try XCTUnwrap(pendingReads[slot].continuation)
        pendingReads[slot].continuation = nil
        continuation.resume(with: outcome)
    }

    func answerPolicy(_ index: Int = 0, with outcome: Result<PolicyResult, any Error>) throws {
        let continuation = try XCTUnwrap(pendingPolicies[index])
        pendingPolicies[index] = nil
        continuation.resume(with: outcome)
    }

    func answerAvatar(_ index: Int = 0, with outcome: Result<AvatarResult, any Error>) throws {
        let continuation = try XCTUnwrap(pendingAvatars[index])
        pendingAvatars[index] = nil
        continuation.resume(with: outcome)
    }

    func answerRole(_ index: Int = 0, with outcome: Result<RoleResult, any Error>) throws {
        let continuation = try XCTUnwrap(pendingRoles[index])
        pendingRoles[index] = nil
        continuation.resume(with: outcome)
    }

    func answerTransfer(_ index: Int = 0, with outcome: Result<TransferResult, any Error>) throws {
        let continuation = try XCTUnwrap(pendingTransfers[index])
        pendingTransfers[index] = nil
        continuation.resume(with: outcome)
    }
}

private final class AdminURLProtocolState: @unchecked Sendable {
    private let lock = NSLock()
    private var _handler: ((URLRequest) -> (Int, [String: String], Data))?
    private var _requestCount = 0

    var handler: ((URLRequest) -> (Int, [String: String], Data))? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    var requestCount: Int { lock.withLock { _requestCount } }

    func handle(_ request: URLRequest) -> (Int, [String: String], Data) {
        let handler = lock.withLock { () -> ((URLRequest) -> (Int, [String: String], Data))? in
            _requestCount += 1
            return _handler
        }
        return handler?(request) ?? (500, [:], Data())
    }

    func reset() {
        lock.withLock {
            _handler = nil
            _requestCount = 0
        }
    }
}

private final class AdminURLProtocol: URLProtocol {
    static let state = AdminURLProtocolState()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, headers, body) = Self.state.handle(request)
        let url = request.url ?? URL(string: "https://api.atumplatform.com")!
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// What the URL protocol saw, read back on the test's actor.
private final class AdminLockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value

    init(_ value: Value) { _value = value }

    var value: Value { lock.withLock { _value } }

    func mutate(_ change: (inout Value) -> Void) {
        lock.withLock { change(&_value) }
    }
}
