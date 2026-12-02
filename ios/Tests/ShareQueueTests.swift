import XCTest
@testable import AtumNativeAPI

final class ShareQueueTests: XCTestCase {
    private func fixture() throws -> (ShareQueue, ShareAccount, ShareJob) {
        let queue = ShareQueue(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let account = ShareAccount(userID: "@owner:example.com", generation: UUID())
        try queue.publish(ShareDirectory(account: account, chats: [
            ShareChat(id: "!one:example.com", name: "One", isGroup: false, recipients: ["@one:example.com"]),
            ShareChat(id: "!two:example.com", name: "Two", isGroup: true, recipients: ["@two:example.com"])
        ]))
        let id = try queue.begin(account: account)
        let job = ShareJob(id: id, account: account, items: [ShareItem(kind: .text, text: "Hello")],
                           caption: "Caption", rooms: ["!one:example.com", "!two:example.com"])
        addTeardownBlock { try? FileManager.default.removeItem(at: queue.root) }
        return (queue, account, job)
    }
    func testCommitRoundTripAndMultipleRecipients() throws {
        let (queue, account, job) = try fixture()
        try queue.commit(job)
        let reader = ShareQueue(root: queue.root)
        XCTAssertEqual(try reader.jobs(account: account), [job])
        XCTAssertEqual(job.deliveries.count, 2)
    }
    /// REL-B2: without Allow, Share offers no assistant chats; people, groups
    /// and apps stay, in order. With Allow, the directory is unchanged.
    func testAssistantChatsNeedAIProviderConsent() {
        let account = ShareAccount(userID: "@owner:example.com", generation: UUID())
        let chats = [
            ShareChat(id: "!atum:example.com", name: "Atum", isGroup: false, recipients: [], face: .atum),
            ShareChat(id: "!person:example.com", name: "Lan", isGroup: false, recipients: [], face: .person),
            ShareChat(id: "!helper:example.com", name: "Helper", isGroup: false, recipients: [], face: .assistant),
            ShareChat(id: "!group:example.com", name: "Team", isGroup: true, recipients: [], face: .group),
            ShareChat(id: "!moon:example.com", name: "Moon", isGroup: false, recipients: [], face: .app),
            ShareChat(id: "!legacy:example.com", name: "Old", isGroup: false, recipients: [])
        ]
        let directory = ShareDirectory(account: account, chats: chats)
        XCTAssertEqual(directory.admittingAssistants(true), directory)
        XCTAssertEqual(directory.admittingAssistants(false).chats.map(\.id),
                       ["!person:example.com", "!group:example.com", "!moon:example.com", "!legacy:example.com"])
        XCTAssertEqual(directory.admittingAssistants(false).account, account)
    }

    /// REL-B4/B2 finalize (b): a group or team room an assistant reads leaves
    /// the Share sheet until Allow; a people-only group stays.
    func testGroupsAnAssistantReadsNeedAIProviderConsent() {
        let account = ShareAccount(userID: "@owner:example.com", generation: UUID())
        let chats = [
            ShareChat(id: "!people:example.com", name: "Family", isGroup: true, recipients: [], face: .group),
            ShareChat(id: "!withagent:example.com", name: "Plans", isGroup: true, recipients: [], face: .group),
            ShareChat(id: "!person:example.com", name: "Lan", isGroup: false, recipients: [], face: .person)
        ]
        let directory = ShareDirectory(account: account, chats: chats)
        let gated: Set<String> = ["!withagent:example.com"]
        XCTAssertEqual(directory.admittingAssistants(false, gatedRoomIDs: gated).chats.map(\.id),
                       ["!people:example.com", "!person:example.com"])
        XCTAssertEqual(directory.admittingAssistants(true, gatedRoomIDs: gated), directory)
    }
    func testUncommittedJobIsInvisible() throws {
        let (queue, account, _) = try fixture()
        XCTAssertEqual(try queue.jobs(account: account), [])
    }
    func testDifferentGenerationCannotDrain() throws {
        let (queue, account, job) = try fixture(); try queue.commit(job)
        XCTAssertTrue(try queue.jobs(account: ShareAccount(userID: account.userID, generation: UUID())).isEmpty)
    }
    func testChangedAccountCannotCommit() throws {
        let (queue, account, job) = try fixture()
        let previous = try XCTUnwrap(queue.readDirectory())
        let other = ShareAccount(userID: "@other:example.com", generation: account.generation)
        try queue.publish(ShareDirectory(account: other, chats: previous.chats))
        XCTAssertThrowsError(try queue.commit(job))
        XCTAssertFalse(FileManager.default.fileExists(atPath: queue.folder(job.id).path))
    }
    func testRemovedRecipientCannotCommit() throws {
        let (queue, account, job) = try fixture()
        try queue.publish(ShareDirectory(account: account, chats: []))
        XCTAssertThrowsError(try queue.commit(job))
    }
    func testCannotCommitTwice() throws {
        let (queue, _, job) = try fixture(); try queue.commit(job)
        XCTAssertThrowsError(try queue.commit(job))
    }
    func testClearRemovesDirectoryAndJobs() throws {
        let (queue, account, job) = try fixture()
        try queue.commit(job)
        let staged = try queue.begin(account: account)
        try queue.clear()
        XCTAssertNil(try queue.readDirectory())
        XCTAssertTrue(try queue.jobs(account: account).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: queue.folder(job.id).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: queue.folder(staged).path))
        XCTAssertThrowsError(try queue.save(job))
    }

    func testSuspendedSignOutRefusesExtensionWritesUntilSameAccountRepublishes() throws {
        let (queue, account, job) = try fixture()
        let directory = try XCTUnwrap(queue.readDirectory())
        try queue.suspendIntake()
        XCTAssertThrowsError(try queue.begin(account: account))
        XCTAssertThrowsError(try queue.commit(job))
        XCTAssertThrowsError(try queue.save(job))
        try queue.publish(directory)
        try queue.commit(job)
        XCTAssertEqual(try queue.jobs(account: account), [job])
    }

    func testNewGenerationPurgesSuspendedAccountJobsAndStaging() throws {
        let (queue, account, job) = try fixture()
        let directory = try XCTUnwrap(queue.readDirectory())
        try queue.commit(job)
        let staged = try queue.begin(account: account)
        try queue.suspendIntake()
        let successor = ShareAccount(userID: account.userID, generation: UUID())
        try queue.publish(ShareDirectory(account: successor, chats: directory.chats))
        XCTAssertTrue(try queue.jobs(account: successor).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: queue.folder(job.id).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: queue.folder(staged).path))
        XCTAssertThrowsError(try queue.save(job))
    }

    func testCopiedFileSurvivesProviderRemoval() throws {
        let (queue, account, job) = try fixture()
        let source = queue.root.appendingPathComponent("input.pdf"); try Data("bytes".utf8).write(to: source)
        let item = try queue.copyFile(source, jobID: job.id, kind: .file, type: "com.adobe.pdf", name: "report.pdf")
        try FileManager.default.removeItem(at: source)
        let file = try queue.fileURL(item, jobID: job.id)
        XCTAssertEqual(try Data(contentsOf: file), Data("bytes".utf8))
        let fileJob = ShareJob(id: job.id, account: account, items: [item], caption: "", rooms: ["!one:example.com"])
        try queue.commit(fileJob)
        XCTAssertEqual(try queue.jobs(account: account).first?.items, [item])
    }
    func testOversizeAndDirectoryRefused() throws {
        let (queue, _, job) = try fixture()
        let source = queue.root.appendingPathComponent("large")
        FileManager.default.createFile(atPath: source.path, contents: nil)
        let handle = try FileHandle(forWritingTo: source)
        try handle.truncate(atOffset: UInt64(ShareQueue.maximumItemBytes + 1)); try handle.close()
        XCTAssertThrowsError(try queue.copyFile(source, jobID: job.id, kind: .video, type: nil, name: nil))
        XCTAssertThrowsError(try queue.copyFile(queue.root, jobID: job.id, kind: .file, type: nil, name: nil))
    }
    func testPathTraversalRefused() throws {
        let (queue, account, job) = try fixture()
        let invalid = ShareJob(id: job.id, account: account, items: [ShareItem(kind: .file, file: "../secret")],
                               caption: "", rooms: ["!one:example.com"])
        XCTAssertThrowsError(try queue.commit(invalid))
    }
    @MainActor
    func testSuccessfulDrainRemovesOnlyAfterAllDestinations() async throws {
        let (queue, account, job) = try fixture(); try queue.commit(job)
        var sent = [String]()
        let result = try await ShareQueueDrainer().drain(queue: queue, account: account, prepare: { _, _ in }, send: { _, delivery in
            XCTAssertEqual(try queue.jobs(account: account).first?.deliveries.filter { $0.state == .handingOff }.count, 1)
            sent.append(delivery.roomID)
        })
        XCTAssertEqual(result, .complete); XCTAssertEqual(sent.count, 2)
        XCTAssertTrue(try queue.jobs(account: account).isEmpty)
    }
    @MainActor
    func testPreparationFailureRemainsPending() async throws {
        let (queue, account, job) = try fixture(); try queue.commit(job)
        let result = try await ShareQueueDrainer().drain(queue: queue, account: account, prepare: { _, _ in
            throw ShareQueueFailure.unavailable
        }, send: { _, _ in XCTFail("Must not send") })
        XCTAssertEqual(result, .retryLater)
        XCTAssertTrue(try queue.jobs(account: account)[0].deliveries.allSatisfy { $0.state == .pending })
    }
    @MainActor
    func testUncertainSendNeverAutomaticallyReplayed() async throws {
        let (queue, account, job) = try fixture(); try queue.commit(job)
        let drainer = ShareQueueDrainer()
        let first = try await drainer.drain(queue: queue, account: account, prepare: { _, _ in }, send: { _, _ in throw ShareQueueFailure.unavailable })
        XCTAssertEqual(first, .needsReview)
        let second = try await drainer.drain(queue: queue, account: account, prepare: { _, _ in XCTFail() }, send: { _, _ in XCTFail() })
        XCTAssertEqual(second, .needsReview)
    }
    @MainActor
    func testCrashHandoffResumesOtherRecipientsWithoutReplayingAcceptedOrUncertain() async throws {
        let (queue, account, initial) = try fixture()
        let directory = try XCTUnwrap(queue.readDirectory())
        let third = ShareChat(id: "!three:example.com", name: "Three", isGroup: false, recipients: [])
        try queue.publish(ShareDirectory(account: account, chats: directory.chats + [third]))
        var job = ShareJob(id: initial.id, account: account, items: initial.items, caption: initial.caption,
                           rooms: directory.chats.map(\.id) + [third.id])
        try queue.commit(job)
        job.deliveries[0].state = .accepted
        job.deliveries[1].state = .handingOff
        try queue.save(job)
        var sent = [String]()
        let result = try await ShareQueueDrainer().drain(queue: queue, account: account,
            prepare: { _, _ in }, send: { _, target in sent.append(target.roomID) })
        XCTAssertEqual(result, .needsReview)
        XCTAssertEqual(sent, [third.id])
        XCTAssertEqual(try queue.jobs(account: account).first?.deliveries.map(\.state), [.accepted, .handingOff, .accepted])
    }
    func testMissingFileDoesNotPreventSignOutClear() throws {
        let (queue, account, initial) = try fixture()
        let source = queue.root.appendingPathComponent("input"); try Data("file".utf8).write(to: source)
        let item = try queue.copyFile(source, jobID: initial.id, kind: .file, type: nil, name: nil)
        let job = ShareJob(id: initial.id, account: account, items: [item], caption: "", rooms: ["!one:example.com"])
        try queue.commit(job)
        try FileManager.default.removeItem(at: queue.fileURL(item, jobID: job.id))
        XCTAssertEqual(try queue.jobs(account: account).count, 1)
        try queue.clear()
        XCTAssertTrue(try queue.jobs(account: account).isEmpty)
    }
    func testTextAndCaptionBounds() throws {
        let (queue, account, job) = try fixture()
        let invalid = ShareJob(id: job.id, account: account, items: [ShareItem(kind: .text, text: String(repeating: "x", count: ShareQueue.maximumTextBytes + 1))], caption: "", rooms: ["!one:example.com"])
        XCTAssertThrowsError(try queue.commit(invalid))
    }
}
