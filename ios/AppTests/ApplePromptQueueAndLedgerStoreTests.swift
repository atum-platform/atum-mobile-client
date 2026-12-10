import AtumChat
import Foundation
import XCTest
@testable import AtumMobile

/// REQ-APPLE-INTEGRATIONS-01 Wave 3 (S4m-Bridge): the prompt queue S4u
/// consumes, the file-protected write-ledger store and the persisted sources
/// state.
@MainActor
final class ApplePromptQueueAndLedgerStoreTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ApplePromptQueueAndLedgerStoreTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Prompt queue

    private func queue(deadline: Duration = .seconds(3_600)) -> ApplePromptQueue {
        ApplePromptQueue(deadline: deadline)
    }

    private func confirm(_ owner: String = "$turn1") -> ApplePrompt {
        .confirm(id: UUID(), ownerEventID: owner,
                 preview: AppleWritePreview(operation: .createReminder, destinationName: "Reminders",
                                            reason: .destinationUnverifiedOrShared, title: "Buy milk"))
    }

    private func consent(_ owner: String = "$turn1") -> ApplePrompt {
        .consent(id: UUID(), ownerEventID: owner, source: .calendar, requiresAIConsentFirst: false)
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    func testDefaultDeadlineIsNinetySeconds() {
        XCTAssertEqual(ApplePromptQueue.deadline, .seconds(90))
    }

    func testFIFOShowsOnePromptAtATime() async {
        let prompts = queue()
        let first = confirm(), second = consent()
        let firstTask = Task { await prompts.enqueue(first) }
        let secondTask = Task { await prompts.enqueue(second) }
        await settle()
        XCTAssertEqual(prompts.active?.id, first.id)
        XCTAssertEqual(prompts.queued.map(\.id), [second.id])
        prompts.resolve(id: first.id, outcome: .confirmed)
        let firstOutcome = await firstTask.value
        XCTAssertEqual(firstOutcome, .confirmed)
        XCTAssertEqual(prompts.active?.id, second.id)
        XCTAssertTrue(prompts.queued.isEmpty)
        prompts.resolve(id: second.id, outcome: .allowed)
        let secondOutcome = await secondTask.value
        XCTAssertEqual(secondOutcome, .allowed)
        XCTAssertNil(prompts.active)
        XCTAssertFalse(prompts.hasPrompts)
    }

    func testDeadlineTimesThePromptOut() async {
        let prompts = queue(deadline: .milliseconds(20))
        let outcome = await prompts.enqueue(confirm())
        XCTAssertEqual(outcome, .timedOut)
        XCTAssertNil(prompts.active)
    }

    func testResolvingAnUnknownOrFinishedPromptIsANoOp() async {
        let prompts = queue()
        let prompt = confirm()
        let task = Task { await prompts.enqueue(prompt) }
        await settle()
        prompts.resolve(id: prompt.id, outcome: .confirmed)
        prompts.resolve(id: prompt.id, outcome: .dismissed)
        prompts.resolve(id: UUID(), outcome: .dismissed)
        let outcome = await task.value
        XCTAssertEqual(outcome, .confirmed)
    }

    func testCancelForOwnerEventEndsOnlyThatTurnAndRefusesItsLaterPrompts() async {
        let prompts = queue()
        let mine = confirm("$turn1"), other = confirm("$turn2")
        let mineTask = Task { await prompts.enqueue(mine) }
        let otherTask = Task { await prompts.enqueue(other) }
        await settle()
        prompts.cancelForOwnerEvent("$turn1")
        let mineOutcome = await mineTask.value
        XCTAssertEqual(mineOutcome, .cancelled)
        XCTAssertEqual(prompts.active?.id, other.id)
        let late = await prompts.enqueue(confirm("$turn1"))
        XCTAssertEqual(late, .cancelled)
        XCTAssertTrue(prompts.isOwnerEventCancelled("$turn1"))
        prompts.resolve(id: other.id, outcome: .confirmed)
        let otherOutcome = await otherTask.value
        XCTAssertEqual(otherOutcome, .confirmed)
    }

    func testBackgroundCancelsEveryPrompt() async {
        let prompts = queue()
        let tasks = [confirm(), consent()].map { prompt in Task { await prompts.enqueue(prompt) } }
        await settle()
        prompts.cancelAllForBackground()
        for task in tasks {
            let outcome = await task.value
            XCTAssertEqual(outcome, .cancelled)
        }
        XCTAssertFalse(prompts.hasPrompts)
    }

    func testSignOutCancelsEverythingAndForgetsStoppedTurns() async {
        let prompts = queue()
        prompts.cancelForOwnerEvent("$turn1")
        let task = Task { await prompts.enqueue(confirm("$turn2")) }
        await settle()
        prompts.cancelAllForSignOut()
        let outcome = await task.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertFalse(prompts.isOwnerEventCancelled("$turn1"))
    }

    func testCancellingTheWaitingTaskCancelsItsPrompt() async {
        let prompts = queue()
        let task = Task { await prompts.enqueue(confirm()) }
        await settle()
        task.cancel()
        let outcome = await task.value
        XCTAssertEqual(outcome, .cancelled)
        await settle()
        XCTAssertNil(prompts.active)
    }

    // MARK: Ledger store

    private static func request(effectID: String = "e1", owner: String = "$turn1") -> AppleDeviceRequest {
        AppleDeviceRequest(id: "r-\(effectID)", effectID: effectID,
                           args: .remindersCreate(.init(title: "Buy milk", externalContentReadInTurn: false)),
                           roomID: "!room:atum.test", ownerEventID: owner, nonce: "n", expiresAtMillis: 1)
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testBeginPersistsPendingAndARelaunchRecoversItAsOutcomeUnknown() throws {
        let store = try AppleWriteLedgerStore(accountID: "@owner:atum.test", installGeneration: "g1", directory: directory)
        XCTAssertEqual(try store.begin(Self.request(), turnExpiresAt: now + 600, now: now), .proceed)
        // The process is killed before `finish`.
        let relaunched = try AppleWriteLedgerStore(accountID: "@owner:atum.test", installGeneration: "g1",
                                                   directory: directory)
        XCTAssertEqual(relaunched.recoveredInFlight, 1)
        XCTAssertEqual(relaunched.ledger.record(effectID: "e1")?.state, .outcomeUnknown)
        XCTAssertEqual(try relaunched.begin(Self.request(), turnExpiresAt: now + 600, now: now), .outcomeUnknown)
        // The recovery itself was persisted at once.
        let third = try AppleWriteLedgerStore(accountID: "@owner:atum.test", installGeneration: "g1", directory: directory)
        XCTAssertEqual(third.recoveredInFlight, 0)
        XCTAssertEqual(third.ledger.record(effectID: "e1")?.state, .outcomeUnknown)
    }

    func testDoneOutcomeSurvivesARelaunchAndReplays() throws {
        let store = try AppleWriteLedgerStore(accountID: "@owner:atum.test", installGeneration: "g1", directory: directory)
        _ = try store.begin(Self.request(), turnExpiresAt: now + 600, now: now)
        let outcome = AppleWriteOutcome(status: .ok, result: .object(["id": .string("rem-1")]))
        try store.finish(effectID: "e1", outcome: outcome, now: now)
        let relaunched = try AppleWriteLedgerStore(accountID: "@owner:atum.test", installGeneration: "g1",
                                                   directory: directory)
        XCTAssertEqual(try relaunched.begin(Self.request(), turnExpiresAt: now + 600, now: now), .replay(outcome))
    }

    func testLedgerIsScopedByAccountAndInstallGeneration() throws {
        let store = try AppleWriteLedgerStore(accountID: "@owner:atum.test", installGeneration: "g1", directory: directory)
        _ = try store.begin(Self.request(), turnExpiresAt: now + 600, now: now)
        let otherGeneration = try AppleWriteLedgerStore(accountID: "@owner:atum.test", installGeneration: "g2",
                                                        directory: directory)
        let otherAccount = try AppleWriteLedgerStore(accountID: "@other:atum.test", installGeneration: "g1",
                                                     directory: directory)
        XCTAssertNil(otherGeneration.ledger.record(effectID: "e1"))
        XCTAssertNil(otherAccount.ledger.record(effectID: "e1"))
        XCTAssertNotEqual(store.file, otherGeneration.file)
        XCTAssertFalse(store.file.path.contains("owner"), "no identifier in the path")
    }

    func testAForeignOrCorruptFileRefusesToOpenRatherThanForget() throws {
        let store = try AppleWriteLedgerStore(accountID: "@owner:atum.test", installGeneration: "g1", directory: directory)
        try Data("not json".utf8).write(to: store.file)
        XCTAssertThrowsError(try AppleWriteLedgerStore(accountID: "@owner:atum.test", installGeneration: "g1",
                                                       directory: directory)) {
            XCTAssertEqual($0 as? AppleWriteLedgerStoreError, .unreadable)
        }
    }

    func testFileIsExcludedFromBackup() throws {
        let store = try AppleWriteLedgerStore(accountID: "@owner:atum.test", installGeneration: "g1", directory: directory)
        let values = try store.file.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    func testSignOutPurgeDeletesTheAccountFolderAndAnInFlightWriteNeverRecreatesIt() throws {
        let store = try AppleWriteLedgerStore(accountID: "@owner:atum.test", installGeneration: "g1", directory: directory)
        _ = try store.begin(Self.request(), turnExpiresAt: now + 600, now: now)
        try store.purge()
        try AppleWriteLedgerStore.purge(accountID: "@owner:atum.test", directory: directory)
        let folder = AppleWriteLedgerStore.folder(accountID: "@owner:atum.test", directory: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        try store.finish(effectID: "e1", outcome: AppleWriteOutcome(status: .ok), now: now)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.file.path))
        let fresh = try AppleWriteLedgerStore(accountID: "@owner:atum.test", installGeneration: "g1", directory: directory)
        XCTAssertTrue(fresh.ledger.records.isEmpty)
    }

    // MARK: Sources state

    func testSwitchesPersistPerAccountAndDeviceAndPurgeResetsThem() async throws {
        let service = FakeAppleSourcesService()
        service.auth[.reminders] = .fullAccess
        let state = AppleSourcesState(service: service, directory: directory, isFeatureEnabled: true)
        XCTAssertEqual(state.state(for: .reminders), .off)
        state.bind(accountID: "@owner:atum.test", deviceID: "PHONE")
        await state.setSwitch(.reminders, on: true)
        await state.setSwitch(.calendar, on: true)
        XCTAssertEqual(state.state(for: .reminders), .on)
        XCTAssertEqual(state.state(for: .calendar), .needsPermission)
        XCTAssertEqual(service.requestAccessCalls, [.calendar], "turning a row on asks iOS only when it has not asked")

        let reopened = AppleSourcesState(service: service, directory: directory, isFeatureEnabled: true)
        reopened.bind(accountID: "@owner:atum.test", deviceID: "PHONE")
        XCTAssertEqual(reopened.state(for: .reminders), .on)
        let otherDevice = AppleSourcesState(service: service, directory: directory, isFeatureEnabled: true)
        otherDevice.bind(accountID: "@owner:atum.test", deviceID: "OTHER")
        XCTAssertEqual(otherDevice.state(for: .reminders), .off)

        reopened.purge()
        XCTAssertFalse(reopened.isBound)
        XCTAssertEqual(reopened.state(for: .reminders), .off)
        let afterPurge = AppleSourcesState(service: service, directory: directory, isFeatureEnabled: true)
        afterPurge.bind(accountID: "@owner:atum.test", deviceID: "PHONE")
        XCTAssertEqual(afterPurge.state(for: .reminders), .off)
    }

    func testNotNowSuppressesThirtyDaysAndTheOriginHintStaysEmptyWithoutConsent() async {
        let service = FakeAppleSourcesService()
        service.auth[.calendar] = .fullAccess
        let clock = AppleDeviceBridgeTests.Knobs()
        let state = AppleSourcesState(service: service, directory: directory, isFeatureEnabled: true, now: { clock.now })
        state.bind(accountID: "@owner:atum.test", deviceID: "PHONE")
        state.recordNotNow(source: .contacts)
        XCTAssertTrue(state.isSuppressed(.contacts))
        clock.now += AppleSourcesPolicy.notNowSuppression
        XCTAssertFalse(state.isSuppressed(.contacts))
        await state.setSwitch(.calendar, on: true)
        XCTAssertEqual(state.originHintSources(aiConsentGranted: false), [])
        XCTAssertEqual(state.originHintSources(aiConsentGranted: true), [.calendar])
    }

    func testUnboundStateIgnoresActions() async {
        let state = AppleSourcesState(service: FakeAppleSourcesService(), directory: directory, isFeatureEnabled: true)
        let result = await state.setSwitch(.calendar, on: true)
        XCTAssertEqual(result, .off)
        state.recordNotNow(source: .calendar)
        XCTAssertFalse(state.isSuppressed(.calendar))
        XCTAssertNil(state.originHint(roomID: "!r:x", eventID: "$e", nonce: "n", aiConsentGranted: true, foreground: true))
    }
}
