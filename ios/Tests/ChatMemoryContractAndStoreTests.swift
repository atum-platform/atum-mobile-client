import Foundation
import XCTest
@testable import AtumNativeAPI

@available(macOS 14.0, *)
@MainActor
final class ChatMemoryContractAndStoreTests: XCTestCase {
    private nonisolated static let primaryRoom = "!personal1:chat.atumplatform.com"
    private nonisolated static let secondRoom = "!personal2:chat.atumplatform.com"
    private nonisolated static let successorRoom = "!successor1:chat.atumplatform.com"
    private nonisolated static let tombstonedRoom = "!oldroom1:chat.atumplatform.com"
    private nonisolated static let accountA = "acct-owner-a"
    private nonisolated static let accountB = "acct-owner-b"

    override func tearDown() {
        ChatMemoryStubProtocol.state.reset()
        super.tearDown()
    }

    // MARK: - 1. Vendored 51 Golden Fixtures & §12 Privacy Wording Boundary

    func testVendoredMetadataAndAll51GoldenFixtures() throws {
        let dir = try fixtureDirectoryURL()
        let metadataData = try Data(contentsOf: dir.appendingPathComponent("VENDORED.json"))
        let metadata = try XCTUnwrap(
            JSONSerialization.jsonObject(with: metadataData) as? [String: Any]
        )
        XCTAssertEqual(metadata["contract"] as? String, ChatMemoryContract.contract)
        XCTAssertEqual(metadata["sourceCommit"] as? String, "5308de27b6d450bb9efda352bd009010e5681f62")
        XCTAssertEqual(metadata["fixtureCount"] as? Int, 51)
        XCTAssertEqual(metadata["positiveCount"] as? Int, 26)
        XCTAssertEqual(metadata["negativeCount"] as? Int, 25)
        let sourceFiles = try XCTUnwrap(metadata["sourceFiles"] as? [String: String])
        XCTAssertEqual(sourceFiles["packages/protocol/src/chat-memory.ts"]?.count, 64)
        XCTAssertEqual(sourceFiles["packages/protocol/src/chat-memory-fixtures.ts"]?.count, 64)

        let fixturesData = try Data(contentsOf: dir.appendingPathComponent("fixtures.json"))
        let rawCases = try XCTUnwrap(
            JSONSerialization.jsonObject(with: fixturesData) as? [[String: Any]]
        )
        XCTAssertEqual(rawCases.count, 51)

        var acceptCount = 0
        var rejectCount = 0

        for rawCase in rawCases {
            let name = try XCTUnwrap(rawCase["name"] as? String)
            let kind = try XCTUnwrap(rawCase["kind"] as? String)
            let expect = try XCTUnwrap(rawCase["expect"] as? String)
            let note = try XCTUnwrap(rawCase["note"] as? String)
            let inputObj = try XCTUnwrap(rawCase["input"])
            let inputData = try JSONSerialization.data(withJSONObject: inputObj, options: [])

            if name == "put.reject_unsafe_integer_generation" {
                let text = String(decoding: inputData, as: UTF8.self)
                XCTAssertTrue(text.contains("9007199254740992"), "Expected exact 2^53 boundary token")
            }
            if name == "put.reject_float_generation" {
                let text = String(decoding: inputData, as: UTF8.self)
                XCTAssertTrue(text.contains("1.5"), "Expected float token")
            }

            let decoded: Bool
            do {
                switch kind {
                case "list.response":
                    _ = try ChatMemoryContract.decodeListResponse(inputData)
                case "room.response":
                    _ = try ChatMemoryContract.decodeRoom(inputData)
                case "put.request":
                    _ = try ChatMemoryContract.decodeSetRequest(inputData)
                case "get.query":
                    _ = try ChatMemoryContract.decodeGetQuery(inputData)
                case "error.response":
                    _ = try ChatMemoryContract.decodeErrorResponse(inputData)
                default:
                    XCTFail("Unknown fixture kind '\(kind)' in fixture '\(name)'")
                    return
                }
                decoded = true
            } catch {
                decoded = false
            }

            if expect == "accept" {
                acceptCount += 1
                XCTAssertTrue(decoded, "Expected accept for fixture '\(name)' (\(note))")
                let serialized = String(decoding: inputData, as: UTF8.self)
                XCTAssertEqual(
                    ChatMemoryContract.findForbiddenTerms(in: serialized), [],
                    "Positive fixture '\(name)' violated §12 forbidden terms"
                )
            } else {
                rejectCount += 1
                XCTAssertFalse(decoded, "Expected reject for fixture '\(name)' (\(note))")
            }
        }

        XCTAssertEqual(acceptCount, 26)
        XCTAssertEqual(rejectCount, 25)
    }

    func testStrictIntegerAndForbiddenFieldDecodingEdgeCases() {
        let basePut: String = """
        {"v":1,"roomId":"!personal1:chat.atumplatform.com","excluded":true,"expectedGeneration":0,"requestId":"11111111-1111-4111-8111-111111111111"}
        """
        XCTAssertNoThrow(try ChatMemoryContract.decodeSetRequest(Data(basePut.utf8)))

        // Float 1.0, boolean, string, null rejected for integer fields.
        let rejectedPayloads: [String] = [
            """
            {"v":1,"roomId":"!personal1:chat.atumplatform.com","excluded":true,"expectedGeneration":1.0,"requestId":"11111111-1111-4111-8111-111111111111"}
            """,
            """
            {"v":1,"roomId":"!personal1:chat.atumplatform.com","excluded":true,"expectedGeneration":true,"requestId":"11111111-1111-4111-8111-111111111111"}
            """,
            """
            {"v":1,"roomId":"!personal1:chat.atumplatform.com","excluded":true,"expectedGeneration":"0","requestId":"11111111-1111-4111-8111-111111111111"}
            """,
            """
            {"v":1,"roomId":"!personal1:chat.atumplatform.com","excluded":true,"expectedGeneration":0,"requestId":"11111111-1111-4111-8111-111111111111","accessToken":"tok"}
            """,
        ]
        for payload in rejectedPayloads {
            XCTAssertThrowsError(try ChatMemoryContract.decodeSetRequest(Data(payload.utf8)))
        }

        // Null optional fields are rejected (Zod optional != nullable).
        let nullResumedAt = """
        {"roomId":"!personal1:chat.atumplatform.com","eligible":true,"capability":{"enforced":true},"state":"included","generation":1,"enforcement":"confirmed","resumedAtMs":null,"knowledgeBase":"purged"}
        """
        XCTAssertThrowsError(try ChatMemoryContract.decodeRoom(Data(nullResumedAt.utf8)))

        // Canonical room ID rejects non-ASCII, control chars, aliases, overlong localparts.
        XCTAssertTrue(ChatMemoryContract.isCanonicalRoomID("!abc:chat.atumplatform.com"))
        XCTAssertTrue(ChatMemoryContract.isCanonicalRoomID("!a+b&c=d:chat.atumplatform.com:8448"))
        XCTAssertFalse(ChatMemoryContract.isCanonicalRoomID("#alias:chat.atumplatform.com"))
        XCTAssertFalse(ChatMemoryContract.isCanonicalRoomID("!bad space:chat.atumplatform.com"))
        XCTAssertFalse(ChatMemoryContract.isCanonicalRoomID("!café:chat.atumplatform.com"))
        XCTAssertFalse(ChatMemoryContract.isCanonicalRoomID("!" + String(repeating: "a", count: 256) + ":chat.atumplatform.com"))
        XCTAssertFalse(ChatMemoryContract.isCanonicalRoomID("!room:"))
        XCTAssertFalse(ChatMemoryContract.isCanonicalRoomID("!:chat.atumplatform.com"))
    }

    func testPrivacyWordingBoundaryOnAllContractTokens() {
        var tokens: [String] = [
            ChatMemoryContract.contract,
            ChatMemoryContract.endpointPath,
        ]
        tokens += ChatMemoryRoomState.allCases.map(\.rawValue)
        tokens += ChatMemoryEnforcementState.allCases.map(\.rawValue)
        tokens += ChatMemoryKnowledgeBaseState.allCases.map(\.rawValue)
        tokens += ChatMemoryIneligibleReason.allCases.map(\.rawValue)
        tokens += ChatMemoryErrorCode.allCases.map(\.rawValue)
        tokens += ChatMemoryRefusalReason.allCases.map(\.rawValue)
        tokens += [
            ChatMemoryDisplayState.unknown,
            .off,
            .turningOn,
            .on,
            .turningOff,
            .refused(.enforcementUnavailable),
            .ineligible(.noVerifiedBinding),
        ].map(\.wireToken)

        for token in tokens {
            XCTAssertEqual(
                ChatMemoryContract.findForbiddenTerms(in: token), [],
                "Contract token '\(token)' violated §12 forbidden terms"
            )
        }
        for forbidden in ChatMemoryContract.forbiddenCopyTerms {
            XCTAssertTrue(
                ChatMemoryContract.findForbiddenTerms(in: "Chat is \(forbidden) now").contains(forbidden)
            )
            let snake = forbidden.replacingOccurrences(of: " ", with: "_")
            XCTAssertTrue(
                ChatMemoryContract.findForbiddenTerms(in: "code_\(snake)_mode").contains(forbidden)
            )
        }
    }

    // MARK: - 2. ChatMemoryClient HTTP Transport Tests

    func testClientListFetchAndPutHappyPathsAndQueryEncoding() async throws {
        let specialRoom = "!a+b&c=d:chat.atumplatform.com"
        let requestID = "11111111-1111-4111-8111-111111111111"

        ChatMemoryStubProtocol.state.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token-1")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            XCTAssertFalse(request.httpShouldHandleCookies)
            XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
            XCTAssertEqual(request.url?.scheme, "https")
            XCTAssertEqual(request.url?.host, "api.atumplatform.com")
            XCTAssertEqual(request.url?.path, "/api/matrix/v1/chat-memory")

            if request.httpMethod == "GET", request.url?.query == nil {
                return .json("""
                {"v":1,"revision":5,"rooms":[{"roomId":"\(Self.primaryRoom)","eligible":true,"capability":{"enforced":true},"state":"excluded","generation":1,"enforcement":"confirmed","knowledgeBase":"purged"}]}
                """)
            }
            if request.httpMethod == "GET", let query = request.url?.query {
                // Verify strict percent encoding of special characters so `&`, `=`, `+` never split params.
                XCTAssertFalse(query.contains("+"))
                XCTAssertFalse(query.contains("&"))
                let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
                XCTAssertEqual(components?.queryItems?.count, 1)
                XCTAssertEqual(components?.queryItems?.first?.name, "roomId")
                XCTAssertEqual(components?.queryItems?.first?.value, specialRoom)
                return .json("""
                {"roomId":"\(specialRoom)","eligible":true,"capability":{"enforced":true},"state":"included","generation":0,"enforcement":"confirmed","knowledgeBase":"none"}
                """)
            }
            if request.httpMethod == "PUT" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                let body = Self.extractBody(from: request)
                let decoded = try ChatMemoryContract.decodeSetRequest(body)
                XCTAssertEqual(decoded.v, 1)
                XCTAssertEqual(decoded.roomId, Self.primaryRoom)
                XCTAssertTrue(decoded.excluded)
                XCTAssertEqual(decoded.expectedGeneration, 0)
                XCTAssertEqual(decoded.requestId, requestID)
                return .json("""
                {"roomId":"\(Self.primaryRoom)","eligible":true,"capability":{"enforced":true},"state":"excluded","generation":1,"enforcement":"applying","knowledgeBase":"reconciling"}
                """)
            }
            XCTFail("Unexpected request: \(request)")
            return .status(500)
        }

        let client = ChatMemoryClient(
            testAuthorization: { _ in "token-1" },
            protocolClasses: [ChatMemoryStubProtocol.self]
        )

        let list = try await client.listRooms()
        XCTAssertEqual(list.v, 1)
        XCTAssertEqual(list.revision, 5)
        XCTAssertEqual(list.rooms.count, 1)
        XCTAssertEqual(list.rooms[0].roomId, Self.primaryRoom)

        let single = try await client.fetchRoom(roomID: specialRoom)
        XCTAssertEqual(single.roomId, specialRoom)
        XCTAssertEqual(single.generation, 0)

        let putReq = try ChatMemorySetRequest(
            roomId: Self.primaryRoom,
            excluded: true,
            expectedGeneration: 0,
            requestId: requestID
        )
        let putRoom = try await client.setRoomMemory(putReq)
        XCTAssertEqual(putRoom.state, .excluded)
        XCTAssertEqual(putRoom.enforcement, .applying)
        XCTAssertEqual(putRoom.generation, 1)
    }

    func testClientRejectsInvalidRoomIDBeforeNetwork() async {
        ChatMemoryStubProtocol.state.handler = { _ in
            XCTFail("Must not hit network for non-canonical room alias")
            return .status(500)
        }
        let client = ChatMemoryClient(
            testAuthorization: { _ in "token-1" },
            protocolClasses: [ChatMemoryStubProtocol.self]
        )
        do {
            _ = try await client.fetchRoom(roomID: "#alias:chat.atumplatform.com")
            XCTFail("Expected invalidRequest")
        } catch let failure as ChatMemoryFailure {
            XCTAssertEqual(failure, .invalidRequest)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(ChatMemoryStubProtocol.state.requestCount, 0)
    }

    func testClientRejectsMismatchedResponseRoomIDAsUnknown() async {
        ChatMemoryStubProtocol.state.handler = { _ in
            .json("""
            {"roomId":"\(Self.secondRoom)","eligible":true,"capability":{"enforced":true},"state":"excluded","generation":1,"enforcement":"confirmed","knowledgeBase":"purged"}
            """)
        }
        let client = ChatMemoryClient(
            testAuthorization: { _ in "token-1" },
            protocolClasses: [ChatMemoryStubProtocol.self]
        )
        do {
            _ = try await client.fetchRoom(roomID: Self.primaryRoom)
            XCTFail("Expected unknown on mismatched roomId")
        } catch let failure as ChatMemoryFailure {
            XCTAssertEqual(failure, .unknown)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testClientErrorEnvelopes400_403_409_422_503_5xxAndTimeout() async throws {
        let putReq = try ChatMemorySetRequest(
            roomId: Self.primaryRoom,
            excluded: false,
            expectedGeneration: 1,
            requestId: "22222222-2222-4222-8222-222222222222"
        )
        let client = ChatMemoryClient(
            testAuthorization: { _ in "token-1" },
            protocolClasses: [ChatMemoryStubProtocol.self]
        )

        // 400 invalid
        ChatMemoryStubProtocol.state.handler = { _ in
            .json(#"{"error":"invalid","message":"bad field"}"#, status: 400)
        }
        await assertChatMemoryFailure(.invalidRequest) { try await client.setRoomMemory(putReq) }

        // 403 not_owner_room
        ChatMemoryStubProtocol.state.handler = { _ in
            .json(#"{"error":"not_owner_room"}"#, status: 403)
        }
        await assertChatMemoryFailure(.notOwnerRoom) { try await client.setRoomMemory(putReq) }

        // 409 generation_conflict carrying authoritative Room
        let expectedConflictRoom = try makeRoom(
            roomId: Self.primaryRoom, state: .excluded, generation: 2, enforcement: .confirmed, knowledgeBase: .purged
        )
        ChatMemoryStubProtocol.state.handler = { _ in
            .json("""
            {"error":"generation_conflict","room":{"roomId":"\(Self.primaryRoom)","eligible":true,"capability":{"enforced":true},"state":"excluded","generation":2,"enforcement":"confirmed","knowledgeBase":"purged"}}
            """, status: 409)
        }
        await assertChatMemoryFailure(.generationConflict(room: expectedConflictRoom)) {
            try await client.setRoomMemory(putReq)
        }

        // 409 enforcement_unavailable
        ChatMemoryStubProtocol.state.handler = { _ in
            .json(#"{"error":"enforcement_unavailable"}"#, status: 409)
        }
        await assertChatMemoryFailure(.enforcementUnavailable) { try await client.setRoomMemory(putReq) }

        // 422 ineligible
        ChatMemoryStubProtocol.state.handler = { _ in
            .json(#"{"error":"ineligible","reason":"company_cos_room"}"#, status: 422)
        }
        await assertChatMemoryFailure(.ineligible(reason: .companyCosRoom, room: nil)) {
            try await client.setRoomMemory(putReq)
        }

        // 503 JSON unavailable -> .unavailable
        ChatMemoryStubProtocol.state.handler = { _ in
            .json(#"{"error":"unavailable"}"#, status: 503)
        }
        await assertChatMemoryFailure(.unavailable) { try await client.setRoomMemory(putReq) }

        // 503 proxy HTML -> .unavailable (not invalidResponse / not did-not-apply)
        ChatMemoryStubProtocol.state.handler = { _ in
            .raw(Data("<html>503</html>".utf8), status: 503, contentType: "text/html")
        }
        await assertChatMemoryFailure(.unavailable) { try await client.setRoomMemory(putReq) }

        // 502 / 500 -> .unknown
        ChatMemoryStubProtocol.state.handler = { _ in
            .raw(Data("<html>502</html>".utf8), status: 502, contentType: "text/html")
        }
        await assertChatMemoryFailure(.unknown) { try await client.setRoomMemory(putReq) }

        // Network timeout -> .unknown
        ChatMemoryStubProtocol.state.handler = { _ in
            .error(URLError(.timedOut))
        }
        await assertChatMemoryFailure(.unknown) { try await client.setRoomMemory(putReq) }

        // Redirect 302 -> refused -> .unknown
        ChatMemoryStubProtocol.state.handler = { _ in
            .redirect(location: "https://example.invalid/redirect")
        }
        await assertChatMemoryFailure(.unknown) { try await client.fetchRoom(roomID: Self.primaryRoom) }
    }

    func testClientSingleFlight401RefreshAndTerminalRejection() async throws {
        var refreshCalls = 0
        var authFailures = 0

        ChatMemoryStubProtocol.state.handler = { request in
            let auth = request.value(forHTTPHeaderField: "Authorization")
            if auth == "Bearer expired-token" {
                return .json(#"{"error":"unauthorized"}"#, status: 401)
            }
            XCTAssertEqual(auth, "Bearer fresh-token")
            return .json(#"{"v":1,"revision":1,"rooms":[]}"#, status: 200)
        }

        let client = ChatMemoryClient(
            testAuthorization: { forceRefresh in
                if forceRefresh {
                    refreshCalls += 1
                    return "fresh-token"
                }
                return "expired-token"
            },
            protocolClasses: [ChatMemoryStubProtocol.self],
            onAuthenticationFailure: { _ in authFailures += 1 }
        )

        let list = try await client.listRooms()
        XCTAssertEqual(list.revision, 1)
        XCTAssertEqual(refreshCalls, 1)
        XCTAssertEqual(authFailures, 0)
        XCTAssertEqual(ChatMemoryStubProtocol.state.requestCount, 2)

        // Terminal 401 after refresh -> reports failure and throws .unauthorized.
        ChatMemoryStubProtocol.state.reset()
        ChatMemoryStubProtocol.state.handler = { _ in
            .json(#"{"error":"unauthorized"}"#, status: 401)
        }
        await assertChatMemoryFailure(.unauthorized) { try await client.listRooms() }
        XCTAssertEqual(refreshCalls, 2)
        XCTAssertEqual(authFailures, 1)
    }

    func testClientDispatchGateAbortsBeforeSendAndBefore401Retry() async {
        var current = false
        ChatMemoryStubProtocol.state.handler = { _ in
            XCTFail("Stale dispatch gate must block request before URLSession start")
            return .status(200)
        }
        let client = ChatMemoryClient(
            testAuthorization: { _ in "token-1" },
            protocolClasses: [ChatMemoryStubProtocol.self]
        )
        await assertChatMemoryFailure(.cancelled) {
            try await client.listRooms(isCurrent: { current })
        }
        XCTAssertEqual(ChatMemoryStubProtocol.state.requestCount, 0)

        // Now allow first attempt (gets 401), then flip gate to false during refresh -> retry MUST NOT fire!
        current = true
        ChatMemoryStubProtocol.state.handler = { _ in
            .json(#"{"error":"unauthorized"}"#, status: 401)
        }
        let gatedClient = ChatMemoryClient(
            testAuthorization: { forceRefresh in
                if forceRefresh {
                    current = false
                    return "token-2"
                }
                return "token-1"
            },
            protocolClasses: [ChatMemoryStubProtocol.self]
        )
        await assertChatMemoryFailure(.cancelled) {
            try await gatedClient.listRooms(isCurrent: { current })
        }
        XCTAssertEqual(ChatMemoryStubProtocol.state.requestCount, 1)
    }

    // MARK: - 3. ChatMemoryStore Display States & Badge Rule

    func testStoreAll7DisplayStatesAndStrict4PartBadgeRule() async throws {
        let mock = MockChatMemoryClient()
        let store = ChatMemoryStore(client: mock)
        store.beginAccountScope(Self.accountA)

        // 1. Unknown before any fetch
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .unknown)
        XCTAssertFalse(store.showsProtectedBadge(for: Self.primaryRoom))

        // 2. Off (absent row, gen 0)
        mock.nextFetchRoom = { _ in
            try self.makeRoom(roomId: Self.primaryRoom, state: .included, generation: 0, enforcement: .confirmed, knowledgeBase: .none)
        }
        _ = await store.refreshRoom(roomID: Self.primaryRoom)
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .off)
        XCTAssertFalse(store.showsProtectedBadge(for: Self.primaryRoom))

        // 3. Turning on (excluded + applying) -> badge MUST be false!
        mock.nextFetchRoom = { _ in
            try self.makeRoom(roomId: Self.primaryRoom, state: .excluded, generation: 1, enforcement: .applying, knowledgeBase: .reconciling)
        }
        _ = await store.refreshRoom(roomID: Self.primaryRoom)
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .turningOn)
        XCTAssertFalse(store.showsProtectedBadge(for: Self.primaryRoom))

        // 4. On (eligible && excluded && confirmed && capability.enforced) -> badge TRUE!
        mock.nextFetchRoom = { _ in
            try self.makeRoom(roomId: Self.primaryRoom, state: .excluded, generation: 1, enforcement: .confirmed, knowledgeBase: .purged)
        }
        _ = await store.refreshRoom(roomID: Self.primaryRoom)
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .on)
        XCTAssertTrue(store.showsProtectedBadge(for: Self.primaryRoom))

        // 5. Turning off (resuming = phase 1 of OFF) -> badge REMOVED IMMEDIATELY!
        mock.nextFetchRoom = { _ in
            try self.makeRoom(roomId: Self.primaryRoom, state: .resuming, generation: 2, enforcement: .confirmed, knowledgeBase: .purged)
        }
        _ = await store.refreshRoom(roomID: Self.primaryRoom)
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .turningOff)
        XCTAssertFalse(store.showsProtectedBadge(for: Self.primaryRoom))

        // 6. Refused (excluded + capability.enforced == false) -> badge FALSE!
        mock.nextFetchRoom = { _ in
            try self.makeRoom(
                roomId: Self.primaryRoom, capabilityEnforced: false, state: .excluded,
                generation: 3, enforcement: .confirmed, knowledgeBase: .purged
            )
        }
        _ = await store.refreshRoom(roomID: Self.primaryRoom)
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .refused(.enforcementUnavailable))
        XCTAssertFalse(store.showsProtectedBadge(for: Self.primaryRoom))

        // 7. Ineligible (tombstoned excluded room) -> badge FALSE!
        mock.nextFetchRoom = { _ in
            try self.makeRoom(
                roomId: Self.tombstonedRoom, eligible: false, ineligibleReason: .roomTombstoned,
                capabilityEnforced: false, state: .excluded, generation: 4, enforcement: .confirmed, knowledgeBase: .purged
            )
        }
        _ = await store.refreshRoom(roomID: Self.tombstonedRoom)
        XCTAssertEqual(store.displayState(for: Self.tombstonedRoom), .ineligible(.roomTombstoned))
        XCTAssertFalse(store.showsProtectedBadge(for: Self.tombstonedRoom))

        // Timeout / 5xx on refresh -> transitions back to .unknown (NEVER "did not apply") and drops badge!
        mock.nextFetchRoom = { _ in
            try self.makeRoom(roomId: Self.primaryRoom, state: .excluded, generation: 5, enforcement: .confirmed, knowledgeBase: .purged)
        }
        _ = await store.refreshRoom(roomID: Self.primaryRoom)
        XCTAssertTrue(store.showsProtectedBadge(for: Self.primaryRoom))

        mock.nextFetchRoom = { _ in throw ChatMemoryFailure.unavailable }
        _ = await store.refreshRoom(roomID: Self.primaryRoom)
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .unknown)
        XCTAssertFalse(store.showsProtectedBadge(for: Self.primaryRoom))
    }

    // MARK: - 4. Toggle Lifecycle: Composer Hold, T6.1 Conflict, T6.2 Idempotent Replay

    func testToggleHoldsComposerPerRoomAndDropsBadgeImmediatelyOnOff() async throws {
        let mock = MockChatMemoryClient()
        let store = ChatMemoryStore(client: mock)
        store.beginAccountScope(Self.accountA)

        // Seed Room A as ON (gen 1) and Room B as ON (gen 1)
        mock.nextListRooms = {
            try ChatMemoryListResponse(revision: 2, rooms: [
                self.makeRoom(roomId: Self.primaryRoom, state: .excluded, generation: 1, enforcement: .confirmed, knowledgeBase: .purged),
                self.makeRoom(roomId: Self.secondRoom, state: .excluded, generation: 1, enforcement: .confirmed, knowledgeBase: .purged),
            ])
        }
        _ = await store.refreshAll()
        XCTAssertTrue(store.showsProtectedBadge(for: Self.primaryRoom))
        XCTAssertTrue(store.showsProtectedBadge(for: Self.secondRoom))

        // Suspend OFF PUT for Room A so we can observe in-flight invariants!
        var resumePut: CheckedContinuation<ChatMemoryRoom, any Error>?
        mock.nextSetRoomMemory = { _ in
            try await withCheckedThrowingContinuation { cont in
                resumePut = cont
            }
        }

        let toggleTask = Task {
            await store.setMemoryExcluded(roomID: Self.primaryRoom, excluded: false)
        }
        await Task.yield()

        // While OFF is in flight on Room A:
        // - Composer is held for Room A, NOT Room B (T6.11 independence)
        // - Badge is dropped IMMEDIATELY for Room A, stays on Room B
        // - Display state is .turningOff for Room A
        XCTAssertTrue(store.isComposerHeld(roomID: Self.primaryRoom))
        XCTAssertFalse(store.isComposerHeld(roomID: Self.secondRoom))
        XCTAssertFalse(store.showsProtectedBadge(for: Self.primaryRoom))
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .turningOff)
        XCTAssertTrue(store.showsProtectedBadge(for: Self.secondRoom))

        // Attempting a protected send while toggle is in flight holds immediately without hitting network.
        let decisionWhileToggling = await store.authorizeProtectedSend(roomID: Self.primaryRoom, intendedGeneration: 1)
        XCTAssertEqual(decisionWhileToggling, .hold(.toggleInFlight))
        XCTAssertEqual(mock.fetchRoomCalls.count, 0)

        let resumedRoom = try makeRoom(
            roomId: Self.primaryRoom, state: .included, generation: 3, enforcement: .confirmed,
            resumedAtMs: 1797159600000, knowledgeBase: .purged
        )
        resumePut?.resume(returning: resumedRoom)

        let outcome = await toggleTask.value
        XCTAssertEqual(outcome, .applied(room: resumedRoom))
        XCTAssertFalse(store.isComposerHeld(roomID: Self.primaryRoom))
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .off)
        XCTAssertFalse(store.showsProtectedBadge(for: Self.primaryRoom))
    }

    func testT6_1DelayedOffHits409GenerationConflictAndKeepsAuthoritativeExcludedRoom() async throws {
        let mock = MockChatMemoryClient()
        let store = ChatMemoryStore(client: mock)
        store.beginAccountScope(Self.accountA)

        // Device A last knew generation 1 (excluded)
        mock.nextFetchRoom = { _ in
            try self.makeRoom(roomId: Self.primaryRoom, state: .excluded, generation: 1, enforcement: .confirmed, knowledgeBase: .purged)
        }
        _ = await store.refreshRoom(roomID: Self.primaryRoom)

        // Device B toggled OFF then ON -> server is now at generation 4 (excluded, confirmed)
        let authoritativeServerRoom = try makeRoom(
            roomId: Self.primaryRoom, state: .excluded, generation: 4, enforcement: .confirmed, knowledgeBase: .purged
        )
        mock.nextSetRoomMemory = { req in
            XCTAssertFalse(req.excluded)
            XCTAssertEqual(req.expectedGeneration, 1)
            throw ChatMemoryFailure.generationConflict(room: authoritativeServerRoom)
        }

        let outcome = await store.setMemoryExcluded(roomID: Self.primaryRoom, excluded: false)
        XCTAssertEqual(outcome, .conflict(authoritativeRoom: authoritativeServerRoom))
        XCTAssertEqual(mock.setRoomMemoryCalls.count, 1, "Must not silently retry/overwrite on 409 conflict")
        XCTAssertEqual(store.roomSnapshot(for: Self.primaryRoom), authoritativeServerRoom)
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .on)
        XCTAssertTrue(store.showsProtectedBadge(for: Self.primaryRoom))
        XCTAssertNil(store.pendingReplay(for: Self.primaryRoom))
    }

    func testT6_2LostPutReplyBecomesUnknownAndReplaysWithExactSameRequestId() async throws {
        let mock = MockChatMemoryClient()
        let generatedIDs = [
            "11111111-1111-4111-8111-111111111111",
            "22222222-2222-4222-8222-222222222222",
        ]
        var nextIDIndex = 0
        let store = ChatMemoryStore(client: mock, requestIDGenerator: {
            defer { nextIDIndex += 1 }
            return generatedIDs[nextIDIndex]
        })
        store.beginAccountScope(Self.accountA)

        mock.nextFetchRoom = { _ in
            try self.makeRoom(roomId: Self.primaryRoom, state: .excluded, generation: 1, enforcement: .confirmed, knowledgeBase: .purged)
        }
        _ = await store.refreshRoom(roomID: Self.primaryRoom)
        XCTAssertTrue(store.showsProtectedBadge(for: Self.primaryRoom))

        // Attempt 1: OFF commits on server, reply is lost (timeout / .unknown)
        mock.nextSetRoomMemory = { _ in throw ChatMemoryFailure.unknown }
        let firstOutcome = await store.setMemoryExcluded(roomID: Self.primaryRoom, excluded: false)
        guard case let .unknown(pendingReplay) = firstOutcome else {
            return XCTFail("Expected .unknown outcome on lost reply, got \(firstOutcome)")
        }
        XCTAssertEqual(pendingReplay.requestId, generatedIDs[0])
        XCTAssertEqual(pendingReplay.expectedGeneration, 1)
        XCTAssertFalse(pendingReplay.excluded)
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .unknown)
        XCTAssertFalse(store.showsProtectedBadge(for: Self.primaryRoom))
        XCTAssertEqual(store.pendingReplay(for: Self.primaryRoom), pendingReplay)

        // Attempt 2: Replay sends the EXACT SAME requestId and expectedGeneration (never allocates a second UUID!)
        let storedServerOutcome = try makeRoom(
            roomId: Self.primaryRoom, state: .included, generation: 3, enforcement: .confirmed,
            resumedAtMs: 1797159600000, knowledgeBase: .purged
        )
        mock.nextSetRoomMemory = { req in
            XCTAssertEqual(req.requestId, generatedIDs[0])
            XCTAssertEqual(req.expectedGeneration, 1)
            XCTAssertFalse(req.excluded)
            return storedServerOutcome
        }
        let replayOutcome = await store.replayPendingToggle(roomID: Self.primaryRoom)
        XCTAssertEqual(replayOutcome, .applied(room: storedServerOutcome))
        XCTAssertEqual(nextIDIndex, 1, "Must reuse retained requestId, never generate a new one on replay")
        XCTAssertNil(store.pendingReplay(for: Self.primaryRoom))
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .off)

        // Also verify re-invoking setMemoryExcluded directly after a lost ON reply reuses the same requestId.
        mock.nextSetRoomMemory = { _ in throw ChatMemoryFailure.unavailable }
        let lostOnOutcome = await store.setMemoryExcluded(roomID: Self.primaryRoom, excluded: true)
        guard case let .unknown(pendingOn) = lostOnOutcome else {
            return XCTFail("Expected .unknown outcome on lost ON reply")
        }
        XCTAssertEqual(pendingOn.requestId, generatedIDs[1])
        XCTAssertEqual(pendingOn.expectedGeneration, 3)

        let confirmedOn = try makeRoom(
            roomId: Self.primaryRoom, state: .excluded, generation: 4, enforcement: .confirmed, knowledgeBase: .purged
        )
        mock.nextSetRoomMemory = { req in
            XCTAssertEqual(req.requestId, generatedIDs[1])
            XCTAssertEqual(req.expectedGeneration, 3)
            XCTAssertTrue(req.excluded)
            return confirmedOn
        }
        let directRetryOutcome = await store.setMemoryExcluded(roomID: Self.primaryRoom, excluded: true)
        XCTAssertEqual(directRetryOutcome, .applied(room: confirmedOn))
        XCTAssertEqual(nextIDIndex, 2)
        XCTAssertNil(store.pendingReplay(for: Self.primaryRoom))
        XCTAssertTrue(store.showsProtectedBadge(for: Self.primaryRoom))
    }

    func testToggle409EnforcementUnavailableAnd422Ineligible() async throws {
        let mock = MockChatMemoryClient()
        let store = ChatMemoryStore(client: mock)
        store.beginAccountScope(Self.accountA)

        // T6.6 mixed rollout: Room B has capability.enforced == false, ON returns 409 enforcement_unavailable
        mock.nextFetchRoom = { _ in
            try self.makeRoom(
                roomId: Self.secondRoom, capabilityEnforced: false, state: .included,
                generation: 0, enforcement: .confirmed, knowledgeBase: .none
            )
        }
        _ = await store.refreshRoom(roomID: Self.secondRoom)

        mock.nextSetRoomMemory = { _ in throw ChatMemoryFailure.enforcementUnavailable }
        let refused = await store.setMemoryExcluded(roomID: Self.secondRoom, excluded: true)
        XCTAssertEqual(refused, .refused(.enforcementUnavailable))
        XCTAssertEqual(store.displayState(for: Self.secondRoom), .refused(.enforcementUnavailable))
        XCTAssertFalse(store.showsProtectedBadge(for: Self.secondRoom))

        // 422 ineligible
        mock.nextSetRoomMemory = { _ in throw ChatMemoryFailure.ineligible(reason: .companyCosRoom, room: nil) }
        let ineligible = await store.setMemoryExcluded(roomID: Self.secondRoom, excluded: true, expectedGeneration: 0)
        XCTAssertEqual(ineligible, .ineligible(reason: .companyCosRoom, room: nil))
        XCTAssertEqual(store.displayState(for: Self.secondRoom), .ineligible(.companyCosRoom))
    }

    // MARK: - 5. T6.3 Out-of-Order Replies

    func testT6_3OutOfOrderRepliesEndOnHighestGeneration() async throws {
        let mock = MockChatMemoryClient()
        let store = ChatMemoryStore(client: mock)
        store.beginAccountScope(Self.accountA)

        var cont1: CheckedContinuation<ChatMemoryRoom, any Error>?
        var cont2: CheckedContinuation<ChatMemoryRoom, any Error>?
        var callIndex = 0
        mock.nextFetchRoom = { _ in
            callIndex += 1
            let currentCall = callIndex
            return try await withCheckedThrowingContinuation { cont in
                if currentCall == 1 { cont1 = cont } else { cont2 = cont }
            }
        }

        let t1 = Task { await store.refreshRoom(roomID: Self.primaryRoom) }
        await Task.yield()
        let t2 = Task { await store.refreshRoom(roomID: Self.primaryRoom) }
        await Task.yield()

        // Newer response (gen 3, included) arrives FIRST
        let newerRoom = try makeRoom(
            roomId: Self.primaryRoom, state: .included, generation: 3, enforcement: .confirmed,
            resumedAtMs: 1797159600000, knowledgeBase: .purged
        )
        cont2?.resume(returning: newerRoom)
        _ = await t2.value
        XCTAssertEqual(store.roomSnapshot(for: Self.primaryRoom)?.generation, 3)
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .off)

        // Older response (gen 1, excluded) arrives LATE -> MUST be discarded!
        let olderRoom = try makeRoom(
            roomId: Self.primaryRoom, state: .excluded, generation: 1, enforcement: .confirmed, knowledgeBase: .purged
        )
        cont1?.resume(returning: olderRoom)
        _ = await t1.value
        XCTAssertEqual(store.roomSnapshot(for: Self.primaryRoom)?.generation, 3)
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .off)
        XCTAssertFalse(store.showsProtectedBadge(for: Self.primaryRoom))
    }

    // MARK: - 6. §9.2 Send Authority Gate (T6.4, T6.5, T6.6, T6.10, T6.13 + All 6 Invariants)

    func testSendAuthorityAllAllowAndFailureBranches() async throws {
        let mock = MockChatMemoryClient()
        let store = ChatMemoryStore(client: mock)
        store.beginAccountScope(Self.accountA)

        let confirmedGen1 = try makeRoom(
            roomId: Self.primaryRoom, state: .excluded, generation: 1, enforcement: .confirmed, knowledgeBase: .purged
        )

        // Seed display cache with confirmed gen 1 so badge is ON
        mock.nextFetchRoom = { _ in confirmedGen1 }
        _ = await store.refreshRoom(roomID: Self.primaryRoom)
        XCTAssertTrue(store.showsProtectedBadge(for: Self.primaryRoom))
        XCTAssertEqual(mock.fetchRoomCalls.count, 1)

        // Happy path: fresh single-room GET ALWAYS runs (even right after refresh) and allows when all 6 invariants hold!
        mock.nextFetchRoom = { _ in confirmedGen1 }
        let allow = await store.authorizeProtectedSend(roomID: Self.primaryRoom, intendedGeneration: 1)
        XCTAssertEqual(allow, .allow(room: confirmedGen1))
        XCTAssertEqual(mock.fetchRoomCalls.count, 2, "Send authority MUST perform a fresh single-room GET")

        // T6.4 variant: newer generation (gen 4) that is AGAIN excluded+confirmed+enforced MUST HOLD!
        let newerExcludedGen4 = try makeRoom(
            roomId: Self.primaryRoom, state: .excluded, generation: 4, enforcement: .confirmed, knowledgeBase: .purged
        )
        mock.nextFetchRoom = { _ in newerExcludedGen4 }
        let holdNewerGen = await store.authorizeProtectedSend(roomID: Self.primaryRoom, intendedGeneration: 1)
        XCTAssertEqual(holdNewerGen, .hold(.generationChanged(expected: 1, actual: 4)))
        XCTAssertEqual(store.roomSnapshot(for: Self.primaryRoom)?.generation, 4, "Display cache must update from fresh GET")

        // T6.5: Display cache shows protected badge (gen 4), B turns OFF -> fresh GET sees resuming -> HOLD & drop badge!
        XCTAssertTrue(store.showsProtectedBadge(for: Self.primaryRoom))
        let resumingGen5 = try makeRoom(
            roomId: Self.primaryRoom, state: .resuming, generation: 5, enforcement: .confirmed, knowledgeBase: .purged
        )
        mock.nextFetchRoom = { _ in resumingGen5 }
        let holdResuming = await store.authorizeProtectedSend(roomID: Self.primaryRoom, intendedGeneration: 4)
        XCTAssertEqual(holdResuming, .hold(.resuming))
        XCTAssertFalse(store.showsProtectedBadge(for: Self.primaryRoom))
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .turningOff)

        // T6.4 / T6.5: Fresh GET sees included -> HOLD & display cache becomes .off
        let includedGen6 = try makeRoom(
            roomId: Self.primaryRoom, state: .included, generation: 6, enforcement: .confirmed,
            resumedAtMs: 1797159600000, knowledgeBase: .purged
        )
        mock.nextFetchRoom = { _ in includedGen6 }
        let holdIncluded = await store.authorizeProtectedSend(roomID: Self.primaryRoom, intendedGeneration: 4)
        XCTAssertEqual(holdIncluded, .hold(.included))
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .off)

        // Applying (not yet confirmed) -> HOLD
        let applyingGen7 = try makeRoom(
            roomId: Self.primaryRoom, state: .excluded, generation: 7, enforcement: .applying, knowledgeBase: .reconciling
        )
        mock.nextFetchRoom = { _ in applyingGen7 }
        let holdApplying = await store.authorizeProtectedSend(roomID: Self.primaryRoom, intendedGeneration: 7)
        XCTAssertEqual(holdApplying, .hold(.applying))
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .turningOn)

        // T6.6: Runtime replaced under excluded room -> capability drops while SQL stays excluded -> HOLD & remove badge!
        let capLostGen7 = try makeRoom(
            roomId: Self.primaryRoom, capabilityEnforced: false, state: .excluded,
            generation: 7, enforcement: .confirmed, knowledgeBase: .purged
        )
        mock.nextFetchRoom = { _ in capLostGen7 }
        let holdCapLost = await store.authorizeProtectedSend(roomID: Self.primaryRoom, intendedGeneration: 7)
        XCTAssertEqual(holdCapLost, .hold(.capabilityLost))
        XCTAssertFalse(store.showsProtectedBadge(for: Self.primaryRoom))
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .refused(.enforcementUnavailable))

        // Ineligible -> HOLD
        let tombstoned = try makeRoom(
            roomId: Self.tombstonedRoom, eligible: false, ineligibleReason: .roomTombstoned,
            capabilityEnforced: false, state: .excluded, generation: 8, enforcement: .confirmed, knowledgeBase: .purged
        )
        mock.nextFetchRoom = { _ in tombstoned }
        let holdIneligible = await store.authorizeProtectedSend(roomID: Self.tombstonedRoom, intendedGeneration: 8)
        XCTAssertEqual(holdIneligible, .hold(.ineligible(.roomTombstoned)))

        // Generation 0 is never a valid intendedGeneration -> HOLD without hitting network
        let callsBeforeZero = mock.fetchRoomCalls.count
        let holdZeroGen = await store.authorizeProtectedSend(roomID: Self.primaryRoom, intendedGeneration: 0)
        XCTAssertEqual(holdZeroGen, .hold(.invalidIntendedGeneration))
        XCTAssertEqual(mock.fetchRoomCalls.count, callsBeforeZero)

        // Non-canonical room alias -> HOLD without hitting network
        let holdAlias = await store.authorizeProtectedSend(roomID: "#general:chat.atumplatform.com", intendedGeneration: 1)
        XCTAssertEqual(holdAlias, .hold(.invalidRoomID))
        XCTAssertEqual(mock.fetchRoomCalls.count, callsBeforeZero)

        // Network failure during fresh GET -> HOLD (.unavailable / .unknown) & display becomes .unknown
        mock.nextFetchRoom = { _ in throw ChatMemoryFailure.unavailable }
        let holdUnavailable = await store.authorizeProtectedSend(roomID: Self.primaryRoom, intendedGeneration: 7)
        XCTAssertEqual(holdUnavailable, .hold(.unavailable))
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .unknown)
    }

    func testLateSendReadCannotOverrideCapabilityLossOrUnknownOff() async throws {
        let mock = MockChatMemoryClient()
        let store = ChatMemoryStore(client: mock)
        store.beginAccountScope(Self.accountA)
        let protected = try makeRoom(roomId: Self.primaryRoom, state: .excluded, generation: 1,
                                     enforcement: .confirmed, knowledgeBase: .purged)
        let lost = try makeRoom(roomId: Self.primaryRoom, capabilityEnforced: false, state: .excluded,
                                generation: 1, enforcement: .confirmed, knowledgeBase: .purged)
        mock.nextFetchRoom = { _ in protected }
        await store.refreshRoom(roomID: Self.primaryRoom)

        // The newer read completes while the older send GET is suspended.
        mock.nextFetchRoom = { _ in lost }
        mock.nextFetchRoomWithGate = { roomID, _ in
            await store.refreshRoom(roomID: roomID)
            return protected
        }
        let stale = await store.authorizeProtectedSend(roomID: Self.primaryRoom, intendedGeneration: 1)
        guard case .hold = stale else { return XCTFail("Superseded GET released a protected send") }
        XCTAssertTrue(store.requiresProtectedSendAuthorization(roomID: Self.primaryRoom))
        XCTAssertFalse(store.showsProtectedBadge(for: Self.primaryRoom))

        mock.nextFetchRoom = { _ in protected }
        await store.refreshRoom(roomID: Self.primaryRoom)
        mock.nextSetRoomMemory = { _ in throw ChatMemoryFailure.unavailable }
        mock.nextFetchRoomWithGate = { roomID, _ in
            await store.setMemoryExcluded(roomID: roomID, excluded: false)
            return protected
        }
        let delayed = await store.authorizeProtectedSend(roomID: Self.primaryRoom, intendedGeneration: 1)
        guard case .hold = delayed else { return XCTFail("GET predating an ambiguous OFF released a send") }
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .unknown)
        XCTAssertTrue(store.requiresProtectedSendAuthorization(roomID: Self.primaryRoom))
    }

    func testRefreshCannotConsumeLostOnReplayOrRestoreStaleCapability() async throws {
        let mock = MockChatMemoryClient()
        let store = ChatMemoryStore(client: mock)
        store.beginAccountScope(Self.accountA)
        mock.nextSetRoomMemory = { _ in throw ChatMemoryFailure.unknown }
        let result = await store.setMemoryExcluded(roomID: Self.primaryRoom, excluded: true, expectedGeneration: 0)
        guard case let .unknown(pending) = result else { return XCTFail("Missing replay") }
        XCTAssertTrue(store.requiresProtectedSendAuthorization(roomID: Self.primaryRoom))

        let lost = try makeRoom(roomId: Self.primaryRoom, capabilityEnforced: false, state: .excluded,
                                generation: 1, enforcement: .confirmed, knowledgeBase: .purged)
        mock.nextFetchRoom = { _ in lost }
        await store.refreshRoom(roomID: Self.primaryRoom)
        XCTAssertEqual(store.pendingReplay(for: Self.primaryRoom), pending)
        let original = try makeRoom(roomId: Self.primaryRoom, state: .excluded, generation: 1,
                                    enforcement: .confirmed, knowledgeBase: .purged)
        mock.nextSetRoomMemory = { _ in original }
        let replay = await store.replayPendingToggle(roomID: Self.primaryRoom)
        XCTAssertEqual(replay, .applied(room: original))
        XCTAssertEqual(mock.setRoomMemoryCalls, [mock.setRoomMemoryCalls[0], mock.setRoomMemoryCalls[0]])
        XCTAssertEqual(store.roomSnapshot(for: Self.primaryRoom), lost)
        XCTAssertFalse(store.showsProtectedBadge(for: Self.primaryRoom))
    }

    func testHigherListRevisionWinsSameGenerationEvenWhenRequestedFirst() async throws {
        let mock = MockChatMemoryClient()
        let store = ChatMemoryStore(client: mock)
        store.beginAccountScope(Self.accountA)
        let protected = try makeRoom(roomId: Self.primaryRoom, state: .excluded, generation: 1,
                                     enforcement: .confirmed, knowledgeBase: .purged)
        let lost = try makeRoom(roomId: Self.primaryRoom, capabilityEnforced: false, state: .excluded,
                                generation: 1, enforcement: .confirmed, knowledgeBase: .purged)
        mock.nextListRooms = {
            mock.nextListRooms = { try ChatMemoryListResponse(revision: 1, rooms: [protected]) }
            await store.refreshAll()
            return try ChatMemoryListResponse(revision: 2, rooms: [lost])
        }
        await store.refreshAll()
        XCTAssertEqual(store.lastListRevision, 2)
        XCTAssertEqual(store.roomSnapshot(for: Self.primaryRoom), lost)
        XCTAssertFalse(store.showsProtectedBadge(for: Self.primaryRoom))
    }

    func testT6_13ReplayedPutResponseNeverAuthorizesSend() async throws {
        let mock = MockChatMemoryClient()
        let store = ChatMemoryStore(client: mock)
        store.beginAccountScope(Self.accountA)

        // Initial room at gen 0
        mock.nextFetchRoom = { _ in
            try self.makeRoom(roomId: Self.primaryRoom, state: .included, generation: 0, enforcement: .confirmed, knowledgeBase: .none)
        }
        _ = await store.refreshRoom(roomID: Self.primaryRoom)

        // Replayed PUT response shows excluded + confirmed at gen 1 (from an earlier requestId)
        let replayedPutRoom = try makeRoom(
            roomId: Self.primaryRoom, state: .excluded, generation: 1, enforcement: .confirmed, knowledgeBase: .purged
        )
        mock.nextSetRoomMemory = { _ in replayedPutRoom }
        let putOutcome = await store.setMemoryExcluded(roomID: Self.primaryRoom, excluded: true)
        XCTAssertEqual(putOutcome, .applied(room: replayedPutRoom))

        // Meanwhile the room has actually resumed to gen 3 included on the server.
        // Send authority MUST hit fresh single-room GET and HOLD — never trust the replayed PUT!
        let liveServerRoom = try makeRoom(
            roomId: Self.primaryRoom, state: .included, generation: 3, enforcement: .confirmed,
            resumedAtMs: 1797159600000, knowledgeBase: .purged
        )
        mock.nextFetchRoom = { _ in liveServerRoom }
        let decision = await store.authorizeProtectedSend(roomID: Self.primaryRoom, intendedGeneration: 1)
        XCTAssertEqual(decision, .hold(.included))
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .off)
        XCTAssertFalse(store.showsProtectedBadge(for: Self.primaryRoom))
    }

    func testT6_10SuccessorRoomNeverInheritsExcludedState() async throws {
        let mock = MockChatMemoryClient()
        let store = ChatMemoryStore(client: mock)
        store.beginAccountScope(Self.accountA)

        let excludedPredecessor = try makeRoom(
            roomId: Self.primaryRoom, state: .excluded, generation: 1, enforcement: .confirmed, knowledgeBase: .purged
        )
        mock.nextFetchRoom = { _ in excludedPredecessor }
        _ = await store.refreshRoom(roomID: Self.primaryRoom)

        XCTAssertTrue(store.showsProtectedBadge(for: Self.primaryRoom))
        // Successor room has no entry, no badge, unknown state.
        XCTAssertNil(store.roomSnapshot(for: Self.successorRoom))
        XCTAssertFalse(store.showsProtectedBadge(for: Self.successorRoom))
        XCTAssertEqual(store.displayState(for: Self.successorRoom), .unknown)

        // Even if server erroneously returns predecessor's room when querying successor -> fail closed (.unknown / .hold(.unknown))!
        mock.nextFetchRoom = { _ in excludedPredecessor }
        let decision = await store.authorizeProtectedSend(roomID: Self.successorRoom, intendedGeneration: 1)
        XCTAssertEqual(decision, .hold(.unknown))
        XCTAssertFalse(store.showsProtectedBadge(for: Self.successorRoom))
    }

    // MARK: - 7. Account Switch Full Wipe & Epoch Fencing

    func testAccountSwitchWipesStateAndFencesLateResponses() async throws {
        let mock = MockChatMemoryClient()
        let store = ChatMemoryStore(client: mock)
        store.beginAccountScope(Self.accountA)

        // Populate Account A with an excluded room
        let accountARoom = try makeRoom(
            roomId: Self.primaryRoom, state: .excluded, generation: 2, enforcement: .confirmed, knowledgeBase: .purged
        )
        mock.nextFetchRoom = { _ in accountARoom }
        _ = await store.refreshRoom(roomID: Self.primaryRoom)
        XCTAssertTrue(store.showsProtectedBadge(for: Self.primaryRoom))

        // Start a send-authority GET under Account A and suspend it
        var capturedGate: NativeDispatchGate?
        var resumeFetch: CheckedContinuation<ChatMemoryRoom, any Error>?
        mock.nextFetchRoomWithGate = { _, gate in
            capturedGate = gate
            return try await withCheckedThrowingContinuation { cont in
                resumeFetch = cont
            }
        }

        let pendingSendTask = Task {
            await store.authorizeProtectedSend(roomID: Self.primaryRoom, intendedGeneration: 2)
        }
        await Task.yield()

        XCTAssertEqual(capturedGate?(), true)

        // Switch to Account B while Account A's request is in flight!
        store.beginAccountScope(Self.accountB)

        // Full wipe + dispatch gate immediately invalidated!
        XCTAssertEqual(store.activeAccountID, Self.accountB)
        XCTAssertNil(store.roomSnapshot(for: Self.primaryRoom))
        XCTAssertEqual(store.displayState(for: Self.primaryRoom), .unknown)
        XCTAssertFalse(store.showsProtectedBadge(for: Self.primaryRoom))
        XCTAssertEqual(capturedGate?(), false)

        // Account A's delayed response arrives now -> MUST hold with .accountChanged AND MUST NOT populate Account B!
        resumeFetch?.resume(returning: accountARoom)
        let decision = await pendingSendTask.value
        XCTAssertEqual(decision, .hold(.accountChanged))
        XCTAssertNil(store.roomSnapshot(for: Self.primaryRoom))
        XCTAssertFalse(store.showsProtectedBadge(for: Self.primaryRoom))

        // Sign-out / withdrawal wipes Account B cleanly too
        store.clearAccountScope()
        XCTAssertNil(store.activeAccountID)
        let signedOutDecision = await store.authorizeProtectedSend(roomID: Self.primaryRoom, intendedGeneration: 2)
        XCTAssertEqual(signedOutDecision, .hold(.accountChanged))
    }

    // MARK: - Helpers

    private func fixtureDirectoryURL() throws -> URL {
        guard let url = Bundle.module.url(forResource: "chat-memory-v1", withExtension: nil, subdirectory: "Fixtures")
            ?? Bundle.module.url(forResource: "chat-memory-v1", withExtension: nil) else {
            throw NSError(domain: "ChatMemoryTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Missing Fixtures/chat-memory-v1 in test bundle"
            ])
        }
        return url
    }

    private func makeRoom(roomId: String,
                          eligible: Bool = true,
                          ineligibleReason: ChatMemoryIneligibleReason? = nil,
                          capabilityEnforced: Bool = true,
                          state: ChatMemoryRoomState,
                          generation: Int64,
                          enforcement: ChatMemoryEnforcementState,
                          resumedAtMs: Int64? = nil,
                          knowledgeBase: ChatMemoryKnowledgeBaseState) throws -> ChatMemoryRoom {
        try ChatMemoryRoom(
            roomId: roomId,
            eligible: eligible,
            ineligibleReason: ineligibleReason,
            capability: ChatMemoryCapability(enforced: capabilityEnforced),
            state: state,
            generation: generation,
            enforcement: enforcement,
            resumedAtMs: resumedAtMs,
            knowledgeBase: knowledgeBase
        )
    }

    private func assertChatMemoryFailure<T>(
        _ expected: ChatMemoryFailure,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ operation: () async throws -> T
    ) async {
        do {
            _ = try await operation()
            XCTFail("Expected \(expected), succeeded instead", file: file, line: line)
        } catch let actual as ChatMemoryFailure {
            XCTAssertEqual(actual, expected, file: file, line: line)
        } catch {
            XCTFail("Expected \(expected), got \(error)", file: file, line: line)
        }
    }

    private nonisolated static func extractBody(from request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            result.append(buffer, count: count)
        }
        return result
    }
}

// MARK: - Test Doubles

@MainActor
private final class MockChatMemoryClient: ChatMemoryClientProtocol {
    var listRoomsCallCount = 0
    var fetchRoomCalls: [String] = []
    var setRoomMemoryCalls: [ChatMemorySetRequest] = []

    var nextListRooms: (@MainActor () async throws -> ChatMemoryListResponse)?
    var nextFetchRoom: (@MainActor (String) async throws -> ChatMemoryRoom)?
    var nextFetchRoomWithGate: (@MainActor (String, @escaping NativeDispatchGate) async throws -> ChatMemoryRoom)?
    var nextSetRoomMemory: (@MainActor (ChatMemorySetRequest) async throws -> ChatMemoryRoom)?

    func listRooms(isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryListResponse {
        listRoomsCallCount += 1
        guard isCurrent() else { throw ChatMemoryFailure.cancelled }
        guard let nextListRooms else { throw ChatMemoryFailure.unknown }
        return try await nextListRooms()
    }

    func fetchRoom(roomID: String, isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryRoom {
        fetchRoomCalls.append(roomID)
        guard isCurrent() else { throw ChatMemoryFailure.cancelled }
        if let nextFetchRoomWithGate {
            let handler = nextFetchRoomWithGate
            self.nextFetchRoomWithGate = nil
            return try await handler(roomID, isCurrent)
        }
        guard let nextFetchRoom else { throw ChatMemoryFailure.unknown }
        return try await nextFetchRoom(roomID)
    }

    func setRoomMemory(_ request: ChatMemorySetRequest,
                       isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryRoom {
        setRoomMemoryCalls.append(request)
        guard isCurrent() else { throw ChatMemoryFailure.cancelled }
        guard let nextSetRoomMemory else { throw ChatMemoryFailure.unknown }
        return try await nextSetRoomMemory(request)
    }
}

private enum ChatMemoryStubReply: Sendable {
    case response(status: Int, contentType: String, body: Data)
    case redirect(location: String)
    case error(any Error)

    static func json(_ text: String, status: Int = 200) -> Self {
        .response(status: status, contentType: "application/json", body: Data(text.utf8))
    }

    static func raw(_ data: Data, status: Int, contentType: String) -> Self {
        .response(status: status, contentType: contentType, body: data)
    }

    static func status(_ code: Int) -> Self {
        .response(status: code, contentType: "application/json", body: Data())
    }
}

private final class ChatMemoryStubState: @unchecked Sendable {
    private let lock = NSLock()
    private var _handler: (@Sendable (URLRequest) throws -> ChatMemoryStubReply)?
    private var _requestCount = 0

    var handler: (@Sendable (URLRequest) throws -> ChatMemoryStubReply)? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    var requestCount: Int {
        lock.withLock { _requestCount }
    }

    func recordAndHandle(_ request: URLRequest) throws -> ChatMemoryStubReply {
        let currentHandler: (@Sendable (URLRequest) throws -> ChatMemoryStubReply)? = lock.withLock {
            _requestCount += 1
            return _handler
        }
        guard let currentHandler else {
            return .status(500)
        }
        return try currentHandler(request)
    }

    func reset() {
        lock.withLock {
            _handler = nil
            _requestCount = 0
        }
    }
}

private final class ChatMemoryStubProtocol: URLProtocol {
    static let state = ChatMemoryStubState()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let reply = try Self.state.recordAndHandle(request)
            switch reply {
            case let .error(error):
                client?.urlProtocol(self, didFailWithError: error)
            case let .redirect(location):
                let url = request.url ?? ChatMemoryContract.endpointURL
                let redirectResponse = HTTPURLResponse(
                    url: url,
                    statusCode: 302,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Location": location]
                )!
                let targetRequest = URLRequest(url: URL(string: location)!)
                client?.urlProtocol(self, wasRedirectedTo: targetRequest, redirectResponse: redirectResponse)
            case let .response(status, contentType, body):
                let url = request.url ?? ChatMemoryContract.endpointURL
                let headers = [
                    "Content-Type": contentType,
                    "Content-Length": String(body.count),
                ]
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: headers
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                if !body.isEmpty {
                    client?.urlProtocol(self, didLoad: body)
                }
                client?.urlProtocolDidFinishLoading(self)
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
