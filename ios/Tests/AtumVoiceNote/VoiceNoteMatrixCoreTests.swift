import AtumChat
@testable import AtumVoiceNote
import CryptoKit
import Foundation
import XCTest

@MainActor
final class VoiceNoteMatrixCoreTests: XCTestCase {
    private let owner = "@owner:test"
    private let assistant = "@assistant:test"

    // MARK: - N+1 Elimination (50 Joined Rooms)

    func testFiftyJoinedRoomsAvoidsNPlusOneStateStormViaLocalFilter() async throws {
        let target = "!target:test"
        let olderSameAssistant = "!older-same:test"

        var joined: Set<String> = [target, olderSameAssistant]
        var localHints: [String: VoiceNoteAssistantRoomVerifier.LocalRoomHint] = [:]

        // 40 non-assistant rooms (human DMs, groups, Team Space channels)
        for index in 0..<40 {
            let id = "!non-assistant-\(index):test"
            joined.insert(id)
            localHints[id] = VoiceNoteAssistantRoomVerifier.localHint(
                roomType: index.isMultiple(of: 2) ? nil : "io.atum.company.channel",
                hasCreateState: true,
                memberStateKeys: [owner, "@human-\(index):test"],
                owner: owner,
                assistant: assistant
            )
        }

        // 8 rooms belonging to OTHER assistants (io.atum.assistant, but different member)
        for index in 0..<8 {
            let id = "!other-assistant-\(index):test"
            joined.insert(id)
            localHints[id] = VoiceNoteAssistantRoomVerifier.localHint(
                roomType: "io.atum.assistant",
                hasCreateState: true,
                memberStateKeys: [owner, "@other-assistant-\(index):test"],
                owner: owner,
                assistant: assistant
            )
        }

        // 1 older room for the SAME assistant -> must still be checked!
        localHints[olderSameAssistant] = VoiceNoteAssistantRoomVerifier.localHint(
            roomType: "io.atum.assistant",
            hasCreateState: true,
            memberStateKeys: [owner, assistant],
            owner: owner,
            assistant: assistant
        )

        XCTAssertEqual(joined.count, 50)

        let tracker = StateFetchTracker()
        let targetState = try assistantStateJSON(roomID: target, role: "main", at: 20, encrypted: true)
        let olderState = try assistantStateJSON(roomID: olderSameAssistant, role: "main", at: 10, encrypted: true)
        let cache = VoiceNoteAssistantRoomVerifier.Cache()
        let scope = VoiceNoteAssistantRoomVerifier.CacheScope(
            sessionID: 1, sessionEpoch: 1, accountUserID: owner, roomPublication: 1
        )

        let encrypted = try await VoiceNoteAssistantRoomVerifier.verify(
            targetRoomID: target,
            owner: owner,
            assistantID: assistant,
            currentScope: { scope },
            localCachedEncryption: { true },
            cache: cache,
            isTargetStillJoinedWithTwoMembers: { true },
            fetchJoinedRooms: { joined },
            inspectLocalRoom: { localHints[$0] ?? .unknown },
            fetchRoomState: { roomID, _ in
                await tracker.record(roomID)
                if roomID == target { return targetState }
                if roomID == olderSameAssistant { return olderState }
                XCTFail("Unexpected remote /state fetch for locally-excluded room \(roomID)")
                return nil
            }
        )

        XCTAssertTrue(encrypted)
        let fetched = await tracker.fetchedRoomIDs
        XCTAssertEqual(Set(fetched), [target, olderSameAssistant])
        XCTAssertEqual(fetched.count, 2, "Must issue 2 /state calls (target + 1 matching assistant room), never 50")
    }

    // MARK: - Bounded Concurrency (Limit = 4)

    func testUnknownRoomsRespectBoundedConcurrencyLimitOfFour() async throws {
        let target = "!target:test"
        var joined: Set<String> = [target]
        for index in 0..<16 {
            joined.insert("!unsynced-\(String(format: "%02d", index)):test")
        }

        let targetState = try assistantStateJSON(roomID: target, role: "main", at: 100, encrypted: true)
        let nonAssistantState = try JSONSerialization.data(withJSONObject: [
            ["type": "m.room.create", "state_key": "", "content": [:], "sender": owner],
            ["type": "m.room.member", "state_key": owner, "content": ["membership": "join"], "sender": owner]
        ])
        let tracker = StateFetchTracker(artificialDelayNanoseconds: 15_000_000)
        let scope = VoiceNoteAssistantRoomVerifier.CacheScope(
            sessionID: 1, sessionEpoch: 1, accountUserID: owner, roomPublication: 1
        )

        let encrypted = try await VoiceNoteAssistantRoomVerifier.verify(
            targetRoomID: target,
            owner: owner,
            assistantID: assistant,
            currentScope: { scope },
            localCachedEncryption: { true },
            cache: nil,
            isTargetStillJoinedWithTwoMembers: { true },
            fetchJoinedRooms: { joined },
            inspectLocalRoom: { _ in .unknown },
            fetchRoomState: { roomID, isTarget in
                await tracker.begin(roomID)
                try await Task.sleep(nanoseconds: tracker.delay)
                await tracker.finishSync()
                return isTarget ? targetState : nonAssistantState
            }
        )

        XCTAssertTrue(encrypted)
        let stats = await tracker.snapshot()
        XCTAssertEqual(stats.fetched.count, 17, "Target + all 16 unsynced rooms must be checked")
        XCTAssertLessThanOrEqual(
            stats.maxConcurrent,
            VoiceNoteAssistantRoomVerifier.maxConcurrentStateFetches,
            "Remote /state fetches must never exceed concurrency 4"
        )
        XCTAssertGreaterThan(stats.maxConcurrent, 1, "Candidate fetches should run concurrently up to the cap")
    }

    func testSupersededTargetFailsFastWithoutScanningCandidates() async throws {
        let target = "!superseded:test"
        var joined: Set<String> = [target]
        for index in 0..<20 { joined.insert("!unknown-\(index):test") }

        let targetState = try assistantStateJSON(roomID: target, role: "earlier", main: "!newer:test", at: 5, encrypted: true)
        let tracker = StateFetchTracker()
        let scope = VoiceNoteAssistantRoomVerifier.CacheScope(
            sessionID: 1, sessionEpoch: 1, accountUserID: owner, roomPublication: 1
        )

        do {
            _ = try await VoiceNoteAssistantRoomVerifier.verify(
                targetRoomID: target,
                owner: owner,
                assistantID: assistant,
                currentScope: { scope },
                localCachedEncryption: { true },
                cache: nil,
                isTargetStillJoinedWithTwoMembers: { true },
                fetchJoinedRooms: { joined },
                inspectLocalRoom: { _ in .unknown },
                fetchRoomState: { roomID, isTarget in
                    await tracker.record(roomID)
                    guard isTarget else {
                        XCTFail("Superseded target must fail fast without querying candidates")
                        return nil
                    }
                    return targetState
                }
            )
            XCTFail("Expected superseded room to throw .unavailable")
        } catch VoiceNoteMatrixCoreError.unavailable {}

        let fetched = await tracker.fetchedRoomIDs
        XCTAssertEqual(fetched, [target])
    }

    // MARK: - Session-Scoped Cache & Strict Invalidation

    func testCacheHitsWithinScopeAndInvalidatesOnSessionAccountRoomListE2EEFailureAndTTL() async throws {
        var target = "!target:test"
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let cache = VoiceNoteAssistantRoomVerifier.Cache(ttl: 30, now: { now })

        var scope = VoiceNoteAssistantRoomVerifier.CacheScope(
            sessionID: 10, sessionEpoch: 1, accountUserID: owner, roomPublication: 1
        )
        var localEncryption: Bool? = true
        var serverEncrypted = true
        var targetSuperseded = false
        var joinedRoomCalls = 0
        let tracker = StateFetchTracker()

        func runVerify(bypassCache: Bool = false) async throws -> Bool {
            let currentEncrypted = serverEncrypted
            let targetState = try assistantStateJSON(
                roomID: target, role: targetSuperseded ? "earlier" : "main",
                main: targetSuperseded ? "!newer:test" : target, at: 10, encrypted: currentEncrypted
            )
            return try await VoiceNoteAssistantRoomVerifier.verify(
                targetRoomID: target,
                owner: owner,
                assistantID: assistant,
                currentScope: { scope },
                localCachedEncryption: { localEncryption },
                bypassCache: bypassCache,
                cache: cache,
                isTargetStillJoinedWithTwoMembers: { true },
                fetchJoinedRooms: {
                    joinedRoomCalls += 1
                    return [target]
                },
                inspectLocalRoom: { _ in .excluded },
                fetchRoomState: { roomID, _ in
                    await tracker.record(roomID)
                    return targetState
                }
            )
        }

        // 1. Cold verify hits network once.
        let r1 = try await runVerify()
        XCTAssertTrue(r1)
        XCTAssertEqual(joinedRoomCalls, 1)

        // 2. Warm hit within same scope & matching encryption -> 0 network calls.
        now.addTimeInterval(5)
        let r2 = try await runVerify()
        XCTAssertTrue(r2)
        XCTAssertEqual(joinedRoomCalls, 1, "Warm cache hit must avoid /joined_rooms and /state")

        // 3. Room-list mutation (roomPublication bump) invalidates cache immediately.
        scope = .init(sessionID: 10, sessionEpoch: 1, accountUserID: owner, roomPublication: 2)
        let r3 = try await runVerify()
        XCTAssertTrue(r3)
        XCTAssertEqual(joinedRoomCalls, 2)

        // 4. Session epoch bump invalidates cache immediately.
        scope = .init(sessionID: 10, sessionEpoch: 2, accountUserID: owner, roomPublication: 2)
        let r4 = try await runVerify()
        XCTAssertTrue(r4)
        XCTAssertEqual(joinedRoomCalls, 3)

        // 5. Account switch invalidates cache immediately.
        scope = .init(sessionID: 10, sessionEpoch: 2, accountUserID: "@other-owner:test", roomPublication: 2)
        let otherOwnerState = try assistantStateJSON(
            roomID: target, owner: "@other-owner:test", role: "main", at: 10, encrypted: true
        )
        let otherEncrypted = try await VoiceNoteAssistantRoomVerifier.verify(
            targetRoomID: target,
            owner: "@other-owner:test",
            assistantID: assistant,
            currentScope: { scope },
            localCachedEncryption: { true },
            cache: cache,
            isTargetStillJoinedWithTwoMembers: { true },
            fetchJoinedRooms: {
                joinedRoomCalls += 1
                return [target]
            },
            inspectLocalRoom: { _ in .excluded },
            fetchRoomState: { _, _ in otherOwnerState }
        )
        XCTAssertTrue(otherEncrypted)
        XCTAssertEqual(joinedRoomCalls, 4)

        // Switch back to original account and warm cache.
        scope = .init(sessionID: 10, sessionEpoch: 3, accountUserID: owner, roomPublication: 3)
        let r5 = try await runVerify()
        XCTAssertTrue(r5)
        XCTAssertEqual(joinedRoomCalls, 5)

        // 6. E2EE downgrade / mismatch guard: localCachedEncryption flips to false or nil -> MUST re-verify!
        localEncryption = false
        serverEncrypted = false
        do {
            _ = try await runVerify()
            XCTFail("A late plaintext result cannot erase a proven encryption requirement")
        } catch VoiceNoteMatrixCoreError.unavailable {}
        XCTAssertEqual(joinedRoomCalls, 6)

        // A different room that has always been plaintext is still valid.
        target = "!s2:test"
        let r6 = try await runVerify()
        XCTAssertFalse(r6, "Valid unencrypted S2 assistant room must re-verify and return false")
        XCTAssertEqual(joinedRoomCalls, 7)

        // Warm hit for valid unencrypted S2 cloud assistant room.
        let r6Warm = try await runVerify()
        XCTAssertFalse(r6Warm)
        XCTAssertEqual(joinedRoomCalls, 7)

        // Nil/unknown local encryption state never trusts cache.
        localEncryption = nil
        let r7 = try await runVerify()
        XCTAssertFalse(r7)
        XCTAssertEqual(joinedRoomCalls, 8)

        // Restore encrypted state & warm cache.
        localEncryption = true
        serverEncrypted = true
        let r8 = try await runVerify()
        XCTAssertTrue(r8)
        XCTAssertEqual(joinedRoomCalls, 9)

        // 7. TTL expiry forces re-verification.
        now.addTimeInterval(31)
        let r9 = try await runVerify()
        XCTAssertTrue(r9)
        XCTAssertEqual(joinedRoomCalls, 10)

        // 8. Verification failure (via bypassCache) evicts cached entry so subsequent non-bypass MUST re-verify.
        targetSuperseded = true
        do {
            _ = try await runVerify(bypassCache: true)
            XCTFail("Expected superseded room failure")
        } catch VoiceNoteMatrixCoreError.unavailable {}
        XCTAssertEqual(joinedRoomCalls, 11)

        do {
            _ = try await runVerify(bypassCache: false)
            XCTFail("Cache entry must have been invalidated by prior verification failure")
        } catch VoiceNoteMatrixCoreError.unavailable {}
        XCTAssertEqual(joinedRoomCalls, 12)
    }

    func testScopeAdvanceDuringInFlightVerificationDoesNotPoisonNewScopeCache() async throws {
        let target = "!target:test"
        let cache = VoiceNoteAssistantRoomVerifier.Cache()
        var scope = VoiceNoteAssistantRoomVerifier.CacheScope(
            sessionID: 1, sessionEpoch: 1, accountUserID: owner, roomPublication: 1
        )
        let targetState = try assistantStateJSON(roomID: target, role: "main", at: 10, encrypted: true)
        var joinedCalls = 0

        do {
            _ = try await VoiceNoteAssistantRoomVerifier.verify(
                targetRoomID: target,
                owner: owner,
                assistantID: assistant,
                currentScope: { scope },
                localCachedEncryption: { true },
                cache: cache,
                isTargetStillJoinedWithTwoMembers: { true },
                fetchJoinedRooms: {
                    joinedCalls += 1
                    // Room list mutates mid-flight!
                    scope = .init(sessionID: 1, sessionEpoch: 1, accountUserID: self.owner, roomPublication: 2)
                    return [target]
                },
                inspectLocalRoom: { _ in .excluded },
                fetchRoomState: { _, _ in targetState }
            )
            XCTFail("A changed publication cannot authorize the in-flight turn")
        } catch VoiceNoteMatrixCoreError.unavailable {}
        XCTAssertEqual(joinedCalls, 1)

        // Next call at publication 2 must NOT get a stale cache hit from publication 1.
        let second = try await VoiceNoteAssistantRoomVerifier.verify(
            targetRoomID: target,
            owner: owner,
            assistantID: assistant,
            currentScope: { scope },
            localCachedEncryption: { true },
            cache: cache,
            isTargetStillJoinedWithTwoMembers: { true },
            fetchJoinedRooms: {
                joinedCalls += 1
                return [target]
            },
            inspectLocalRoom: { _ in .excluded },
            fetchRoomState: { _, _ in targetState }
        )
        XCTAssertTrue(second)
        XCTAssertEqual(joinedCalls, 2)
    }

    func testNewMainWithIncompleteLocalStateBlocksLegacyTurn() async throws {
        let target = "!legacy:test", newer = "!newer:test"
        let legacy = try assistantStateJSON(roomID: target)
        let main = try assistantStateJSON(roomID: newer, role: "main", at: 2)
        let scope = VoiceNoteAssistantRoomVerifier.CacheScope(
            sessionID: 1, sessionEpoch: 1, accountUserID: owner, roomPublication: 1
        )
        do {
            _ = try await VoiceNoteAssistantRoomVerifier.verify(
                targetRoomID: target, owner: owner, assistantID: assistant,
                currentScope: { scope }, localCachedEncryption: { false },
                isTargetStillJoinedWithTwoMembers: { true }, fetchJoinedRooms: { [target, newer] },
                inspectLocalRoom: { _ in
                    .unknown
                },
                fetchRoomState: { _, isTarget in isTarget ? legacy : main }
            )
            XCTFail("An unknown room may be the main conversation")
        } catch VoiceNoteMatrixCoreError.unavailable {}
    }

    func testInvalidationDuringReadPreventsRepopulation() async throws {
        let target = "!target:test"
        let state = try assistantStateJSON(roomID: target)
        let scope = VoiceNoteAssistantRoomVerifier.CacheScope(
            sessionID: 1, sessionEpoch: 1, accountUserID: owner, roomPublication: 1
        )
        let cache = VoiceNoteAssistantRoomVerifier.Cache()
        var reads = 0
        func read() async throws {
            _ = try await VoiceNoteAssistantRoomVerifier.verify(
                targetRoomID: target, owner: owner, assistantID: assistant,
                currentScope: { scope }, localCachedEncryption: { false }, bypassCache: false, cache: cache,
                isTargetStillJoinedWithTwoMembers: { true },
                fetchJoinedRooms: {
                    reads += 1
                    if reads == 1 { cache.invalidate(targetRoomID: target) }
                    return [target]
                },
                inspectLocalRoom: { _ in .unknown }, fetchRoomState: { _, _ in state }
            )
        }
        do {
            try await read()
            XCTFail("An invalidated proof must not authorize the caller")
        } catch VoiceNoteMatrixCoreError.unavailable {}
        try await read()
        try await read()
        XCTAssertEqual(reads, 2)
    }

    // MARK: - Unified Encrypted Attachment & Upload Core

    func testEncryptedAttachmentPreparesUniqueCiphertextBuildsAudioContentAndValidatesUploads() throws {
        var bytes = Data(repeating: 0, count: 48)
        bytes.replaceSubrange(0..<4, with: "OggS".utf8)
        bytes[26] = 1
        bytes.replaceSubrange(28..<36, with: "OpusHead".utf8)
        let metadata = try XCTUnwrap(VoiceNoteMetadata(duration: 1_200, waveform: [10, 500, 900]))
        let note = try XCTUnwrap(OutgoingVoiceNote(bytes: bytes, metadata: metadata, filename: "Voice note.ogg"))

        let first = try VoiceNoteEncryptedAttachment.prepare(note)
        let second = try VoiceNoteEncryptedAttachment.prepare(note)
        XCTAssertEqual(first.ciphertext.count, bytes.count)
        XCTAssertNotEqual(first.ciphertext, bytes)
        XCTAssertNotEqual(first.ciphertext, second.ciphertext)
        XCTAssertNotEqual(first.descriptor.key.k, second.descriptor.key.k)
        XCTAssertNotEqual(first.descriptor.iv, second.descriptor.iv)

        let key = first.descriptor.key
        XCTAssertEqual(key.kty, "oct")
        XCTAssertEqual(key.alg, "A256CTR")
        XCTAssertEqual(key.key_ops, ["encrypt", "decrypt"])
        XCTAssertTrue(key.ext)
        XCTAssertNotNil(key.k.wholeMatch(of: #/[A-Za-z0-9_-]{43}/#))
        let iv = try XCTUnwrap(Data(base64Encoded: first.descriptor.iv + "=="))
        XCTAssertEqual(iv.count, 16)
        XCTAssertEqual(iv.suffix(8), Data(repeating: 0, count: 8))
        XCTAssertEqual(first.descriptor.sha256,
                       String(Data(SHA256.hash(data: first.ciphertext)).base64EncodedString().dropLast()))
        XCTAssertThrowsError(try VoiceNoteEncryptedAttachment.Prepared(
            ciphertext: second.ciphertext, descriptor: first.descriptor
        ))

        let json = try VoiceNoteEncryptedAttachment.messageContent(
            prepared: first.descriptor,
            metadata: metadata,
            filename: note.filename,
            provider: .openai,
            url: "mxc://test/abc_123-XYZ",
            extra: ["msgtype": "m.text", "io.atum.voice_note": ["v": 1, "id": "test-id"]]
        )
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(parsed["msgtype"] as? String, "m.audio", "Core msgtype must never be overwritten by extra")
        XCTAssertEqual(parsed[VoiceNoteFormat.providerKey] as? String, VoiceNoteProvider.openai.rawValue)
        let file = try XCTUnwrap(parsed["file"] as? [String: Any])
        XCTAssertEqual(file["url"] as? String, "mxc://test/abc_123-XYZ")
        XCTAssertEqual(file["v"] as? String, "v2")
        XCTAssertEqual(file["iv"] as? String, first.descriptor.iv)
        XCTAssertEqual((file["hashes"] as? [String: String])?["sha256"], first.descriptor.sha256)
        XCTAssertEqual((file["key"] as? [String: Any])?["k"] as? String, key.k)
        XCTAssertEqual((parsed["io.atum.voice_note"] as? [String: Any])?["v"] as? Int, 1)
        XCTAssertNil(parsed["url"])

        XCTAssertEqual(
            try VoiceNoteEncryptedAttachment.decodeUploadResponse(
                Data(#"{"content_uri":"mxc://test/media1"}"#.utf8), status: 200
            ),
            "mxc://test/media1"
        )
        XCTAssertThrowsError(
            try VoiceNoteEncryptedAttachment.decodeUploadResponse(Data("Payload Too Large".utf8), status: 413)
        ) { error in
            XCTAssertEqual(error as? VoiceNoteMediaUploadError, .mediaTooLarge)
        }
        XCTAssertThrowsError(
            try VoiceNoteEncryptedAttachment.decodeUploadResponse(Data(), status: 502)
        ) { error in
            XCTAssertEqual(error as? VoiceNoteMediaUploadError, .invalidUpload)
        }

        XCTAssertTrue(VoiceNoteEncryptedAttachment.isLocalMedia("mxc://test/media_1-A", userID: "@owner:test"))
        XCTAssertFalse(VoiceNoteEncryptedAttachment.isLocalMedia("mxc://evil.other/media_1", userID: "@owner:test"))
        XCTAssertFalse(VoiceNoteEncryptedAttachment.isLocalMedia("https://test/media_1", userID: "@owner:test"))
    }

    // MARK: - Helpers

    private nonisolated func assistantStateJSON(
        roomID: String,
        owner: String? = nil,
        role: String? = nil,
        main: String? = nil,
        at: Int = 1,
        encrypted: Bool = false
    ) throws -> Data {
        let resolvedOwner = owner ?? "@owner:test"
        func event(_ type: String, key: String = "", content: [String: Any]) -> [String: Any] {
            ["type": type, "state_key": key, "content": content, "sender": resolvedOwner]
        }
        var state: [[String: Any]] = [
            event("m.room.create", content: ["type": "io.atum.assistant"]),
            event("m.room.history_visibility", content: ["history_visibility": "joined"]),
            event("m.room.member", key: resolvedOwner, content: ["membership": "join"]),
            event("m.room.member", key: "@assistant:test", content: ["membership": "join"])
        ]
        if let role {
            state.append(event("io.atum.conversation", content: ["v": 1, "role": role, "main": main ?? roomID, "at": at]))
        }
        if encrypted {
            state.append(event("m.room.encryption", content: ["algorithm": "m.megolm.v1.aes-sha2"]))
        }
        return try JSONSerialization.data(withJSONObject: state)
    }
}

private actor StateFetchTracker {
    let delay: UInt64
    private(set) var fetchedRoomIDs: [String] = []
    private var inFlight = 0
    private var maxConcurrent = 0

    init(artificialDelayNanoseconds: UInt64 = 0) {
        delay = artificialDelayNanoseconds
    }

    func record(_ roomID: String) {
        fetchedRoomIDs.append(roomID)
    }

    func begin(_ roomID: String) {
        fetchedRoomIDs.append(roomID)
        inFlight += 1
        if inFlight > maxConcurrent { maxConcurrent = inFlight }
    }

    func finishSync() {
        inFlight = max(0, inFlight - 1)
    }

    func snapshot() -> (fetched: [String], maxConcurrent: Int) {
        (fetchedRoomIDs, maxConcurrent)
    }
}
