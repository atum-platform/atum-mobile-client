import AtumNativeAPI
import CryptoKit
import Foundation
import Observation

/// One confirmed claim or rename of the person's own public handle
/// (`spec/public-handles/v1`). Its request ID and body are fixed when the
/// person confirms; a lost answer is resent exactly as it was, so the
/// platform replays it instead of changing the handle twice.
enum AccountHandleChange: Equatable, Sendable {
    case claim(PersonAliasClaimRequest)
    case rename(PersonAliasRenameRequest)

    var handle: NativeHandle {
        switch self {
        case let .claim(request): request.handle
        case let .rename(request): request.handle
        }
    }

    var requestID: NativeID {
        switch self {
        case let .claim(request): request.requestId
        case let .rename(request): request.requestId
        }
    }

    var isRename: Bool { if case .rename = self { true } else { false } }
}

/// Runs work for one key strictly one after another, whoever asks and
/// whenever: a second editor, a reopened sheet or a later tap queues behind
/// what is already running. Work is never cancelled by its caller going
/// away; a write that has started finishes and its successor sees its result.
@MainActor final class AccountWriteLane {
    private var tails: [String: Task<Void, Never>] = [:]

    func run<T: Sendable>(_ key: String, _ body: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = tails[key]
        let task = Task { @MainActor () async throws -> T in
            await previous?.value
            return try await body()
        }
        tails[key] = Task { _ = await task.result }
        return try await task.value
    }
}

/// The confirmed change still waiting for its answer, one per account. It
/// follows `LiveListingHireStore`: one atomic, protected file per account,
/// named by the full SHA-256 of the Matrix ID, holding only the handle(s)
/// and the request UUID (no token, no display name). A missing file is
/// empty; an unreadable one throws, and the caller then sends nothing.
/// Reading never creates a file. Sign-out keeps it (the answer is still
/// owed to the same account); account deletion removes it.
struct AccountHandleChangeStore {
    private struct Record: Codable, Equatable {
        let kind: String
        let handle: String
        let from: String?
        let requestId: String
    }

    private let file: URL

    init(accountID: String, directory: URL = Self.defaultDirectory) {
        file = directory.appendingPathComponent(Self.fileName(accountID: accountID))
    }

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HandleChanges", isDirectory: true)
    }

    static func fileName(accountID: String) -> String {
        SHA256.hash(data: Data(accountID.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    func load() throws -> AccountHandleChange? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let data = try Data(contentsOf: file)
        guard data.count <= 4_096 else { throw ContractViolation.invalidValue }
        let record = try JSONDecoder().decode(Record.self, from: data)
        let handle = try NativeHandle(record.handle)
        let requestID = try NativeID(record.requestId)
        switch (record.kind, record.from) {
        case ("claim", nil):
            return .claim(PersonAliasClaimRequest(handle: handle, requestId: requestID))
        case let ("rename", from?):
            return .rename(try PersonAliasRenameRequest(handle: handle, from: NativeHandle(from),
                                                        requestId: requestID))
        default:
            throw ContractViolation.invalidValue
        }
    }

    func save(_ change: AccountHandleChange) throws {
        let record: Record
        switch change {
        case let .claim(request):
            record = Record(kind: "claim", handle: request.handle.rawValue, from: nil,
                            requestId: request.requestId.rawValue)
        case let .rename(request):
            record = Record(kind: "rename", handle: request.handle.rawValue, from: request.from.rawValue,
                            requestId: request.requestId.rawValue)
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(record)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }

    /// Clears only the change it observed, so a late answer for an older
    /// request never erases a newer one.
    func clear(requestID: NativeID) throws {
        guard (try? load())?.requestID == requestID else { return }
        try delete()
    }

    func delete() throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.removeItem(at: file)
    }
}

/// Why a handle change was not sent at all.
enum AccountHandleChangeFailure: Error, Equatable {
    /// The account's change ledger could not be read or written, so the
    /// change could not be kept until its answer: nothing was sent.
    case storageUnavailable
    /// Another confirmed change for this account still waits for its answer.
    case anotherChangePending
}

/// The bound directory calls for one account and session, and how their
/// answers reach the rest of the app.
struct AccountHandleDirectory {
    let current: @MainActor () async throws -> AliasCurrentResponse
    let claim: @MainActor (PersonAliasClaimRequest) async throws -> AgentAliasAssignment
    let rename: @MainActor (PersonAliasRenameRequest) async throws -> AgentAliasAssignment
    /// Still the account and session these calls were bound to.
    let isCurrent: @MainActor () -> Bool
    /// Publishes the person's own handle (the verified-handle cache).
    let adopt: @MainActor (NativeHandle?) -> Void
    /// Brackets a sent change, so background own reads hold off meanwhile.
    let changeStarted: @MainActor () -> Void
    let changeEnded: @MainActor () -> Void
}

/// Settings › Account › Public handle's model side, owned by `LiveAppModel`
/// so it outlives any one editor. Per account it:
///
/// - orders every `current` read and every claim/rename on one lane, so an
///   answer is published in the order the calls were made, across editors
///   and reopened sheets;
/// - keeps a confirmed change on disk before it is sent and until its answer
///   is known, and resends exactly that change (same UUID and body) only when
///   the person presses Retry, never by itself;
/// - after a replayed answer (`replayed: true`), reads `current` again and
///   publishes that, never the historical answer.
@MainActor @Observable final class AccountHandleChanges {
    private(set) var pending: [String: AccountHandleChange] = [:]
    private(set) var unreadable: Set<String> = []
    private(set) var sending: Set<String> = []
    @ObservationIgnored private var restored: Set<String> = []
    @ObservationIgnored private let lane = AccountWriteLane()
    @ObservationIgnored private let directory: URL

    init(directory: URL = AccountHandleChangeStore.defaultDirectory) {
        self.directory = directory
    }

    private func store(_ account: String) -> AccountHandleChangeStore {
        AccountHandleChangeStore(accountID: account, directory: directory)
    }

    /// Reads the account's kept change once (read only; never writes).
    /// False when the ledger is unreadable: no new change may then be sent.
    @discardableResult
    func restore(_ account: String) -> Bool {
        guard !restored.contains(account) else { return !unreadable.contains(account) }
        restored.insert(account)
        do {
            pending[account] = try store(account).load()
            unreadable.remove(account)
            return true
        } catch {
            unreadable.insert(account)
            return false
        }
    }

    /// The strict `current` read, ordered after every earlier change. A
    /// change it shows already made needs no resend and is cleared.
    func read(_ account: String, _ directory: AccountHandleDirectory) async throws -> NativeHandle? {
        try await lane.run(account) { [weak self] in
            let answer = try await directory.current()
            guard directory.isCurrent() else { throw NativeDomainClientFailure.cancelled }
            let handle: NativeHandle? = switch answer {
            case .none: nil
            case let .assigned(handle, _): handle
            }
            directory.adopt(handle)
            if let self, let kept = self.pending[account], kept.handle == handle {
                self.forgetAnswered(kept, account: account)
            }
            return handle
        }
    }

    /// Keeps `change` on disk, then sends it after every earlier call for
    /// the account. Answers the handle the account holds afterwards.
    func send(_ change: AccountHandleChange, account: String,
              _ directory: AccountHandleDirectory) async throws -> NativeHandle? {
        guard restore(account) else { throw AccountHandleChangeFailure.storageUnavailable }
        if let kept = pending[account], kept != change { throw AccountHandleChangeFailure.anotherChangePending }
        guard directory.isCurrent() else { throw NativeDomainClientFailure.cancelled }
        do { try store(account).save(change) } catch { throw AccountHandleChangeFailure.storageUnavailable }
        pending[account] = change
        return try await dispatch(change, account: account, directory)
    }

    /// Retry: resends the kept change exactly as it was.
    func resend(_ account: String, _ directory: AccountHandleDirectory) async throws -> NativeHandle? {
        guard restore(account) else { throw AccountHandleChangeFailure.storageUnavailable }
        guard let kept = pending[account] else { throw NativeDomainClientFailure.cancelled }
        return try await dispatch(kept, account: account, directory)
    }

    /// Account deletion: the account and its handle are gone, so no answer
    /// is owed any more.
    func forgetAccount(_ account: String) throws {
        pending[account] = nil
        unreadable.remove(account)
        restored.remove(account)
        try store(account).delete()
    }

    private func dispatch(_ change: AccountHandleChange, account: String,
                          _ directory: AccountHandleDirectory) async throws -> NativeHandle? {
        try await lane.run(account) { [weak self] in
            // Fenced at dispatch: a change for an account that is no longer
            // signed in here stays kept for it, unsent.
            guard let self, directory.isCurrent(), self.pending[account] == change else {
                throw NativeDomainClientFailure.cancelled
            }
            self.sending.insert(account)
            directory.changeStarted()
            defer {
                directory.changeEnded()
                self.sending.remove(account)
            }
            let assignment: AgentAliasAssignment
            do {
                switch change {
                case let .claim(request): assignment = try await directory.claim(request)
                case let .rename(request): assignment = try await directory.rename(request)
                }
            } catch {
                // Authentication can fail before the directory checks the original request.
                if !AccountHandleNotice.leavesChangeUnanswered(error) {
                    self.forgetAnswered(change, account: account)
                }
                throw error
            }
            self.forgetAnswered(change, account: account)
            guard directory.isCurrent() else { throw NativeDomainClientFailure.cancelled }
            guard assignment.replayed else {
                directory.adopt(assignment.handle)
                return assignment.handle
            }
            // A replay answers what the change did back then; the handle may
            // have moved since. Publish what the directory holds now.
            let now = try await directory.current()
            guard directory.isCurrent() else { throw NativeDomainClientFailure.cancelled }
            let handle: NativeHandle? = switch now {
            case .none: nil
            case let .assigned(handle, _): handle
            }
            directory.adopt(handle)
            return handle
        }
    }

    /// Drops a change whose answer is known, on disk first. If the file
    /// cannot be cleared the change stays kept and is offered again; a resend
    /// then only replays the same answer.
    private func forgetAnswered(_ change: AccountHandleChange, account: String) {
        do {
            try store(account).clear(requestID: change.requestID)
            if pending[account] == change { pending[account] = nil }
        } catch {
            unreadable.insert(account)
        }
    }
}

/// Refresh in the handle editor after the advisory check for the typed
/// handle failed: the check is asked again for that same handle. Its task is
/// keyed by the typed text, which Refresh does not change, so without this
/// the failed answer would stay and Save would stay off.
enum AccountHandleRefresh {
    static func rechecks(editing: Bool, typed: String, checkedHandle: String?, checkFailed: Bool) -> Bool {
        editing && !typed.isEmpty && checkFailed && checkedHandle == typed
    }
}

/// What the person's handle editor says after a directory call failed, as a
/// `shared.matrix-alias-copy.copy.<key>`, or the day a rename cooldown ends.
enum AccountHandleNotice: Equatable {
    case copy(String)
    case tooSoon(Date)

    /// A rename's `alias_rename_too_soon` names the day (now plus
    /// `Retry-After`); a spent check budget is "limit"; claims not open yet
    /// is "closed", never a permission problem. A person has no assistant to
    /// lose, so a 404 (a Shell without the route) reads as "failed".
    static func after(_ error: Error, renaming: Bool, now: Date) -> AccountHandleNotice {
        if case .cancelled? = error as? NativeDomainClientFailure { return .copy("cancelled") }
        if renaming, let wait = AgentAliasRefusal.renameWait(error), wait > 0 {
            return .tooSoon(now.addingTimeInterval(TimeInterval(wait)))
        }
        switch AgentAliasRefusal.from(error) {
        case .limit: return .copy("limit")
        case .invalid: return .copy("invalid")
        case .authentication: return .copy("authentication")
        case .denied: return .copy("denied")
        case .closed: return .copy("closed")
        case .conflict: return .copy("conflict")
        case .missing, .unavailable: return .copy("failed")
        }
    }

    /// Whether a sent claim or rename has no known answer, so it must be
    /// kept and resent exactly as it was (same request ID and body) for the
    /// platform to replay. Authentication failures leave prior attempts unresolved.
    static func leavesChangeUnanswered(_ error: Error) -> Bool {
        if case .cancelled? = error as? NativeDomainClientFailure { return true }
        switch AgentAliasRefusal.from(error) {
        case .authentication, .unavailable: return true
        default: return false
        }
    }

    /// How long a spent check budget pauses further checks: the platform's
    /// `Retry-After`, else a minute. Nil when the check was not rate limited.
    static func checkPause(after error: Error) -> TimeInterval? {
        guard case let .limit(seconds) = AgentAliasRefusal.from(error) else { return nil }
        return TimeInterval(max(seconds ?? 60, 1))
    }
}
