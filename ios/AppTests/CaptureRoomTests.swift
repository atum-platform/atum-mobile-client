import AtumChat
import AtumNativeAPI
@testable import AtumMobile
import Foundation
import XCTest

@MainActor
final class CaptureRoomTests: XCTestCase {
    func testUsesJoinedOpaqueRoomAndRegistersWithoutCreating() async throws {
        let id = "!cRDqllroS8CY-p5JrGhehjf46o2m4rgW4RyUVJA79hY"
        var registered: [String] = []
        let room = CaptureRoom(operations: .init(
            read: { id }, isJoined: { $0 == id },
            create: { XCTFail("Already joined"); return "!unexpected" },
            write: { _ in XCTFail("Already published") }, leave: { _ in XCTFail("No candidate") },
            register: { registered.append($0) }
        ))
        let result = try await room.ensure()
        XCTAssertEqual(result, id)
        XCTAssertEqual(registered, [id])
    }

    func testRereadAdoptsWinnerAndLeavesOnlyLocallyCreatedRoom() async throws {
        var reads = [nil, nil, "!winner"] as [String?]
        var operations: [String] = []
        let room = CaptureRoom(operations: .init(
            read: { reads.removeFirst() }, isJoined: { $0 == "!winner" },
            create: { operations.append("create"); return "!local" },
            write: { operations.append("publish " + $0) },
            leave: { operations.append("leave " + $0) },
            register: { operations.append("register " + $0) }
        ))
        let result = try await room.ensure()
        XCTAssertEqual(result, "!winner")
        XCTAssertEqual(operations, ["create", "publish !local", "leave !local", "register !winner"])
    }

    func testPrivateRoomProofRejectsInviteKnockThirdPartyInviteAndPublicJoins() throws {
        let owner = "@owner:test"
        func event(_ type: String, _ key: String = "", _ content: [String: Any]) -> [String: Any] {
            ["type": type, "state_key": key, "content": content]
        }
        let state = [
            event("m.room.member", owner, ["membership": "join"]),
            event("m.room.encryption", "", ["algorithm": "m.megolm.v1.aes-sha2"]),
            event("io.atum.capture_room", "", ["v": 1])
        ]
        func accepts(_ rule: String, extra: [[String: Any]] = []) throws -> Bool {
            try CaptureRoomProof.isValid(JSONSerialization.data(withJSONObject:
                state + [event("m.room.join_rules", "", ["join_rule": rule])] + extra), owner: owner)
        }
        XCTAssertTrue(try accepts("invite"))
        XCTAssertFalse(try accepts("public"))
        for membership in ["knock", "invite", "join"] {
            XCTAssertFalse(try accepts("invite", extra: [event("m.room.member", "@other:test", ["membership": membership])]))
        }
        XCTAssertFalse(try accepts("invite", extra: [event("m.room.third_party_invite", "invite-token", [:])]))
    }

    func testRetiredCaptureRoomClassifierParsesStateAndAccountDataAuthoritatively() {
        XCTAssertTrue(RetiredCaptureRoomClassifier.isCaptureRoomStateContent(#"{"v":1}"#))
        XCTAssertTrue(RetiredCaptureRoomClassifier.isCaptureRoomStateContent(#"{"v":2}"#))
        XCTAssertFalse(RetiredCaptureRoomClassifier.isCaptureRoomStateContent(#"{}"#))
        XCTAssertFalse(RetiredCaptureRoomClassifier.isCaptureRoomStateContent(#"{"v":0}"#))
        XCTAssertFalse(RetiredCaptureRoomClassifier.isCaptureRoomStateContent("not json"))

        XCTAssertEqual(
            RetiredCaptureRoomClassifier.classifyStateResponse(status: 200, body: Data(#"{"v":1}"#.utf8)),
            .captureRoom
        )
        XCTAssertEqual(
            RetiredCaptureRoomClassifier.classifyStateResponse(status: 200, body: Data(#"{}"#.utf8)),
            .ordinaryRoom
        )
        XCTAssertEqual(
            RetiredCaptureRoomClassifier.classifyStateResponse(
                status: 404,
                body: Data(#"{"errcode":"M_NOT_FOUND","error":"Event not found."}"#.utf8)
            ),
            .ordinaryRoom
        )
        XCTAssertEqual(
            RetiredCaptureRoomClassifier.classifyStateResponse(status: 502, body: Data()),
            .unavailable
        )

        XCTAssertEqual(
            RetiredCaptureRoomClassifier.roomID(fromAccountDataJSON: #"{"roomId":"!cap:test"}"#),
            "!cap:test"
        )
        XCTAssertEqual(
            RetiredCaptureRoomClassifier.roomID(
                fromAccountDataJSON: #"{"type":"io.atum.capture_room","content":{"roomId":"!cap2:test"}}"#
            ),
            "!cap2:test"
        )
        XCTAssertNil(
            RetiredCaptureRoomClassifier.roomID(
                fromAccountDataJSON: #"{"type":"io.atum.other","content":{"roomId":"!cap2:test"}}"#
            )
        )
        XCTAssertNil(RetiredCaptureRoomClassifier.roomID(fromAccountDataJSON: #"{"roomId":"invalid"}"#))
    }

    func testRetiredCaptureRoomProbeTargetsOnlySoloEncryptedUntypedRoomsAndCachesResults() {
        let soloCapture = makeRoom("!cap:test", name: "Voice capture", memberCount: 1, isEncrypted: true)
        let humanDM = makeRoom("!dm:test", name: "Minh", isDirect: true, memberUserIDs: ["@minh:test"], memberCount: 2, isEncrypted: true)
        let group = makeRoom("!grp:test", name: "Family", memberUserIDs: ["@minh:test", "@lan:test"], memberCount: 3, isEncrypted: true)
        let assistantDM = makeRoom("!agent:test", name: "Atum", isDirect: true, memberUserIDs: ["@atum:test"], memberCount: 2, roomType: "io.atum.assistant", isEncrypted: false)
        let teamChannel = makeRoom("!team:test", name: "General", memberCount: 1, roomType: "io.atum.company_channel.v1", isEncrypted: true)
        let soloPlain = makeRoom("!plain:test", name: "Empty Room", memberCount: 1, isEncrypted: false)
        let alreadyMarked = makeRoom("!marked:test", name: "Voice capture", memberCount: 1, isEncrypted: true, isCaptureRoom: true)

        XCTAssertTrue(RetiredCaptureRoomClassifier.shouldProbeState(for: soloCapture))
        XCTAssertFalse(RetiredCaptureRoomClassifier.shouldProbeState(for: humanDM))
        XCTAssertFalse(RetiredCaptureRoomClassifier.shouldProbeState(for: group))
        XCTAssertFalse(RetiredCaptureRoomClassifier.shouldProbeState(for: assistantDM))
        XCTAssertFalse(RetiredCaptureRoomClassifier.shouldProbeState(for: teamChannel))
        XCTAssertFalse(RetiredCaptureRoomClassifier.shouldProbeState(for: soloPlain))
        XCTAssertFalse(RetiredCaptureRoomClassifier.shouldProbeState(for: alreadyMarked))

        var cache = RetiredCaptureRoomCache()
        let allRooms = [soloCapture, humanDM, group, assistantDM, teamChannel, soloPlain, alreadyMarked]
        XCTAssertTrue(cache.absorbKnownMarkers(from: allRooms))
        XCTAssertEqual(cache.retiredRoomIDs, ["!marked:test"])

        // First claim probes only the solo encrypted untyped room; second claim deduplicates in-flight.
        XCTAssertEqual(cache.claimRoomsToProbe(from: allRooms), ["!cap:test"])
        XCTAssertEqual(cache.claimRoomsToProbe(from: allRooms), [])

        // Transient failure leaves room retryable without misclassifying as ordinary.
        XCTAssertFalse(cache.finishProbe(roomID: "!cap:test", result: .unavailable))
        XCTAssertEqual(cache.claimRoomsToProbe(from: allRooms), ["!cap:test"])

        // Confirmed capture room is cached permanently for this session and never re-probed.
        XCTAssertTrue(cache.finishProbe(roomID: "!cap:test", result: .captureRoom))
        XCTAssertEqual(cache.retiredRoomIDs, ["!marked:test", "!cap:test"])
        XCTAssertEqual(cache.claimRoomsToProbe(from: allRooms), [])

        // Ordinary room is cached as false and never re-probed.
        let soloOrdinary = makeRoom("!solo:test", name: "Scratch", memberCount: 1, isEncrypted: true)
        XCTAssertEqual(cache.claimRoomsToProbe(from: [soloOrdinary]), ["!solo:test"])
        XCTAssertFalse(cache.finishProbe(roomID: "!solo:test", result: .ordinaryRoom))
        XCTAssertFalse(cache.retiredRoomIDs.contains("!solo:test"))
        XCTAssertEqual(cache.claimRoomsToProbe(from: [soloOrdinary]), [])

        // Reset clears all session state cleanly.
        cache.reset()
        XCTAssertTrue(cache.retiredRoomIDs.isEmpty)
    }

    func testRetiredCaptureRoomsAreExcludedFromRosterBadgesAndWidgetSnapshotsWhileNormalRoomsStay() throws {
        let captureByState = makeRoom("!capState:test", name: "Voice capture",
                                      unreadCount: 5, notificationCount: 5, isMarkedUnread: true,
                                      memberCount: 1, isEncrypted: true, isCaptureRoom: true)
        let captureByCache = makeRoom("!capCache:test", name: "Voice capture",
                                      unreadCount: 3, notificationCount: 3,
                                      memberCount: 1, isEncrypted: true)
        let humanDM = makeRoom("!dm:test", name: "Minh",
                               unreadCount: 2, notificationCount: 2,
                               isDirect: true, memberUserIDs: ["@minh:test"], memberCount: 2, isEncrypted: true)
        let group = makeRoom("!grp:test", name: "Weekend",
                             unreadCount: 1, notificationCount: 1,
                             memberUserIDs: ["@minh:test", "@lan:test"], memberCount: 3, isEncrypted: true)
        let agentJSON: [[String: Any]] = [[
            "id": "00000000-0000-4000-8000-00000000a701",
            "identity_id": NSNull(),
            "display_name": "Atum",
            "slug": "atum",
            "avatar": "",
            "avatar_url": NSNull(),
            "is_default": true,
            "lifecycle_revision": 1,
            "identity_revision": 1,
            "definition_revision": 1,
            "status": "active",
            "answering": "cloud",
            "principal": "00000000-0000-4000-8000-00000000a701",
            "matrixUser": "@atum:test",
        ]]
        let agent = try XCTUnwrap(
            NativeAPI.decode(AgentsResponse.self, from: JSONSerialization.data(withJSONObject: agentJSON)).agents.first
        )
        let agentDM = makeRoom("!atum:test", name: "Atum",
                               unreadCount: 4, notificationCount: 4,
                               isDirect: true, memberUserIDs: ["@atum:test"], memberCount: 2,
                               roomType: "io.atum.assistant", isEncrypted: false)
        let key = String(repeating: "A", count: 43)
        let hash = String(repeating: "a", count: 64)
        let appBody: [String: Any] = [
            "profile": AppCatalogResponse.profile,
            "apps": [[
                "app": "moon",
                "app_id": "00000000-0000-4000-8000-00000000b001",
                "app_version_id": "00000000-0000-4000-8000-d005dc4bc41d",
                "name": ["vi": "Moon", "en": "Moon"],
                "subtitle": NSNull(),
                "description": NSNull(),
                "icon": NSNull(),
                "accent": "#2c8078",
                "affiliation": "first_party",
                "verified": true,
                "verification": "official",
                "availability": "available",
                "roster_default": true,
                "roster_order": 0,
                "supported_modes": ["direct"],
                "matrix_room_context": "addressed_only",
                "has_surface": true,
                "link": ["mode": "external_account", "state": "linked"],
                "bot": [
                    "v": 1, "user_id": "@moon:test", "handle": "moon_bot", "display_name": "Moon",
                    "avatar": ["url": "https://images.atum.test/moon.png", "sha256": hash],
                    "device_generation": 1,
                    "device": ["device_id": "MOON", "ed25519": key, "curve25519": key],
                    "state": "active", "groups": true, "consent": "accepted",
                    "disclosure_version": 1, "open_route_id": "open",
                    "open_shared_memory": false, "purchase_route_id": "purchase",
                ],
            ]],
        ]
        let app = try XCTUnwrap(
            NativeAPI.decode(AppCatalogResponse.self, from: JSONSerialization.data(withJSONObject: appBody)).apps.first
        )
        let botDM = makeRoom("!moon:test", name: "Moon",
                             unreadCount: 1, notificationCount: 1,
                             isDirect: true, memberUserIDs: ["@moon:test"], memberCount: 2, isEncrypted: false)

        let output = LiveRosterRows.rows(.init(
            agents: [agent],
            retiredCaptureRoomIDs: ["!capCache:test"],
            apps: [app],
            rooms: [captureByState, captureByCache, humanDM, group, agentDM, botDM],
            invites: [],
            pointers: [:],
            hiddenRooms: MobileHiddenRoomLedger(),
            locale: "en"
        ))

        let rowIDs = Set(output.rows.map(\.id))
        XCTAssertFalse(rowIDs.contains("!capState:test"))
        XCTAssertFalse(rowIDs.contains("!capCache:test"))
        XCTAssertEqual(rowIDs, ["!dm:test", "!grp:test", "!atum:test", "!moon:test"])

        let homeRows = output.rows.map { HomeRow(product: $0, locale: Locale(identifier: "en")) }
        let home = HomePresentation(state: .ready, rows: homeRows)
        // Badge total counts only the 4 normal rooms (2 + 1 + 4 + 1 = 8), never the 5 + 3 capture unreads.
        XCTAssertEqual(home.appIconCount, 8)

        let generation = WidgetSnapshot.generation(for: UUID())
        let draft = WidgetSnapshotPublisher.draft(from: home, generation: generation)
        XCTAssertEqual(draft.appIconCount, 8)
        let widgetRoomIDs = Set(draft.rows.map(\.chat.roomID))
        XCTAssertFalse(widgetRoomIDs.contains("!capState:test"))
        XCTAssertFalse(widgetRoomIDs.contains("!capCache:test"))
        XCTAssertEqual(widgetRoomIDs, ["!dm:test", "!grp:test", "!atum:test", "!moon:test"])

        // Cached ChatListSnapshot rows for retired capture rooms are filtered out too.
        let cachedCapture = HomeRow(id: "!capCache:test", kind: .group, name: "Voice capture").snapshotRow
        let cachedNormal = HomeRow(id: "!dm:test", kind: .person, name: "Minh").snapshotRow
        XCTAssertTrue(LiveRosterRows.isRetiredCaptureHomeRow(cachedCapture, retiredCaptureRoomIDs: ["!capCache:test"]))
        XCTAssertFalse(LiveRosterRows.isRetiredCaptureHomeRow(cachedNormal, retiredCaptureRoomIDs: ["!capCache:test"]))

        // Retired capture rooms are never candidates for last personal chat restore.
        XCTAssertFalse(PersonalChatRestorePolicy.isLocalPersonalCandidate(captureByState))
        XCTAssertTrue(PersonalChatRestorePolicy.isLocalPersonalCandidate(humanDM))
    }

    private func makeRoom(
        _ id: String,
        name: String,
        unreadCount: UInt64 = 0,
        notificationCount: UInt64 = 0,
        isMarkedUnread: Bool = false,
        isDirect: Bool = false,
        memberUserIDs: [String] = [],
        memberCount: UInt64 = 1,
        roomType: String? = nil,
        isEncrypted: Bool? = nil,
        isCaptureRoom: Bool = false
    ) -> LiveMatrixRoomRow {
        LiveMatrixRoomRow(
            roomID: id,
            displayName: name,
            avatarURL: nil,
            latestText: "Hello",
            latestPreviewContent: .text("Hello"),
            latestSenderID: memberUserIDs.first ?? "@owner:test",
            latestSenderName: name,
            latestIsOwn: memberUserIDs.isEmpty,
            latestIsNotice: false,
            latestSendState: .sent,
            latestTimestamp: 1_796_000_000_000,
            unreadCount: unreadCount,
            notificationCount: notificationCount,
            highlightCount: 0,
            isMarkedUnread: isMarkedUnread,
            isFavourite: false,
            isMuted: false,
            isDirect: isDirect,
            memberUserIDs: memberUserIDs,
            memberCount: memberCount,
            roomType: roomType,
            isEncrypted: isEncrypted,
            membersConfirmed: true,
            membersCurrent: true,
            isCaptureRoom: isCaptureRoom
        )
    }
}
