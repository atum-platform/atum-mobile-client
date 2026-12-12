@testable import AtumMobile
import AtumNativeAPI
import Foundation
import XCTest

/// Settings › Account › Public handle's model side (`spec/public-handles/v1`
/// consumer rules): a confirmed change is kept on disk before it is sent and
/// until its answer is known, resent exactly only on Retry, reads and changes
/// are ordered across editors, a replay publishes a fresh `current`, and an
/// account switch fences dispatch. Also the photo lane and the Refresh recheck.
@MainActor final class AccountHandleChangesTests: XCTestCase {
    private let account = "@person:example.test"
    private var directoryURL: URL!

    override func setUp() async throws {
        directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("AccountHandleChangesTests-" + UUID().uuidString, isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directoryURL)
    }

    /// A scripted directory. Each call is recorded in `log`; a call with a
    /// gate waits until the test opens it.
    private final class Fake {
        var log: [String] = []
        var adopted: [String?] = []
        var currentAnswers: [AliasCurrentResponse] = []
        var claimResult: Result<AgentAliasAssignment, Error>?
        var renameResult: Result<AgentAliasAssignment, Error>?
        var isCurrent = true
        var renameGate: CheckedContinuation<Void, Never>?
        var holdRename = false
        var currentGate: CheckedContinuation<Void, Never>?
        var holdCurrent = false
        var changeBrackets: [String] = []
    }

    private func directory(_ fake: Fake) -> AccountHandleDirectory {
        AccountHandleDirectory(
            current: {
                fake.log.append("current")
                if fake.holdCurrent { await withCheckedContinuation { fake.currentGate = $0 } }
                return fake.currentAnswers.isEmpty ? .none : fake.currentAnswers.removeFirst()
            },
            claim: { request in
                fake.log.append("claim \(request.handle.rawValue) \(request.requestId.rawValue)")
                return try XCTUnwrap(fake.claimResult).get()
            },
            rename: { request in
                fake.log.append("rename \(request.from.rawValue)->\(request.handle.rawValue) \(request.requestId.rawValue)")
                if fake.holdRename { await withCheckedContinuation { fake.renameGate = $0 } }
                fake.log.append("rename answered")
                return try XCTUnwrap(fake.renameResult).get()
            },
            isCurrent: { fake.isCurrent },
            adopt: { fake.adopted.append($0?.rawValue) },
            changeStarted: { fake.changeBrackets.append("start") },
            changeEnded: { fake.changeBrackets.append("end") })
    }

    private func claim(_ handle: String, _ id: String = "11111111-1111-4111-8111-111111111111") throws
        -> AccountHandleChange {
        .claim(PersonAliasClaimRequest(handle: try NativeHandle(handle), requestId: try NativeID(id)))
    }

    private func rename(_ from: String, _ to: String, _ id: String = "22222222-2222-4222-8222-222222222222") throws
        -> AccountHandleChange {
        .rename(try PersonAliasRenameRequest(handle: NativeHandle(to), from: NativeHandle(from),
                                             requestId: NativeID(id)))
    }

    private func assignment(_ handle: String, replayed: Bool = false) throws -> AgentAliasAssignment {
        AgentAliasAssignment(handle: try NativeHandle(handle),
                             principal: try NativeID("33333333-3333-4333-8333-333333333333"),
                             generation: 1, replayed: replayed)
    }

    private var lost: Error { NativeDomainClientFailure.transportUnavailable }

    private func conflict() throws -> Error {
        NativeDomainClientFailure.http(try NativeHTTPFailure(
            status: 409, headers: [:], body: Data(#"{"error":"matrix_409"}"#.utf8)))
    }

    // MARK: Kept before dispatch, replayed exactly after relaunch

    func testAConfirmedChangeIsOnDiskBeforeItIsSent() async throws {
        let changes = AccountHandleChanges(directory: directoryURL)
        let fake = Fake()
        let change = try claim("lan")
        var keptAtDispatch: AccountHandleChange?
        let store = AccountHandleChangeStore(accountID: account, directory: directoryURL)
        var base = directory(fake)
        base = AccountHandleDirectory(
            current: base.current,
            claim: { request in
                keptAtDispatch = try store.load()
                return try self.assignment(request.handle.rawValue)
            },
            rename: base.rename, isCurrent: base.isCurrent, adopt: base.adopt,
            changeStarted: base.changeStarted, changeEnded: base.changeEnded)
        let handle = try await changes.send(change, account: account, base)
        XCTAssertEqual(keptAtDispatch, change)
        XCTAssertEqual(handle?.rawValue, "lan")
        // Answered: cleared on disk and in memory.
        XCTAssertNil(try store.load())
        XCTAssertNil(changes.pending[account])
    }

    func testALostAnswerSurvivesRelaunchAndIsResentExactlyOnlyOnRetry() async throws {
        let fake = Fake()
        fake.renameResult = .failure(lost)
        let change = try rename("lan", "lan_new")
        let first = AccountHandleChanges(directory: directoryURL)
        do {
            _ = try await first.send(change, account: account, directory(fake))
            XCTFail("a lost answer must surface")
        } catch {}
        XCTAssertEqual(first.pending[account], change)

        // Relaunch: a new model reads the kept change and sends nothing.
        let relaunched = AccountHandleChanges(directory: directoryURL)
        XCTAssertTrue(relaunched.restore(account))
        XCTAssertEqual(relaunched.pending[account], change)
        XCTAssertEqual(fake.log.filter { $0.hasPrefix("rename lan") }.count, 1)

        fake.renameResult = .success(try assignment("lan_new"))
        let handle = try await relaunched.resend(account, directory(fake))
        let sent = fake.log.filter { $0.hasPrefix("rename lan") }
        XCTAssertEqual(sent, ["rename lan->lan_new 22222222-2222-4222-8222-222222222222",
                              "rename lan->lan_new 22222222-2222-4222-8222-222222222222"])
        XCTAssertEqual(handle?.rawValue, "lan_new")
        XCTAssertNil(relaunched.pending[account])
        XCTAssertNil(try AccountHandleChangeStore(accountID: account, directory: directoryURL).load())
    }

    func testUnauthenticatedRetryKeepsOriginalRenameAcrossSignIn() async throws {
        let fake = Fake()
        let change = try rename("lan", "lan_new")
        let changes = AccountHandleChanges(directory: directoryURL)
        fake.renameResult = .failure(lost)
        _ = try? await changes.send(change, account: account, directory(fake))
        fake.renameResult = .failure(NativeDomainClientFailure.http(try NativeHTTPFailure(
            status: 401, headers: [:], body: Data(#"{"error":"matrix_401"}"#.utf8))))
        _ = try? await changes.resend(account, directory(fake))
        XCTAssertEqual(changes.pending[account], change)

        let restored = AccountHandleChanges(directory: directoryURL)
        XCTAssertTrue(restored.restore(account))
        XCTAssertEqual(restored.pending[account], change)
        fake.renameResult = .success(try assignment("lan_new"))
        _ = try await restored.resend(account, directory(fake))
        let sends = fake.log.filter { $0.hasPrefix("rename lan->") }
        XCTAssertEqual(sends.count, 3)
        XCTAssertEqual(Set(sends).count, 1)
        XCTAssertNil(restored.pending[account])
    }

    func testARefusalIsAnAnswerAndClearsTheKeptChange() async throws {
        let fake = Fake()
        fake.claimResult = .failure(try conflict())
        let changes = AccountHandleChanges(directory: directoryURL)
        do {
            _ = try await changes.send(try claim("taken"), account: account, directory(fake))
            XCTFail("a refusal must surface")
        } catch {}
        XCTAssertNil(changes.pending[account])
        XCTAssertNil(try AccountHandleChangeStore(accountID: account, directory: directoryURL).load())
    }

    func testAnotherChangeWaitsForTheKeptOneAndAnUnreadableLedgerSendsNothing() async throws {
        let fake = Fake()
        fake.claimResult = .failure(lost)
        let changes = AccountHandleChanges(directory: directoryURL)
        _ = try? await changes.send(try claim("lan"), account: account, directory(fake))
        do {
            _ = try await changes.send(try claim("other", "44444444-4444-4444-8444-444444444444"),
                                       account: account, directory(fake))
            XCTFail("a second change must wait for the first one's answer")
        } catch {
            XCTAssertEqual(error as? AccountHandleChangeFailure, .anotherChangePending)
        }

        let other = "@other:example.test"
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directoryURL.appendingPathComponent(
            AccountHandleChangeStore.fileName(accountID: other)))
        let fresh = AccountHandleChanges(directory: directoryURL)
        do {
            _ = try await fresh.send(try claim("mine"), account: other, directory(fake))
            XCTFail("an unreadable ledger must send nothing")
        } catch {
            XCTAssertEqual(error as? AccountHandleChangeFailure, .storageUnavailable)
        }
        XCTAssertEqual(fake.log.filter { $0.hasPrefix("claim mine") }, [])
    }

    func testAccountDeletionForgetsTheKeptChange() async throws {
        let fake = Fake()
        fake.claimResult = .failure(lost)
        let changes = AccountHandleChanges(directory: directoryURL)
        _ = try? await changes.send(try claim("lan"), account: account, directory(fake))
        XCTAssertNotNil(changes.pending[account])
        try changes.forgetAccount(account)
        XCTAssertNil(changes.pending[account])
        XCTAssertNil(try AccountHandleChangeStore(accountID: account, directory: directoryURL).load())
        XCTAssertTrue(AccountHandleChanges(directory: directoryURL).restore(account))
    }

    // MARK: Order, replay and the account fence

    /// A read asked by a reopened editor while an earlier editor's rename is
    /// on the wire is sent only after the rename's answer, and published
    /// after it, so the old handle never returns.
    func testAReadFromAReopenedEditorWaitsForTheRenameStillOut() async throws {
        let fake = Fake()
        fake.holdRename = true
        fake.renameResult = .success(try assignment("lan_new"))
        fake.currentAnswers = [.assigned(handle: try NativeHandle("lan_new"), generation: 2)]
        let changes = AccountHandleChanges(directory: directoryURL)
        let firstEditor = Task { try await changes.send(try self.rename("lan", "lan_new"), account: account,
                                                        self.directory(fake)) }
        for _ in 0..<50 where fake.renameGate == nil { await Task.yield() }
        XCTAssertTrue(changes.sending.contains(account))
        let reopened = Task { try await changes.read(account, self.directory(fake)) }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(fake.log.contains("current"), "the read must wait for the rename")
        try XCTUnwrap(fake.renameGate).resume()
        _ = try await firstEditor.value
        let read = try await reopened.value
        XCTAssertEqual(read?.rawValue, "lan_new")
        XCTAssertEqual(Array(fake.log.suffix(2)), ["rename answered", "current"])
        XCTAssertEqual(fake.adopted, ["lan_new", "lan_new"])
        XCTAssertEqual(fake.changeBrackets, ["start", "end"])
    }

    func testAReplayedAnswerPublishesAFreshCurrentNotTheHistoricalHandle() async throws {
        let fake = Fake()
        fake.claimResult = .success(try assignment("lan", replayed: true))
        fake.currentAnswers = [.assigned(handle: try NativeHandle("lan_later"), generation: 3)]
        let changes = AccountHandleChanges(directory: directoryURL)
        let handle = try await changes.send(try claim("lan"), account: account, directory(fake))
        XCTAssertEqual(handle?.rawValue, "lan_later")
        XCTAssertEqual(fake.adopted, ["lan_later"])
        XCTAssertEqual(fake.log.last, "current")
    }

    func testASwitchedAccountSendsNothingAndKeepsTheChangeForItsAccount() async throws {
        let fake = Fake()
        fake.holdCurrent = true
        fake.renameResult = .success(try assignment("lan_new"))
        fake.currentAnswers = [.assigned(handle: try NativeHandle("lan"), generation: 1)]
        let changes = AccountHandleChanges(directory: directoryURL)
        // A read is ahead in the lane; the confirmed change is kept and queued
        // behind it; then the account switches.
        let reading = Task { try await changes.read(account, self.directory(fake)) }
        for _ in 0..<50 where fake.currentGate == nil { await Task.yield() }
        let change = try rename("lan", "lan_new")
        let sending = Task { try await changes.send(change, account: account, self.directory(fake)) }
        for _ in 0..<50 where changes.pending[account] == nil { await Task.yield() }
        XCTAssertEqual(changes.pending[account], change)
        fake.isCurrent = false
        try XCTUnwrap(fake.currentGate).resume()
        do {
            _ = try await reading.value
            XCTFail("the read for the old account must not publish")
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .cancelled)
        }
        do {
            _ = try await sending.value
            XCTFail("the change must stop at dispatch")
        } catch {
            XCTAssertEqual(error as? NativeDomainClientFailure, .cancelled)
        }
        XCTAssertFalse(fake.log.contains { $0.hasPrefix("rename lan") })
        XCTAssertEqual(fake.adopted, [])
        XCTAssertEqual(fake.changeBrackets, [])
        // Still owed to that account: kept on disk for its next sign-in.
        XCTAssertEqual(try AccountHandleChangeStore(accountID: account, directory: directoryURL).load(), change)
    }

    func testAKeptChangeTheDirectoryAlreadyShowsIsCleared() async throws {
        let fake = Fake()
        fake.claimResult = .failure(lost)
        let changes = AccountHandleChanges(directory: directoryURL)
        _ = try? await changes.send(try claim("lan"), account: account, directory(fake))
        fake.currentAnswers = [.assigned(handle: try NativeHandle("lan"), generation: 1)]
        _ = try await changes.read(account, directory(fake))
        XCTAssertNil(changes.pending[account])
        XCTAssertNil(try AccountHandleChangeStore(accountID: account, directory: directoryURL).load())
    }

    // MARK: Photo lane and Refresh

    /// An upload that started first and answers late finishes before a later
    /// removal starts, so the removal is what stays.
    func testAnEarlierPhotoUploadCannotUndoALaterRemoval() async throws {
        let lane = AccountWriteLane()
        var profile: String? = "old"
        var log: [String] = []
        var uploadGate: CheckedContinuation<Void, Never>?
        let upload = Task {
            try await lane.run(self.account) { () async -> String in
                log.append("upload started")
                await withCheckedContinuation { uploadGate = $0 }
                profile = "uploaded"
                log.append("upload done")
                return "upload"
            }
        }
        for _ in 0..<50 where uploadGate == nil { await Task.yield() }
        let removal = Task {
            try await lane.run(self.account) { () async -> String in
                log.append("removal started")
                profile = nil
                return "removal"
            }
        }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(log, ["upload started"])
        try XCTUnwrap(uploadGate).resume()
        _ = try await upload.value
        _ = try await removal.value
        XCTAssertEqual(log, ["upload started", "upload done", "removal started"])
        XCTAssertNil(profile)
    }

    func testRefreshAfterAFailedCheckAsksAboutTheSameHandleAgain() {
        XCTAssertTrue(AccountHandleRefresh.rechecks(editing: true, typed: "lan", checkedHandle: "lan",
                                                    checkFailed: true))
        XCTAssertFalse(AccountHandleRefresh.rechecks(editing: true, typed: "lan", checkedHandle: "lan",
                                                     checkFailed: false))
        XCTAssertFalse(AccountHandleRefresh.rechecks(editing: true, typed: "lan2", checkedHandle: "lan",
                                                     checkFailed: true))
        XCTAssertFalse(AccountHandleRefresh.rechecks(editing: false, typed: "lan", checkedHandle: "lan",
                                                     checkFailed: true))
    }
}
