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
        XCTAssertEqual(cache.absorbKnownMarkers(from: allRooms), ["!marked:test"])
        XCTAssertEqual(cache.retiredRoomIDs, ["!marked:test"])

        let t0 = ContinuousClock.now
        // First claim probes only the solo encrypted untyped room; second claim deduplicates in-flight.
        XCTAssertEqual(cache.claimRoomsToProbe(from: allRooms, now: t0), ["!cap:test"])
        XCTAssertEqual(cache.claimRoomsToProbe(from: allRooms, now: t0), [])

        // Transient failure enforces cooldown without misclassifying as ordinary, then retries after cooldown.
        XCTAssertFalse(cache.finishProbe(roomID: "!cap:test", result: .unavailable, now: t0))
        XCTAssertEqual(cache.claimRoomsToProbe(from: allRooms, now: t0.advanced(by: .seconds(59))), [])
        XCTAssertEqual(cache.claimRoomsToProbe(from: allRooms, now: t0.advanced(by: .seconds(60))), ["!cap:test"])

        // Confirmed capture room is cached permanently for this session and never re-probed.
        XCTAssertTrue(cache.finishProbe(roomID: "!cap:test", result: .captureRoom, now: t0.advanced(by: .seconds(61))))
        XCTAssertEqual(cache.retiredRoomIDs, ["!marked:test", "!cap:test"])
        XCTAssertEqual(cache.claimRoomsToProbe(from: allRooms, now: t0.advanced(by: .seconds(120))), [])

        // Ordinary room is cached as false and never re-probed.
        let soloOrdinary = makeRoom("!solo:test", name: "Scratch", memberCount: 1, isEncrypted: true)
        XCTAssertEqual(cache.claimRoomsToProbe(from: [soloOrdinary], now: t0), ["!solo:test"])
        XCTAssertFalse(cache.finishProbe(roomID: "!solo:test", result: .ordinaryRoom, now: t0))
        XCTAssertFalse(cache.retiredRoomIDs.contains("!solo:test"))
        XCTAssertEqual(cache.claimRoomsToProbe(from: [soloOrdinary], now: t0.advanced(by: .seconds(120))), [])

        // Reset clears all session state cleanly.
        cache.reset()
        XCTAssertTrue(cache.retiredRoomIDs.isEmpty)
        XCTAssertTrue(cache.inFlight.isEmpty)
    }

    func testRetiredCaptureRoomProbeCapsBatchSizeEnforcesCooldownAndClearsInFlightOnEpochOrReset() {
        var cache = RetiredCaptureRoomCache()
        let t0 = ContinuousClock.now
        let candidates = (0..<50).map { index in
            makeRoom("!solo\(index):test", name: "Room \(index)", memberCount: 1, isEncrypted: true)
        }

        // Batch is capped at defaultMaxBatchSize (5), never all 50 at once.
        let firstBatch = cache.claimRoomsToProbe(from: candidates, now: t0)
        XCTAssertEqual(firstBatch, ["!solo0:test", "!solo1:test", "!solo2:test", "!solo3:test", "!solo4:test"])
        XCTAssertEqual(firstBatch.count, RetiredCaptureRoomCache.defaultMaxBatchSize)

        // While the batch is in-flight, another roster tick cannot exceed capacity or re-claim.
        XCTAssertEqual(cache.claimRoomsToProbe(from: candidates, now: t0), [])

        // Transient .unavailable puts those 5 rooms on a 60s cooldown so the next tick does not hammer them.
        for roomID in firstBatch {
            XCTAssertFalse(cache.finishProbe(roomID: roomID, result: .unavailable, now: t0))
        }
        XCTAssertEqual(cache.claimRoomsToProbe(from: Array(candidates.prefix(5)), now: t0), [])
        XCTAssertEqual(cache.claimRoomsToProbe(from: Array(candidates.prefix(5)), now: t0.advanced(by: .seconds(59))), [])

        // After cooldown elapses, the cooled-down rooms are eligible again.
        XCTAssertEqual(
            cache.claimRoomsToProbe(from: Array(candidates.prefix(5)), now: t0.advanced(by: .seconds(60))),
            firstBatch
        )

        // Confirm one room before epoch bump, leave the other 4 stranded in-flight.
        XCTAssertTrue(cache.finishProbe(roomID: "!solo0:test", result: .captureRoom, now: t0.advanced(by: .seconds(61))))
        XCTAssertEqual(cache.inFlight.count, 4)

        // Epoch bump clears abandoned inFlight claims and cooldowns while preserving confirmed results.
        XCTAssertTrue(cache.syncSessionEpoch(1))
        XCTAssertTrue(cache.inFlight.isEmpty)
        XCTAssertEqual(cache.retiredRoomIDs, ["!solo0:test"])
        let afterEpoch = cache.claimRoomsToProbe(from: Array(candidates.prefix(6)), now: t0.advanced(by: .seconds(62)))
        XCTAssertEqual(afterEpoch, ["!solo1:test", "!solo2:test", "!solo3:test", "!solo4:test", "!solo5:test"])

        // Reconnect cooldown clearing allows immediate retry of .unavailable rooms without waiting 60s.
        for roomID in afterEpoch {
            XCTAssertFalse(cache.finishProbe(roomID: roomID, result: .unavailable, now: t0.advanced(by: .seconds(63))))
        }
        XCTAssertEqual(cache.claimRoomsToProbe(from: Array(candidates.prefix(6)), now: t0.advanced(by: .seconds(64))), [])
        cache.clearRetryCooldowns()
        XCTAssertEqual(cache.claimRoomsToProbe(from: Array(candidates.prefix(6)), now: t0.advanced(by: .seconds(64))), afterEpoch)

        // Full reset clears inFlight, cooldowns, and classifications so a new session probes cleanly.
        cache.reset()
        XCTAssertTrue(cache.inFlight.isEmpty)
        XCTAssertTrue(cache.retiredRoomIDs.isEmpty)
        XCTAssertEqual(cache.claimRoomsToProbe(from: Array(candidates.prefix(5)), now: t0.advanced(by: .seconds(65))), firstBatch)
    }

    func testUnverifiedAccountDataAndRegistrationPointersNeverHideOrdinaryRoomsAndDropStaleHints() throws {
        let humanDM = makeRoom("!dm:test", name: "Minh",
                               unreadCount: 2, notificationCount: 2,
                               isDirect: true, memberUserIDs: ["@minh:test"], memberCount: 2, isEncrypted: true)
        let group = makeRoom("!grp:test", name: "Family",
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
                    "v": 1, "user_id": "@app-moon:atumplatform.com", "handle": "moon_bot", "display_name": "Moon",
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
                             isDirect: true, memberUserIDs: ["@app-moon:atumplatform.com"], memberCount: 2, isEncrypted: false)
        let ordinaryRooms = [humanDM, group, agentDM, botDM]

        var cache = RetiredCaptureRoomCache()
        for ordinary in ordinaryRooms {
            XCTAssertTrue(cache.recordAccountDataRoomID(ordinary.roomID))
            XCTAssertTrue(cache.setCachedRegistrationRoomID(ordinary.roomID))
            // Unverified pointers NEVER hide ordinary chats and NEVER schedule probes for them.
            XCTAssertTrue(cache.retiredRoomIDs.isEmpty, "Pointer to \(ordinary.roomID) must not hide it")
            XCTAssertEqual(cache.claimRoomsToProbe(from: ordinaryRooms), [], "Must not probe \(ordinary.roomID)")
        }

        // Even if a corrupted retired set named every ordinary room, live invariant guards refuse to hide them.
        let corruptedIDs = Set(ordinaryRooms.map(\.roomID))
        let output = LiveRosterRows.rows(.init(
            agents: [agent],
            retiredCaptureRoomIDs: corruptedIDs,
            apps: [app],
            rooms: ordinaryRooms,
            invites: [],
            pointers: [:],
            hiddenRooms: MobileHiddenRoomLedger(),
            locale: "en"
        ))
        XCTAssertEqual(Set(output.rows.map(\.id)), corruptedIDs)

        // Solo encrypted untyped pointer is prioritized for probing, not hidden until confirmed.
        let soloA = makeRoom("!soloA:test", name: "Solo A", memberCount: 1, isEncrypted: true)
        let soloB = makeRoom("!soloB:test", name: "Solo B", memberCount: 1, isEncrypted: true)
        var hintCache = RetiredCaptureRoomCache()
        XCTAssertTrue(hintCache.recordAccountDataRoomID("!soloA:test"))
        XCTAssertTrue(hintCache.retiredRoomIDs.isEmpty)

        // Replacing or removing the pointer drops any unverified stale hint without hiding !soloA:test.
        XCTAssertTrue(hintCache.recordAccountDataRoomID("!soloB:test"))
        XCTAssertEqual(hintCache.accountDataRoomID, "!soloB:test")
        XCTAssertTrue(hintCache.retiredRoomIDs.isEmpty)
        XCTAssertEqual(hintCache.claimRoomsToProbe(from: [soloA, soloB]), ["!soloB:test", "!soloA:test"])

        // Confirming !soloA:test keeps it retired even after the pointer is cleared, while !soloB:test stays visible.
        XCTAssertTrue(hintCache.finishProbe(roomID: "!soloA:test", result: .captureRoom))
        XCTAssertFalse(hintCache.finishProbe(roomID: "!soloB:test", result: .ordinaryRoom))
        XCTAssertTrue(hintCache.recordAccountDataRoomID(nil))
        XCTAssertNil(hintCache.accountDataRoomID)
        XCTAssertEqual(hintCache.retiredRoomIDs, ["!soloA:test"])
    }

    func testOfflineColdLaunchWithPersistedRetiredStoreHidesCaptureRowAndScrubsWidgetSnapshot() throws {
        let suite = "CaptureRoomTests.OfflineColdLaunch." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let generationA = UUID()
        let generationB = UUID()
        let widgetGenA = WidgetSnapshot.generation(for: generationA)
        RetiredCaptureRoomStore.record(["!capRetired:test"], for: generationA, defaults: defaults)
        RetiredCaptureRoomStore.record(["!otherAccountCap:test"], for: generationB, defaults: defaults)
        XCTAssertEqual(RetiredCaptureRoomStore.load(for: generationA, defaults: defaults), ["!capRetired:test"])
        XCTAssertEqual(RetiredCaptureRoomStore.load(for: generationB, defaults: defaults), ["!otherAccountCap:test"])

        // Pre-existing ChatListSnapshot on disk from a prior session still holds the retired capture row.
        let snapshotDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CaptureRoomTests-ChatList-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: snapshotDir) }
        let chatStore = ChatListSnapshotStore(directory: snapshotDir)
        let capturedRow = HomeRow(
            id: "!capRetired:test", kind: .group, name: "Voice capture",
            badgeInput: .init(notifications: 5)
        ).snapshotRow
        let normalRow = HomeRow(
            id: "!dm:test", kind: .person, name: "Minh",
            badgeInput: .init(notifications: 2)
        ).snapshotRow
        let installID = UUID()
        try chatStore.save(accountID: "@owner:test", rooms: [capturedRow, normalRow], installationID: installID)

        // Pre-existing same-generation WidgetSnapshot on disk also holds the retired capture row and its 5 unreads.
        let widgetRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("CaptureRoomTests-Widget-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: widgetRoot) }
        let widgetStore = WidgetSnapshotStore(root: widgetRoot)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let captureKey = WidgetSnapshot.roomKey(generation: widgetGenA, roomID: "!capRetired:test")
        let dmKey = WidgetSnapshot.roomKey(generation: widgetGenA, roomID: "!dm:test")
        let initialIdentity = WidgetSnapshot.Identity(generation: widgetGenA, chats: [
            .init(id: captureKey, roomID: "!capRetired:test", kind: .group, name: "Voice capture", isAtum: false),
            .init(id: dmKey, roomID: "!dm:test", kind: .person, name: "Minh", isAtum: false),
        ])
        let initialCounts = WidgetSnapshot.Counts(
            state: .signedIn,
            generation: widgetGenA,
            observedAt: now,
            writtenAt: now,
            appIconCount: 7,
            marks: [captureKey: .count(5), dmKey: .count(2)],
            atumRoomKey: nil
        )
        let ticket = try widgetStore.ticket(for: widgetGenA, observedAt: now)
        XCTAssertTrue(try widgetStore.commit(initialCounts, initialIdentity, faces: [:], ticket: ticket))

        // Offline cold launch: hydrate synchronously from RetiredCaptureRoomStore with zero network sync.
        var coldCache = RetiredCaptureRoomCache()
        XCTAssertTrue(coldCache.absorbPersistedConfirmed(
            RetiredCaptureRoomStore.load(for: generationA, defaults: defaults)
        ))
        XCTAssertEqual(coldCache.retiredRoomIDs, ["!capRetired:test"])

        // Cached ChatListSnapshot rows hide the retired room and clear its unread badge immediately.
        let loadedSnapshot = try XCTUnwrap(chatStore.load(accountID: "@owner:test", installationID: installID))
        let filteredCached = loadedSnapshot.rooms.filter {
            !LiveRosterRows.isRetiredCaptureHomeRow($0, retiredCaptureRoomIDs: coldCache.retiredRoomIDs)
        }
        XCTAssertEqual(filteredCached.map(\.roomID), ["!dm:test"])
        let coldHome = HomePresentation(state: .ready, rows: filteredCached.map { HomeRow(snapshot: $0) })
        XCTAssertEqual(coldHome.appIconCount, 2)

        // WidgetSnapshotPublisher scrubs the pre-existing same-generation snapshot synchronously offline.
        let reloader = OfflineWidgetReloaderStub()
        let publisher = WidgetSnapshotPublisher(
            store: widgetStore,
            renderer: OfflineWidgetRendererStub(),
            clock: OfflineWidgetClockStub(now: now + 30),
            scheduler: OfflineWidgetSchedulerStub(),
            reloader: reloader
        )
        try publisher.setAccountGeneration(generationA)
        XCTAssertTrue(publisher.pruneRetiredRooms(
            coldCache.retiredRoomIDs,
            accountGeneration: generationA,
            recomputedAppIconCount: coldHome.appIconCount
        ))

        let scrubbed = try XCTUnwrap(widgetStore.readSnapshot())
        XCTAssertEqual(scrubbed.identity?.chats.map(\.roomID), ["!dm:test"])
        XCTAssertNil(scrubbed.counts.marks[captureKey])
        XCTAssertEqual(scrubbed.counts.marks[dmKey], .count(2))
        XCTAssertEqual(scrubbed.counts.appIconCount, 2)
        XCTAssertEqual(reloader.kinds, ["com.atum.mobile.widget.chats", "com.atum.mobile.widget.chat"])

        // P1 case A: muted retired room with 5 mentions + 2 unrelated unreads stays 2 (never 0).
        let mutedCounts = WidgetSnapshot.Counts(
            state: .signedIn,
            generation: widgetGenA,
            observedAt: now + 40,
            writtenAt: now + 40,
            appIconCount: 2,
            marks: [captureKey: .mention(5), dmKey: .count(2)],
            atumRoomKey: nil
        )
        let mutedTicket = try widgetStore.ticket(for: widgetGenA, observedAt: now + 40)
        XCTAssertTrue(try widgetStore.commit(mutedCounts, initialIdentity, faces: [:], ticket: mutedTicket))
        XCTAssertTrue(publisher.pruneRetiredRooms(
            coldCache.retiredRoomIDs,
            accountGeneration: generationA,
            recomputedAppIconCount: coldHome.appIconCount
        ))
        XCTAssertEqual(try XCTUnwrap(widgetStore.readSnapshot()).counts.appIconCount, 2)

        // P1 case B: retired room with 5 unreads outside the widget's 24-chat cap still scrubs 7 -> 2.
        let overflowIdentity = WidgetSnapshot.Identity(generation: widgetGenA, chats: [
            .init(id: dmKey, roomID: "!dm:test", kind: .person, name: "Minh", isAtum: false),
        ])
        let overflowCounts = WidgetSnapshot.Counts(
            state: .signedIn,
            generation: widgetGenA,
            observedAt: now + 50,
            writtenAt: now + 50,
            appIconCount: 7,
            marks: [dmKey: .count(2)],
            atumRoomKey: nil
        )
        let overflowTicket = try widgetStore.ticket(for: widgetGenA, observedAt: now + 50)
        XCTAssertTrue(try widgetStore.commit(overflowCounts, overflowIdentity, faces: [:], ticket: overflowTicket))
        XCTAssertTrue(publisher.pruneRetiredRooms(
            coldCache.retiredRoomIDs,
            accountGeneration: generationA,
            recomputedAppIconCount: coldHome.appIconCount
        ))
        XCTAssertEqual(try XCTUnwrap(widgetStore.readSnapshot()).counts.appIconCount, 2)

        // Draft generation also excludes confirmed retired rooms and omits their badge counts.
        let unfilteredHome = HomePresentation(state: .ready, rows: [
            HomeRow(snapshot: capturedRow),
            HomeRow(snapshot: normalRow),
        ])
        let draft = WidgetSnapshotPublisher.draft(
            from: unfilteredHome,
            generation: widgetGenA,
            excludingRoomIDs: coldCache.retiredRoomIDs
        )
        XCTAssertEqual(draft.rows.map(\.chat.roomID), ["!dm:test"])
        XCTAssertEqual(draft.appIconCount, 2)

        // Clearing generationA leaves generationB untouched; clearAll removes every retired-room key.
        RetiredCaptureRoomStore.clear(generation: generationA, defaults: defaults)
        XCTAssertTrue(RetiredCaptureRoomStore.load(for: generationA, defaults: defaults).isEmpty)
        XCTAssertEqual(RetiredCaptureRoomStore.load(for: generationB, defaults: defaults), ["!otherAccountCap:test"])
        RetiredCaptureRoomStore.clearAll(defaults: defaults)
        XCTAssertTrue(RetiredCaptureRoomStore.load(for: generationB, defaults: defaults).isEmpty)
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
                    "v": 1, "user_id": "@app-moon:atumplatform.com", "handle": "moon_bot", "display_name": "Moon",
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
                             isDirect: true, memberUserIDs: ["@app-moon:atumplatform.com"], memberCount: 2, isEncrypted: false)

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

@MainActor
private final class OfflineWidgetClockStub: WidgetPublicationClock {
    var now: Date
    init(now: Date) { self.now = now }
}

@MainActor
private final class OfflineWidgetSchedulerStub: WidgetPublicationScheduler {
    var now: ContinuousClock.Instant = ContinuousClock().now
    func sleep(until deadline: ContinuousClock.Instant) async throws {}
}

@MainActor
private final class OfflineWidgetRendererStub: WidgetFaceRendering {
    func png(for face: WidgetSnapshotPublisher.Face) async -> Data? { nil }
}

@MainActor
private final class OfflineWidgetReloaderStub: WidgetTimelineReloading {
    var kinds: [String] = []
    func reloadTimelines(ofKind kind: String) { kinds.append(kind) }
}
