import AtumChat
import AtumNativeAPI
@testable import AtumMobile
import Foundation
import enum MatrixRustSDK.ClientError
import XCTest

@MainActor
final class CaptureDeliveryTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let owner = CaptureQueue.Owner(account: ShareAccount(userID: "@owner:test", generation: UUID()),
                                           deviceID: "FIXTUREDEVICE")
    private let roomID = "!voiceCapture:matrix.example"

    func testRelaunchReusesCiphertextAndReconcileFindsOriginalBeforeIntakeCleanup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = CaptureContractFixture.id
        let queue = CaptureQueue(root: root)
        let files = try enqueue(in: queue)
        var date = start
        var uploads: [Data] = []
        var submitted = 0
        var scans = 0
        var intakes = 0
        let operations = CaptureDelivery.Operations(
            ensureRoom: { self.roomID },
            upload: { data, _ in
                uploads.append(data)
                if uploads.count == 1 { throw URLError(.networkConnectionLost) }
                return "mxc://matrix.example/ciphertextId"
            },
            latestEvent: { _ in "$anchor" },
            sendCapture: { _, _, _, _, _, willSubmit in
                try willSubmit()
                submitted += 1
                throw URLError(.networkConnectionLost)
            },
            sendReceipt: { _, _, willSubmit in
                try willSubmit()
                return "$terminalReceipt"
            },
            reconcile: { _, match, boundary in
                XCTAssertEqual(match, .capture(id))
                XCTAssertEqual(boundary, "$anchor")
                scans += 1
                return .found("$recordedEvent")
            },
            intake: { input in
                intakes += 1
                XCTAssertEqual(input.eventId, "$recordedEvent")
                XCTAssertEqual(input.startDeviceId, self.owner.deviceID)
                return try CaptureContractFixture.job("status_R1")
            },
            status: { _ in [] }
        )
        func delivery(_ queue: CaptureQueue) -> CaptureDelivery {
            .init(queue: queue, root: root, owner: owner, operations: operations, isCurrent: { true }, now: { date })
        }
        try await delivery(queue).deliver(consentVersion: 1, locale: "vi", syncObservedAt: nil)
        let originalDescriptor = try Data(contentsOf: files.descriptor)
        XCTAssertEqual(uploads.count, 1)

        let relaunched = CaptureQueue(root: root, now: { date })
        let resumed = delivery(relaunched)
        date = start + 6
        try await resumed.deliver(consentVersion: 1, locale: "en", syncObservedAt: nil)
        XCTAssertEqual(uploads.count, 2)
        XCTAssertEqual(uploads[0], uploads[1])
        XCTAssertEqual(try Data(contentsOf: files.descriptor), originalDescriptor)
        XCTAssertEqual(submitted, 1)
        XCTAssertEqual(intakes, 0)

        date += 119
        try await resumed.deliver(consentVersion: 1, locale: "en", syncObservedAt: date)
        XCTAssertEqual(scans, 0)
        XCTAssertEqual(submitted, 1)
        date += 1
        try await resumed.deliver(consentVersion: 1, locale: "en", syncObservedAt: date)
        XCTAssertEqual(scans, 1)
        XCTAssertEqual(submitted, 1)
        XCTAssertEqual(intakes, 1)
        XCTAssertEqual(try relaunched.items(owner: owner).first?.state, .intakeAccepted)
        for url in [files.caf, files.ogg, files.encrypted, files.descriptor] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }
        // The intake route records the same late network ACK, and only its job reports processing.
        let evidence = try XCTUnwrap(resumed.deliveryEvidence().first)
        XCTAssertEqual(evidence.route, .intake)
        XCTAssertEqual(evidence.eventID, "$recordedEvent")
        XCTAssertEqual(evidence.acknowledgement, .historyCheck)
        XCTAssertEqual(evidence.acknowledgedAt, date)
        XCTAssertEqual(evidence.submittedAt, start + 6)
        let recordings = VoiceCaptureSettingsState.projectRecordings(
            queue: try relaunched.items(owner: owner), evidence: [evidence], jobs: try resumed.jobs())
        XCTAssertEqual(recordings.map(\.delivery), [.delivered(at: date)])
        XCTAssertEqual(recordings.map(\.processing), [.done])
        XCTAssertEqual(VoiceCaptureSettingsState.projectRecordings(
            queue: try relaunched.items(owner: owner), evidence: [evidence]).map(\.processing), [.notReported],
                       "an acknowledged event without a reported job is never shown as processed")

        try await resumed.postReceipts(syncObservedAt: date, body: { _ in "Saved to Inbox" })
        XCTAssertEqual(try relaunched.items(owner: owner).first?.receiptPosted, true)
        date += 7 * 24 * 60 * 60 - 1
        try await relaunched.recover()
        XCTAssertEqual(try relaunched.items(owner: owner).first?.state, .intakeAccepted)
        date += 1
        try await relaunched.recover()
        XCTAssertTrue(try relaunched.items(owner: owner).isEmpty)
    }

    func testMediaLimitHoldsCaptureAcrossRelaunch() async throws {
        try await assertHeld("mediaTooLarge", failedUpload: { _ in throw CaptureDelivery.Failure.mediaTooLarge })
    }

    func testUploadWaitRetiresOnTimeoutAndCancellationBeforeSDKReturns() async throws {
        for cancel in [false, true] {
            let (started, signal) = AsyncStream<Void>.makeStream()
            var pending: CheckedContinuation<String, Never>?
            let task = Task {
                try await CaptureDelivery.awaitMediaUpload(timeout: cancel ? .seconds(10) : .milliseconds(50)) {
                    await withCheckedContinuation { continuation in
                        pending = continuation
                        signal.yield(())
                    }
                }
            }
            for await _ in started { break }
            if cancel { task.cancel() }
            do {
                _ = try await task.value
                XCTFail("A retired upload must not return a media URL")
            } catch is CancellationError {
                XCTAssertTrue(cancel)
            } catch let error as URLError {
                XCTAssertFalse(cancel)
                XCTAssertEqual(error.code, .timedOut)
            }
            pending?.resume(returning: "mxc://matrix.example/late")
        }
    }

    func testNonJSONUpload413HoldsCaptureAcrossRelaunch() async throws {
        try await assertHeld("mediaTooLarge", failedUpload: { _ in
            throw CaptureDelivery.mapMediaUploadError(
                ClientError.Generic(msg: "HTTP 413 Payload Too Large", details: nil)
            )
        })
        try await assertHeld("mediaTooLarge", failedUpload: { _ in
            throw CaptureDelivery.mapMediaUploadError(
                ClientError.MatrixApi(kind: .tooLarge, code: "M_TOO_LARGE", msg: "Too large", details: nil)
            )
        })
    }

    func testIntake413HoldsSentCaptureAcrossRelaunch() async throws {
        try await assertHeld("mediaTooLarge", rejectIntake: true)
    }

    func testRoomChangeHoldsCaptureAcrossRelaunch() async throws {
        try await assertHeld("roomChanged", changeRoom: true, failedUpload: { _ in
            throw URLError(.networkConnectionLost)
        })
    }

    private func assertHeld(_ expected: String, changeRoom: Bool = false, rejectIntake: Bool = false,
                            failedUpload: (@MainActor (Data) async throws -> String)? = nil) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let files = try enqueue(in: queue)
        var date = start
        var room = roomID
        var roomLookups = 0
        var uploads = 0
        var sends = 0
        var intakes = 0
        let operations = CaptureDelivery.Operations(
            ensureRoom: {
                roomLookups += 1
                return room
            },
            upload: { bytes, _ in
                uploads += 1
                if let failedUpload { return try await failedUpload(bytes) }
                return "mxc://matrix.example/ciphertextId"
            },
            latestEvent: { _ in "$anchor" },
            sendCapture: { _, _, _, _, _, willSubmit in
                sends += 1
                try willSubmit()
                return "$capture"
            },
            sendReceipt: { _, _, _ in throw CaptureQueue.Failure.invalidState },
            reconcile: { _, _, _ in throw CaptureQueue.Failure.invalidState },
            intake: { _ in
                intakes += 1
                throw CaptureIntakeClient.Failure(status: 413, code: nil)
            },
            status: { _ in [] }
        )
        func delivery(_ queue: CaptureQueue) -> CaptureDelivery {
            .init(queue: queue, root: root, owner: owner, operations: operations, isCurrent: { true }, now: { date })
        }
        let original = delivery(queue)
        try await original.deliver(consentVersion: 1, locale: "en", syncObservedAt: nil)
        if changeRoom {
            XCTAssertEqual(try original.nextDeliveryRetry(), start + 5)
            date += 5
            room = "!newCaptureRoom:matrix.example"
            try await original.deliver(consentVersion: 1, locale: "en", syncObservedAt: nil)
        }
        let held = try XCTUnwrap(queue.items(owner: owner).first)
        XCTAssertEqual(held.lastError, expected)
        XCTAssertEqual(held.state, rejectIntake ? .sent : .uploading)
        XCTAssertNil(try original.nextDeliveryRetry())
        let retained = [files.caf, files.ogg, files.encrypted, files.descriptor,
                        files.directory.appendingPathComponent("meta.json"),
                        files.directory.appendingPathComponent("delivery.json")]
        let data = try retained.map { try Data(contentsOf: $0) }

        let relaunchedQueue = CaptureQueue(root: root, now: { date })
        let relaunched = delivery(relaunchedQueue)
        date += 8 * 24 * 60 * 60
        try await relaunchedQueue.recover()
        for _ in 0..<2 {
            try await relaunched.deliver(consentVersion: 1, locale: "en", syncObservedAt: date)
            XCTAssertNil(try relaunched.nextDeliveryRetry())
        }
        XCTAssertEqual(try relaunchedQueue.items(owner: owner).first?.lastError, expected)
        XCTAssertEqual(try retained.map { try Data(contentsOf: $0) }, data)
        XCTAssertEqual(roomLookups, changeRoom ? 2 : 1)
        XCTAssertEqual(uploads, 1)
        XCTAssertEqual(sends, rejectIntake ? 1 : 0)
        XCTAssertEqual(intakes, rejectIntake ? 1 : 0)
    }

    func testCompleteNegativeReconcileAllowsExactlyOneResend() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        _ = try enqueue(in: queue)
        var date = start
        var sends = 0
        var intakes = 0
        var scans: [CaptureReconcile.Result] = []
        var visible = false
        let sender = owner.account.userID
        let matchID = CaptureContractFixture.id
        let marker = """
            {"type":"m.room.message","content":{"msgtype":"m.audio","io.atum.capture":{"v":1,"id":"\(matchID.uuidString.lowercased())"}}}
            """
        let operations = CaptureDelivery.Operations(
            ensureRoom: { self.roomID },
            upload: { _, _ in "mxc://matrix.example/ciphertextId" },
            latestEvent: { _ in "$anchor" },
            sendCapture: { _, _, _, _, _, willSubmit in
                try willSubmit()
                sends += 1
                throw URLError(.networkConnectionLost)
            },
            sendReceipt: { _, _, _ in throw CaptureQueue.Failure.invalidState },
            reconcile: { _, match, boundary in
                XCTAssertEqual(match, .capture(matchID))
                XCTAssertEqual(boundary, "$anchor")
                let result = try await CaptureReconcile.scan(sender: sender, match: match, boundary: boundary, read: { _ in
                    let ids = visible ? ["$resent", "$reaction", "$redaction", "$anchor"] : ["$reaction", "$redaction", "$anchor"]
                    return .init(chunk: ids.map { .init(event_id: $0, sender: sender, type: "m.room.encrypted") }, end: nil)
                }, decrypt: { id in
                    switch id {
                    case "$reaction": return try .init(json: #"{"type":"m.reaction","content":{}}"#)
                    case "$redaction": return try .init(json: #"{"type":"m.room.redaction","content":{}}"#)
                    default: return try .init(json: marker)
                    }
                })
                scans.append(result)
                return result
            },
            intake: { request in
                intakes += 1
                XCTAssertEqual(request.eventId, "$resent")
                return try CaptureContractFixture.job("status_received")
            },
            status: { _ in [] }
        )
        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, operations: operations,
                                       isCurrent: { true }, now: { date })
        try await delivery.deliver(consentVersion: 1, locale: "en", syncObservedAt: nil)
        XCTAssertEqual(sends, 1)
        date += 120
        try await delivery.deliver(consentVersion: 1, locale: "en", syncObservedAt: date)
        XCTAssertEqual(sends, 2)
        date += 120
        try await delivery.deliver(consentVersion: 1, locale: "en", syncObservedAt: date)
        XCTAssertEqual(sends, 2)
        XCTAssertEqual(intakes, 0)
        visible = true
        try await delivery.deliver(consentVersion: 1, locale: "en", syncObservedAt: date)
        XCTAssertEqual(scans, [.absent, .absent, .found("$resent")])
        XCTAssertEqual(sends, 2)
        XCTAssertEqual(intakes, 1)
        XCTAssertEqual(try queue.items(owner: owner).first?.state, .intakeAccepted)
    }

    func testReceiptFailureStillPrunesExpiredSidecarAndRetainsCursor() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var date = start
        let store = CaptureStatusStore(root: root, owner: owner, now: { date })
        let expired = try CaptureContractFixture.job("status_R1")
        let expiredID = try XCTUnwrap(expired.captureID)
        try store.persistPage([expired])
        var posted = try XCTUnwrap(store.record(expiredID))
        try posted.receipts[0].send.submitting(at: date)
        try posted.receipts[0].send.posted("$receipt")
        try store.save(posted)

        date += 7 * 24 * 60 * 60
        let freshID = UUID()
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(expired)) as? [String: Any])
        payload["captureId"] = freshID.uuidString.lowercased()
        payload["statusRevision"] = expired.statusRevision + 1
        let fresh = try JSONDecoder().decode(CaptureJob.self, from: JSONSerialization.data(withJSONObject: payload))
        try store.persistPage([fresh])
        let operations = CaptureDelivery.Operations(
            ensureRoom: { throw CaptureRoomFailure.unavailable },
            upload: { _, _ in throw CaptureRoomFailure.unavailable },
            latestEvent: { _ in nil },
            sendCapture: { _, _, _, _, _, _ in throw CaptureRoomFailure.unavailable },
            sendReceipt: { _, _, _ in throw URLError(.networkConnectionLost) },
            reconcile: { _, _, _ in .incomplete },
            intake: { _ in throw CaptureRoomFailure.unavailable },
            status: { _ in [] }
        )
        let delivery = CaptureDelivery(queue: CaptureQueue(root: root), root: root, owner: owner,
                                       operations: operations, isCurrent: { true }, now: { date })
        do {
            try await delivery.postReceipts(syncObservedAt: date)
            XCTFail("Expected the fresh receipt failure")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .networkConnectionLost)
        }
        XCTAssertNil(try store.record(expiredID))
        XCTAssertNotNil(try store.record(freshID))
        XCTAssertEqual(try store.cursor, fresh.statusRevision)
    }

    private func enqueue(in queue: CaptureQueue) throws -> CaptureQueue.Files {
        let id = CaptureContractFixture.id
        let caf = try queue.begin(id: id, owner: owner, recordedAt: start, timeZone: .gmt, source: .control)
        try Data([1]).write(to: caf)
        let files = try queue.files(id: id, owner: owner)
        try CaptureContractFixture.oggHeader.write(to: files.ogg)
        try queue.markEncoding(id)
        try queue.enqueue(id, metadata: XCTUnwrap(VoiceNoteMetadata(duration: 500, waveform: [12])))
        return files
    }

    func testEveryShellOperationCarriesBothBearerHeadersAndUsesP1RouteShape() async throws {
        let fixture = try JSONDecoder().decode(CaptureIntake.self, from: CaptureContractFixture.payload("intake"))
        let accepted = try CaptureContractFixture.job("status_received")
        let envelope = try JSONSerialization.data(withJSONObject: [
            "job": JSONSerialization.jsonObject(with: JSONEncoder().encode(accepted))
        ])
        var requests: [URLRequest] = []
        let api = CaptureIntakeClient(isCurrent: { true },
                                      binding: { .init(accountBearer: "account-bearer", matrixBearer: "matrix-bearer") },
                                      transport: { request in
            requests.append(request)
            if request.httpMethod == "GET" { return (Data("{\"jobs\":[]}".utf8), 200) }
            switch request.url?.lastPathComponent {
            case "captures", "decision": return (envelope, 200)
            case "cancel": return (try CaptureContractFixture.payload("command_stop_requested_response"), 202)
            default: return (Data(), 204)
            }
        })
        try await api.register(roomID: accepted.roomId)
        _ = try await api.intake(fixture)
        _ = try await api.status(since: 3)
        _ = try await api.decide(captureID: CaptureContractFixture.id,
                                 .init(action: .inbox, agentUserId: nil, transcriptSha256: String(repeating: "a", count: 64)))
        let outcome = try await api.cancel(captureID: CaptureContractFixture.id)
        XCTAssertEqual(outcome, .stopRequested)
        try await api.revokeGrant(captureID: CaptureContractFixture.id)
        try await api.setAliases(agentUserID: "@test_assistant:matrix.example", aliases: ["helper"])
        XCTAssertEqual(requests.compactMap(\.httpMethod), ["PUT", "POST", "GET", "POST", "POST", "DELETE", "PUT"])
        XCTAssertEqual(requests[2].url?.query, "since=3")
        XCTAssertNil(requests[5].httpBody)
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer account-bearer")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Atum-Matrix-Authorization"), "Bearer matrix-bearer")
            XCTAssertEqual(request.url?.host, "api.atumplatform.com")
            XCTAssertTrue(request.url?.path.hasPrefix("/api/matrix/v1/captures") == true)
        }
        let body = try XCTUnwrap(requests[1].httpBody)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertNil(object["authenticated"])
        XCTAssertEqual(object["startDeviceId"] as? String, "FIXTUREDEVICE")
    }

    func testStatusPollRefusalPreservesQueuedCommandAndSuspendsPollingUntilResumed() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        var date = start
        var statusCalls = 0
        var nextStatusResult: Result<[CaptureJob], any Error> = .success([])
        let queuedJob = CaptureJob(
            jobId: "job-queued-1",
            captureId: CaptureContractFixture.id.uuidString.lowercased(),
            roomId: roomID,
            eventId: "$captureEvent",
            postingDeviceId: owner.deviceID,
            deviceBound: true,
            statusRevision: 7,
            state: .command,
            receipt: nil,
            command: .init(state: .queued, agentUserId: "@agent:test", dispatchAfter: nil,
                           roomId: roomID, eventId: nil, reason: nil),
            reason: nil,
            transcript: nil,
            transcriptSha256: nil,
            candidateAgentUserIds: nil,
            expiresAt: nil
        )
        let operations = CaptureDelivery.Operations(
            ensureRoom: { self.roomID },
            upload: { _, _ in "mxc://matrix.example/unused" },
            latestEvent: { _ in nil },
            sendCapture: { _, _, _, _, _, _ in "$unused" },
            sendReceipt: { _, _, _ in "$unused" },
            reconcile: { _, _, _ in .absent },
            intake: { _ in queuedJob },
            status: { _ in
                statusCalls += 1
                return try nextStatusResult.get()
            }
        )
        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, operations: operations,
                                       isCurrent: { true }, now: { date })
        try delivery.recordDecision(queuedJob)
        XCTAssertEqual(try delivery.nextStatusPollDelay(), 2)

        // Flag-off 404 preserves the queued command and suspends polling.
        nextStatusResult = .failure(CaptureIntakeClient.Failure(status: 404, code: nil))
        do {
            try await delivery.pollStatus()
            XCTFail("Expected 404 refusal")
        } catch let error as CaptureIntakeClient.Failure {
            XCTAssertEqual(error.status, 404)
        }
        XCTAssertEqual(statusCalls, 1)
        XCTAssertEqual(try delivery.jobs().first?.command?.state, .queued)
        XCTAssertNil(try delivery.nextStatusPollDelay())
        try await delivery.pollStatus()
        XCTAssertEqual(statusCalls, 1)

        // Resuming restores polling; 403 refusal suspends again while keeping the queued command.
        delivery.resumeStatusPolling()
        XCTAssertEqual(try delivery.nextStatusPollDelay(), 2)
        nextStatusResult = .failure(CaptureIntakeClient.Failure(status: 403, code: "forbidden"))
        do {
            try await delivery.pollStatus()
            XCTFail("Expected 403 refusal")
        } catch let error as CaptureIntakeClient.Failure {
            XCTAssertEqual(error.status, 403)
        }
        XCTAssertEqual(statusCalls, 2)
        XCTAssertEqual(try delivery.jobs().first?.command?.state, .queued)
        XCTAssertNil(try delivery.nextStatusPollDelay())

        // Transient failure backs off and resets cleanly on the next successful poll.
        delivery.resumeStatusPolling()
        nextStatusResult = .failure(URLError(.timedOut))
        do {
            try await delivery.pollStatus()
            XCTFail("Expected timeout")
        } catch is URLError {}
        XCTAssertEqual(statusCalls, 3)
        XCTAssertEqual(try delivery.nextStatusPollDelay(), 4)
        try await delivery.pollStatus()
        XCTAssertEqual(statusCalls, 3)

        date += 4
        nextStatusResult = .success([])
        try await delivery.pollStatus()
        XCTAssertEqual(statusCalls, 4)
        XCTAssertEqual(try delivery.nextStatusPollDelay(), 2)
    }
}

@MainActor
final class CaptureHermesDeliveryTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let owner = CaptureQueue.Owner(account: ShareAccount(userID: "@owner:test", generation: UUID()),
                                           deviceID: "HERMES-DEVICE")
    private let primary = CaptureDestination(assistantUserID: "@atum:test", roomID: "!atum:test",
                                             name: "Atum", isPrimary: true)
    private let secondary = CaptureDestination(assistantUserID: "@test_assistant:test", roomID: "!test_assistant:test",
                                               name: "Test Assistant", isPrimary: false)

    func testDeliversDirectlyToPrimaryAndSwitchedSecondaryAssistant() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let primaryID = UUID()
        let secondaryID = UUID()
        let primaryFiles = try enqueue(primaryID, in: queue, target: nil)
        let secondaryFiles = try enqueue(secondaryID, in: queue, target: primary)
        try queue.setTarget(id: secondaryID, owner: owner,
                            assistantUserID: secondary.assistantUserID, roomID: secondary.roomID)

        var sentTargets: [(UUID, CaptureDestination, VoiceNoteProvider, Bool)] = []
        let ops = CaptureDelivery.AssistantDeliveryOperations(
            resolveTarget: { item in
                if item.targetAssistantUserID == self.secondary.assistantUserID {
                    return .resolved(self.secondary)
                }
                return .resolved(self.primary)
            },
            admitsAIConsent: { _ in true },
            checkTranscriptionConsent: { _ in .allowed(.openai) },
            verifyAssistantRoom: { $0.roomID == self.primary.roomID ? false : true },
            upload: { _, target in
                let token = target.name.lowercased().replacingOccurrences(of: " ", with: "_")
                return "mxc://test/\(token)Media"
            },
            latestEvent: { _ in "$anchor" },
            sendVoiceNote: { _, _, provider, _, target, verifiedEncrypted, marker, willSubmit in
                try willSubmit()
                sentTargets.append((UUID(uuidString: marker.id)!, target, provider, verifiedEncrypted))
                let token = target.name.lowercased().replacingOccurrences(of: " ", with: "_")
                return "$event-\(token)"
            },
            reconcile: { _, _, _ in .absent }
        )
        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: ops,
                                       isCurrent: { true }, now: { self.start })
        try await delivery.deliverToAssistant(syncObservedAt: start)

        XCTAssertEqual(sentTargets.count, 2)
        let byID = Dictionary(uniqueKeysWithValues: sentTargets.map { ($0.0, ($0.1, $0.2, $0.3)) })
        let primarySent = try XCTUnwrap(byID[primaryID])
        XCTAssertEqual(primarySent.0, primary)
        XCTAssertEqual(primarySent.1, .openai)
        XCTAssertEqual(primarySent.2, false)
        let secondarySent = try XCTUnwrap(byID[secondaryID])
        XCTAssertEqual(secondarySent.0, secondary)
        XCTAssertEqual(secondarySent.1, .openai)
        XCTAssertEqual(secondarySent.2, true)

        let stored = try queue.items(owner: owner)
        let storedByID = Dictionary(uniqueKeysWithValues: stored.map { ($0.id, $0) })
        XCTAssertEqual(storedByID[primaryID]?.state, .intakeAccepted)
        XCTAssertEqual(storedByID[primaryID]?.receiptPosted, true)
        XCTAssertEqual(storedByID[primaryID]?.eventID, "$event-atum")
        XCTAssertEqual(storedByID[secondaryID]?.state, .intakeAccepted)
        XCTAssertEqual(storedByID[secondaryID]?.receiptPosted, true)
        XCTAssertEqual(storedByID[secondaryID]?.eventID, "$event-test_assistant")
        for files in [primaryFiles, secondaryFiles] {
            for url in [files.caf, files.ogg, files.encrypted, files.descriptor,
                        files.directory.appendingPathComponent("delivery.json")] {
                XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            }
        }
    }

    func testReconcileRecognizesLegacyPlaintextHistoryWithoutResending() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = CaptureContractFixture.id
        _ = try enqueue(id, in: queue, target: primary)
        var date = start
        var uploads = 0
        var sends = 0
        var reconciles = 0

        let serverHistoryJSON = """
        {
          "chunk": [
            {
              "event_id": "$sentBeforeCrash",
              "sender": "\(owner.account.userID)",
              "type": "m.room.message",
              "content": {
                "msgtype": "m.audio",
                "io.atum.capture": {"v": 1, "id": "\(id.uuidString.lowercased())"}
              }
            },
            {
              "event_id": "$anchor",
              "sender": "\(owner.account.userID)",
              "type": "m.room.message",
              "content": {"msgtype": "m.text"}
            }
          ]
        }
        """
        let page = try JSONDecoder().decode(CaptureReconcile.Page.self, from: Data(serverHistoryJSON.utf8))

        let ops = CaptureDelivery.AssistantDeliveryOperations(
            resolveTarget: { _ in .resolved(self.primary) },
            admitsAIConsent: { _ in true },
            checkTranscriptionConsent: { _ in .allowed(.groq) },
            verifyAssistantRoom: { _ in true },
            upload: { _, _ in
                uploads += 1
                return "mxc://test/media1"
            },
            latestEvent: { _ in "$anchor" },
            sendVoiceNote: { _, _, _, _, _, _, _, willSubmit in
                try willSubmit()
                sends += 1
                throw URLError(.networkConnectionLost)
            },
            reconcile: { _, match, boundary in
                reconciles += 1
                return try await CaptureReconcile.scan(
                    sender: self.owner.account.userID,
                    match: match,
                    boundary: boundary,
                    read: { _ in page },
                    decrypt: { _ in XCTFail("Plaintext assistant room should match directly"); return nil }
                )
            }
        )
        let first = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: ops,
                                    isCurrent: { true }, now: { date })
        try await first.deliverToAssistant(syncObservedAt: nil)
        XCTAssertEqual(uploads, 1)
        XCTAssertEqual(sends, 1)
        XCTAssertEqual(reconciles, 0)

        // Relaunch after crash: once sync observes >= 120 s after attempt, reconcile finds the event without resending.
        let relaunched = CaptureQueue(root: root, now: { date })
        let resumed = CaptureDelivery(queue: relaunched, root: root, owner: owner, assistantOperations: ops,
                                      isCurrent: { true }, now: { date })
        date += 120
        try await resumed.deliverToAssistant(syncObservedAt: date)
        XCTAssertEqual(uploads, 1, "ciphertext upload must not repeat")
        XCTAssertEqual(reconciles, 1)
        XCTAssertEqual(sends, 1, "reconcile must prevent duplicate voice note send")
        let item = try XCTUnwrap(relaunched.items(owner: owner).first)
        XCTAssertEqual(item.state, .intakeAccepted)
        XCTAssertEqual(item.eventID, "$sentBeforeCrash")
    }

    func testMissingTranscriptionConsentHoldsSafelyThenGrantAndRetryDelivers() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        let files = try enqueue(id, in: queue, target: secondary)
        var consented = false
        var uploads = 0
        var sends = 0

        let ops = CaptureDelivery.AssistantDeliveryOperations(
            resolveTarget: { _ in .resolved(self.secondary) },
            admitsAIConsent: { _ in true },
            checkTranscriptionConsent: { _ in consented ? .allowed(.openai) : .required(.openai) },
            verifyAssistantRoom: { _ in true },
            upload: { _, _ in
                uploads += 1
                return "mxc://test/media2"
            },
            latestEvent: { _ in "$anchor" },
            sendVoiceNote: { _, _, _, _, _, _, _, willSubmit in
                try willSubmit()
                sends += 1
                return "$sentAfterConsent"
            },
            reconcile: { _, _, _ in .absent }
        )
        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: ops,
                                       isCurrent: { true }, now: { self.start })

        try await delivery.deliverToAssistant(syncObservedAt: start)
        let held = try XCTUnwrap(queue.items(owner: owner).first)
        XCTAssertEqual(held.lastError, "transcriptionConsentRequired")
        XCTAssertTrue(held.isHeld)
        XCTAssertEqual(uploads, 0)
        XCTAssertEqual(sends, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.ogg.path), "audio must never be dropped on consent hold")
        XCTAssertNil(try delivery.nextDeliveryRetry(), "held item must not spin retries")

        // Granting transcription consent and clearing the hold delivers on the next pass.
        consented = true
        try queue.updateDelivery(id: id, owner: owner) { $0.lastError = nil }
        try await delivery.deliverToAssistant(syncObservedAt: start)
        XCTAssertEqual(uploads, 1)
        XCTAssertEqual(sends, 1)
        let accepted = try XCTUnwrap(queue.items(owner: owner).first)
        XCTAssertEqual(accepted.state, .intakeAccepted)
        XCTAssertEqual(accepted.eventID, "$sentAfterConsent")
    }

    func testAIProviderConsentGateBlocksDeliveryWithoutDroppingAudio() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        let files = try enqueue(id, in: queue, target: primary)
        var aiAllowed = false
        var uploads = 0
        var sends = 0

        let ops = CaptureDelivery.AssistantDeliveryOperations(
            resolveTarget: { _ in .resolved(self.primary) },
            admitsAIConsent: { _ in aiAllowed },
            checkTranscriptionConsent: { _ in .allowed(.openai) },
            verifyAssistantRoom: { _ in true },
            upload: { _, _ in
                uploads += 1
                return "mxc://test/media3"
            },
            latestEvent: { _ in "$anchor" },
            sendVoiceNote: { _, _, _, _, _, _, _, willSubmit in
                try willSubmit()
                sends += 1
                return "$sentAfterAI"
            },
            reconcile: { _, _, _ in .absent }
        )
        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: ops,
                                       isCurrent: { true }, now: { self.start })

        try await delivery.deliverToAssistant(syncObservedAt: start)
        XCTAssertEqual(uploads, 0)
        XCTAssertEqual(sends, 0)
        let waiting = try XCTUnwrap(queue.items(owner: owner).first)
        XCTAssertEqual(waiting.state, .queued)
        XCTAssertFalse(waiting.isHeld)
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.ogg.path))

        aiAllowed = true
        try await delivery.deliverToAssistant(syncObservedAt: start)
        XCTAssertEqual(uploads, 1)
        XCTAssertEqual(sends, 1)
        XCTAssertEqual(try queue.items(owner: owner).first?.state, .intakeAccepted)
    }

    func testPendingHydrationWaitsWithoutHoldingThenDeliversOrHoldsWhenUnavailable() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        _ = try enqueue(id, in: queue, target: secondary)
        var resolution = CaptureDelivery.TargetResolution.pendingHydration
        var sends = 0

        let ops = CaptureDelivery.AssistantDeliveryOperations(
            resolveTarget: { _ in resolution },
            admitsAIConsent: { _ in true },
            checkTranscriptionConsent: { _ in .allowed(.openai) },
            verifyAssistantRoom: { _ in true },
            upload: { _, _ in "mxc://test/media4" },
            latestEvent: { _ in "$anchor" },
            sendVoiceNote: { _, _, _, _, _, _, _, willSubmit in
                try willSubmit()
                sends += 1
                return "$sent"
            },
            reconcile: { _, _, _ in .absent }
        )
        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: ops,
                                       isCurrent: { true }, now: { self.start })

        try await delivery.deliverToAssistant(syncObservedAt: start)
        let hydratedWait = try XCTUnwrap(queue.items(owner: owner).first)
        XCTAssertEqual(hydratedWait.state, .queued)
        XCTAssertEqual(hydratedWait.attempts, 0)
        XCTAssertNil(hydratedWait.lastError)
        XCTAssertEqual(sends, 0)

        resolution = .unavailable
        try await delivery.deliverToAssistant(syncObservedAt: start)
        let unavailable = try XCTUnwrap(queue.items(owner: owner).first)
        XCTAssertEqual(unavailable.lastError, "roomChanged")
        XCTAssertTrue(unavailable.isHeld)
        XCTAssertEqual(sends, 0)
    }

    func testDestinationResolutionOrdersPrimaryFirstAndExcludesLocalRetiredAndNonPersonalRooms() throws {
        let agents = try NativeAPI.decode(AgentsResponse.self, from: Data("""
        [
          {
            "id": "11111111-1111-4111-8111-111111111111", "identity_id": null,
            "principal": "11111111-1111-4111-8111-111111111112",
            "display_name": "Nova", "slug": null, "avatar_url": null,
            "is_default": false, "lifecycle_revision": 1, "identity_revision": 1, "definition_revision": 1,
            "status": "active", "answering": "cloud", "matrixUser": "@nova:test"
          },
          {
            "id": "22222222-2222-4222-8222-222222222221", "identity_id": null,
            "principal": "22222222-2222-4222-8222-222222222222",
            "display_name": "MacLocal", "slug": null, "avatar_url": null,
            "is_default": false, "lifecycle_revision": 1, "identity_revision": 1, "definition_revision": 1,
            "status": "active", "answering": "local", "matrixUser": "@local:test"
          },
          {
            "id": "33333333-3333-4333-8333-333333333331", "identity_id": null,
            "principal": "33333333-3333-4333-8333-333333333332",
            "display_name": "Atum", "slug": null, "avatar_url": null,
            "is_default": true, "lifecycle_revision": 1, "identity_revision": 1, "definition_revision": 1,
            "status": "active", "answering": "cloud", "matrixUser": "@atum:test"
          },
          {
            "id": "44444444-4444-4444-8444-444444444441", "identity_id": null,
            "principal": "44444444-4444-4444-8444-444444444442",
            "display_name": "Test Assistant", "slug": null, "avatar_url": null,
            "is_default": false, "lifecycle_revision": 1, "identity_revision": 1, "definition_revision": 1,
            "status": "active", "answering": "cloud", "matrixUser": "@test_assistant:test"
          },
          {
            "id": "55555555-5555-4555-8555-555555555551", "identity_id": null,
            "principal": "55555555-5555-4555-8555-555555555552",
            "display_name": "Retired", "slug": null, "avatar_url": null,
            "is_default": false, "lifecycle_revision": 1, "identity_revision": 1, "definition_revision": 1,
            "status": "retired", "answering": "cloud", "matrixUser": "@retired:test"
          },
          {
            "id": "66666666-6666-4666-8666-666666666661", "identity_id": null,
            "principal": "66666666-6666-4666-8666-666666666662",
            "display_name": "CompanyCos", "slug": null, "avatar_url": null,
            "is_default": false, "lifecycle_revision": 1, "identity_revision": 1, "definition_revision": 1,
            "status": "active", "answering": "cloud", "matrixUser": "@cos:test"
          }
        ]
        """.utf8)).agents

        let rooms: [CaptureDestinationRoomCandidate] = [
            .init(roomID: "!nova:test", roomType: "io.atum.assistant", memberCount: 2,
                  memberUserIDs: ["@nova:test"], latestSenderID: nil, latestTimestamp: 100,
                  isPersonalOrUnknown: true, isExcluded: false),
            .init(roomID: "!local:test", roomType: "io.atum.assistant", memberCount: 2,
                  memberUserIDs: ["@local:test"], latestSenderID: nil, latestTimestamp: 100,
                  isPersonalOrUnknown: true, isExcluded: false),
            .init(roomID: "!atum:test", roomType: "io.atum.assistant", memberCount: 2,
                  memberUserIDs: ["@atum:test"], latestSenderID: nil, latestTimestamp: 200,
                  isPersonalOrUnknown: true, isExcluded: false),
            .init(roomID: "!test_assistant:test", roomType: "io.atum.assistant", memberCount: 2,
                  memberUserIDs: ["@test_assistant:test"], latestSenderID: nil, latestTimestamp: 150,
                  isPersonalOrUnknown: true, isExcluded: false),
            .init(roomID: "!retired:test", roomType: "io.atum.assistant", memberCount: 2,
                  memberUserIDs: ["@retired:test"], latestSenderID: nil, latestTimestamp: 100,
                  isPersonalOrUnknown: true, isExcluded: false),
            .init(roomID: "!cos:test", roomType: "io.atum.assistant", memberCount: 2,
                  memberUserIDs: ["@cos:test"], latestSenderID: nil, latestTimestamp: 100,
                  isPersonalOrUnknown: false, isExcluded: false),
        ]

        let resolved = CaptureDestination.resolve(agents: agents, rooms: rooms)
        XCTAssertEqual(resolved, [
            CaptureDestination(assistantUserID: "@atum:test", roomID: "!atum:test", name: "Atum", isPrimary: true),
            CaptureDestination(assistantUserID: "@nova:test", roomID: "!nova:test", name: "Nova", isPrimary: false),
            CaptureDestination(assistantUserID: "@test_assistant:test", roomID: "!test_assistant:test", name: "Test Assistant", isPrimary: false),
        ])
    }

    func testConsentWithdrawalDuringUploadAbortsBeforeSend() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = CaptureContractFixture.id
        _ = try enqueue(id, in: queue, target: primary)
        var revision: UInt64 = 1
        var consentAllowed = true
        var sends = 0

        let ops = CaptureDelivery.AssistantDeliveryOperations(
            resolveTarget: { _ in .resolved(self.primary) },
            admitsAIConsent: { _ in consentAllowed },
            consentRevision: { revision },
            checkTranscriptionConsent: { _ in .allowed(.openai) },
            verifyAssistantRoom: { _ in true },
            upload: { _, _ in
                // User withdraws account-wide AI consent while the encrypted upload is in flight.
                consentAllowed = false
                revision += 1
                return "mxc://test/uploadedBeforeWithdraw"
            },
            latestEvent: { _ in "$anchor" },
            sendVoiceNote: { _, _, _, _, _, _, _, willSubmit in
                try willSubmit()
                sends += 1
                return "$shouldNeverSend"
            },
            reconcile: { _, _, _ in .absent }
        )
        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: ops,
                                       isCurrent: { true }, now: { self.start })
        try await delivery.deliverToAssistant(syncObservedAt: start)

        XCTAssertEqual(sends, 0)
        let item = try XCTUnwrap(queue.items(owner: owner).first)
        XCTAssertNotEqual(item.state, .intakeAccepted)
        XCTAssertNil(item.eventID)
    }

    // MARK: Per-recording status evidence (Action Button incident)

    private func operations(send: @escaping @MainActor (@MainActor () throws -> Void) async throws -> String,
                            reconcile: @escaping @MainActor () async throws -> CaptureReconcile.Result = { .absent },
                            uploads: @escaping @MainActor () -> Void = {})
        -> CaptureDelivery.AssistantDeliveryOperations {
        .init(
            resolveTarget: { _ in .resolved(self.primary) },
            admitsAIConsent: { _ in true },
            checkTranscriptionConsent: { _ in .allowed(.openai) },
            verifyAssistantRoom: { _ in true },
            upload: { _, _ in
                uploads()
                return "mxc://test/statusMedia"
            },
            latestEvent: { _ in "$anchor" },
            sendVoiceNote: { _, _, _, _, _, _, _, willSubmit in try await send(willSubmit) },
            reconcile: { _, _, _ in try await reconcile() }
        )
    }

    func testDirectDeliveryPersistsAccountEvidenceBeforeDroppingMediaAndNeverClaimsProcessing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        let files = try enqueue(id, in: queue, target: primary)
        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: operations(send: {
            try $0()
            return "$delivered"
        }), isCurrent: { true }, now: { self.start })

        try await delivery.deliverToAssistant(syncObservedAt: start)

        XCTAssertFalse(FileManager.default.fileExists(atPath: files.ogg.path))
        let evidence = try XCTUnwrap(delivery.deliveryEvidence().first)
        XCTAssertEqual(evidence.captureID, id)
        XCTAssertEqual(evidence.eventID, "$delivered")
        XCTAssertEqual(evidence.route, .assistant)
        XCTAssertEqual(evidence.assistantUserID, primary.assistantUserID)
        XCTAssertEqual(evidence.roomID, primary.roomID)
        XCTAssertEqual(evidence.acknowledgement, .sendResponse)
        XCTAssertEqual(evidence.acknowledgedAt, start)
        XCTAssertEqual(evidence.submittedAt, start)

        // The evidence is account-scoped: a rebound generation on another device still reads it,
        // even after the queue has dropped the recording entirely.
        let rebound = CaptureQueue.Owner(account: ShareAccount(userID: owner.account.userID, generation: UUID()),
                                         deviceID: "OTHER-DEVICE")
        try FileManager.default.removeItem(at: files.directory)
        let other = CaptureDelivery(queue: CaptureQueue(root: root), root: root, owner: rebound,
                                    assistantOperations: operations(send: { _ in "$never" }),
                                    isCurrent: { true }, now: { self.start })
        let recordings = VoiceCaptureSettingsState.projectRecordings(
            queue: try queue.items(accountUserID: owner.account.userID), evidence: try other.deliveryEvidence())
        XCTAssertEqual(recordings, [.init(id: id, recordedAt: start, assistantUserID: primary.assistantUserID,
                                          delivery: .delivered(at: start), processing: .notReported,
                                          recovered: false)])
    }

    func testLateAcknowledgementAfterInterruptedSendIsCheckedNotResentAndRecordedOnce() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        _ = try enqueue(id, in: queue, target: primary)
        var date = start
        var sends = 0
        var reconciles = 0
        let ops = operations(send: { willSubmit in
            try willSubmit()
            sends += 1
            throw URLError(.timedOut)
        }, reconcile: {
            reconciles += 1
            return .found("$arrivedLate")
        })
        let first = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: ops,
                                    isCurrent: { true }, now: { date })
        try await first.deliverToAssistant(syncObservedAt: date)
        XCTAssertEqual(try first.unconfirmedSends(), [id])
        XCTAssertEqual(VoiceCaptureSettingsState.projectRecordings(
            queue: try queue.items(owner: owner), evidence: try first.deliveryEvidence(),
            unconfirmed: try first.unconfirmedSends()).map(\.delivery), [.checking])

        // Relaunch: the history check finds the event; nothing is sent twice.
        date += 130
        let relaunched = CaptureQueue(root: root, now: { date })
        let resumed = CaptureDelivery(queue: relaunched, root: root, owner: owner, assistantOperations: ops,
                                      isCurrent: { true }, now: { date })
        try await resumed.deliverToAssistant(syncObservedAt: date)
        try await resumed.deliverToAssistant(syncObservedAt: date + 200)
        XCTAssertEqual(sends, 1)
        XCTAssertEqual(reconciles, 1)
        let evidence = try resumed.deliveryEvidence()
        XCTAssertEqual(evidence.count, 1)
        XCTAssertEqual(evidence.first?.eventID, "$arrivedLate")
        XCTAssertEqual(evidence.first?.acknowledgement, .historyCheck)
        XCTAssertEqual(evidence.first?.acknowledgedAt, start + 130)
        XCTAssertEqual(evidence.first?.submittedAt, start)
        XCTAssertTrue(try resumed.unconfirmedSends().isEmpty)
        XCTAssertEqual(VoiceCaptureSettingsState.projectRecordings(
            queue: try relaunched.items(owner: owner), evidence: evidence).map(\.delivery),
                       [.delivered(at: start + 130)])
    }

    func testRetryAfterFailedSendShowsRetryingThenOneAcknowledgementAcrossRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        _ = try enqueue(id, in: queue, target: nil)
        var date = start
        var online = false
        var uploads = 0
        let ops = operations(send: { willSubmit in
            guard online else { throw URLError(.notConnectedToInternet) }
            try willSubmit()
            return "$afterRetry"
        }, uploads: { uploads += 1 })
        let first = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: ops,
                                    isCurrent: { true }, now: { date })
        try await first.deliverToAssistant(syncObservedAt: date)
        let failed = try XCTUnwrap(queue.items(owner: owner).first)
        XCTAssertEqual(failed.attempts, 1)
        XCTAssertFalse(failed.isHeld)
        XCTAssertEqual(VoiceCaptureSettingsState.projectRecordings(
            queue: [failed], evidence: [], primaryAssistantUserID: primary.assistantUserID),
                       [.init(id: id, recordedAt: start, assistantUserID: primary.assistantUserID,
                              delivery: .retrying, processing: nil, recovered: false)])

        online = true
        date += 5
        let relaunched = CaptureQueue(root: root, now: { date })
        let resumed = CaptureDelivery(queue: relaunched, root: root, owner: owner, assistantOperations: ops,
                                      isCurrent: { true }, now: { date })
        try await resumed.deliverToAssistant(syncObservedAt: date)
        try await resumed.deliverToAssistant(syncObservedAt: date)
        XCTAssertEqual(uploads, 1, "the ciphertext upload is reused across the retry")
        let evidence = try resumed.deliveryEvidence()
        XCTAssertEqual(evidence.map(\.eventID), ["$afterRetry"])
        XCTAssertEqual(evidence.first?.acknowledgedAt, start + 5)

        // First write wins: a replayed record cannot move the acknowledgement.
        let store = CaptureDeliveryEvidenceStore(root: root, userID: owner.account.userID)
        let original = try XCTUnwrap(evidence.first)
        let replay = CaptureDeliveryEvidence(captureID: id, recordedAt: start, tz: "GMT", source: .control,
                                             route: .assistant, assistantUserID: nil, roomID: primary.roomID,
                                             eventID: "$duplicate", submittedAt: nil, acknowledgedAt: start + 999,
                                             acknowledgement: .historyCheck, recovered: false)
        XCTAssertEqual(try store.persist(replay), original)
        XCTAssertEqual(try store.records(), [original])

        // Retention follows the queue's seven days.
        try store.pruneExpired(now: start + 5 + CaptureDeliveryEvidenceStore.retention)
        XCTAssertTrue(try store.records().isEmpty)
    }

    func testPreexistingPendingAndLegacyDeliveredRecordingsAreListed() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let pending = UUID()
        let legacy = UUID()
        let held = UUID()
        _ = try enqueue(pending, in: queue, target: nil)
        _ = try enqueue(legacy, in: queue, target: secondary)
        _ = try enqueue(held, in: queue, target: secondary)
        // Delivered before evidence existed: the queue keeps its event, with no ACK time on record.
        try queue.updateDelivery(id: legacy, owner: owner) {
            $0.state = .intakeAccepted
            $0.eventID = "$legacy"
            $0.receiptPosted = true
        }
        try queue.updateDelivery(id: held, owner: owner) { $0.lastError = "transcriptionConsentRequired" }

        let rows = VoiceCaptureSettingsState.projectRecordings(
            queue: try queue.items(accountUserID: owner.account.userID), evidence: [],
            primaryAssistantUserID: primary.assistantUserID)
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(byID[pending]?.delivery, .onPhone)
        XCTAssertEqual(byID[pending]?.assistantUserID, primary.assistantUserID)
        XCTAssertNil(byID[pending]?.processing)
        XCTAssertEqual(byID[legacy]?.delivery, .delivered(at: nil))
        XCTAssertEqual(byID[legacy]?.processing, .notReported)
        XCTAssertEqual(byID[held]?.delivery, .held(.transcriptionConsentRequired))
        XCTAssertEqual(byID[held]?.assistantUserID, secondary.assistantUserID)

        var state = VoiceCaptureSettingsState(signedIn: true)
        state.held = VoiceCaptureSettingsState.project(queue: try queue.items(owner: owner)).held
        XCTAssertEqual(state.summary, .needsAction(1), "a hold is reachable from the Settings row")
    }

    private func enqueue(_ id: UUID, in queue: CaptureQueue, target: CaptureDestination?) throws -> CaptureQueue.Files {
        let caf = try queue.begin(id: id, owner: owner, recordedAt: start, timeZone: .gmt, source: .control,
                                  targetAssistantUserID: target?.assistantUserID, targetRoomID: target?.roomID)
        try Data([1]).write(to: caf)
        let files = try queue.files(id: id, owner: owner)
        try CaptureContractFixture.oggHeader.write(to: files.ogg)
        try queue.markEncoding(id)
        try queue.enqueue(id, metadata: XCTUnwrap(VoiceNoteMetadata(duration: 1_500, waveform: [12, 24])))
        return files
    }
}

/// Owner-confirmed recovery of `roomChanged` holds (owner's 1.0.17 Settings:
/// three rows "Couldn't file this recording. It's still here." with only
/// Share and Delete). Items are seeded on disk exactly as the pre-update
/// build left them: a v2 manifest with `lastError = "roomChanged"`, no
/// target fields, and the delivery journal of whatever stage it reached.
@MainActor
final class CaptureHeldRecoveryTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let owner = CaptureQueue.Owner(account: ShareAccount(userID: "@owner:test", generation: UUID()),
                                           deviceID: "HERMES-DEVICE")
    private let primary = CaptureDestination(assistantUserID: "@atum:test", roomID: "!atum:test",
                                             name: "Atum", isPrimary: true)
    private let secondary = CaptureDestination(assistantUserID: "@test_assistant:test", roomID: "!test_assistant:test",
                                               name: "Test Assistant", isPrimary: false)
    private let oldAssistantRoom = "!test_assistant-old:test"

    /// Mutable fakes for one test's network and consent answers.
    @MainActor private final class Harness {
        var date = Date(timeIntervalSince1970: 1_800_000_600)
        var destinations: [CaptureDestination]
        var settled = true
        var aiAllowed = true
        var revision: UInt64 = 1
        var transcription: VoiceNoteTranscription.Decision = .allowed(.openai)
        var verifyFails = false
        var current = true
        var reconcile: [String: CaptureReconcile.Result] = [:]
        var reconcileFails = false
        var roomEncrypted = true
        var onVerify: @MainActor () -> Void = {}
        var reconciledRooms: [String] = []
        var uploads = 0
        var sends: [(UUID, CaptureDestination)] = []
        var sentEncrypted: [Bool] = []

        init(destinations: [CaptureDestination]) { self.destinations = destinations }

        var roster: CaptureDelivery.HeldRecoveryRoster { .init(destinations: destinations, settled: settled) }
    }

    private func operations(_ h: Harness) -> CaptureDelivery.AssistantDeliveryOperations {
        .init(
            resolveTarget: { item in
                if let target = item.targetAssistantUserID {
                    if let match = h.destinations.first(where: { $0.assistantUserID == target }) { return .resolved(match) }
                    return h.settled ? .unavailable : .pendingHydration
                }
                if let first = h.destinations.first { return .resolved(first) }
                return h.settled ? .unavailable : .pendingHydration
            },
            admitsAIConsent: { _ in h.aiAllowed },
            consentRevision: { h.revision },
            checkTranscriptionConsent: { _ in h.transcription },
            verifyAssistantRoom: { _ in
                h.onVerify()
                if h.verifyFails { throw VoiceNoteMatrixError.unavailable }
                return h.roomEncrypted
            },
            upload: { _, _ in
                h.uploads += 1
                return "mxc://test/recovered"
            },
            latestEvent: { _ in "$anchor" },
            sendVoiceNote: { _, _, _, _, target, verifiedEncrypted, marker, willSubmit in
                try willSubmit()
                h.sends.append((UUID(uuidString: marker.id)!, target))
                h.sentEncrypted.append(verifiedEncrypted)
                return "$recovered-\(h.sends.count)"
            },
            reconcile: { room, _, _ in
                h.reconciledRooms.append(room)
                if h.reconcileFails { throw URLError(.notConnectedToInternet) }
                return h.reconcile[room] ?? .absent
            }
        )
    }

    private func makeDelivery(_ queue: CaptureQueue, root: URL, _ h: Harness) -> CaptureDelivery {
        CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: operations(h),
                        isCurrent: { h.current }, now: { h.date })
    }

    private func check(_ delivery: CaptureDelivery, _ id: UUID, _ h: Harness,
                       sync: Date? = nil) async throws -> CaptureDelivery.HeldRecoveryCheck {
        try await delivery.checkHeldRecovery(id: id, roster: { h.roster }, syncObservedAt: sync)
    }

    private func confirm(_ delivery: CaptureDelivery, _ proposal: CaptureDelivery.HeldRecoveryProposal,
                         _ h: Harness, sync: Date? = nil) async throws -> CaptureDelivery.HeldRecoveryResult {
        try await delivery.confirmHeldRecovery(proposal, roster: { h.roster }, syncObservedAt: sync)
    }

    private struct Journal {
        var roomID: String?
        var state = "pending"
        var attempts = 0
        var attemptAt: Date?
        var eventID: String?
        var boundary: String?
    }

    /// A held item exactly as 1.0.17 persisted it.
    @discardableResult
    private func seedLegacyHold(_ id: UUID, in queue: CaptureQueue, root: URL, state: String = "queued",
                                attempts: Int = 1, target: (String, String)? = nil,
                                journal: Journal? = nil) throws -> CaptureQueue.Files {
        let caf = try queue.begin(id: id, owner: owner, recordedAt: start, timeZone: .gmt, source: .control)
        try Data([1]).write(to: caf)
        let files = try queue.files(id: id, owner: owner)
        try CaptureContractFixture.oggHeader.write(to: files.ogg)
        try queue.markEncoding(id)
        try queue.enqueue(id, metadata: XCTUnwrap(VoiceNoteMetadata(duration: 1_500, waveform: [12, 24])))
        let meta = files.directory.appendingPathComponent("meta.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: meta)) as? [String: Any])
        object.removeValue(forKey: "targetAssistantUserID")
        object.removeValue(forKey: "targetRoomID")
        if let target {
            object["targetAssistantUserID"] = target.0
            object["targetRoomID"] = target.1
        }
        object["state"] = state
        object["attempts"] = attempts
        object["lastError"] = "roomChanged"
        try JSONSerialization.data(withJSONObject: object).write(to: meta)
        if let journal {
            var send: [String: Any] = ["state": journal.state, "attempts": journal.attempts]
            if let at = journal.attemptAt { send["attemptAt"] = at.timeIntervalSinceReferenceDate }
            if let event = journal.eventID { send["eventID"] = event }
            var progress: [String: Any] = ["send": send]
            if let room = journal.roomID { progress["roomID"] = room }
            if let boundary = journal.boundary { progress["boundary"] = boundary }
            if journal.state == "posted" { progress["mxc"] = "mxc://test/before" }
            try JSONSerialization.data(withJSONObject: progress)
                .write(to: files.directory.appendingPathComponent("delivery.json"))
        }
        return files
    }

    private func makeRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    private func journalRoom(_ files: CaptureQueue.Files) throws -> String? {
        let data = try Data(contentsOf: files.directory.appendingPathComponent("delivery.json"))
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["roomID"] as? String
    }

    func testSeededLegacyHoldNeverSendsUntilTheOwnerConfirmsTheVisibleDestination() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        let files = try seedLegacyHold(id, in: queue, root: root)
        let h = Harness(destinations: [primary, secondary])
        let delivery = makeDelivery(queue, root: root, h)

        // Background delivery and retries leave it alone.
        try await delivery.deliverToAssistant(syncObservedAt: start + 600)
        XCTAssertTrue(h.sends.isEmpty)
        XCTAssertEqual(try queue.items(owner: owner).first?.lastError, "roomChanged")

        // A recording that never chose an assistant was made for the primary.
        let checked = try await check(delivery, id, h)
        guard case let .confirm(proposal) = checked else { return XCTFail("expected a proposal, got \(checked)") }
        XCTAssertEqual(proposal.destination, primary)
        XCTAssertFalse(proposal.roomChanged)
        XCTAssertTrue(h.sends.isEmpty, "checking never sends")
        XCTAssertEqual(try queue.items(owner: owner).first?.lastError, "roomChanged", "checking never releases")

        do { let value = try await confirm(delivery, proposal, h); XCTAssertEqual(value, .queued) }
        let released = try XCTUnwrap(queue.items(owner: owner).first)
        XCTAssertNil(released.lastError)
        XCTAssertEqual(released.targetAssistantUserID, primary.assistantUserID)
        XCTAssertEqual(released.targetRoomID, primary.roomID)
        XCTAssertEqual(try journalRoom(files), primary.roomID, "the confirmed room is pinned")

        try await delivery.deliverToAssistant(syncObservedAt: start + 600)
        XCTAssertEqual(h.sends.map { $0.1 }, [primary])
        XCTAssertEqual(try delivery.deliveryEvidence().map(\.roomID), [primary.roomID])
    }

    func testSameAssistantRoomChangeNeedsExplicitConfirmationAndOtherAssistantsAreNeverProposed() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        let files = try seedLegacyHold(id, in: queue, root: root, target: (secondary.assistantUserID, oldAssistantRoom),
                                       journal: Journal(roomID: oldAssistantRoom))
        let h = Harness(destinations: [primary, secondary])
        let delivery = makeDelivery(queue, root: root, h)

        let checked = try await check(delivery, id, h)
        guard case let .confirm(proposal) = checked else { return XCTFail("expected a proposal, got \(checked)") }
        XCTAssertEqual(proposal.destination, secondary)
        XCTAssertEqual(proposal.previousRoomID, oldAssistantRoom)
        XCTAssertTrue(proposal.roomChanged)
        XCTAssertTrue(h.reconciledRooms.isEmpty, "no attempt was ever submitted")

        do { let value = try await confirm(delivery, proposal, h); XCTAssertEqual(value, .queued) }
        XCTAssertEqual(try journalRoom(files), secondary.roomID)
        try await delivery.deliverToAssistant(syncObservedAt: start + 600)
        XCTAssertEqual(h.sends.map { $0.1 }, [secondary])

        // The intended assistant gone: the primary is never offered instead.
        let other = UUID()
        let otherFiles = try seedLegacyHold(other, in: queue, root: root,
                                            target: (secondary.assistantUserID, oldAssistantRoom))
        h.destinations = [primary]
        do { let value = try await check(delivery, other, h); XCTAssertEqual(value, .blocked(.assistantUnavailable)) }
        h.settled = false
        do { let value = try await check(delivery, other, h); XCTAssertEqual(value, .blocked(.checking), "a hydrating roster is not proof") }
        XCTAssertEqual(h.sends.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherFiles.ogg.path), "audio stays on failure")
    }

    func testUnencryptedS2AssistantRoomRecoversHeldRecordingAndDeliversWithVerifiedEncryptedFalse() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        _ = try seedLegacyHold(id, in: queue, root: root, target: (primary.assistantUserID, primary.roomID),
                               journal: Journal(roomID: primary.roomID))
        let h = Harness(destinations: [primary])
        h.roomEncrypted = false
        let delivery = makeDelivery(queue, root: root, h)

        h.verifyFails = true
        var waits: [CaptureDelivery.HeldRecoveryWait] = []
        let failed = try await delivery.checkHeldRecovery(id: id, roster: { h.roster }, syncObservedAt: { nil },
                                                         refresh: { waits.append($0) })
        XCTAssertEqual(failed, .blocked(.checking))
        XCTAssertEqual(waits, [.roomCheckFailed])
        XCTAssertEqual(h.uploads, 0)
        XCTAssertTrue(h.sends.isEmpty)
        h.verifyFails = false
        let checked = try await check(delivery, id, h)
        guard case let .confirm(proposal) = checked else {
            return XCTFail("unencrypted S2 assistant room must be recoverable, got \(checked)")
        }
        XCTAssertEqual(proposal.destination, primary)
        XCTAssertFalse(proposal.roomChanged)

        do { let value = try await confirm(delivery, proposal, h); XCTAssertEqual(value, .queued) }
        try await delivery.deliverToAssistant(syncObservedAt: start + 600)
        XCTAssertEqual(h.sends.map { $0.0 }, [id])
        XCTAssertEqual(h.sends.map { $0.1 }, [primary])
        XCTAssertEqual(h.sentEncrypted, [false])
        XCTAssertEqual(try queue.items(owner: owner).first?.state, .intakeAccepted)
    }

    func testHeldE2EERecordingCannotDowngradeAtConfirmationOrDelivery() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        try seedLegacyHold(id, in: queue, root: root, target: (primary.assistantUserID, primary.roomID))
        let h = Harness(destinations: [primary])
        let delivery = makeDelivery(queue, root: root, h)
        guard case let .confirm(proposal) = try await check(delivery, id, h) else { return XCTFail() }

        h.roomEncrypted = false
        let blocked = try await confirm(delivery, proposal, h)
        XCTAssertEqual(blocked, .blocked(.checking))
        XCTAssertEqual(queue.item(id: id, owner: owner)?.lastError, "roomChanged")

        h.roomEncrypted = true
        let released = try await confirm(delivery, proposal, h)
        XCTAssertEqual(released, .queued)
        h.roomEncrypted = false
        try await makeDelivery(queue, root: root, h).deliverToAssistant(syncObservedAt: start + 600)
        XCTAssertEqual(h.uploads, 0)
        XCTAssertTrue(h.sends.isEmpty)
    }

    func testTargetlessJournalRoomThatNoLongerResolvesIsAmbiguousNotRetargeted() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        let files = try seedLegacyHold(id, in: queue, root: root, journal: Journal(roomID: "!gone:test"))
        let h = Harness(destinations: [primary, secondary])
        let delivery = makeDelivery(queue, root: root, h)

        do { let value = try await check(delivery, id, h); XCTAssertEqual(value, .blocked(.ambiguous)) }
        h.settled = false
        do { let value = try await check(delivery, id, h); XCTAssertEqual(value, .blocked(.checking)) }
        XCTAssertTrue(h.sends.isEmpty)
        XCTAssertEqual(try queue.items(owner: owner).first?.lastError, "roomChanged")
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.ogg.path))
    }

    func testUnconfirmedSendIsReconciledInItsOriginalRoomAndFoundIsRecordedWithoutResending() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        try seedLegacyHold(id, in: queue, root: root, state: "uploading",
                           target: (secondary.assistantUserID, oldAssistantRoom),
                           journal: Journal(roomID: oldAssistantRoom, state: "unconfirmed", attempts: 1,
                                            attemptAt: start, boundary: "$anchor"))
        let h = Harness(destinations: [primary, secondary])
        let delivery = makeDelivery(queue, root: root, h)

        // Without a sync checkpoint after the attempt, history can't prove anything yet.
        do { let value = try await check(delivery, id, h); XCTAssertEqual(value, .blocked(.checking)) }
        XCTAssertTrue(h.reconciledRooms.isEmpty)

        h.reconcileFails = true
        do { let value = try await check(delivery, id, h, sync: start + 130); XCTAssertEqual(value, .blocked(.checking)) }
        XCTAssertEqual(try delivery.unconfirmedSends(), [id], "the journal is kept on a failed check")

        h.reconcileFails = false
        h.reconcile[oldAssistantRoom] = .found("$arrivedEarlier")
        do { let value = try await check(delivery, id, h, sync: start + 130); XCTAssertEqual(value, .delivered) }
        XCTAssertEqual(h.reconciledRooms.last, oldAssistantRoom)
        XCTAssertTrue(h.sends.isEmpty, "never sent twice")
        let evidence = try XCTUnwrap(delivery.deliveryEvidence().first)
        XCTAssertEqual(evidence.eventID, "$arrivedEarlier")
        XCTAssertEqual(evidence.roomID, oldAssistantRoom)
        XCTAssertEqual(evidence.acknowledgement, .historyCheck)
        XCTAssertEqual(try queue.items(owner: owner).first?.state, .intakeAccepted)
    }

    func testUnconfirmedSendProvenAbsentRebindsOnceAfterConfirmation() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        let incomplete = UUID()
        try seedLegacyHold(id, in: queue, root: root, target: (secondary.assistantUserID, oldAssistantRoom),
                           journal: Journal(roomID: oldAssistantRoom, state: "unconfirmed", attempts: 1, attemptAt: start))
        try seedLegacyHold(incomplete, in: queue, root: root, target: (secondary.assistantUserID, "!test_assistant-other:test"),
                           journal: Journal(roomID: "!test_assistant-other:test", state: "unconfirmed", attempts: 1,
                                            attemptAt: start))
        let h = Harness(destinations: [primary, secondary])
        h.reconcile["!test_assistant-other:test"] = .incomplete
        let delivery = makeDelivery(queue, root: root, h)

        do { let value = try await check(delivery, incomplete, h, sync: start + 130); XCTAssertEqual(value, .blocked(.checking)) }
        XCTAssertEqual(try delivery.unconfirmedSends(), [id, incomplete])

        let checked = try await check(delivery, id, h, sync: start + 130)
        guard case let .confirm(proposal) = checked else { return XCTFail("expected a proposal, got \(checked)") }
        XCTAssertEqual(proposal.previousRoomID, oldAssistantRoom)
        do { let value = try await confirm(delivery, proposal, h, sync: start + 130); XCTAssertEqual(value, .queued) }
        try await delivery.deliverToAssistant(syncObservedAt: start + 130)
        XCTAssertEqual(h.sends.map { $0.0 }, [id])
        XCTAssertEqual(h.sends.map { $0.1 }, [secondary])
        XCTAssertEqual(try queue.items(owner: owner).first(where: { $0.id == incomplete })?.lastError, "roomChanged")
    }

    func testAbsentEarlierAttemptIsRecheckedInItsOriginalRoomBeforeRebinding() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        try seedLegacyHold(id, in: queue, root: root, target: (secondary.assistantUserID, oldAssistantRoom),
                           journal: Journal(roomID: oldAssistantRoom, state: "pending", attempts: 1, attemptAt: start))
        let h = Harness(destinations: [primary, secondary])
        let delivery = makeDelivery(queue, root: root, h)

        h.reconcile[oldAssistantRoom] = .found("$surprise")
        do { let value = try await check(delivery, id, h); XCTAssertEqual(value, .blocked(.ambiguous)) }
        h.reconcileFails = true
        do { let value = try await check(delivery, id, h); XCTAssertEqual(value, .blocked(.checking)) }
        h.reconcileFails = false
        h.reconcile[oldAssistantRoom] = .absent
        guard case .confirm = try await check(delivery, id, h) else { return XCTFail("expected a proposal") }
        XCTAssertEqual(h.reconciledRooms, [oldAssistantRoom, oldAssistantRoom, oldAssistantRoom])
        XCTAssertTrue(h.sends.isEmpty)
    }

    func testInterruptedRoomRebindRetainsOriginalAttemptForReconciliation() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let queue = CaptureQueue(root: root)
        let files = try seedLegacyHold(id, in: queue, root: root, target: (secondary.assistantUserID, oldAssistantRoom),
                                       journal: Journal(roomID: oldAssistantRoom, state: "pending", attempts: 1,
                                                        attemptAt: start))
        let item = try XCTUnwrap(queue.items(owner: owner).first)
        // Simulate process death after the manifest commit but before the journal write.
        try queue.releaseRoomChangedHold(id: id, owner: owner, expectedAttempts: item.attempts,
                                         assistantUserID: secondary.assistantUserID, roomID: secondary.roomID)
        let h = Harness(destinations: [primary, secondary])
        let delivery = makeDelivery(CaptureQueue(root: root), root: root, h)
        try await delivery.deliverToAssistant(syncObservedAt: start + 600)
        XCTAssertEqual(try journalRoom(files), oldAssistantRoom)
        h.reconcile[oldAssistantRoom] = .found("$lateOriginal")
        let result = try await check(delivery, id, h)
        XCTAssertEqual(result, .blocked(.ambiguous))
        XCTAssertEqual(h.reconciledRooms, [oldAssistantRoom])
        XCTAssertTrue(h.sends.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.ogg.path))
    }

    func testPostedJournalFinishesAsDeliveredWithoutSending() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        try seedLegacyHold(id, in: queue, root: root, state: "sent",
                           journal: Journal(roomID: primary.roomID, state: "posted", attempts: 1,
                                            attemptAt: start, eventID: "$alreadyThere"))
        let h = Harness(destinations: [primary])
        let delivery = makeDelivery(queue, root: root, h)

        do { let value = try await check(delivery, id, h); XCTAssertEqual(value, .delivered) }
        XCTAssertTrue(h.sends.isEmpty)
        let evidence = try XCTUnwrap(delivery.deliveryEvidence().first)
        XCTAssertEqual(evidence.eventID, "$alreadyThere")
        XCTAssertEqual(evidence.assistantUserID, primary.assistantUserID)
        XCTAssertEqual(try queue.items(owner: owner).first?.state, .intakeAccepted)
    }

    func testChangedDestinationVoidsConfirmationAndTransientChecksKeepTheHold() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        let files = try seedLegacyHold(id, in: queue, root: root, target: (secondary.assistantUserID, secondary.roomID))
        let h = Harness(destinations: [primary, secondary])
        let delivery = makeDelivery(queue, root: root, h)
        guard case let .confirm(seen) = try await check(delivery, id, h) else { return XCTFail("expected a proposal") }
        XCTAssertFalse(seen.roomChanged)

        // Between seeing and confirming, the assistant's room changed: nothing is sent there silently.
        let moved = CaptureDestination(assistantUserID: secondary.assistantUserID, roomID: "!test_assistant-new:test",
                                       name: "Test Assistant", isPrimary: false)
        h.destinations = [primary, moved]
        let result = try await confirm(delivery, seen, h)
        guard case let .changed(.confirm(fresh)) = result else { return XCTFail("expected a new proposal, got \(result)") }
        XCTAssertEqual(fresh.destination, moved)
        XCTAssertEqual(fresh.previousRoomID, secondary.roomID)
        XCTAssertEqual(try queue.items(owner: owner).first?.lastError, "roomChanged")

        // Consent and lookups, freshly checked: each keeps the hold and the audio.
        h.aiAllowed = false
        do { let value = try await confirm(delivery, fresh, h); XCTAssertEqual(value, .blocked(.aiConsentRequired)) }
        h.aiAllowed = true
        h.transcription = .required(.openai)
        do { let value = try await confirm(delivery, fresh, h); XCTAssertEqual(value, .blocked(.transcriptionConsentRequired)) }
        h.transcription = .unavailable
        do { let value = try await confirm(delivery, fresh, h); XCTAssertEqual(value, .blocked(.checking)) }
        h.transcription = .allowed(.openai)
        h.verifyFails = true
        do { let value = try await confirm(delivery, fresh, h); XCTAssertEqual(value, .blocked(.checking)) }
        h.verifyFails = false
        h.onVerify = { h.revision += 1 }
        do { let value = try await confirm(delivery, fresh, h); XCTAssertEqual(value, .blocked(.checking), "a consent change mid-check") }
        h.onVerify = {}
        XCTAssertTrue(h.sends.isEmpty)
        XCTAssertEqual(try queue.items(owner: owner).first?.lastError, "roomChanged")
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.ogg.path))

        do { let value = try await confirm(delivery, fresh, h); XCTAssertEqual(value, .queued) }
        try await delivery.deliverToAssistant(syncObservedAt: start + 600)
        XCTAssertEqual(h.sends.map { $0.1 }, [moved])
    }

    func testRepeatedRestartedAndRacedConfirmationsSendOnce() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        let deleted = UUID()
        try seedLegacyHold(id, in: queue, root: root)
        let deletedFiles = try seedLegacyHold(deleted, in: queue, root: root)
        let h = Harness(destinations: [primary])
        let first = makeDelivery(queue, root: root, h)
        guard case let .confirm(proposal) = try await check(first, id, h) else { return XCTFail("expected a proposal") }

        // Restart between seeing and confirming: the value still confirms only after a fresh check.
        let relaunched = CaptureQueue(root: root)
        let second = makeDelivery(relaunched, root: root, h)
        do { let value = try await confirm(second, proposal, h); XCTAssertEqual(value, .queued) }
        do { let value = try await confirm(second, proposal, h); XCTAssertEqual(value, .blocked(.notHeld), "a second tap is a no-op") }
        do { let value = try await confirm(first, proposal, h); XCTAssertEqual(value, .blocked(.notHeld)) }
        try await second.deliverToAssistant(syncObservedAt: start + 600)
        try await CaptureDelivery(queue: CaptureQueue(root: root), root: root, owner: owner,
                                  assistantOperations: operations(h), isCurrent: { true },
                                  now: { self.start + 600 }).deliverToAssistant(syncObservedAt: start + 600)
        XCTAssertEqual(h.sends.map { $0.0 }, [id])

        // A check in flight blocks a concurrent confirmation; a delete in between voids it.
        guard case let .confirm(other) = try await check(second, deleted, h) else { return XCTFail("expected a proposal") }
        h.onVerify = { XCTAssertTrue(second.isRecoveringHeld(deleted)) }
        _ = try await check(second, deleted, h)
        h.onVerify = {}
        XCTAssertFalse(second.isRecoveringHeld(deleted))
        try relaunched.deleteHeld(id: deleted, owner: owner)
        let raced = try await confirm(second, other, h)
        XCTAssertEqual(raced, .blocked(.notHeld))
        XCTAssertFalse(FileManager.default.fileExists(atPath: deletedFiles.directory.path))
        XCTAssertEqual(h.sends.count, 1)
    }

    func testIdentityChangeDuringRecoveryAbortsWithoutReleasing() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        let files = try seedLegacyHold(id, in: queue, root: root)
        let h = Harness(destinations: [primary])
        let delivery = makeDelivery(queue, root: root, h)
        guard case let .confirm(proposal) = try await check(delivery, id, h) else { return XCTFail("expected a proposal") }

        h.onVerify = { h.current = false }
        do {
            _ = try await confirm(delivery, proposal, h)
            XCTFail("an account change must abort")
        } catch CaptureDelivery.Failure.admission {}
        h.current = true
        h.onVerify = {}
        XCTAssertEqual(try queue.items(owner: owner).first?.lastError, "roomChanged")
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.ogg.path))

        // Another account on this iPhone never sees or recovers this recording.
        let stranger = CaptureDelivery(
            queue: queue, root: root,
            owner: .init(account: ShareAccount(userID: "@other:test", generation: UUID()), deviceID: "HERMES-DEVICE"),
            assistantOperations: operations(h), isCurrent: { true }, now: { self.start })
        do { let value = try await stranger.checkHeldRecovery(id: id, roster: { h.roster }, syncObservedAt: nil); XCTAssertEqual(value, .blocked(.notHeld)) }
        do { let value = try await stranger.confirmHeldRecovery(proposal, roster: { h.roster }, syncObservedAt: nil); XCTAssertEqual(value, .blocked(.notHeld)) }
        XCTAssertTrue(h.sends.isEmpty)
    }

    func testMissingTranscriptionProviderRetriesInsteadOfHoldingAsRoomChanged() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        let caf = try queue.begin(id: id, owner: owner, recordedAt: start, timeZone: .gmt, source: .control,
                                  targetAssistantUserID: primary.assistantUserID, targetRoomID: primary.roomID)
        try Data([1]).write(to: caf)
        try CaptureContractFixture.oggHeader.write(to: queue.files(id: id, owner: owner).ogg)
        try queue.markEncoding(id)
        try queue.enqueue(id, metadata: XCTUnwrap(VoiceNoteMetadata(duration: 1_500, waveform: [12, 24])))
        let h = Harness(destinations: [primary])
        h.transcription = .unavailable
        let delivery = makeDelivery(queue, root: root, h)

        try await delivery.deliverToAssistant(syncObservedAt: start)
        let item = try XCTUnwrap(queue.items(owner: owner).first)
        XCTAssertEqual(item.lastError, "transcriptionUnavailable")
        XCTAssertFalse(item.isHeld)
        XCTAssertEqual(item.attempts, 1)
        XCTAssertNotNil(try delivery.nextDeliveryRetry())

        // A different joined room for the same assistant still requires confirmation,
        // including when the failed first check left no room in the journal.
        h.destinations = [.init(assistantUserID: primary.assistantUserID, roomID: "!moved:test",
                                name: primary.name, isPrimary: true)]
        h.transcription = .allowed(.openai)
        h.date += 3_600
        try await delivery.deliverToAssistant(syncObservedAt: start + 3_600)
        XCTAssertEqual(try queue.items(owner: owner).first?.lastError, "roomChanged")
    }

    // MARK: 1.0.19: Check and send resolves stale inputs itself

    /// Owner 1.0.18: three held recordings answered "Couldn't check right now"
    /// on every tap because the roster never settled again after a failed
    /// agents read. The check now refreshes once and the same tap ends in a
    /// destination to confirm. Nothing is sent or released by checking.
    func testUnsettledRosterIsRefreshedOnceAndTheSameTapEndsInAConfirmation() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        try seedLegacyHold(id, in: queue, root: root, target: (secondary.assistantUserID, secondary.roomID))
        let h = Harness(destinations: [])
        h.settled = false
        let delivery = makeDelivery(queue, root: root, h)
        var refreshes: [CaptureDelivery.HeldRecoveryWait] = []

        let checked = try await delivery.checkHeldRecovery(id: id, roster: { h.roster }, syncObservedAt: { nil },
                                                           refresh: { wait in
            refreshes.append(wait)
            h.destinations = [self.primary, self.secondary]
            h.settled = true
        })
        guard case let .confirm(proposal) = checked else { return XCTFail("expected a proposal, got \(checked)") }
        XCTAssertEqual(refreshes, [.rosterUnsettled])
        XCTAssertEqual(proposal.destination, secondary, "only the recording's own assistant is proposed")
        XCTAssertTrue(h.sends.isEmpty, "checking never sends")
        XCTAssertEqual(try queue.items(owner: owner).first?.lastError, "roomChanged", "checking never releases")
    }

    /// The refresh could not bring the roster back within its limit: the tap
    /// still ends (no second refresh, no loop) in `.checking`, and the hold
    /// stays untouched for the owner to try again.
    func testRefreshThatCannotSettleEndsInCheckingWithOneRefreshAndNoSend() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        try seedLegacyHold(id, in: queue, root: root, target: (secondary.assistantUserID, secondary.roomID))
        let h = Harness(destinations: [])
        h.settled = false
        let delivery = makeDelivery(queue, root: root, h)
        var refreshes = 0

        let checked = try await delivery.checkHeldRecovery(id: id, roster: { h.roster }, syncObservedAt: { nil },
                                                           refresh: { _ in refreshes += 1 })
        XCTAssertEqual(checked, .blocked(.checking))
        XCTAssertEqual(refreshes, 1, "one bounded refresh per tap")
        XCTAssertTrue(h.sends.isEmpty)
        XCTAssertFalse(delivery.isRecoveringHeld(id), "a finished check frees the row for Delete and retry")
        XCTAssertEqual(try queue.items(owner: owner).first?.lastError, "roomChanged")

        // The next tap, after the roster has settled, resolves.
        h.destinations = [primary, secondary]
        h.settled = true
        let retried = try await delivery.checkHeldRecovery(id: id, roster: { h.roster }, syncObservedAt: { nil },
                                                           refresh: { _ in refreshes += 1 })
        guard case .confirm = retried else { return XCTFail("expected a proposal, got \(retried)") }
        XCTAssertEqual(refreshes, 1, "a check with fresh inputs needs no refresh")
    }

    /// An unconfirmed send with no sync checkpoint: the refresh takes one,
    /// the original room is reconciled, and a send found there is recorded
    /// as delivered without sending again.
    func testMissingSyncCheckpointIsTakenAndAFoundSendIsRecordedAsDelivered() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        try seedLegacyHold(id, in: queue, root: root, target: (secondary.assistantUserID, secondary.roomID),
                           journal: Journal(roomID: secondary.roomID, state: "unconfirmed", attempts: 1,
                                            attemptAt: start))
        let h = Harness(destinations: [primary, secondary])
        h.reconcile[secondary.roomID] = .found("$found")
        let delivery = makeDelivery(queue, root: root, h)
        var observed: Date?
        var refreshes: [CaptureDelivery.HeldRecoveryWait] = []

        let checked = try await delivery.checkHeldRecovery(id: id, roster: { h.roster }, syncObservedAt: { observed },
                                                           refresh: { wait in
            refreshes.append(wait)
            observed = h.date
        })
        XCTAssertEqual(checked, .delivered)
        XCTAssertEqual(refreshes, [.syncCheckpoint])
        XCTAssertEqual(h.reconciledRooms, [secondary.roomID])
        XCTAssertTrue(h.sends.isEmpty, "a found send is never sent twice")
        XCTAssertEqual(try delivery.deliveryEvidence().map(\.eventID), ["$found"])
    }

    /// Confirm refreshes stale inputs too, but a refresh that finds a
    /// different room never retargets: the owner is asked again.
    func testConfirmAfterRefreshNeverRetargetsWithoutANewConfirmation() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        try seedLegacyHold(id, in: queue, root: root, target: (secondary.assistantUserID, secondary.roomID))
        let h = Harness(destinations: [primary, secondary])
        let delivery = makeDelivery(queue, root: root, h)
        let checked = try await check(delivery, id, h)
        guard case let .confirm(proposal) = checked else { return XCTFail("expected a proposal, got \(checked)") }

        let moved = CaptureDestination(assistantUserID: secondary.assistantUserID, roomID: "!test_assistant-new:test",
                                       name: secondary.name, isPrimary: false)
        h.destinations = []
        h.settled = false
        let result = try await delivery.confirmHeldRecovery(proposal, roster: { h.roster }, syncObservedAt: { nil },
                                                            refresh: { _ in
            h.destinations = [self.primary, moved]
            h.settled = true
        })
        guard case let .changed(.confirm(fresh)) = result else { return XCTFail("expected a new proposal, got \(result)") }
        XCTAssertEqual(fresh.destination, moved)
        XCTAssertTrue(fresh.roomChanged)
        XCTAssertTrue(h.sends.isEmpty)
        XCTAssertEqual(try queue.items(owner: owner).first?.lastError, "roomChanged", "nothing released")
        try await delivery.deliverToAssistant(syncObservedAt: start + 600)
        XCTAssertTrue(h.sends.isEmpty, "background delivery never sends an unconfirmed hold")
    }

    /// Sol R1 P1 ordering: a check starts on capture session A, its refresh
    /// waits through a keep-alive renewal that installs session B (A's gate
    /// closes), and the refresh then succeeds. The check no longer exits on
    /// A: it runs again from the start on B and ends in a confirmation, and
    /// confirming on B still requires exactly the proposal the owner saw.
    func testHeldCheckSurvivesACaptureSessionSwapDuringItsRefresh() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let id = UUID()
        try seedLegacyHold(id, in: queue, root: root, target: (secondary.assistantUserID, secondary.roomID))
        let h = Harness(destinations: [])
        h.settled = false
        @MainActor final class Runtime {
            var aCurrent = true
            var bCurrent = false
            var live: CaptureDelivery?
        }
        let runtime = Runtime()
        let a = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: operations(h),
                                isCurrent: { runtime.aCurrent }, now: { h.date })
        let b = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: operations(h),
                                isCurrent: { runtime.bCurrent }, now: { h.date })
        runtime.live = a
        var swaps = 0
        var refreshes = 0

        let checked = try await MobileSessionSwapRetry.run(current: { runtime.live }, onRetry: { swaps += 1 }) { delivery in
            try await delivery.checkHeldRecovery(id: id, roster: { h.roster }, syncObservedAt: { nil },
                                                 refresh: { _ in
                refreshes += 1
                // The renewal lands mid-refresh: A retires, B goes live, roster settles.
                runtime.aCurrent = false
                runtime.bCurrent = true
                runtime.live = b
                h.destinations = [self.primary, self.secondary]
                h.settled = true
            })
        }
        guard case let .confirm(proposal) = checked else { return XCTFail("expected a proposal, got \(checked)") }
        XCTAssertEqual(swaps, 1)
        XCTAssertEqual(refreshes, 1, "B found fresh inputs and needed no refresh")
        XCTAssertEqual(proposal.destination, secondary)
        XCTAssertFalse(a.isRecoveringHeld(id))
        XCTAssertTrue(h.sends.isEmpty)
        XCTAssertEqual(try queue.items(owner: owner).first?.lastError, "roomChanged")

        // Confirm on the live session releases only the shown destination.
        let released = try await MobileSessionSwapRetry.run(current: { runtime.live }) { delivery in
            try await delivery.confirmHeldRecovery(proposal, roster: { h.roster }, syncObservedAt: { nil },
                                                   refresh: nil)
        }
        XCTAssertEqual(released, .queued)
        let item = try XCTUnwrap(queue.items(owner: owner).first)
        XCTAssertEqual(item.targetRoomID, secondary.roomID)
        XCTAssertTrue(h.sends.isEmpty, "release only; delivery sends on its own pass")
    }
}

/// REQ-CAPTURE-DELIVERY-01: an assistant's profile advertised `openrouter`,
/// which 1.0.19 decoded to nil, so an existing recording sat in automatic
/// retry ("Not sent yet · will try again") with no upload, and "Try now"
/// silently waited out the 600 s backoff. Items are
/// seeded on disk exactly as that build left them (attempts 4,
/// `transcriptionUnavailable`, a journal deadline 600 s ahead), next to an
/// unrelated `roomChanged` hold. All values are synthetic; the consent check
/// runs the real `VoiceNoteTranscription.decide` over a fake account store.
@MainActor
final class CaptureOpenRouterUpgradeTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let owner = CaptureQueue.Owner(account: ShareAccount(userID: "@owner:test", generation: UUID()),
                                           deviceID: "HERMES-DEVICE")
    private let assistantA = CaptureDestination(assistantUserID: "@test_assistant:test", roomID: "!test_assistant:test",
                                                 name: "Test Assistant", isPrimary: true)

    /// The homeserver as delivery sees it: the profile's raw provider and
    /// the account's global account data.
    @MainActor private final class Server {
        var date: Date
        var providerRaw: String?
        var current = true
        var grants: [String: String] = [:]
        var reads: [String] = []
        var writes: [String] = []
        var consentChecks = 0
        var uploads = 0
        var reconciles = 0
        var sends: [(id: UUID, provider: VoiceNoteProvider)] = []

        init(date: Date, providerRaw: String?) {
            self.date = date
            self.providerRaw = providerRaw
        }

        /// What `LiveMatrixSession.voiceNoteConsent` decodes and decides.
        func consent(_ assistantID: String, confirmed: VoiceNoteProvider?) async throws -> VoiceNoteTranscription.Decision {
            try await VoiceNoteTranscription.decide(
                assistantID: assistantID,
                currentProvider: providerRaw.flatMap(VoiceNoteProvider.init(rawValue:)),
                confirmed: confirmed,
                read: { self.reads.append($0); return self.grants[$0] },
                writeGrant: { self.writes.append($0); self.grants[$0] = VoiceNoteTranscription.grantJSON }
            )
        }
    }

    private func operations(_ s: Server) -> CaptureDelivery.AssistantDeliveryOperations {
        .init(
            resolveTarget: { _ in .resolved(self.assistantA) },
            admitsAIConsent: { _ in true },
            checkTranscriptionConsent: { target in
                s.consentChecks += 1
                return try await s.consent(target.assistantUserID, confirmed: nil)
            },
            verifyAssistantRoom: { _ in true },
            upload: { _, _ in
                s.uploads += 1
                return "mxc://test/openrouter"
            },
            latestEvent: { _ in "$anchor" },
            sendVoiceNote: { _, _, provider, _, _, _, marker, willSubmit in
                try willSubmit()
                s.sends.append((UUID(uuidString: marker.id)!, provider))
                return "$delivered-\(s.sends.count)"
            },
            reconcile: { _, _, _ in
                s.reconciles += 1
                return .absent
            }
        )
    }

    /// One recording as the pre-fix build persisted it.
    @discardableResult
    private func seed(_ id: UUID, in queue: CaptureQueue, attempts: Int, lastError: String,
                      journal: [String: Any], target: CaptureDestination? = nil) throws -> CaptureQueue.Files {
        let target = target ?? assistantA
        let caf = try queue.begin(id: id, owner: owner, recordedAt: start, timeZone: .gmt, source: .control,
                                  targetAssistantUserID: target.assistantUserID, targetRoomID: target.roomID)
        try Data([1]).write(to: caf)
        let files = try queue.files(id: id, owner: owner)
        try CaptureContractFixture.oggHeader.write(to: files.ogg)
        try queue.markEncoding(id)
        try queue.enqueue(id, metadata: XCTUnwrap(VoiceNoteMetadata(duration: 1_500, waveform: [12, 24])))
        let meta = files.directory.appendingPathComponent("meta.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: meta)) as? [String: Any])
        object["state"] = "queued"
        object["attempts"] = attempts
        object["lastError"] = lastError
        try JSONSerialization.data(withJSONObject: object).write(to: meta)
        try JSONSerialization.data(withJSONObject: journal)
            .write(to: files.directory.appendingPathComponent("delivery.json"))
        return files
    }

    /// The stuck item: four failed lookups, next attempt 600 s from now.
    private func seedRetrying(_ id: UUID, in queue: CaptureQueue, send: [String: Any] = ["state": "pending", "attempts": 0],
                              extra: [String: Any] = [:]) throws -> CaptureQueue.Files {
        var journal: [String: Any] = ["send": send, "nextAttemptAt": (start + 600).timeIntervalSinceReferenceDate]
        journal.merge(extra) { _, new in new }
        return try seed(id, in: queue, attempts: 4, lastError: "transcriptionUnavailable", journal: journal)
    }

    private func item(_ id: UUID, _ queue: CaptureQueue) throws -> CaptureQueue.Item {
        try XCTUnwrap(queue.items(owner: owner).first { $0.id == id })
    }

    private func grantKey(_ provider: VoiceNoteProvider, for assistant: CaptureDestination? = nil) throws -> String {
        try VoiceNoteTranscription.accountDataType(assistantID: (assistant ?? assistantA).assistantUserID,
                                                   provider: provider)
    }

    /// What one delivery worker did, read after its task ends.
    @MainActor private final class WorkerProbe {
        var passes = 0
        var ticket: UInt64 = 0
        var wakeRequested = false
    }

    /// One manual or automatic pass as capture work runs it.
    private func pass(_ delivery: CaptureDelivery,
                      at date: Date) -> @MainActor (Bool) async -> CaptureManualPasses.Outcome {
        { ignoreBackoff in
            do {
                let failures = try await delivery.deliverToAssistant(syncObservedAt: date, ignoreBackoff: ignoreBackoff)
                return CaptureManualPasses.Outcome(passSucceeded: true, failures: failures)
            } catch {
                return CaptureManualPasses.Outcome(passSucceeded: false, failures: nil)
            }
        }
    }

    func testExistingRetryingCaptureCrossesTheUpgradeAndDeliversOnceAfterDeliberateOpenRouterConsent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let itemID = UUID()
        let otherID = UUID()
        let files = try seedRetrying(itemID, in: queue)
        let otherFiles = try seed(otherID, in: queue, attempts: 1, lastError: "roomChanged",
                                  journal: ["send": ["state": "pending", "attempts": 0]])
        let s = Server(date: start, providerRaw: "openrouter")
        // The account already allowed the assistant's previous local provider.
        s.grants[try grantKey(.local)] = VoiceNoteTranscription.grantJSON
        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: operations(s),
                                       isCurrent: { true }, now: { s.date })

        // 1. An automatic wake respects the journal's deadline: nothing runs.
        try await delivery.deliverToAssistant(syncObservedAt: start)
        XCTAssertEqual(s.consentChecks, 0)
        XCTAssertEqual(try item(itemID, queue).attempts, 4)
        XCTAssertEqual(try item(itemID, queue).lastError, "transcriptionUnavailable")

        // 2. The owner's "Try now" runs past the deadline. OpenRouter now
        //    decodes; the local grant does not cover it, so the recording is
        //    held for consent (never roomChanged), intact, with nothing sent.
        try await delivery.deliverToAssistant(syncObservedAt: start, ignoreBackoff: true)
        XCTAssertEqual(s.consentChecks, 1)
        let held = try item(itemID, queue)
        XCTAssertEqual(held.id, itemID)
        XCTAssertEqual(held.lastError, "transcriptionConsentRequired")
        XCTAssertTrue(held.isHeld)
        XCTAssertEqual(VoiceCaptureSettingsState.heldReason(held), .transcriptionConsentRequired)
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.ogg.path), "the original audio is kept")
        XCTAssertEqual(s.uploads, 0)
        XCTAssertEqual(s.sends.count, 0)
        XCTAssertEqual(s.writes, [], "no grant is written by delivery")
        XCTAssertEqual(s.reads, [try grantKey(.openrouter)], "only the openrouter grant is consulted")
        XCTAssertTrue(delivery.lastPassFailures.isEmpty, "a consent hold is shown as its own row, not a failure")
        XCTAssertEqual(try item(otherID, queue).lastError, "roomChanged")
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherFiles.ogg.path))
        XCTAssertNil(try delivery.nextDeliveryRetry(), "a held item does not spin retries")

        // 3. Two-step consent. The check discloses OpenRouter and writes nothing;
        //    a confirmation for another provider fails closed.
        let check = try await s.consent(assistantA.assistantUserID, confirmed: nil)
        XCTAssertEqual(check, .required(.openrouter))
        let mismatched = try await s.consent(assistantA.assistantUserID, confirmed: .openai)
        XCTAssertEqual(mismatched, .required(.openrouter))
        XCTAssertEqual(s.writes, [])
        let confirmed = try await s.consent(assistantA.assistantUserID, confirmed: .openrouter)
        XCTAssertEqual(confirmed, .allowed(.openrouter))
        XCTAssertEqual(s.writes, [try grantKey(.openrouter)], "only the openrouter grant is written")
        LiveAppModel.releaseTranscriptionConsentHolds(in: queue, userID: owner.account.userID, for: assistantA,
                                                      primaryAssistantUserID: assistantA.assistantUserID)
        XCTAssertNil(try item(itemID, queue).lastError)
        XCTAssertEqual(try item(otherID, queue).lastError, "roomChanged", "the unrelated hold stays held")

        // The release's automatic wake delivers the same recording, once.
        try await delivery.deliverToAssistant(syncObservedAt: start)
        XCTAssertEqual(s.uploads, 1)
        XCTAssertEqual(s.sends.count, 1)
        XCTAssertEqual(s.sends.first?.id, itemID, "the exact same capture UUID is delivered")
        XCTAssertEqual(s.sends.first?.provider, .openrouter)
        let delivered = try item(itemID, queue)
        XCTAssertEqual(delivered.state, .intakeAccepted)
        XCTAssertEqual(delivered.eventID, "$delivered-1")
        XCTAssertEqual(try delivery.deliveryEvidence().map(\.captureID), [itemID])

        // Further passes and Try now never send it again; the other stays held.
        try await delivery.deliverToAssistant(syncObservedAt: start, ignoreBackoff: true)
        s.date += 3_600
        try await delivery.deliverToAssistant(syncObservedAt: s.date)
        XCTAssertEqual(s.uploads, 1)
        XCTAssertEqual(s.sends.count, 1)
        XCTAssertEqual(s.writes, [try grantKey(.openrouter)])
        XCTAssertEqual(try item(otherID, queue).lastError, "roomChanged")
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherFiles.ogg.path))
    }

    func testUnfamiliarProviderStaysUnavailableAndTryNowRunsHonestly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let itemID = UUID()
        let files = try seedRetrying(itemID, in: queue)
        let s = Server(date: start, providerRaw: "future-asr")
        for provider in VoiceNoteProvider.allCases { s.grants[try grantKey(provider)] = VoiceNoteTranscription.grantJSON }
        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: operations(s),
                                       isCurrent: { true }, now: { s.date })

        try await delivery.deliverToAssistant(syncObservedAt: start)
        XCTAssertEqual(s.consentChecks, 0, "an automatic wake keeps the backoff")
        XCTAssertTrue(delivery.lastPassFailures.isEmpty)

        try await delivery.deliverToAssistant(syncObservedAt: start, ignoreBackoff: true)
        XCTAssertEqual(s.consentChecks, 1, "Try now actually ran")
        XCTAssertEqual(s.reads, [], "an unfamiliar provider is never matched to any grant")
        XCTAssertEqual(s.writes, [])
        XCTAssertEqual(s.uploads, 0)
        XCTAssertEqual(s.sends.count, 0)
        let kept = try item(itemID, queue)
        XCTAssertEqual(kept.id, itemID)
        XCTAssertEqual(kept.attempts, 5)
        XCTAssertEqual(kept.lastError, "transcriptionUnavailable")
        XCTAssertFalse(kept.isHeld)
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.ogg.path))
        XCTAssertEqual(delivery.lastPassFailures, [itemID: "transcriptionUnavailable"],
                       "Try now reports the failed attempt instead of claiming success")
        let rows = VoiceCaptureSettingsState.projectRecordings(queue: try queue.items(owner: owner), evidence: [])
        XCTAssertEqual(rows.first { $0.id == itemID }?.delivery, .retrying)
        XCTAssertEqual(VoiceCaptureSettingsState.project(queue: try queue.items(owner: owner)).waiting, 1)
    }

    /// "Try now" skips only the deadline: an unconfirmed earlier send still
    /// waits for its sync checkpoint and reconcile, so it can never send twice.
    func testTryNowNeverBypassesTheUnconfirmedSendReconcileGate() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let itemID = UUID()
        try seedRetrying(itemID, in: queue,
                         send: ["state": "unconfirmed", "attempts": 1,
                                "attemptAt": start.timeIntervalSinceReferenceDate],
                         extra: ["roomID": assistantA.roomID, "mxc": "mxc://test/before", "boundary": "$anchor"])
        let s = Server(date: start + 30, providerRaw: "openrouter")
        s.grants[try grantKey(.openrouter)] = VoiceNoteTranscription.grantJSON
        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: operations(s),
                                       isCurrent: { true }, now: { s.date })

        try await delivery.deliverToAssistant(syncObservedAt: start + 30, ignoreBackoff: true)
        XCTAssertEqual(s.consentChecks, 0)
        XCTAssertEqual(s.reconciles, 0)
        XCTAssertEqual(s.uploads, 0)
        XCTAssertEqual(s.sends.count, 0)
        XCTAssertEqual(try delivery.unconfirmedSends(), [itemID])
    }

    // MARK: Sol R1 regressions

    /// A response that lands after dismissal must not mark setup ready or
    /// release a held recording, even if the server reported an existing grant.
    func testStaleConsentResponseDoesNotMarkReadyOrReleaseHolds() async throws {
        let root = captureTestDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "CaptureSetup." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = CaptureQueue(root: root)
        let held = UUID()
        _ = try seed(held, in: queue, attempts: 1, lastError: "transcriptionConsentRequired",
                     journal: ["send": ["state": "pending", "attempts": 0]], target: assistantA)
        var current = true
        do {
            _ = try await LiveAppModel.captureTranscriptionConsentStep(
                for: assistantA, confirming: nil, userID: owner.account.userID, queue: queue,
                primaryAssistantUserID: assistantA.assistantUserID, defaults: defaults,
                isCurrent: { current }, decide: { confirmed in
                    XCTAssertNil(confirmed)
                    current = false
                    return .allowed(.openrouter)
                })
            XCTFail("A stale setup must be cancelled")
        } catch is CancellationError {}
        XCTAssertFalse(VoiceCaptureTranscriptionConsentCache.isGranted(
            userID: owner.account.userID, assistantUserID: assistantA.assistantUserID, defaults: defaults))
        XCTAssertTrue(try item(held, queue).isHeld)
    }

    /// P1: the confirmation is bound to the assistant whose profile was
    /// checked. Assistant A is checked (`openrouter`); the primary switches
    /// to assistant B, which also advertises `openrouter`, before the owner
    /// taps OK: no grant is written for B, B's held recording stays held,
    /// and the page asks again about B. (Synthetic fixture assistants.)
    func testConfirmationShownForOneAssistantNeverGrantsOrReleasesForASwitchedPrimary() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "CaptureOpenRouterUpgradeTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = CaptureQueue(root: root)
        let nova = CaptureDestination(assistantUserID: "@nova:test", roomID: "!nova:test", name: "Nova", isPrimary: true)
        let novaHeld = UUID()
        _ = try seed(novaHeld, in: queue, attempts: 1, lastError: "transcriptionConsentRequired",
                 journal: ["send": ["state": "pending", "attempts": 0]], target: nova)
        let s = Server(date: start, providerRaw: "openrouter")
        let userID = owner.account.userID
        // B's readiness mark from before the switch to OpenRouter.
        VoiceCaptureTranscriptionConsentCache.grant(userID: userID, assistantUserID: nova.assistantUserID,
                                                    provider: .local, defaults: defaults)
        func step(_ destination: CaptureDestination,
                  confirming: CaptureTranscriptionConsentRequest?) async throws -> CaptureTranscriptionConsentStep {
            try await LiveAppModel.captureTranscriptionConsentStep(
                for: destination, confirming: confirming, userID: userID, queue: queue,
                primaryAssistantUserID: destination.assistantUserID, defaults: defaults,
                isCurrent: { true },
                decide: { try await s.consent(destination.assistantUserID, confirmed: $0) }
            )
        }
        let assistantRequest = CaptureTranscriptionConsentRequest(assistantUserID: assistantA.assistantUserID,
                                                                provider: .openrouter)
        let novaRequest = CaptureTranscriptionConsentRequest(assistantUserID: nova.assistantUserID, provider: .openrouter)

        // Step 1 while A is primary: the page shows A's question.
        let shown = try await step(assistantA, confirming: nil)
        XCTAssertEqual(shown, .confirm(assistantRequest))
        XCTAssertEqual(s.writes, [])

        // The primary is now B; the owner confirms A's question.
        let switched = try await step(nova, confirming: assistantRequest)
        XCTAssertEqual(switched, .confirm(novaRequest), "the page asks again, about B")
        XCTAssertEqual(s.writes, [], "zero grants: none for B, none for A")
        let stillHeld = try item(novaHeld, queue)
        XCTAssertEqual(stillHeld.lastError, "transcriptionConsentRequired", "B's recording is not released")
        XCTAssertTrue(stillHeld.isHeld)
        XCTAssertFalse(VoiceCaptureTranscriptionConsentCache.isGranted(userID: userID,
                                                                       assistantUserID: nova.assistantUserID,
                                                                       defaults: defaults),
                       "the stale readiness mark is dropped")

        // A provider switch on the same assistant between the taps: the same.
        let wrongProvider = CaptureTranscriptionConsentRequest(assistantUserID: nova.assistantUserID, provider: .openai)
        let reasked = try await step(nova, confirming: wrongProvider)
        XCTAssertEqual(reasked, .confirm(novaRequest))
        XCTAssertEqual(s.writes, [])
        XCTAssertTrue(try item(novaHeld, queue).isHeld)

        // B already allowed elsewhere: a tap shown for A still releases
        // nothing; B's own check does.
        s.grants[try grantKey(.openrouter, for: nova)] = VoiceNoteTranscription.grantJSON
        let allowedElsewhere = try await step(nova, confirming: assistantRequest)
        XCTAssertEqual(allowedElsewhere, .allowed(releasedHolds: false))
        XCTAssertEqual(s.writes, [])
        XCTAssertTrue(try item(novaHeld, queue).isHeld)
        s.grants = [:]

        // A fresh deliberate tap on B's own question grants B only.
        let granted = try await step(nova, confirming: novaRequest)
        XCTAssertEqual(granted, .allowed(releasedHolds: true))
        XCTAssertEqual(s.writes, [try grantKey(.openrouter, for: nova)])
        XCTAssertNil(try item(novaHeld, queue).lastError)
        XCTAssertEqual(VoiceCaptureTranscriptionConsentCache.grantedProvider(userID: userID,
                                                                             assistantUserID: nova.assistantUserID,
                                                                             defaults: defaults), .openrouter)
    }

    /// P1: an automatic pass queued behind a failing "Try now" pass skips
    /// the item (now backed off) and clears `lastPassFailures`; "Try now"
    /// still reports its own pass's failure. A "Try now" that arrives while
    /// an automatic pass is running is answered by the manual pass after it.
    func testTryNowReportsItsOwnFailedPassEvenWhenAnAutomaticPassFollows() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let itemID = UUID()
        // Seed within the [5, 30, 120, 600] backoff schedule (attempt 2, 30 s
        // remaining) so the failing manual pass (attempt 3) schedules a fresh
        // 120 s backoff that the coalesced automatic pass skips.
        _ = try seed(itemID, in: queue, attempts: 2, lastError: "transcriptionUnavailable",
                     journal: ["send": ["state": "pending", "attempts": 0],
                               "nextAttemptAt": (start + 30).timeIntervalSinceReferenceDate])
        let s = Server(date: start, providerRaw: "future-asr")
        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: operations(s),
                                       isCurrent: { true }, now: { s.date })
        let passes = CaptureManualPasses()
        let run = pass(delivery, at: start)

        let ticket = passes.request()
        XCTAssertTrue(passes.isPending)
        let manual = await passes.run(run)
        XCTAssertEqual(manual, .itemsFailed([itemID: "transcriptionUnavailable"]))
        XCTAssertEqual(s.consentChecks, 1, "the manual pass ran past the deadline")
        XCTAssertNotNil(try delivery.nextDeliveryRetry(), "the failure scheduled a new backoff")

        // The coalesced automatic wake right after: it keeps the new backoff,
        // skips the item, and clears lastPassFailures.
        let automatic = await passes.run(run)
        XCTAssertEqual(automatic, .completed)
        XCTAssertEqual(s.consentChecks, 1, "the automatic pass skipped the backed-off item")
        XCTAssertTrue(delivery.lastPassFailures.isEmpty)
        XCTAssertEqual(passes.outcome(for: ticket), .itemsFailed([itemID: "transcriptionUnavailable"]),
                       "Try now still reports its own failed attempt")
        XCTAssertThrowsError(try passes.outcome(for: ticket)?.check())

        // A "Try now" during a running automatic pass is not answered by it.
        var late: UInt64 = 0
        await passes.run { ignoreBackoff in
            XCTAssertFalse(ignoreBackoff, "an automatic pass keeps the retry deadline")
            late = passes.request()
            return await run(ignoreBackoff)
        }
        XCTAssertNil(passes.outcome(for: late))
        XCTAssertTrue(passes.isPending)
        await passes.run { ignoreBackoff in
            XCTAssertTrue(ignoreBackoff, "the next pass is the manual one")
            return await run(ignoreBackoff)
        }
        XCTAssertEqual(s.consentChecks, 2)
        XCTAssertEqual(passes.outcome(for: late), .itemsFailed([itemID: "transcriptionUnavailable"]))
        XCTAssertEqual(try item(itemID, queue).attempts, 4)
        XCTAssertEqual(s.sends.count, 0)

        // A session that ends fails a pending tap: no later pass answers it
        // or skips the deadline for it.
        let abandoned = passes.request()
        passes.finish()
        XCTAssertFalse(passes.isPending)
        XCTAssertEqual(passes.outcome(for: abandoned), .passFailed)
        await passes.run { ignoreBackoff in
            XCTAssertFalse(ignoreBackoff)
            return await run(ignoreBackoff)
        }
        XCTAssertEqual(passes.outcome(for: abandoned), .passFailed)
    }

    /// R3 P1: a "Try now" queued behind a running automatic pass whose task
    /// iOS cancels (or expires) before the manual pass starts fails at once,
    /// and the next automatic wake keeps the retry deadline.
    func testTryNowQueuedBehindACancelledWorkerFailsAndLeavesNoTicketForTheNextWake() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let itemID = UUID()
        _ = try seedRetrying(itemID, in: queue)
        let s = Server(date: start, providerRaw: "future-asr")
        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: operations(s),
                                       isCurrent: { true }, now: { s.date })
        let passes = CaptureManualPasses()
        let run = pass(delivery, at: start)

        let probe = WorkerProbe()
        let worker = Task { @MainActor in
            let run = self.pass(delivery, at: self.start)
            await passes.serve({ ignoreBackoff in
                probe.passes += 1
                XCTAssertFalse(ignoreBackoff, "the running pass is automatic")
                // The owner taps "Try now" while it runs ...
                probe.ticket = passes.request()
                probe.wakeRequested = true
                let outcome = await run(ignoreBackoff)
                // ... and iOS expires the background task before the next pass.
                withUnsafeCurrentTask { $0?.cancel() }
                return outcome
            }, again: { probe.wakeRequested })
        }
        await worker.value
        let ticket = probe.ticket
        XCTAssertEqual(probe.passes, 1, "the cancelled worker never started the manual pass")
        XCTAssertEqual(s.consentChecks, 0, "the automatic pass kept the retry deadline")
        XCTAssertFalse(passes.isPending, "no ticket is left for a later wake")
        XCTAssertEqual(passes.outcome(for: ticket), .passFailed)
        XCTAssertThrowsError(try passes.outcome(for: ticket)?.check()) { error in
            XCTAssertEqual(error as? CaptureManualPasses.Failure, .passFailed)
        }

        // The next automatic wake does not consume the leftover tap.
        await passes.serve({ ignoreBackoff in
            XCTAssertFalse(ignoreBackoff, "an automatic wake keeps the retry deadline")
            return await run(ignoreBackoff)
        }, again: { false })
        XCTAssertEqual(s.consentChecks, 0, "the backed-off item was not attempted")
        XCTAssertEqual(try item(itemID, queue).attempts, 4)
        XCTAssertEqual(passes.outcome(for: ticket), .passFailed)
        XCTAssertEqual(s.sends.count, 0)
    }

    /// R3 P1: each capture session owns its ledger. A worker retired with
    /// session 1 that keeps running and exits after session 2 queued a fresh
    /// "Try now" neither consumes nor fails session 2's tap.
    func testRetiredWorkerCannotConsumeOrFailTheReplacementSessionsTryNow() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let itemID = UUID()
        _ = try seedRetrying(itemID, in: queue)
        let s = Server(date: start, providerRaw: "future-asr")
        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: operations(s),
                                       isCurrent: { true }, now: { s.date })
        let session1 = CaptureManualPasses()
        let session2 = CaptureManualPasses()
        let run = pass(delivery, at: start)

        let tap1 = session1.request()
        var tap2: UInt64 = 0
        var retiredPasses = 0
        await session1.serve({ ignoreBackoff in
            retiredPasses += 1
            XCTAssertTrue(ignoreBackoff, "session 1's own tap")
            // Session 1 is retired mid-pass; session 2 starts and the owner
            // taps "Try now" there.
            session1.finish()
            tap2 = session2.request()
            return await run(ignoreBackoff)
        }, again: { false })
        XCTAssertEqual(retiredPasses, 1)
        XCTAssertEqual(session1.outcome(for: tap1), .itemsFailed([itemID: "transcriptionUnavailable"]))
        XCTAssertEqual(s.consentChecks, 1)

        XCTAssertTrue(session2.isPending, "session 1's exit left session 2's tap queued")
        XCTAssertNil(session2.outcome(for: tap2), "and did not answer it")

        // Session 2's own worker serves it as a manual pass.
        await session2.serve({ ignoreBackoff in
            XCTAssertTrue(ignoreBackoff, "session 2's worker serves its own tap")
            return await run(ignoreBackoff)
        }, again: { false })
        XCTAssertEqual(s.consentChecks, 2)
        XCTAssertEqual(session2.outcome(for: tap2), .itemsFailed([itemID: "transcriptionUnavailable"]))
        XCTAssertFalse(session2.isPending)
        XCTAssertEqual(s.sends.count, 0)
    }

    /// P1: a pass-level failure during "Try now" (no item-level failures
    /// recorded) is reported as a failure, never as success.
    func testTryNowReportsAPassLevelFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let itemID = UUID()
        _ = try seedRetrying(itemID, in: queue)
        let s = Server(date: start, providerRaw: "openrouter")
        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: operations(s),
                                       isCurrent: { s.current }, now: { s.date })
        let passes = CaptureManualPasses()

        let ticket = passes.request()
        s.current = false
        let outcome = await passes.run(pass(delivery, at: start))
        XCTAssertEqual(outcome, .passFailed)
        XCTAssertTrue(delivery.lastPassFailures.isEmpty, "no item-level failure was recorded")
        XCTAssertEqual(passes.outcome(for: ticket), .passFailed)
        XCTAssertThrowsError(try passes.outcome(for: ticket)?.check()) { error in
            XCTAssertEqual(error as? CaptureManualPasses.Failure, .passFailed)
        }
        XCTAssertEqual(s.sends.count, 0)

        // A pass that did not run at all is also a failure for "Try now".
        XCTAssertEqual(CaptureManualPasses.Outcome(passSucceeded: true, failures: nil), .passFailed)
        XCTAssertEqual(CaptureManualPasses.Outcome(passSucceeded: false, failures: [:]), .passFailed)
        XCTAssertEqual(CaptureManualPasses.Outcome(passSucceeded: true, failures: [:]), .completed)
        XCTAssertNoThrow(try CaptureManualPasses.Outcome.completed.check())
    }

}

extension CaptureHermesDeliveryTests {
    // MARK: - V2a Pipeline Speed, Caching, Connectivity Drain & Idempotency

    func testVerifiedDestinationAndConsentPreflightCacheCollapsesRepeatedRTTs() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let firstID = UUID()
        let secondID = UUID()
        let thirdID = UUID()
        _ = try enqueue(firstID, in: queue, target: primary)
        _ = try enqueue(secondID, in: queue, target: primary)

        var date = start
        var consentChecks = 0
        var roomChecks = 0
        var uploads = 0
        var latestLookups = 0
        var sends = 0

        let ops = CaptureDelivery.AssistantDeliveryOperations(
            resolveTarget: { _ in .resolved(self.primary) },
            admitsAIConsent: { _ in true },
            consentRevision: { 1 },
            checkTranscriptionConsent: { _ in
                consentChecks += 1
                return .allowed(.openai)
            },
            verifyAssistantRoom: { _ in
                roomChecks += 1
                return true
            },
            upload: { _, _ in
                uploads += 1
                return "mxc://test/clip-\(uploads)"
            },
            latestEvent: { _ in
                latestLookups += 1
                return "$anchor-\(latestLookups)"
            },
            sendVoiceNote: { _, _, _, _, _, _, _, willSubmit in
                try willSubmit()
                sends += 1
                return "$sent-\(sends)"
            },
            reconcile: { _, _, _ in .absent }
        )

        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: ops,
                                       isCurrent: { true }, now: { date })
        try await delivery.deliverToAssistant(syncObservedAt: date)

        // Two clips share one cold preflight. Each gets its own final checks.
        XCTAssertEqual(sends, 2)
        XCTAssertEqual(uploads, 2)
        XCTAssertEqual(consentChecks, 3, "The key-bearing message must always check consent")
        XCTAssertEqual(roomChecks, 3, "Only the upload preflight may reuse the room proof")
        XCTAssertEqual(latestLookups, 2, "Each clip fetches its reconcile boundary in parallel with upload")

        // After TTL expiry (300 s), the next clip re-verifies preflight cleanly.
        date += 301
        _ = try enqueue(thirdID, in: queue, target: primary)
        try await delivery.deliverToAssistant(syncObservedAt: date)
        XCTAssertEqual(sends, 3)
        XCTAssertEqual(consentChecks, 5, "Expired cache entry must re-verify consent")
        XCTAssertEqual(roomChecks, 5, "Expired cache entry must re-verify room")
    }

    func testPreflightCacheInvalidatesOnConsentRevocationDestinationChangeAndAccountSwitch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        var revision: UInt64 = 1
        var consentChecks = 0
        var roomChecks = 0
        var sends = 0

        func makeOps(target: CaptureDestination) -> CaptureDelivery.AssistantDeliveryOperations {
            .init(
                resolveTarget: { _ in .resolved(target) },
                admitsAIConsent: { _ in true },
                consentRevision: { revision },
                checkTranscriptionConsent: { _ in
                    consentChecks += 1
                    return .allowed(.openai)
                },
                verifyAssistantRoom: { _ in
                    roomChecks += 1
                    return true
                },
                upload: { _, _ in "mxc://test/media-\(sends + 1)" },
                latestEvent: { _ in "$anchor" },
                sendVoiceNote: { _, _, _, _, _, _, _, willSubmit in
                    try willSubmit()
                    sends += 1
                    return "$sent-\(sends)"
                },
                reconcile: { _, _, _ in .absent }
            )
        }

        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner,
                                       assistantOperations: makeOps(target: primary),
                                       isCurrent: { true }, now: { self.start })

        // 1. Prime cache for primary destination.
        _ = try enqueue(UUID(), in: queue, target: primary)
        try await delivery.deliverToAssistant(syncObservedAt: start)
        XCTAssertEqual(consentChecks, 2)
        XCTAssertEqual(roomChecks, 2)

        // 2. Consent revision bump invalidates cached consent/room immediately.
        revision += 1
        _ = try enqueue(UUID(), in: queue, target: primary)
        try await delivery.deliverToAssistant(syncObservedAt: start)
        XCTAssertEqual(consentChecks, 4, "Consent revision bump must bypass cache")
        XCTAssertEqual(roomChecks, 4)

        // 3. Explicit invalidation (e.g. revocation or settings change) forces fresh check.
        delivery.invalidatePreflightCache()
        _ = try enqueue(UUID(), in: queue, target: primary)
        try await delivery.deliverToAssistant(syncObservedAt: start)
        XCTAssertEqual(consentChecks, 6)
        XCTAssertEqual(roomChecks, 6)

        // 4. Switching destination uses separate cache key -> fresh preflight.
        let multiDelivery = CaptureDelivery(
            queue: queue, root: root, owner: owner,
            assistantOperations: .init(
                resolveTarget: { item in
                    item.targetAssistantUserID == self.secondary.assistantUserID
                        ? .resolved(self.secondary) : .resolved(self.primary)
                },
                admitsAIConsent: { _ in true },
                consentRevision: { revision },
                checkTranscriptionConsent: { _ in consentChecks += 1; return .allowed(.openai) },
                verifyAssistantRoom: { _ in roomChecks += 1; return true },
                upload: { _, _ in "mxc://test/media-\(sends + 1)" },
                latestEvent: { _ in "$anchor" },
                sendVoiceNote: { _, _, _, _, _, _, _, willSubmit in
                    try willSubmit(); sends += 1; return "$sent-\(sends)"
                },
                reconcile: { _, _, _ in .absent }
            ),
            isCurrent: { true }, now: { self.start }
        )
        _ = try enqueue(UUID(), in: queue, target: primary)
        _ = try enqueue(UUID(), in: queue, target: secondary)
        try await multiDelivery.deliverToAssistant(syncObservedAt: start)
        XCTAssertEqual(consentChecks, 10, "Different destinations must each verify independently")
        XCTAssertEqual(roomChecks, 10)

        // 5. Account switch creates a fresh CaptureDelivery for the new owner (never shares cache).
        let otherOwner = CaptureQueue.Owner(
            account: ShareAccount(userID: "@other:test", generation: UUID()),
            deviceID: "OTHER-DEVICE"
        )
        let otherQueue = CaptureQueue(root: root)
        let otherID = UUID()
        let otherCAF = try otherQueue.begin(id: otherID, owner: otherOwner, recordedAt: start,
                                            timeZone: .gmt, source: .inApp,
                                            targetAssistantUserID: primary.assistantUserID,
                                            targetRoomID: primary.roomID)
        try Data([1]).write(to: otherCAF)
        try CaptureContractFixture.oggHeader.write(to: otherQueue.files(id: otherID, owner: otherOwner).ogg)
        try otherQueue.markEncoding(otherID)
        try otherQueue.enqueue(otherID, metadata: XCTUnwrap(VoiceNoteMetadata(duration: 1_500, waveform: [12, 24])))
        let otherDelivery = CaptureDelivery(queue: otherQueue, root: root, owner: otherOwner,
                                            assistantOperations: makeOps(target: primary),
                                            isCurrent: { true }, now: { self.start })
        try await otherDelivery.deliverToAssistant(syncObservedAt: start)
        XCTAssertEqual(consentChecks, 12, "Account switch must never reuse previous account cache")
        XCTAssertEqual(roomChecks, 12)
    }

    func testKeyBearingMessageRequiresFreshRoomConsentAndTargetAfterUpload() async throws {
        enum Change: CaseIterable { case invalidRoom, revoked, lostAccess, changedTarget }
        for change in Change.allCases {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let queue = CaptureQueue(root: root)
            let id = UUID()
            let files = try enqueue(id, in: queue, target: primary)
            var uploaded = false
            let ops = CaptureDelivery.AssistantDeliveryOperations(
                resolveTarget: { _ in
                    .resolved(uploaded && change == .changedTarget ? self.secondary : self.primary)
                },
                admitsAIConsent: { _ in true },
                checkTranscriptionConsent: { _ in
                    uploaded && change == .revoked ? .required(.openai) : .allowed(.openai)
                },
                verifyAssistantRoom: { _ in
                    if change == .invalidRoom || (uploaded && change == .lostAccess) {
                        throw VoiceNoteMatrixError.unavailable
                    }
                    return true
                },
                upload: { bytes, _ in
                    XCTAssertNotEqual(bytes, CaptureContractFixture.oggHeader)
                    uploaded = true
                    return "mxc://test/opaque"
                },
                latestEvent: { _ in "$anchor" },
                sendVoiceNote: { _, _, _, _, _, _, _, _ in
                    XCTFail("Must not submit after \(change)")
                    return "$never"
                },
                reconcile: { _, _, _ in .absent }
            )
            let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: ops,
                                           isCurrent: { true }, now: { self.start })
            try await delivery.deliverToAssistant(syncObservedAt: start)
            let item = try XCTUnwrap(queue.item(id: id, owner: owner))
            XCTAssertEqual(uploaded, change != .invalidRoom)
            XCTAssertNil(item.eventID)
            XCTAssertEqual(item.state, .queued)
            XCTAssertTrue(FileManager.default.fileExists(atPath: files.ogg.path))
            if change == .revoked { XCTAssertEqual(item.lastError, "transcriptionConsentRequired") }
            if change == .changedTarget { XCTAssertEqual(item.lastError, "roomChanged") }
            if change == .invalidRoom || change == .lostAccess { XCTAssertEqual(item.lastError, "deliveryFailed") }
        }
    }

    func testUnencryptedS2AssistantRoomDeliversAcrossColdAndWarmPreflightCache() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        var sentFlags: [(UUID, Bool)] = []
        var roomChecks = 0
        let ops = CaptureDelivery.AssistantDeliveryOperations(
            resolveTarget: { _ in .resolved(self.primary) },
            admitsAIConsent: { _ in true },
            consentRevision: { 1 },
            checkTranscriptionConsent: { _ in .allowed(.openai) },
            verifyAssistantRoom: { _ in roomChecks += 1; return false },
            upload: { _, _ in "mxc://test/s2-unencrypted-\(sentFlags.count + 1)" },
            latestEvent: { _ in "$anchor" },
            sendVoiceNote: { _, _, _, _, _, verifiedEncrypted, marker, willSubmit in
                try willSubmit()
                sentFlags.append((UUID(uuidString: marker.id)!, verifiedEncrypted))
                return "$ev-\(sentFlags.count)"
            },
            reconcile: { _, _, _ in .absent }
        )
        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: ops,
                                       isCurrent: { true }, now: { self.start })
        let firstID = UUID()
        let secondID = UUID()
        _ = try enqueue(firstID, in: queue, target: primary)
        try await delivery.deliverToAssistant(syncObservedAt: start)
        _ = try enqueue(secondID, in: queue, target: primary)
        try await delivery.deliverToAssistant(syncObservedAt: start + 5)

        XCTAssertEqual(sentFlags.map(\.0), [firstID, secondID])
        XCTAssertEqual(sentFlags.map(\.1), [false, false])
        XCTAssertEqual(roomChecks, 3, "Only the second upload may reuse the preflight")
        XCTAssertEqual(queue.item(id: firstID, owner: owner)?.state, .intakeAccepted)
        XCTAssertEqual(queue.item(id: secondID, owner: owner)?.state, .intakeAccepted)
    }

    func testEncryptedPreflightCannotDowngradeAfterUploadOrOnRestart() async throws {
        for warm in [false, true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let queue = CaptureQueue(root: root)
            let id = UUID()
            var uploaded = false
            var sends: [Bool] = []
            let ops = CaptureDelivery.AssistantDeliveryOperations(
                resolveTarget: { _ in .resolved(self.primary) },
                admitsAIConsent: { _ in true },
                checkTranscriptionConsent: { _ in .allowed(.openai) },
                verifyAssistantRoom: { _ in !uploaded },
                uploadWithProgress: { _, _, recordingID, _, _ in
                    uploaded = recordingID == id
                    return "mxc://test/opaque"
                },
                latestEvent: { _ in "$anchor" },
                sendVoiceNote: { _, _, _, _, _, encrypted, _, submit in
                    try submit()
                    sends.append(encrypted)
                    return "$ack"
                },
                reconcile: { _, _, _ in .absent })
            func makeDelivery() -> CaptureDelivery {
                CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: ops,
                                isCurrent: { true }, now: { self.start })
            }
            let delivery = makeDelivery()
            if warm {
                _ = try enqueue(UUID(), in: queue, target: primary)
                try await delivery.deliverToAssistant(syncObservedAt: start)
                XCTAssertEqual(sends, [true])
            }
            let files = try enqueue(id, in: queue, target: primary)
            try await delivery.deliverToAssistant(syncObservedAt: start)
            XCTAssertTrue(uploaded)
            try await makeDelivery().deliverToAssistant(syncObservedAt: start, ignoreBackoff: true)
            XCTAssertEqual(sends, warm ? [true] : [])
            XCTAssertEqual(queue.item(id: id, owner: owner)?.state, .queued)
            XCTAssertTrue(FileManager.default.fileExists(atPath: files.ogg.path))
        }
    }

    func testWarmCacheCannotAuthorizeAnotherClipAfterRemoteRevocation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        var allowed = true
        var sends = 0
        let ops = CaptureDelivery.AssistantDeliveryOperations(
            resolveTarget: { _ in .resolved(self.primary) },
            admitsAIConsent: { _ in true },
            consentRevision: { 1 },
            checkTranscriptionConsent: { _ in allowed ? .allowed(.openai) : .required(.openai) },
            verifyAssistantRoom: { _ in true },
            upload: { _, _ in "mxc://test/opaque" },
            latestEvent: { _ in "$anchor" },
            sendVoiceNote: { _, _, _, _, _, _, _, submit in
                try submit()
                sends += 1
                return "$ack"
            },
            reconcile: { _, _, _ in .absent })
        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: ops,
                                       isCurrent: { true }, now: { self.start })
        _ = try enqueue(UUID(), in: queue, target: primary)
        try await delivery.deliverToAssistant(syncObservedAt: start)
        XCTAssertEqual(sends, 1)
        allowed = false
        let id = UUID()
        _ = try enqueue(id, in: queue, target: primary)
        try await delivery.deliverToAssistant(syncObservedAt: start)
        XCTAssertEqual(sends, 1)
        XCTAssertEqual(queue.item(id: id, owner: owner)?.lastError, "transcriptionConsentRequired")
    }

    func testConnectivityRecoveryMonitorDrainsOutboxClearsStuckUploadsAndPreservesHolds() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let offlineClipID = UUID()
        let stuckClipID = UUID()
        let heldClipID = UUID()
        _ = try enqueue(offlineClipID, in: queue, target: primary)
        _ = try enqueue(stuckClipID, in: queue, target: primary)
        _ = try enqueue(heldClipID, in: queue, target: primary)

        // Simulate a clip stranded in `.uploading` after background suspension, and a held clip.
        try queue.updateDelivery(id: stuckClipID, owner: owner) { $0.state = .uploading }
        try queue.updateDelivery(id: heldClipID, owner: owner) { $0.lastError = "roomChanged" }

        var isOnline = false
        var sends: [UUID] = []
        let ops = CaptureDelivery.AssistantDeliveryOperations(
            resolveTarget: { _ in .resolved(self.primary) },
            admitsAIConsent: { _ in true },
            checkTranscriptionConsent: { _ in .allowed(.openai) },
            verifyAssistantRoom: { _ in true },
            upload: { _, _ in
                guard isOnline else { throw URLError(.notConnectedToInternet) }
                return "mxc://test/recovered-\(sends.count + 1)"
            },
            latestEvent: { _ in "$anchor" },
            sendVoiceNote: { _, _, _, _, _, _, marker, willSubmit in
                try willSubmit()
                let id = UUID(uuidString: marker.id)!
                sends.append(id)
                return "$ev-\(sends.count)"
            },
            reconcile: { _, _, _ in .absent }
        )
        let delivery = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: ops,
                                       isCurrent: { true }, now: { self.start })

        // Offline pass fails transiently: resets `.uploading` -> `.queued` and schedules backoff.
        try await delivery.deliverToAssistant(syncObservedAt: start)
        XCTAssertTrue(sends.isEmpty)
        XCTAssertNotNil(try delivery.nextDeliveryRetry())
        let afterOffline = Dictionary(uniqueKeysWithValues: try queue.items(owner: owner).map { ($0.id, $0) })
        XCTAssertEqual(afterOffline[offlineClipID]?.state, .queued)
        XCTAssertEqual(afterOffline[stuckClipID]?.state, .queued, "Transient failure must never strand clip in .uploading")
        XCTAssertTrue(afterOffline[heldClipID]?.isHeld == true)

        // Simulate NWPathMonitor offline -> online transition triggering connectivity recovery drain.
        let monitor = CaptureConnectivityMonitor()
        var restoredTriggers = 0
        monitor.start { restoredTriggers += 1 }
        defer { monitor.stop() }
        monitor.recordConnectivity(isSatisfied: false)
        monitor.recordConnectivity(isSatisfied: false)
        XCTAssertEqual(restoredTriggers, 0)
        monitor.recordConnectivity(isSatisfied: true)
        XCTAssertEqual(restoredTriggers, 1)
        monitor.recordConnectivity(isSatisfied: true)
        XCTAssertEqual(restoredTriggers, 1, "Steady online status must not spam duplicate wakes")

        isOnline = true
        // Re-strand stuckClipID to prove prepareForConnectivityRecovery also clears pre-existing stuck uploads.
        try queue.updateDelivery(id: stuckClipID, owner: owner) { $0.state = .uploading }
        let cleared = delivery.prepareForConnectivityRecovery()
        XCTAssertEqual(cleared, 2, "Both offline retryable clips clear backoff on reconnect")
        try await delivery.deliverToAssistant(syncObservedAt: start)

        XCTAssertEqual(Set(sends), Set([offlineClipID, stuckClipID]))
        let finalItems = Dictionary(uniqueKeysWithValues: try queue.items(owner: owner).map { ($0.id, $0) })
        XCTAssertEqual(finalItems[offlineClipID]?.state, .intakeAccepted)
        XCTAssertEqual(finalItems[stuckClipID]?.state, .intakeAccepted)
        XCTAssertTrue(finalItems[heldClipID]?.isHeld == true, "Reconnect must never bypass durable holds")
    }

    func testExponentialBackoffWithJitterAndIdempotentPerClipTransactionIDPreventDuplicates() async throws {
        // Verify bounded exponential backoff with ±20% jitter, capped at 600 s past attempt 4.
        XCTAssertEqual(CaptureBackoffPolicy.delay(attempt: 1, jitterUnit: 0.0), 4.0, accuracy: 0.001)
        XCTAssertEqual(CaptureBackoffPolicy.delay(attempt: 1, jitterUnit: 0.5), 5.0, accuracy: 0.001)
        XCTAssertEqual(CaptureBackoffPolicy.delay(attempt: 1, jitterUnit: 1.0), 6.0, accuracy: 0.001)
        XCTAssertEqual(CaptureBackoffPolicy.delay(attempt: 2, jitterUnit: 0.5), 30.0, accuracy: 0.001)
        XCTAssertEqual(CaptureBackoffPolicy.delay(attempt: 3, jitterUnit: 0.5), 120.0, accuracy: 0.001)
        XCTAssertEqual(CaptureBackoffPolicy.delay(attempt: 4, jitterUnit: 0.5), 600.0, accuracy: 0.001)
        XCTAssertEqual(CaptureBackoffPolicy.delay(attempt: 10, jitterUnit: 1.0), 720.0, accuracy: 0.001)

        // Verify per-clip deterministic transaction ID persists across crash/relaunch and prevents duplicate sends.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureQueue(root: root)
        let clipID = UUID()
        let files = try enqueue(clipID, in: queue, target: primary)
        let expectedTxnID = CaptureEventSend.transactionID(for: clipID)
        XCTAssertEqual(expectedTxnID, "atum.capture.\(clipID.uuidString.lowercased())")
        var budget = CaptureEventSend()
        try budget.submitting(at: start, transactionID: expectedTxnID)
        try budget.reconcile(.absent)
        XCTAssertThrowsError(try budget.submitting(at: start, transactionID: CaptureEventSend.transactionID(for: UUID())))
        try budget.submitting(at: start, transactionID: expectedTxnID)
        XCTAssertEqual(budget.attempts, 2)

        var date = start
        var sendAttempts = 0
        let ops = CaptureDelivery.AssistantDeliveryOperations(
            resolveTarget: { _ in .resolved(self.primary) },
            admitsAIConsent: { _ in true },
            checkTranscriptionConsent: { _ in .allowed(.openai) },
            verifyAssistantRoom: { _ in true },
            upload: { _, _ in "mxc://test/idempotent" },
            latestEvent: { _ in "$anchor" },
            sendVoiceNote: { _, _, _, _, _, _, _, willSubmit in
                try willSubmit()
                sendAttempts += 1
                throw URLError(.timedOut)
            },
            reconcile: { _, _, _ in .found("$alreadyOnServer") }
        )

        let first = CaptureDelivery(queue: queue, root: root, owner: owner, assistantOperations: ops,
                                    isCurrent: { true }, now: { date }, backoffJitterUnit: { 1.0 })
        try await first.deliverToAssistant(syncObservedAt: nil)
        XCTAssertEqual(sendAttempts, 1)

        // Inspect persisted delivery.json: transactionID must be durably recorded before submission.
        let journalData = try Data(contentsOf: files.directory.appendingPathComponent("delivery.json"))
        let journal = try XCTUnwrap(JSONSerialization.jsonObject(with: journalData) as? [String: Any])
        let sendObj = try XCTUnwrap(journal["send"] as? [String: Any])
        XCTAssertEqual(sendObj["transactionID"] as? String, expectedTxnID)
        XCTAssertEqual(sendObj["state"] as? String, "unconfirmed")

        // On relaunch + sync observation, reconcile resolves the original event with ZERO duplicate sends.
        date += 120
        let relaunched = CaptureDelivery(queue: CaptureQueue(root: root, now: { date }), root: root, owner: owner,
                                         assistantOperations: ops, isCurrent: { true }, now: { date })
        try await relaunched.deliverToAssistant(syncObservedAt: date)
        XCTAssertEqual(sendAttempts, 1, "Idempotent reconcile must never duplicate a voice message")
        let settled = try XCTUnwrap(queue.items(owner: owner).first)
        XCTAssertEqual(settled.state, .intakeAccepted)
        XCTAssertEqual(settled.eventID, "$alreadyOnServer")
    }
}
