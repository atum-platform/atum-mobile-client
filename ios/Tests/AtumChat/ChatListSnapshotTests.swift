import XCTest
@testable import AtumChat

final class ChatListSnapshotTests: XCTestCase {
    private var directory: URL!
    private var store: ChatListSnapshotStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-list-snapshot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = ChatListSnapshotStore(directory: directory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func row(_ id: String, kind: ChatListSnapshot.Kind = .person,
                     avatar: String? = nil, preview: String? = nil,
                     unread: Int = 0, founder: Bool = false) -> ChatListSnapshot.Room {
        ChatListSnapshot.Room(
            id: id, roomID: id, kind: kind, name: "Room \(id)",
            verification: kind == .app ? .official : nil,
            avatarURL: avatar,
            matrixAvatarURL: kind == .person ? "mxc://atum.test/\(id)" : nil,
            avatarSHA256: avatar == nil ? nil : String(repeating: "a", count: 64),
            avatarCandidates: avatar.map {
                [.init(url: $0, sha256: String(repeating: "b", count: 64))]
            } ?? [],
            preview: preview.map {
                RowPreview.Display(prefix: .none, value: .text($0), sendState: .sent)
            } ?? .init(prefix: .none, value: .empty, sendState: .sent),
            latestEventAt: Date(timeIntervalSince1970: 1_800),
            unreadCount: unread, notificationCount: unread,
            isPinned: false, isMuted: false, canOpen: true,
            isFounder: founder
        )
    }

    func testSnapshotRoundTripsEveryRenderedField() throws {
        let rows = [
            row("axe", kind: .assistant, avatar: "https://cdn.atum.test/axe.png", preview: "Building now"),
            row("founder", kind: .person, preview: "Atum founder", unread: 2, founder: true),
            row("app:demoza", kind: .app, avatar: "https://cdn.atum.test/demoza.png"),
        ]
        try store.save(accountID: "@owner:atum.test", rooms: rows,
                       savedAt: Date(timeIntervalSince1970: 1_000))

        let loaded = try XCTUnwrap(store.load(accountID: "@owner:atum.test",
                                              now: Date(timeIntervalSince1970: 2_000)))
        XCTAssertEqual(loaded.rooms, rows)
        XCTAssertEqual(loaded.schemaVersion, ChatListSnapshot.schemaVersion)
    }

    func testOptionalAssistantIdentitySurvivesDiskAndLegacyRowsStillDecode() throws {
        var waiting = row("agent:synthetic", kind: .assistant)
        waiting.assistantPrincipal = "a4000000-0000-4000-8000-000000000001"
        waiting.assistantMatrixUserID = "@private_cos_a:atum.example"
        try store.save(accountID: "synthetic-account", rooms: [waiting])
        XCTAssertEqual(store.load(accountID: "synthetic-account")?.rooms, [waiting])
        // Synthesized optional keys preserve old cache format compatibility.
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any])
        var rows = json["rooms"] as! [[String: Any]]
        rows[0].removeValue(forKey: "assistantPrincipal")
        rows[0].removeValue(forKey: "assistantMatrixUserID")
        json["rooms"] = rows
        try JSONSerialization.data(withJSONObject: json).write(to: store.fileURL)
        let legacy = try XCTUnwrap(store.load(accountID: "synthetic-account")?.rooms.first)
        XCTAssertNil(legacy.assistantPrincipal)
        XCTAssertNil(legacy.assistantMatrixUserID)
        XCTAssertEqual(legacy.id, waiting.id)
    }

    func testSnapshotIsAccountScoped() throws {
        try store.save(accountID: "@other:atum.test", rooms: [row("a")])
        XCTAssertNil(store.load(accountID: "@owner:atum.test"),
                     "another sign-in must never read a previous account's rows")
    }

    func testLegacyUnshieldedSnapshotCannotPaintBeforeRoomInfoArrives() throws {
        try store.save(accountID: "owner", rooms: [row("!room:test", preview: "unverified")])
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any])
        json["schemaVersion"] = 1
        try JSONSerialization.data(withJSONObject: json).write(to: store.fileURL)
        XCTAssertNil(store.load(accountID: "owner"))
    }

    func testStaleAndCorruptSnapshotsAreAbsent() throws {
        try store.save(accountID: "@owner:atum.test", rooms: [row("a")],
                       savedAt: Date(timeIntervalSince1970: 1_000))
        XCTAssertNil(store.load(accountID: "@owner:atum.test",
                                now: Date(timeIntervalSince1970: 1_000 + 31 * 24 * 60 * 60)))
        try Data("not json".utf8).write(to: store.fileURL)
        XCTAssertNil(store.load(accountID: "@owner:atum.test"))
    }

    func testMergeKeepsCachedIdentityAndPreviewWhileLiveSourcesArePartial() {
        let cached = row("axe", kind: .assistant, avatar: "https://cdn.atum.test/axe.png",
                         preview: "Last real answer")
        // The room list synced before /agents: same room, no photo, no real
        // preview yet.
        var live = cached
        live.kind = .person
        live.avatarURL = nil
        live.avatarSHA256 = nil
        live.avatarCandidates = []
        live.preview = .init(prefix: .none, value: .empty, sendState: .sent)
        live.latestEventAt = cached.latestEventAt?.addingTimeInterval(60)
        live.unreadCount = 4
        live.notificationCount = 4

        let merged = ChatListSnapshot.merged(cached: [cached], live: [live],
                                             liveIsAuthoritative: false)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].kind, .assistant, "a partial classification never demotes a cached row")
        XCTAssertEqual(merged[0].avatarURL, "https://cdn.atum.test/axe.png")
        XCTAssertEqual(merged[0].preview.value, .text("Last real answer"))
        XCTAssertEqual(merged[0].latestEventAt, cached.latestEventAt)
        XCTAssertEqual(merged[0].unreadCount, 4, "live counts still move")
    }

    func testMergeLetsRealLivePreviewReplaceTheCachedOne() {
        var cached = row("founder", preview: "Old line")
        var live = cached
        live.preview = .init(prefix: .none, value: .text("New line"), sendState: .sent)
        live.latestEventAt = cached.latestEventAt?.addingTimeInterval(10)

        let merged = ChatListSnapshot.merged(cached: [cached], live: [live],
                                             liveIsAuthoritative: false)
        XCTAssertEqual(merged[0].preview.value, .text("New line"))
        XCTAssertEqual(merged[0].latestEventAt, live.latestEventAt)
        cached.preview = .init(prefix: .none, value: .empty, sendState: .sent)
    }

    func testMergeAppendsLiveOnlyRowsAndDropsCacheWhenAuthoritative() {
        let cached = row("old")
        let fresh = row("new")
        let partial = ChatListSnapshot.merged(cached: [cached], live: [fresh],
                                              liveIsAuthoritative: false)
        XCTAssertEqual(partial.map(\.id), ["old", "new"])

        let authoritative = ChatListSnapshot.merged(cached: [cached], live: [fresh],
                                                    liveIsAuthoritative: true)
        XCTAssertEqual(authoritative.map(\.id), ["new"])
        XCTAssertEqual(ChatListSnapshot.merged(cached: [cached], live: [],
                                               liveIsAuthoritative: true), [])
    }

    func testFirstLiveWindowKeepsHydratedAgentConversationsAndTheirPreviews() {
        var assistant = row("!agent:atum.test", kind: .assistant, preview: "Last answer")
        assistant.assistantID = "agent-a"
        var waiting = row("agent:agent-a", kind: .assistant, preview: "Getting ready")
        waiting.assistantID = assistant.assistantID
        waiting.canOpen = false
        waiting.isWaitingForRoom = true

        var unclassified = row(assistant.roomID, unread: 3)
        unclassified.discardPreview() // The mapping has no preview state yet either.
        for authoritative in [false, true] {
            XCTAssertEqual(ChatListSnapshot.merged(cached: [assistant], live: [],
                                                   liveIsAuthoritative: authoritative), [assistant])
            let merged = ChatListSnapshot.merged(cached: [assistant], live: [waiting, unclassified],
                                                liveIsAuthoritative: authoritative)
            XCTAssertEqual(merged.map(\.roomID), [assistant.roomID])
            XCTAssertEqual(merged.first?.kind, .assistant)
            XCTAssertEqual(merged.first?.preview, assistant.preview)
            XCTAssertEqual(merged.first?.unreadCount, 3)
            XCTAssertTrue(merged.first?.canOpen == true)
        }
    }

    func testConfirmedReplacementAndRemovalCannotReviveAnOldAssistantPreview() {
        var old = row("!old:atum.test", kind: .assistant, preview: "Old room")
        old.assistantID = "agent-a"
        var successor = row("!new:atum.test", kind: .assistant)
        successor.assistantID = old.assistantID
        successor.discardPreview()
        successor.previewState = .unresolved
        XCTAssertTrue(RoomUpgradeRules.links(old: old.roomID, replacement: successor.roomID, predecessor: old.roomID))
        let hidden = RoomUpgradeRules.hiddenPredecessors(verifiedLinks: [old.roomID: successor.roomID])
        let eligibleCache = [old].filter { !hidden.contains($0.roomID) }
        for authoritative in [false, true] {
            let merged = ChatListSnapshot.merged(cached: [old], live: [successor],
                                                liveIsAuthoritative: authoritative)
            XCTAssertEqual(merged, [successor])
            XCTAssertEqual(ChatListSnapshot.merged(cached: eligibleCache, live: [successor],
                                                   liveIsAuthoritative: authoritative), [successor])
            let eligible = merged.filter { $0.roomID != successor.roomID } // Confirmed leave.
            XCTAssertTrue(ChatListSnapshot.merged(cached: eligible, live: [],
                                                  liveIsAuthoritative: authoritative).isEmpty)
        }
    }

    func testEmptyLocalEchoSnapshotKeepsRemotePreviewUnlessInvalidated() {
        let previous = row("!agent:atum.test", kind: .assistant, preview: "Remote answer")
        var live = previous
        live.discardPreview()
        live.previewState = .resolved
        XCTAssertEqual(ChatListSnapshot.authoritative(cached: [previous], live: [live]).first?.preview,
                       previous.preview)
        live.previewState = .invalidated
        XCTAssertEqual(ChatListSnapshot.authoritative(cached: [previous], live: [live]), [live])
    }

    func testPreviewRestorationLoadsCacheOnlyForRowsThatCanBorrow() {
        var sending = row("!sending:atum.test", preview: "Sending")
        sending.preview = .init(prefix: .currentUser, value: .text("Sending"), sendState: .sending)
        sending.previewState = .unresolved
        var failed = row("!failed:atum.test", preview: "Failed")
        failed.preview = .init(prefix: .currentUser, value: .text("Failed"), sendState: .cannotBeSent)
        failed.previewState = .unresolved
        let pending = [sending, failed]
        let cached = pending.map { row($0.id, preview: "Old message") }
        XCTAssertEqual(ChatListSnapshot.restoringPreviews(in: pending) {
            XCTFail("Pending previews do not need cached history")
            return cached
        }, pending)

        var unresolved = row("!waiting:atum.test")
        unresolved.previewState = .unresolved
        let previous = row(unresolved.id, preview: "Verified history")
        let restored = ChatListSnapshot.restoringPreviews(in: pending + [unresolved]) { cached + [previous] }
        XCTAssertEqual(Array(restored.prefix(2)), pending)
        XCTAssertEqual(restored.last?.preview, previous.preview)
        XCTAssertEqual(restored.last?.previewState, .resolved)
    }

    func testLiveStandInDoesNotInheritThePreviousPreviewTime() {
        let cached = row("founder", preview: "Last real answer", founder: true)
        var live = row("founder", preview: "Atum founder", founder: true)
        live.latestEventAt = nil
        let merged = ChatListSnapshot.merged(cached: [cached], live: [live], liveIsAuthoritative: false)
        XCTAssertEqual(merged[0].preview.value, live.preview.value)
        XCTAssertNil(merged[0].latestEventAt)
    }

    func testAuthoritativeMergeKeepsTheLastRealPreviewForADeliveryNotice() {
        let cached = row("demoza", kind: .app, preview: "Here is your reading")
        var live = cached
        live.latestWasDeliveryNotice = true
        live.latestEventAt = cached.latestEventAt?.addingTimeInterval(60)
        live.preview = .init(prefix: .none, value: .empty, sendState: .sent)
        let kept = ChatListSnapshot.merged(cached: [cached], live: [live],
                                           liveIsAuthoritative: true)
        XCTAssertEqual(kept[0].preview.value, .text("Here is your reading"))
        XCTAssertEqual(kept[0].latestEventAt, cached.latestEventAt)
        XCTAssertTrue(kept[0].latestWasDeliveryNotice)

        // A genuinely empty room gets no borrowed line.
        var empty = live
        empty.id = "empty"
        empty.roomID = "empty"
        let noBorrow = ChatListSnapshot.merged(cached: [cached], live: [empty],
                                               liveIsAuthoritative: true)
        XCTAssertEqual(noBorrow[0].preview.value, .empty)
    }

    func testPartialLiveRosterClearsAnEvictedCachedPreview() {
        let cached = row("founder", preview: "Last real answer", founder: true)
        var live = row("founder", founder: true)
        live.discardPreview()
        live.previewState = .invalidated
        let merged = ChatListSnapshot.merged(cached: [cached], live: [live],
                                             liveIsAuthoritative: false)
        XCTAssertEqual(merged.first?.preview.value, .empty)
        XCTAssertNil(merged.first?.latestEventAt)
    }

    func testSixRoomPreviewsSurvivePartialHydrationAndAuthoritativeResaves() throws {
        let account = "@owner:atum.test"
        let ids = (1...6).map { "!roster-\($0):atum.test" }
        let original = ids.enumerated().map { index, id -> ChatListSnapshot.Room in
            var item = row(id, kind: .assistant, preview: "Answer \(index)")
            item.latestEventAt = Date(timeIntervalSince1970: Double(10 + index))
            item.previewState = .resolved
            item.previewIdentity = .init(senderID: "@assistant:atum.test", backingEventIDs: ["$old\(index)"])
            return item
        }
        try store.save(accountID: account, rooms: original)
        var expected = original
        // Simulate cold and warm display cache reads before the first sync,
        // a limited sync, a position reset, a failed restart and a renewed client.
        for phase in ["cold", "limited", "warm", "M_UNKNOWN_POS", "restart", "renewal"] {
            let cached = try XCTUnwrap(store.load(accountID: account)).rooms
            let fresh = ids.enumerated().reversed().map { index, id -> ChatListSnapshot.Room in
                var item = row(id, kind: .assistant)
                item.discardPreview()
                item.previewState = .unresolved
                if index == 5 {
                    item.preview = .init(prefix: .none, value: .text("Live \(phase)"), sendState: .sent)
                    item.latestEventAt = Date(timeIntervalSince1970: 100)
                    item.previewState = .resolved
                    expected[index] = item
                }
                return item
            }
            let partial = ChatListSnapshot.merged(cached: cached, live: fresh, liveIsAuthoritative: false)
            let authoritative = ChatListSnapshot.authoritative(cached: cached, live: fresh)
            XCTAssertEqual(authoritative.map(\.id), fresh.map(\.id), phase)
            for result in [partial, authoritative] {
                let byID = Dictionary(uniqueKeysWithValues: result.map { ($0.id, $0) })
                for previous in expected {
                    XCTAssertEqual(byID[previous.id]?.preview, previous.preview, phase)
                    XCTAssertEqual(byID[previous.id]?.latestEventAt, previous.latestEventAt, phase)
                    XCTAssertEqual(byID[previous.id]?.previewIdentity, previous.previewIdentity, phase)
                }
            }
            try store.save(accountID: account, rooms: authoritative)
            XCTAssertEqual(store.load(accountID: account)?.rooms, authoritative)
        }
    }

    func testExplicitEmptyAndInvalidatedPreviewsStayClearedOnDisk() throws {
        let account = "@owner:atum.test"
        let cached = row("!room:atum.test", preview: "Previous answer")
        for state in [RosterPreview.State.confirmedEmpty, .invalidated] {
            var live = cached
            live.discardPreview()
            live.previewState = state
            live.latestWasDeliveryNotice = true
            let rooms = ChatListSnapshot.authoritative(cached: [cached], live: [live])
            XCTAssertEqual(rooms, [live])
            try store.save(accountID: account, rooms: rooms)
            var unresolved = live
            unresolved.previewState = .unresolved
            let restored = ChatListSnapshot.authoritative(cached: try XCTUnwrap(store.load(accountID: account)).rooms,
                                                           live: [unresolved])
            XCTAssertEqual(restored.first?.preview.value, .empty)
            XCTAssertNil(restored.first?.latestEventAt)
        }
        let left = ChatListSnapshot.authoritative(cached: [cached], live: [])
        try store.save(accountID: account, rooms: left)
        XCTAssertEqual(store.load(accountID: account)?.rooms, [])
        store.clear()
        XCTAssertNil(store.load(accountID: account))
    }

    func testAppShortcutHistoryRequiresTheActualMatrixRoom() throws {
        var cached = row("app:reader", kind: .app, preview: "First room answer")
        cached.previewRoomID = "!first:atum.test"
        var unresolved = row("app:reader", kind: .app)
        unresolved.discardPreview()
        unresolved.previewState = .unresolved
        unresolved.previewRoomID = cached.previewRoomID
        XCTAssertEqual(ChatListSnapshot.authoritative(cached: [cached], live: [unresolved]).first?.preview, cached.preview)
        unresolved.previewRoomID = "!second:atum.test"
        for authority in [false, true] {
            let rows = ChatListSnapshot.merged(cached: [cached], live: [unresolved], liveIsAuthoritative: authority)
            XCTAssertEqual(rows, [unresolved])
        }
        // A v1 catalog shortcut never recorded its underlying Matrix room.
        cached.previewRoomID = nil
        try store.save(accountID: "@owner:atum.test", rooms: [cached])
        let legacy = try XCTUnwrap(store.load(accountID: "@owner:atum.test")).rooms
        XCTAssertNil(legacy.first?.previewRoomID)
        XCTAssertEqual(ChatListSnapshot.authoritative(cached: legacy, live: [unresolved]), [unresolved])
    }

    func testRetentionOnlyPlaintextIsOmittedFromTheDisplaySnapshot() throws {
        let plaintext = "Retention-only decrypted preview"
        var retained = row("retained", preview: plaintext)
        retained.discardPreview()
        let live = row("live", preview: "Current display preview")
        try store.save(accountID: "@owner:atum.test", rooms: [retained, live])
        let json = try String(contentsOf: store.fileURL, encoding: .utf8)
        XCTAssertFalse(json.contains(plaintext))
        XCTAssertEqual(store.load(accountID: "@owner:atum.test")?.rooms, [retained, live])
    }

    func testFounderIdentitySurvivesAPartialLiveRow() {
        let cached = row("founder", founder: true)
        var live = cached
        live.isFounder = false
        let merged = ChatListSnapshot.merged(cached: [cached], live: [live],
                                             liveIsAuthoritative: false)
        XCTAssertTrue(merged[0].isFounder)
    }

    func testDeliveryNoticeUsesTheFirstCachedPreviewWithItsTime() {
        var notice = row("bot", kind: .app, unread: 4)
        notice.latestWasDeliveryNotice = true
        let empty = row("bot", kind: .app)
        let earlier = row("bot", kind: .app, preview: "Earlier", unread: 1)
        let live = [row("other", preview: "Live"), notice, notice]
        XCTAssertEqual(ChatListSnapshot.authoritative(cached: [empty, earlier], live: live), live)
        var expected = live
        expected[1].preview = earlier.preview
        expected[2].preview = earlier.preview
        XCTAssertEqual(ChatListSnapshot.authoritative(cached: [earlier, empty], live: live), expected)
    }

    func testUncertainDeliveryNoticesAreNeverPreviews() {
        let vi = "Demoza có thể đã nhận tin này nhưng câu trả lời không về được đây. "
            + "Lượt nhắn có thể đã được tính và Atum đang kiểm tra lại. "
            + "Nếu bạn không nhận được câu trả lời, hãy báo support@atumplatform.com."
        let en = "Demoza may have received this message, but its answer didn't make it back here. "
            + "The message may have been counted, and Atum is checking. "
            + "If no answer reaches you, email support@atumplatform.com."
        XCTAssertTrue(RowPreview.suppressesPreview(body: vi + "\n" + en, isOwn: false))
        XCTAssertFalse(RowPreview.suppressesPreview(body: vi + "\n" + en, isOwn: true))
        XCTAssertFalse(RowPreview.suppressesPreview(body: "A normal answer", isOwn: false))
        XCTAssertFalse(RowPreview.suppressesPreview(body: "line one\nline two", isOwn: false))
        // A single-language notice is still a delivery warning.
        XCTAssertTrue(RowPreview.suppressesPreview(body: en, isOwn: false, isNotice: true))
        XCTAssertFalse(RowPreview.suppressesPreview(body: en, isOwn: false))
    }

    func testDiskSnapshotLoadScrubsOwnFirstRunGreetingSeedAndAllowsConfirmedEmpty() throws {
        let accountID = "@owner:atum.test"
        let seedBody = "io.atum.first-run.greeting/1 en Minh"
        let seedIdentity = RosterPreview.Identity(senderID: accountID, backingEventIDs: ["$seed"], timestamp: 1_800_000)

        var ownSeedRoom = row("!assistant:atum.test", kind: .assistant)
        ownSeedRoom.preview = RowPreview.Display(prefix: .currentUser, value: .text(seedBody), sendState: .sent)
        ownSeedRoom.latestEventAt = Date(timeIntervalSince1970: 1_800)
        ownSeedRoom.previewState = .resolved
        ownSeedRoom.previewIdentity = seedIdentity

        var ownIdentityOnlySeedRoom = row("!assistant2:atum.test", kind: .assistant)
        ownIdentityOnlySeedRoom.preview = RowPreview.Display(prefix: .none,
                                                             value: .text("io.atum.first-run.greeting/1 vi"),
                                                             sendState: .sent)
        ownIdentityOnlySeedRoom.latestEventAt = Date(timeIntervalSince1970: 1_900)
        ownIdentityOnlySeedRoom.previewState = .resolved
        ownIdentityOnlySeedRoom.previewIdentity = seedIdentity

        var peerSeedRoom = row("!peer:atum.test", kind: .person)
        peerSeedRoom.preview = RowPreview.Display(prefix: .none, value: .text(seedBody), sendState: .sent)
        peerSeedRoom.latestEventAt = Date(timeIntervalSince1970: 2_000)
        peerSeedRoom.previewState = .resolved
        peerSeedRoom.previewIdentity = RosterPreview.Identity(senderID: "@peer:atum.test",
                                                              backingEventIDs: ["$peer"], timestamp: 2_000_000)

        var normalOwnRoom = row("!normal:atum.test", kind: .assistant)
        normalOwnRoom.preview = RowPreview.Display(prefix: .currentUser, value: .text("Hello"), sendState: .sent)
        normalOwnRoom.latestEventAt = Date(timeIntervalSince1970: 2_100)
        normalOwnRoom.previewState = .resolved
        normalOwnRoom.previewIdentity = RosterPreview.Identity(senderID: accountID,
                                                               backingEventIDs: ["$normal"], timestamp: 2_100_000)

        // Write a raw v1.0.x snapshot directly to disk (bypassing save() scrubbing)
        // to simulate an upgrade from a prior app release.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let raw = ChatListSnapshot(accountID: accountID, savedAt: Date(timeIntervalSince1970: 2_200),
                                   rooms: [ownSeedRoom, ownIdentityOnlySeedRoom, peerSeedRoom, normalOwnRoom])
        try FileManager.default.createDirectory(at: store.fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try encoder.encode(raw).write(to: store.fileURL, options: .atomic)

        let loaded = try XCTUnwrap(store.load(accountID: accountID, now: Date(timeIntervalSince1970: 2_300)))
        XCTAssertEqual(loaded.rooms.count, 4)

        for scrubbed in [loaded.rooms[0], loaded.rooms[1]] {
            XCTAssertEqual(scrubbed.preview, RowPreview.Display(prefix: .none, value: .empty, sendState: .sent))
            XCTAssertNil(scrubbed.latestEventAt)
            XCTAssertNil(scrubbed.previewIdentity)
            XCTAssertEqual(scrubbed.previewState, .unresolved)
        }
        // Peer text matching the pattern and normal own messages survive untouched.
        XCTAssertEqual(loaded.rooms[2], peerSeedRoom)
        XCTAssertEqual(loaded.rooms[3], normalOwnRoom)

        // Direct merge/restoringPreviews also refuse to leak an unscrubbed cached own seed.
        var unresolvedLive = row("!assistant:atum.test", kind: .assistant)
        unresolvedLive.discardPreview()
        unresolvedLive.previewState = .unresolved
        for authoritative in [false, true] {
            let merged = ChatListSnapshot.merged(cached: [ownSeedRoom], live: [unresolvedLive],
                                                 liveIsAuthoritative: authoritative)
            XCTAssertEqual(merged.first?.preview.value, .empty)
            XCTAssertNil(merged.first?.latestEventAt)
            XCTAssertNil(merged.first?.previewIdentity)
        }

        // Restoring the scrubbed snapshot into RosterPreview does not install a stale
        // identity, so reaching room creation resolves to .confirmedEmpty.
        var policy = RosterPreview()
        if let restoredIdentity = loaded.rooms[0].previewIdentity {
            policy.restoreCachedIdentity(restoredIdentity, for: "!assistant:atum.test")
        }
        let ownSeedCandidate = RowPreview.LatestEvent.Candidate(
            preview: .init(text: seedBody, content: .text(seedBody),
                           senderID: accountID, isOwn: true, timestamp: 1_800_000),
            originalJSON: #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"io.atum.first-run.greeting/1 en Minh"}}"#,
            backingEventIDs: ["$seed"]
        )
        let resolved = policy.resolve(roomID: "!assistant:atum.test", joined: true,
                                      window: .init(candidates: [ownSeedCandidate], reachesStart: true))
        XCTAssertNil(resolved.entry)
        XCTAssertEqual(resolved.state, .confirmedEmpty)
        XCTAssertFalse(resolved.needsFallback)
    }
}
