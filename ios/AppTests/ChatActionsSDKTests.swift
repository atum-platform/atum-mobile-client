import AtumChat
import CommonCrypto
import CryptoKit
import Foundation
import MatrixRustSDK
import Security
import XCTest
@testable import AtumMobile

@MainActor
final class ChatActionsSDKTests: XCTestCase {
    func testRevocationSupersedesAnInFlightWakeBeforeAnyScopeHasApplied() async {
        for fromServer in [false, true] {
            let phases = LiveScenePhaseRelay()
            let client = LifecycleFixtureClient(noHandle: .init())
            let service = LifecycleFixtureService(noHandle: .init())
            let entered = expectation(description: "The original scope read is suspended")
            let restricted = expectation(description: "Revocation disables the queues")
            let release = AsyncStream<Void>.makeStream()
            let lifecycle = SessionLifecycle(client: client, syncService: service, scenePhases: phases,
                sessionIsCurrent: { true }, refreshDomainReads: {}, transportChanged: { _ in },
                sendQueueWakeScope: { readsServer in
                    guard readsServer else { return .rooms([]) }
                    entered.fulfill()
                    for await _ in release.stream { break }
                    return .all
                })
            client.onWake = {
                if client.wakes == [false] { restricted.fulfill() }
            }
            lifecycle.start()
            let oldWake = lifecycle.wakeSendQueues(reason: "test")
            await fulfillment(of: [entered], timeout: 2)
            if fromServer { lifecycle.consentAnswerRead(allowed: false) }
            else { lifecycle.reevaluateSendQueues(answerChanged: true) }
            await fulfillment(of: [restricted], timeout: 2)
            release.continuation.finish()
            await oldWake.value
            await lifecycle.waitForScheduledSDKActions()
            XCTAssertEqual(client.wakes, [false])
            client.onWake = nil
            await lifecycle.stop()
        }
    }

    func testRevocationDuringAnSDKWakeAppliesItsScopeAfterTheSDKReturns() async {
        let client = LifecycleFixtureClient(noHandle: .init())
        let service = LifecycleFixtureService(noHandle: .init())
        let restricted = expectation(description: "The newer consent answer disables the queues")
        let lifecycle = SessionLifecycle(client: client, syncService: service, scenePhases: LiveScenePhaseRelay(),
            sessionIsCurrent: { true }, refreshDomainReads: {}, transportChanged: { _ in },
            sendQueueWakeScope: { $0 ? .all : .rooms([]) })
        client.onWake = { [weak client, weak lifecycle] in
            guard let client else { return }
            if client.wakes == [true] { lifecycle?.consentAnswerRead(allowed: false) }
            if client.wakes == [true, false] { restricted.fulfill() }
        }
        lifecycle.start()
        await lifecycle.wakeSendQueues(reason: "test").value
        await fulfillment(of: [restricted], timeout: 2)
        await lifecycle.waitForScheduledSDKActions()
        XCTAssertEqual(client.wakes, [true, false])
        await lifecycle.stop()
    }

    func testMembershipChangeDuringRestrictedWakeRefreshesTheScope() async {
        let client = LifecycleFixtureClient(noHandle: .init())
        let service = LifecycleFixtureService(noHandle: .init())
        var reads = [Bool]()
        let lifecycle = SessionLifecycle(client: client, syncService: service, scenePhases: LiveScenePhaseRelay(),
            sessionIsCurrent: { true }, refreshDomainReads: {}, transportChanged: { _ in },
            sendQueueWakeScope: { readsServer in
                reads.append(readsServer)
                return readsServer ? .rooms(["!fixture:example.test"]) : .rooms([])
            })
        client.onWake = { [weak lifecycle] in lifecycle?.reevaluateSendQueues(answerChanged: false) }
        lifecycle.start()
        await lifecycle.wakeSendQueues(reason: "test").value
        await lifecycle.waitForScheduledSDKActions()
        XCTAssertEqual(reads, [true, false])
        XCTAssertEqual(client.wakes, [false])
        await lifecycle.stop()
    }

    func testRefreshRecoveryWakesSendOnlyFailureWithConsentAndRestartsStoppedSync() async throws {
        for allowed in [false, true] {
            let phases = LiveScenePhaseRelay()
            phases.deliver(.active)
            let client = LifecycleFixtureClient(noHandle: .init())
            let service = LifecycleFixtureService(noHandle: .init())
            let lifecycle = SessionLifecycle(client: client, syncService: service, scenePhases: phases,
                sessionIsCurrent: { true }, refreshDomainReads: {}, transportChanged: { _ in },
                sendQueueWakeScope: { _ in allowed ? .all : .rooms([]) })
            let initial = expectation(description: "Foreground admission")
            client.onWake = { initial.fulfill() }
            lifecycle.start()
            await fulfillment(of: [initial], timeout: 2)
            await lifecycle.waitForScheduledSDKActions()
            service.observer?.onUpdate(state: .running)
            let starts = service.starts
            let recovery = expectation(description: "One consent-checked wake")
            client.onWake = { recovery.fulfill() }
            if allowed { lifecycle.refreshSettled(recovered: true) }
            client.listener?.onError(roomId: "!room:example.org", error: .Generic(msg: "transient", details: nil))
            if !allowed { lifecycle.refreshSettled(recovered: false) }
            await fulfillment(of: [recovery], timeout: 3)
            XCTAssertEqual(service.starts, starts)
            XCTAssertEqual(client.wakes, [allowed, allowed])
            let restart = expectation(description: "Same sync service restarts after verified recovery")
            service.onStart = { restart.fulfill() }
            service.observer?.onUpdate(state: .error)
            await Task.yield()
            lifecycle.refreshSettled(recovered: true)
            await fulfillment(of: [restart], timeout: 3)
            XCTAssertEqual(service.starts, starts + 1)
            client.onWake = nil
            service.onStart = nil
            await lifecycle.stop()
            client.listener?.onError(roomId: "!room:example.org", error: .Generic(msg: "late", details: nil))
            lifecycle.refreshSettled(recovered: true)
            await lifecycle.waitForScheduledSDKActions()
            XCTAssertEqual(client.wakes.count, 2)
        }
    }

    func testRetiredForegroundTripNeverStartsSync() async {
        let phases = LiveScenePhaseRelay()
        let client = LifecycleFixtureClient(noHandle: .init())
        let service = LifecycleFixtureService(noHandle: .init())
        let lifecycle = SessionLifecycle(client: client, syncService: service, scenePhases: phases,
            sessionIsCurrent: { false },
            refreshDomainReads: {}, transportChanged: { _ in })
        lifecycle.start()
        phases.deliver(.active)
        phases.deliver(.background)
        phases.deliverWillEnterForeground()
        phases.deliver(.active)
        phases.deliver(.background)
        phases.deliver(.active)
        await lifecycle.stop()
        XCTAssertEqual(service.starts, 0)
    }

    func testQueuedForegroundWorkRechecksTheSessionBeforeCallingMatrix() async {
        enum Scenario: CaseIterable { case current, roomScoped, expired, expiresDuringStart, retired }
        for scenario in Scenario.allCases {
            let phases = LiveScenePhaseRelay()
            let client = LifecycleFixtureClient(noHandle: .init())
            let service = LifecycleFixtureService(noHandle: .init())
            var current = true
            service.onStart = { if scenario == .expiresDuringStart { current = false } }
            let admittedWake = scenario == .current || scenario == .roomScoped
                ? expectation(description: "Apply the admitted scope for \(scenario)") : nil
            client.onWake = { admittedWake?.fulfill() }
            let lifecycle = SessionLifecycle(client: client, syncService: service, scenePhases: phases,
                sessionIsCurrent: { current }, refreshDomainReads: {}, transportChanged: { _ in },
                sendQueueWakeScope: { _ in scenario == .roomScoped ? .rooms([]) : .all })
            lifecycle.start()
            phases.deliver(.active)
            // The eligibility check at enqueue time already passed. Retirement
            // drains the actions after stop, expiration drains them while started.
            current = scenario != .expired
            if let admittedWake { await fulfillment(of: [admittedWake], timeout: 2) }
            if scenario != .retired {
                await lifecycle.waitForScheduledSDKActions()
            }
            await lifecycle.stop() // Drains all queued SDK work before inspecting calls.
            let shouldStart = admittedWake != nil || scenario == .expiresDuringStart
            XCTAssertEqual(service.starts, shouldStart ? 1 : 0, "\(scenario)")
            XCTAssertEqual(client.wakes, admittedWake == nil ? [] : [scenario == .current], "\(scenario)")
            XCTAssertEqual(service.stops, 1, "\(scenario)")
        }
    }

    func testPinnedSDKForwardAndReadbackAndPlainOnlyPreviews() async throws {
        let server = try ChatActionsHomeserver()
        let endpoint = try await server.start()
        defer { server.stop() }
        let client = try await ChatActionsHomeserver.client(endpoint: endpoint)
        let room = try await client.joinRoomById(roomId: "!fixture:example.test")
        let original = #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"Visible text","m.mentions":{"room":true}}}"#
        let projected = try ForwardContent(originalEvent: original, latestEvent: original)
        let sent = try await room.sendRaw(eventType: "m.room.message", content: projected.json)
        XCTAssertEqual(sent, "$forwarded")
        XCTAssertEqual(server.latestSend?["io.atum.forwarded"] as? Bool, true)
        XCTAssertEqual(server.latestSend?["m.mentions"] as? [String: Bool], [:])
        let readBack = try await room.loadOrFetchEvent(eventId: sent)
        guard case .messageLike(.roomMessage(.text(let content), _)) = try readBack.content() else {
            return XCTFail("The forwarded wire event should parse as an ordinary text message")
        }
        XCTAssertEqual(content.body, "Visible text")

        var item = ChatItem(id: sent, kind: .message, eventOrTransactionId: .event(sent))
        item.linkPreviewURL = URL(string: "https://example.test/story")
        let privateRoom = PreviewFixtureRoom(.encrypted)
        let blocked = RoomLinkPreviews(client: client, room: privateRoom, isCurrent: { true })
        let privateCard = await blocked.card(for: item)
        XCTAssertNil(privateCard)
        XCTAssertEqual(server.authenticatedPreviews, 0)
        XCTAssertEqual(privateRoom.encryptionReads, 0)

        let plain = RoomLinkPreviews(client: client, room: PreviewFixtureRoom(.notEncrypted), isCurrent: { true })
        let first = await plain.card(for: item)
        let second = await plain.card(for: item)
        XCTAssertEqual(first?.title, "Preview fixture")
        XCTAssertEqual(first, second)
        XCTAssertEqual(server.authenticatedPreviews, 1)
        plain.close()
        try await client.pause()
    }

    func testPinnedSDKQueuesTextAndUsesCurrentRoomMentionPower() async throws {
        let room = PreviewFixtureRoom(.notEncrypted)
        let explicit = OutgoingMentions(userIDs: [], formattedHTML: nil, room: true)
        let ordinary = try await RoomMentionMatrix.message("Ordinary text", mentions: .none, in: room)
        let typed = try await RoomMentionMatrix.message("Typed @room", mentions: .none, in: room)
        let selected = try await RoomMentionMatrix.message("Picked @channel", mentions: explicit, in: room)
        XCTAssertEqual(room.powerReads, 1)
        let server = try ChatActionsHomeserver()
        let endpoint = try await server.start()
        defer { server.stop() }
        let client = try await ChatActionsHomeserver.client(endpoint: endpoint)
        let joined = try await client.joinRoomById(roomId: "!fixture:example.test")
        let timeline = try await joined.timeline()
        let demoted: RoomMessageEventContentWithoutRelation
        room.canNotify = false
        demoted = try await RoomMentionMatrix.message("Demoted @channel", mentions: explicit, in: room)
        XCTAssertEqual(room.powerReads, 2)
        // A request that misses the fixture timeout on a loaded host is a
        // recoverable send-queue error: the SDK disables the room's queue and
        // parks the rest until something re-enables it. Production wakes it on
        // the next send, retry, foreground or network regain; the test does the
        // same and records every error so a real failure stays visible.
        let errors = QueueErrorRecorder()
        let errorHandle = client.subscribeToSendQueueStatus(listener: errors)
        defer { errorHandle.cancel() }
        for content in [ordinary, typed, selected, demoted] {
            _ = try await timeline.send(msg: content)
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        var wakes = 0
        while server.sendCount < 4, ContinuousClock.now < deadline {
            if errors.count > wakes {
                wakes = errors.count
                joined.enableSendQueue(enable: true)
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        let level = server.mentionFlags
        XCTAssertEqual(level, ["Ordinary text": "absent", "Typed @room": "empty",
                               "Picked @channel": "room", "Demoted @channel": "empty"],
                       "send-queue errors: \(errors.messages)")
        try await client.pause()
    }

    func testLostAcknowledgmentRetriesTheSameTransactionBeforeTheNextSend() async throws {
        let server = try ChatActionsHomeserver(dropFirstSendAcknowledgment: true)
        let endpoint = try await server.start()
        defer { server.stop() }
        let client = try await ChatActionsHomeserver.client(endpoint: endpoint)
        let roomID = "!fixture:example.test"
        let room = try await client.joinRoomById(roomId: roomID)
        let mapper = ItemMapperRoom(roomID: roomID, context: RoomContext(kind: .person, ownUserID: room.ownUserId()),
                                    isEncrypted: false, knownNames: [:], catalogBotUserIDs: [], languageCode: "en")
        let source = try await SDKTimelineSource.make(room: room, mapperRoom: mapper, aliases: [:])
        let errors = QueueErrorRecorder()
        let subscription = client.subscribeToSendQueueStatus(listener: errors)
        defer { subscription.cancel() }

        try await SendQueueRules.send(text: "First message", replyTo: nil, on: source)
        try await SendQueueRules.send(text: "Second message", replyTo: nil, on: source)
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        var repaired = 0
        while server.sendCount < 2, ContinuousClock.now < deadline {
            if errors.count > repaired {
                repaired = errors.count
                try await SendQueueRules.repair(.enableRoomQueue, on: source)
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        let attempts = server.transactionAttempts
        XCTAssertGreaterThanOrEqual(attempts.count, 3, "the first accepted PUT must be retried")
        XCTAssertEqual(Set(attempts).count, 2, "a retry must keep its original transaction ID")
        if let first = attempts.first, let last = attempts.last {
            XCTAssertNotEqual(first, last)
            let firstAttempts = attempts.prefix { $0 == first }.count
            XCTAssertGreaterThanOrEqual(firstAttempts, 2, "the second message overtook the retry")
            XCTAssertTrue(attempts.dropFirst(firstAttempts).allSatisfy { $0 == last })
        }
        XCTAssertEqual(server.acceptedBodies, ["First message", "Second message"])
        await source.stop()
        try await client.pause()
    }

    func testRestoredClientDeliversPersistedQueueWithoutOpeningTheRoom() async throws {
        let server = try ChatActionsHomeserver()
        let endpoint = try await server.start()
        defer { server.stop() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bodies = ["Queued first", "Queued second"]

        func queueWhileOffline() async throws {
            let writer = try await ChatActionsHomeserver.client(endpoint: endpoint, directory: directory, token: "fixture-writer")
            let room = try await writer.joinRoomById(roomId: "!fixture:example.test")
            let timeline = try await room.timeline()
            await writer.enableAllSendQueues(enable: false)
            for body in bodies {
                _ = try await timeline.send(msg: RoomMentionMatrix.message(body, mentions: .none, in: room))
            }
            XCTAssertTrue(server.transactionAttempts.isEmpty)
            try await writer.pause()
        }
        try await queueWhileOffline()

        // Use the foreground wake that SessionLifecycle sends. Opening the
        // room or creating a timeline here would wake its queue on its own.
        let reader = try await ChatActionsHomeserver.client(endpoint: endpoint, directory: directory, token: "fixture-restored")
        await reader.enableAllSendQueues(enable: true)
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while server.sendCount < bodies.count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(server.acceptedBodies, bodies)
        XCTAssertEqual(server.acceptedByRestoredClient, bodies.count)
        XCTAssertEqual(Set(server.transactionAttempts).count, bodies.count)
        try await reader.pause()
    }

    func testAdmittedOnlyWakeSurvivesColdRoomAndDeliversPersistedQueue() async throws {
        let server = try ChatActionsHomeserver()
        let endpoint = try await server.start()
        defer { server.stop() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let roomID = "!fixture:example.test"

        // 1. Cold room (joined, zero timeline opened, zero unsent messages):
        // admitted-only wake must never call synchronous Room.enableSendQueue on a cold room.
        let coldClient = try await ChatActionsHomeserver.client(endpoint: endpoint)
        _ = try await coldClient.joinRoomById(roomId: roomID)
        let coldService = LifecycleFixtureService(noHandle: .init())
        let coldLifecycle = SessionLifecycle(
            client: coldClient, syncService: coldService, scenePhases: LiveScenePhaseRelay(),
            sessionIsCurrent: { true }, refreshDomainReads: {}, transportChanged: { _ in },
            sendQueueWakeScope: { _ in .rooms([roomID]) }
        )
        coldLifecycle.start()
        await coldLifecycle.wakeSendQueues(reason: "cold_room_admitted").value
        await coldLifecycle.waitForScheduledSDKActions()
        await coldLifecycle.stop()
        try await coldClient.pause()

        // 2. Restored client with a persisted unsent message and no open timeline:
        // admitted-only wake must register the pending room on Tokio and deliver it.
        func queueWhileOffline() async throws {
            let writer = try await ChatActionsHomeserver.client(endpoint: endpoint, directory: directory, token: "fixture-writer")
            let room = try await writer.joinRoomById(roomId: roomID)
            let timeline = try await room.timeline()
            await writer.enableAllSendQueues(enable: false)
            _ = try await timeline.send(msg: RoomMentionMatrix.message("Admitted persisted", mentions: .none, in: room))
            try await writer.pause()
        }
        try await queueWhileOffline()

        let reader = try await ChatActionsHomeserver.client(endpoint: endpoint, directory: directory, token: "fixture-restored")
        let readerService = LifecycleFixtureService(noHandle: .init())
        let readerLifecycle = SessionLifecycle(
            client: reader, syncService: readerService, scenePhases: LiveScenePhaseRelay(),
            sessionIsCurrent: { true }, refreshDomainReads: {}, transportChanged: { _ in },
            sendQueueWakeScope: { _ in .rooms([roomID]) }
        )
        readerLifecycle.start()
        await readerLifecycle.wakeSendQueues(reason: "persisted_admitted").value
        await readerLifecycle.waitForScheduledSDKActions()
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while server.sendCount < 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(server.acceptedBodies, ["Admitted persisted"])
        await readerLifecycle.stop()
        try await reader.pause()
    }

    func testRemovingAdmissionDisablesAnEmptyQueueEnabledByAnOpenTimeline() async throws {
        let server = try ChatActionsHomeserver()
        let endpoint = try await server.start()
        defer { server.stop() }
        let client = try await ChatActionsHomeserver.client(endpoint: endpoint)
        let roomID = "!fixture:example.test"
        let room = try await client.joinRoomById(roomId: roomID)
        let reevaluated = expectation(description: "Assistant joined the room")
        let lifecycle = SessionLifecycle(client: client, syncService: LifecycleFixtureService(noHandle: .init()),
            scenePhases: LiveScenePhaseRelay(), sessionIsCurrent: { true }, refreshDomainReads: {},
            transportChanged: { _ in }, sendQueueWakeScope: { readsServer in
                if readsServer { return .rooms([roomID]) }
                reevaluated.fulfill()
                return .rooms([])
            })
        lifecycle.start()
        await lifecycle.wakeSendQueues(reason: "test").value
        await lifecycle.waitForScheduledSDKActions()
        let timeline = try await room.timeline()
        room.enableSendQueue(enable: true)
        XCTAssertTrue(room.isSendQueueEnabled())
        lifecycle.reevaluateSendQueues(answerChanged: false)
        await fulfillment(of: [reevaluated], timeout: 2)
        await lifecycle.waitForScheduledSDKActions()
        XCTAssertFalse(room.isSendQueueEnabled())
        withExtendedLifetime(timeline) {}
        await lifecycle.stop()
        try await client.pause()
    }

    func testPinnedSDKVoiceNoteSendQueueWireMatchesDesktop() async throws {
        let server = try ChatActionsHomeserver()
        let endpoint = try await server.start()
        defer { server.stop() }
        let client = try await ChatActionsHomeserver.client(endpoint: endpoint)
        let room = try await client.joinRoomById(roomId: "!fixture:example.test")
        let cached = try await room.latestEncryptionState()
        XCTAssertEqual(cached, .notEncrypted)
        let mapper = ItemMapperRoom(roomID: room.id(), context: RoomContext(kind: .person, ownUserID: room.ownUserId()),
                                    isEncrypted: false, knownNames: [:], catalogBotUserIDs: [], languageCode: "en")
        let controller = try await RoomTimelineController.make(room: room, mapperRoom: mapper, generation: 1,
                                                                aliases: [:], clock: { Date() })
        defer { controller.close() }
        room.enableSendQueue(enable: false)

        var bytes = Data(repeating: 0, count: 48)
        bytes.replaceSubrange(0..<4, with: "OggS".utf8)
        bytes[26] = 1
        bytes.replaceSubrange(28..<36, with: "OpusHead".utf8)
        let waveform: [UInt16] = [20, 240, 35]
        let metadata = try XCTUnwrap(VoiceNoteMetadata(duration: 500, waveform: waveform))
        let note = try XCTUnwrap(OutgoingVoiceNote(bytes: bytes, metadata: metadata, filename: "Voice note.ogg"))
        let extra = try OutgoingChatAttachment.voiceExtraContentJSON(
            provider: .groq, encrypted: false, filename: note.filename
        )
        let attachment = try await AttachmentPreparer.shared.prepareVoiceNote(note, extraContentJSON: extra)
        defer { Task { await AttachmentPreparer.shared.remove(attachment) } }

        let errors = QueueErrorRecorder()
        let errorHandle = client.subscribeToSendQueueStatus(listener: errors)
        defer { errorHandle.cancel() }

        XCTAssertThrowsError(try controller.enqueueVoice(attachment, room: room, isCurrent: { false }))
        XCTAssertFalse(room.isSendQueueEnabled())
        let handle = try controller.enqueueVoice(attachment, room: room, isCurrent: { true })
        XCTAssertTrue(room.isSendQueueEnabled())
        try await handle.join()
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while server.sendCount == 0, errors.count == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }

        let content = try XCTUnwrap(server.latestSend, "send-queue errors: \(errors.messages)")
        XCTAssertEqual(server.sendCount, 1)
        XCTAssertEqual(server.latestUpload, bytes)
        XCTAssertEqual(content["msgtype"] as? String, "m.audio")
        XCTAssertEqual(content["body"] as? String, note.filename)
        XCTAssertEqual(content["filename"] as? String, note.filename)
        XCTAssertEqual(content["url"] as? String, "mxc://example.test/voice")
        XCTAssertEqual(content["org.matrix.msc3245.voice"] as? [String: String], [:])
        XCTAssertEqual(content["io.atum.voice_transcription_provider"] as? String, "groq")
        let audio = try XCTUnwrap(content["org.matrix.msc1767.audio"] as? [String: Any])
        XCTAssertEqual(audio["duration"] as? Int, 500)
        XCTAssertEqual(audio["waveform"] as? [Int], waveform.map(Int.init))
        let info = try XCTUnwrap(content["info"] as? [String: Any])
        XCTAssertEqual(info["duration"] as? Int, 500)
        XCTAssertEqual(info["size"] as? Int, bytes.count)
        XCTAssertEqual(info["mimetype"] as? String, "audio/ogg")

        let readBack = try await room.loadOrFetchEvent(eventId: "$forwarded")
        guard case let .messageLike(.roomMessage(.audio(voice), _)) = try readBack.content() else {
            return XCTFail("The voice event should parse as an audio message")
        }
        XCTAssertNotNil(voice.voice)
        XCTAssertEqual(voice.audio?.waveform, waveform)
        XCTAssertEqual(voice.audio?.duration, 0.5)
        let downloaded = try await client.getMediaContent(mediaSource: voice.source, progressWatcher: nil)
        XCTAssertEqual(downloaded, bytes)
        try await client.pause()
    }

    func testPinnedSDKVoiceNoteLostAckReusesTransactionAndMediaWithoutDuplicateTurn() async throws {
        let server = try ChatActionsHomeserver(dropFirstSendAcknowledgment: true)
        let endpoint = try await server.start()
        defer { server.stop() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        var bytes = Data(repeating: 0, count: 48)
        bytes.replaceSubrange(0..<4, with: "OggS".utf8)
        bytes[26] = 1
        bytes.replaceSubrange(28..<36, with: "OpusHead".utf8)
        let metadata = try XCTUnwrap(VoiceNoteMetadata(duration: 500, waveform: [20, 240, 35]))
        let note = try XCTUnwrap(OutgoingVoiceNote(bytes: bytes, metadata: metadata, filename: "Voice note.ogg"))
        let extra = try OutgoingChatAttachment.voiceExtraContentJSON(
            provider: .groq, encrypted: false, filename: note.filename
        )
        let attachment = try await AttachmentPreparer.shared.prepareVoiceNote(note, extraContentJSON: extra)
        defer { Task { await AttachmentPreparer.shared.remove(attachment) } }

        func enqueueAndLoseAcknowledgment() async throws {
            let writer = try await ChatActionsHomeserver.client(endpoint: endpoint, directory: directory, token: "fixture-writer")
            let room = try await writer.joinRoomById(roomId: "!fixture:example.test")
            let timeline = try await room.timeline()
            let errors = QueueErrorRecorder()
            let subscription = writer.subscribeToSendQueueStatus(listener: errors)
            defer { subscription.cancel() }
            let handle = try timeline.sendPreparedAttachment(attachment, caption: nil, mentions: nil, replyTo: nil)
            try await handle.join()
            await AttachmentPreparer.shared.remove(attachment)
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            while errors.count == 0, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertFalse(room.isSendQueueEnabled(), "the writer must park the unacknowledged PUT")
            try await writer.pause()
        }
        try await enqueueAndLoseAcknowledgment()
        let writerAttempts = server.transactionAttempts.count
        XCTAssertGreaterThan(writerAttempts, 0)
        XCTAssertEqual(server.sendCount, 1)
        XCTAssertEqual(server.uploadCount, 1)

        // Recreate client on the same SQLite store and wake SendQueue.
        let reader = try await ChatActionsHomeserver.client(endpoint: endpoint, directory: directory, token: "fixture-restored")
        let delivered = expectation(description: "Apple bridge observes the restored voice event")
        let transport = MatrixSDKAppleToDeviceTransport(client: reader)
        let subscription = try await transport.subscribeToSentEvents { roomID, eventID in
            if roomID == "!fixture:example.test", eventID == "$forwarded" { delivered.fulfill() }
        }
        defer { subscription.cancel() }
        await reader.enableAllSendQueues(enable: true)
        await fulfillment(of: [delivered], timeout: 15)
        XCTAssertGreaterThan(server.transactionAttempts.count, writerAttempts, "restored client must retry")
        XCTAssertEqual(Set(server.transactionAttempts).count, 1, "retry must reuse the original txnId")
        XCTAssertEqual(server.sendCount, 1, "Synapse dedup prevents a duplicate voice turn")
        XCTAssertEqual(server.uploadCount, 1, "already-uploaded media is reused from SQLite")
        try await reader.pause()
    }

    func testPinnedSDKReadsBothUpgradeLinksFromSync() async throws {
        let server = try ChatActionsHomeserver()
        let endpoint = try await server.start()
        defer { server.stop() }
        let client = try await ChatActionsHomeserver.client(endpoint: endpoint)
        let sync = try await SessionLifecycle.makeSyncService(client: client)
        await sync.start()
        let until = ContinuousClock.now.advanced(by: .seconds(6))
        let oldID = "!old:example.test"
        let newID = "!new:example.test"
        var old: Room?
        var new: Room?
        while ContinuousClock.now < until {
            old = try client.getRoom(roomId: oldID)
            new = try client.getRoom(roomId: newID)
            if old?.successorRoom()?.roomId == newID, new?.predecessorRoom()?.roomId == oldID { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        await sync.stop()
        XCTAssertEqual(old?.successorRoom()?.roomId, newID)
        XCTAssertEqual(new?.predecessorRoom()?.roomId, oldID)
        try await client.pause()
    }

    func testPinnedSDKReceivesEncryptedOwnerDocumentAndReplyOpensExactFileWithoutReplacement() async throws {
        let server = try ChatActionsHomeserver()
        let endpoint = try await server.start()
        defer { server.stop() }

        let roomID = "!fixture:example.test"
        let agentID = "@assistant:example.test"
        let alphaName = "\(UUID().uuidString.lowercased()).txt"
        let betaName = "\(UUID().uuidString.lowercased()).txt"
        let alphaPlaintext = Data("Synthetic owner document alpha.\n".utf8)
        let betaPlaintext = Data("Synthetic owner document beta.\n".utf8)

        let alphaEncrypted = try Self.encryptAttachmentV2(alphaPlaintext, mxc: "mxc://example.test/doc-alpha")
        let betaEncrypted = try Self.encryptAttachmentV2(betaPlaintext, mxc: "mxc://example.test/doc-beta")
        XCTAssertNotEqual(alphaEncrypted.ciphertext, alphaPlaintext)
        XCTAssertNotEqual(betaEncrypted.ciphertext, betaPlaintext)
        server.registerMedia(betaEncrypted.ciphertext, id: "doc-beta")

        server.registerEvent([
            "type": "m.room.message",
            "event_id": "$agent-reply",
            "room_id": roomID,
            "sender": agentID,
            "origin_server_ts": 2,
            "content": [
                "msgtype": "m.text",
                "body": "Attached the requested document.",
                "m.relates_to": ["m.in_reply_to": ["event_id": "$owner-turn"]],
            ],
        ], id: "$agent-reply")
        server.registerEvent([
            "type": "m.room.message",
            "event_id": "$doc-alpha",
            "room_id": roomID,
            "sender": agentID,
            "origin_server_ts": 3,
            "content": [
                "msgtype": "m.file",
                "body": alphaName,
                "info": ["mimetype": "application/octet-stream", "size": alphaPlaintext.count],
                "file": alphaEncrypted.fileObject,
            ],
        ], id: "$doc-alpha")
        server.registerEvent([
            "type": "m.room.message",
            "event_id": "$doc-beta",
            "room_id": roomID,
            "sender": agentID,
            "origin_server_ts": 4,
            "content": [
                "msgtype": "m.file",
                "body": betaName,
                "info": ["mimetype": "application/octet-stream", "size": betaPlaintext.count],
                "file": betaEncrypted.fileObject,
            ],
        ], id: "$doc-beta")

        let client = try await ChatActionsHomeserver.client(endpoint: endpoint)
        let room = try await client.joinRoomById(roomId: roomID)

        let replyEvent = try await room.loadOrFetchEvent(eventId: "$agent-reply")
        guard case let .messageLike(.roomMessage(.text(replyText), _)) = try replyEvent.content() else {
            return XCTFail("Expected owner reply event to parse as m.text")
        }
        XCTAssertEqual(replyText.body, "Attached the requested document.")

        let alphaEvent = try await room.loadOrFetchEvent(eventId: "$doc-alpha")
        guard case let .messageLike(.roomMessage(.file(alphaContent), _)) = try alphaEvent.content() else {
            return XCTFail("Expected encrypted m.file event to parse as a file message")
        }
        XCTAssertEqual(alphaContent.filename, alphaName)
        XCTAssertNil(alphaContent.caption)
        XCTAssertEqual(alphaContent.info?.mimetype, "application/octet-stream")
        XCTAssertEqual(alphaContent.info?.size, UInt64(alphaPlaintext.count))

        let betaEvent = try await room.loadOrFetchEvent(eventId: "$doc-beta")
        guard case let .messageLike(.roomMessage(.file(betaContent), _)) = try betaEvent.content() else {
            return XCTFail("Expected sibling encrypted m.file event to parse as a file message")
        }
        XCTAssertEqual(betaContent.filename, betaName)

        let alphaMedia = ChatMedia(
            sourceHandle: alphaContent.source.toJson(),
            mimetype: alphaContent.info?.mimetype,
            filename: alphaContent.filename,
            byteSize: alphaContent.info?.size
        )
        let betaMedia = ChatMedia(
            sourceHandle: betaContent.source.toJson(),
            mimetype: betaContent.info?.mimetype,
            filename: betaContent.filename,
            byteSize: betaContent.info?.size
        )
        XCTAssertEqual(alphaMedia.presentationKind(), .document)
        XCTAssertEqual(betaMedia.presentationKind(), .document)

        func download(_ media: ChatMedia) async throws -> LiveMediaFile {
            let handle = try await client.getMediaFile(
                mediaSource: try MediaSource.fromJson(json: media.sourceHandle),
                filename: media.filename, mimeType: media.mimetype ?? "application/octet-stream",
                useCache: true, tempDir: nil, progressWatcher: nil)
            return try LiveMediaFile(handle: handle)
        }

        // Only beta is available. A failed alpha open must never substitute beta.
        let presenter = ChatMediaPresenter()
        let unavailable = try XCTUnwrap(presenter.beginQuickLook(rowID: "$doc-alpha", media: alphaMedia))
        do {
            _ = try await download(alphaMedia)
            XCTFail("Missing attachment unexpectedly opened")
        } catch {
            presenter.cancelQuickLook(unavailable)
        }
        XCTAssertNil(presenter.quickLookFile)
        server.registerMedia(alphaEncrypted.ciphertext, id: "doc-alpha")
        let retry = try XCTUnwrap(presenter.beginQuickLook(rowID: "$doc-alpha", media: alphaMedia))
        let alphaLive = try await download(alphaMedia)
        XCTAssertTrue(presenter.finishQuickLook(alphaLive, for: retry))
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(presenter.quickLookFile?.url)), alphaPlaintext)
        presenter.quickLookFile = nil
        XCTAssertFalse(presenter.finishQuickLook(alphaLive, for: retry))
        let betaLive = try await download(betaMedia)

        XCTAssertEqual(alphaLive.url.lastPathComponent, alphaName)
        XCTAssertEqual(betaLive.url.lastPathComponent, betaName)
        XCTAssertNotEqual(alphaLive.url, betaLive.url)
        XCTAssertEqual(try Data(contentsOf: alphaLive.url), alphaPlaintext)
        XCTAssertEqual(try Data(contentsOf: betaLive.url), betaPlaintext)

        let reqAlpha = try XCTUnwrap(presenter.beginQuickLook(rowID: "$doc-alpha", media: alphaMedia))
        let reqBeta = try XCTUnwrap(presenter.beginQuickLook(rowID: "$doc-beta", media: betaMedia))
        XCTAssertTrue(presenter.finishQuickLook(betaLive, for: reqBeta))
        XCTAssertFalse(presenter.finishQuickLook(alphaLive, for: reqAlpha))
        XCTAssertEqual(presenter.quickLookFile?.url, betaLive.url)
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(presenter.quickLookFile?.url)), betaPlaintext)
        presenter.dismissAll()
        try await client.pause()
    }

    private static func encryptAttachmentV2(_ plaintext: Data, mxc: String) throws -> (ciphertext: Data, fileObject: [String: Any]) {
        var random = [UInt8](repeating: 0, count: 40)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
            throw NSError(domain: "OwnerDocumentFixture", code: 1)
        }
        let key = Data(random.prefix(32))
        let iv = Data(random.suffix(8)) + Data(repeating: 0, count: 8)
        var cryptor: CCCryptorRef?
        let created = key.withUnsafeBytes { keyBytes in
            iv.withUnsafeBytes { ivBytes in
                CCCryptorCreateWithMode(
                    CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
                    CCPadding(ccNoPadding), ivBytes.baseAddress, keyBytes.baseAddress, keyBytes.count,
                    nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &cryptor
                )
            }
        }
        guard created == kCCSuccess, let cryptor else { throw NSError(domain: "OwnerDocumentFixture", code: 2) }
        defer { CCCryptorRelease(cryptor) }
        var ciphertext = Data(count: plaintext.count)
        var written = 0
        let status = ciphertext.withUnsafeMutableBytes { output in
            plaintext.withUnsafeBytes { input in
                CCCryptorUpdate(cryptor, input.baseAddress, input.count, output.baseAddress, output.count, &written)
            }
        }
        guard status == kCCSuccess, written == plaintext.count else {
            throw NSError(domain: "OwnerDocumentFixture", code: 3)
        }
        let unpadded: (Data) -> String = { $0.base64EncodedString().replacingOccurrences(of: "=", with: "") }
        let encodedKey = unpadded(key)
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        let sha256 = unpadded(Data(SHA256.hash(data: ciphertext)))
        let fileObject: [String: Any] = [
            "v": "v2",
            "url": mxc,
            "iv": unpadded(iv),
            "hashes": ["sha256": sha256],
            "key": [
                "kty": "oct",
                "alg": "A256CTR",
                "k": encodedKey,
                "key_ops": ["encrypt", "decrypt"],
                "ext": true,
            ],
        ]
        return (ciphertext, fileObject)
    }
}

private final class LifecycleFixtureHandle: TaskHandle, @unchecked Sendable {
    override func cancel() {}
}

private final class LifecycleFixtureService: SyncService, @unchecked Sendable {
    @MainActor private(set) var starts = 0
    @MainActor private(set) var stops = 0
    @MainActor var onStart: (() -> Void)?
    private(set) var observer: SyncServiceStateObserver?
    override func state(listener: SyncServiceStateObserver) -> TaskHandle {
        observer = listener
        return LifecycleFixtureHandle(noHandle: .init())
    }
    override func start() async {
        await MainActor.run {
            starts += 1
            onStart?()
        }
    }
    override func stop() async { await MainActor.run { stops += 1 } }
}

private final class LifecycleFixtureClient: Client, @unchecked Sendable {
    @MainActor private(set) var wakes = [Bool]()
    @MainActor var onWake: (() -> Void)?

    override func rooms() -> [Room] { [] }
    private(set) var listener: SendQueueRoomErrorListener?
    override func subscribeToSendQueueStatus(listener: SendQueueRoomErrorListener) -> TaskHandle {
        self.listener = listener
        return LifecycleFixtureHandle(noHandle: .init())
    }
    override func subscribeToSendQueueUpdates(listener: SendQueueRoomUpdateListener) async throws -> TaskHandle {
        LifecycleFixtureHandle(noHandle: .init())
    }
    override func enableAllSendQueues(enable: Bool) async {
        await MainActor.run {
            wakes.append(enable)
            onWake?()
        }
    }
}

private final class QueueErrorRecorder: SendQueueRoomErrorListener, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded = [String]()

    var count: Int { lock.withLock { recorded.count } }
    var messages: [String] { lock.withLock { recorded } }

    func onError(roomId: String, error: ClientError) {
        lock.withLock { recorded.append("\(roomId): \(error)") }
    }
}

private final class PreviewFixtureRoom: Room, @unchecked Sendable {
    private let encryption: EncryptionState
    private(set) var encryptionReads = 0
    private(set) var powerReads = 0
    var canNotify = true

    init(_ encryption: EncryptionState) {
        self.encryption = encryption
        super.init(noHandle: Room.NoHandle())
    }

    required init(unsafeFromHandle handle: UInt64) { fatalError("Fixture has no Rust handle") }
    override func membership() -> Membership { .joined }
    override func successorRoom() -> SuccessorRoom? { nil }
    override func ownUserId() -> String { "@me:example.test" }
    override func encryptionState() -> EncryptionState { encryption }
    override func latestEncryptionState() async throws -> EncryptionState {
        encryptionReads += 1
        return encryption
    }
    override func getPowerLevels() async throws -> RoomPowerLevels {
        powerReads += 1
        return FixturePowers(canNotify: canNotify)
    }
}

private final class FixturePowers: RoomPowerLevels, @unchecked Sendable {
    let canNotify: Bool

    init(canNotify: Bool) {
        self.canNotify = canNotify
        super.init(noHandle: RoomPowerLevels.NoHandle())
    }

    required init(unsafeFromHandle handle: UInt64) { fatalError("Fixture has no Rust handle") }
    override func canUserTriggerRoomNotification(userId: String) throws -> Bool { canNotify }
    override func canUserSendMessage(userId: String, message: MessageLikeEventType) throws -> Bool { true }
}
