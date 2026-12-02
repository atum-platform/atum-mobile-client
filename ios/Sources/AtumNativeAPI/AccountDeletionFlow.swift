import Foundation

// REL-DEL: the in-app account deletion flow (atum.account-deletion/1 with its
// D1 native profile). `AccountDeletion.swift` keeps the strict contract-pack
// decoders the conformance tests pin. The live flow reads the same messages
// through the tolerant readers below: an unknown field, category or blocker
// never fails the screen, and nothing here can block sign-in or chat. A reply
// the flow can't read is "unavailable" (the email path) for the status read,
// and "unconfirmed" (replay the same body) for the request.

/// One HTTP answer from the deletion routes: status and bounded body only.
public struct AccountDeletionHTTPReply: Sendable, Equatable {
    public let status: Int
    public let body: Data
    public init(status: Int, body: Data) { self.status = status; self.body = body }
}

public enum AccountDeletionBlocker: String, Sendable, Equatable, CaseIterable {
    case companyOwnerWithMembers = "company_owner_with_members"
    case sellerPayoutPending = "seller_payout_pending"
    case purchaseReconciliationPending = "purchase_reconciliation_pending"
    /// A code this build doesn't know: shown with the generic blocked title.
    case other
}

/// What the status read tells the person before they confirm.
public struct AccountDeletionOverview: Sendable, Equatable {
    public enum State: String, Sendable, Equatable { case none, blocked, inProgress = "in_progress", completed }
    public let state: State
    public let blockers: [AccountDeletionBlocker]
    /// The first `https` action link a blocker carries (e.g. company settings).
    public let blockerActionURL: URL?
    /// Whole Protons left in the balance (the server's micro-Protons, floored).
    /// Nil when the server sent no balance. Only the total is ever shown.
    public let availableProtons: Int64?
    public let refundEligible: Bool
    /// The one-use, ten-minute reauthentication nonce (never logged or shown).
    let reauthNonce: String

    public init(state: State, blockers: [AccountDeletionBlocker], blockerActionURL: URL? = nil,
                availableProtons: Int64?, refundEligible: Bool, reauthNonce: String) {
        self.state = state; self.blockers = blockers; self.blockerActionURL = blockerActionURL
        self.availableProtons = availableProtons; self.refundEligible = refundEligible
        self.reauthNonce = reauthNonce
    }
}

/// The signed-out receipt: everything needed to read progress after every
/// session has ended (contract §3.4). Kept in the Keychain, never in logs.
public struct AccountDeletionReceipt: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let requestID: String
    let statusToken: String
    /// Milliseconds since 1970: the server's `completesBy` (at most 30 days).
    public let completesBy: Int64

    public init?(requestID: String, statusToken: String, completesBy: Int64) {
        guard AccountDeletionWire.isRequestID(requestID), AccountDeletionWire.isToken256(statusToken),
              completesBy >= 0 else { return nil }
        self.requestID = requestID; self.statusToken = statusToken; self.completesBy = completesBy
    }
    public var completesByDate: Date { Date(timeIntervalSince1970: TimeInterval(completesBy) / 1000) }
    public var description: String { "AccountDeletionReceipt(<status token withheld>)" }
    public var debugDescription: String { description }
}

/// The public progress read (contract §3.5).
public struct AccountDeletionProgressSnapshot: Sendable, Equatable {
    public enum State: Sendable, Equatable { case inProgress, completed }
    public let state: State
    public let completesBy: Int64?
    /// Systems done out of all systems listed; for a quiet "3 of 10" if wanted.
    public let stepsDone: Int, stepsTotal: Int
}

/// Why a request didn't go through, as the person needs to know it.
public enum AccountDeletionRefusal: Sendable, Equatable {
    /// The server refused before accepting (4xx): nothing changed.
    case failed
    /// The fresh sign-in or its nonce was refused (expired, used, too old).
    case reauthRequired
    /// The fresh sign-in reached another account.
    case wrongAccount
    /// A blocker appeared between the status read and the request.
    case blocked([AccountDeletionBlocker])
    /// The account already has a request (another device or attempt).
    case alreadyRequested
    case rateLimited
}

/// Tolerant readers for the live flow.
public enum AccountDeletionWire {
    static func isToken256(_ value: String) -> Bool {
        value.utf8.count == 43 && value.range(of: "\\A[A-Za-z0-9_-]{43}\\z", options: .regularExpression) != nil
    }
    static func isRequestID(_ value: String) -> Bool {
        value.range(of: "\\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\\z",
                    options: .regularExpression) != nil
    }
    private static func object(_ data: Data) -> [String: Any]? {
        guard data.count <= 262_144 else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
    private static func integer(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double >= 0, double <= 9_007_199_254_740_991, double.rounded() == double else { return nil }
        return number.int64Value
    }

    /// `GET /api/matrix/v1/account/deletion` (200). Nil only when the answer
    /// has no usable state or nonce; every other field is optional.
    public static func overview(_ data: Data) -> AccountDeletionOverview? {
        guard let root = object(data), let raw = root["state"] as? String,
              let state = AccountDeletionOverview.State(rawValue: raw) else { return nil }
        // The nonce is required to go further; a completed or in-progress
        // account still reads without one.
        let nonce = (root["reauthNonce"] as? String).flatMap { isToken256($0) ? $0 : nil }
        guard nonce != nil || state == .inProgress || state == .completed else { return nil }
        var blockers: [AccountDeletionBlocker] = []
        var action: URL?
        for entry in (root["blockers"] as? [Any]) ?? [] {
            // The status carries `{code, actionUrl?}`; the 409 body carries bare codes.
            let code = (entry as? [String: Any])?["code"] as? String ?? entry as? String
            let blocker = code.flatMap(AccountDeletionBlocker.init(rawValue:)) ?? .other
            if !blockers.contains(blocker) { blockers.append(blocker) }
            if action == nil, let link = (entry as? [String: Any])?["actionUrl"] as? String,
               let url = URL(string: link), url.scheme == "https", url.host?.isEmpty == false,
               url.user == nil, url.password == nil {
                action = url
            }
        }
        let disclosure = root["disclosure"] as? [String: Any]
        let protons = disclosure?["protons"] as? [String: Any]
        let micro = integer(protons?["availableMicroProtons"])
        return AccountDeletionOverview(
            state: state == .none && !blockers.isEmpty ? .blocked : state,
            blockers: blockers, blockerActionURL: action,
            availableProtons: micro.map { $0 / 1_000_000 },
            refundEligible: (protons?["refundEligible"] as? Bool) == true,
            reauthNonce: nonce ?? "")
    }

    /// The `202` body. Nil when it can't be kept as a receipt; the caller then
    /// replays the same body, which returns the same request with a new token.
    public static func receipt(_ data: Data) -> AccountDeletionReceipt? {
        guard let root = object(data), let id = root["requestId"] as? String,
              let token = root["statusToken"] as? String, let completesBy = integer(root["completesBy"]) else { return nil }
        if let state = root["state"] as? String, state != "in_progress" { return nil }
        return AccountDeletionReceipt(requestID: id, statusToken: token, completesBy: completesBy)
    }

    /// The public progress body. Nil when unreadable.
    public static func progress(_ data: Data) -> AccountDeletionProgressSnapshot? {
        guard let root = object(data), let raw = root["state"] as? String else { return nil }
        let steps = (root["steps"] as? [[String: Any]]) ?? []
        let done = steps.filter { ($0["state"] as? String) == "done" }.count
        switch raw {
        case "completed":
            return AccountDeletionProgressSnapshot(state: .completed, completesBy: integer(root["completesBy"]),
                                                   stepsDone: max(done, steps.count), stepsTotal: steps.count)
        case "in_progress":
            return AccountDeletionProgressSnapshot(state: .inProgress, completesBy: integer(root["completesBy"]),
                                                   stepsDone: done, stepsTotal: steps.count)
        default: return nil
        }
    }

    /// Maps a non-202 request answer. Nil means "ambiguous": the request may
    /// have been accepted, so the caller offers to replay the same body.
    /// Only a refusal the server confirmed before accepting says nothing
    /// changed (desktop `mobile-copy.ts` note on deletionFailed).
    public static func refusal(_ reply: AccountDeletionHTTPReply) -> AccountDeletionRefusal? {
        let details = object(reply.body)?["details"] as? [String: Any]
        let reason = details?["reason"] as? String
        switch reply.status {
        case 400: return .failed
        case 401: return reason == "reauth_required" ? .reauthRequired : .failed
        case 403: return reason == "reauth_subject_mismatch" ? .wrongAccount : .failed
        case 409:
            switch reason {
            case "deletion_blocked":
                let codes = (details?["blockers"] as? [Any]) ?? []
                var blockers = codes.map { ($0 as? String).flatMap(AccountDeletionBlocker.init(rawValue:)) ?? .other }
                blockers = blockers.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
                return .blocked(blockers.isEmpty ? [.other] : blockers)
            case "already_requested": return .alreadyRequested
            // Same key, other body: this phone never reuses a key with a new
            // body, so treat it like an earlier attempt that may have landed.
            case "request_conflict": return .alreadyRequested
            default: return nil
            }
        case 429: return .rateLimited
        // 503 deletion_unavailable may follow an accepted commit whose fence
        // didn't finish (contract §3.4: retry the original key and body).
        default: return nil
        }
    }
}

// MARK: - The flow

/// Where the person is in the flow. One value drives the whole sheet.
public enum AccountDeletionStep: Sendable, Equatable {
    case loading
    /// The server hasn't switched deletion on (503 `deletion_unavailable`,
    /// or a route this server doesn't have): the email request takes over.
    case unavailable
    /// The status read failed for another reason: try again, or use email.
    case loadFailed
    /// What's deleted and kept; the person can go on to confirm.
    case disclosure(AccountDeletionOverview)
    /// Something must be settled first (company, payout, purchase).
    case blocked(AccountDeletionOverview)
    /// A deletion is already under way or done for this account.
    case alreadyRequested
    /// Last step before the fresh sign-in.
    case confirm(AccountDeletionOverview)
    case reauthenticating
    case submitting
    /// Accepted: the receipt is in custody and the app signs out.
    case accepted(AccountDeletionReceipt)
    /// The answer was lost or ambiguous: "Try again" replays the same body.
    case unconfirmed
    /// The person closed the sign-in sheet: nothing was requested.
    case reauthCancelled
    case refused(AccountDeletionRefusal)
}

/// The fresh sign-in's result. The ID token is the only thing kept, in memory.
public struct AccountDeletionReauthProof: Sendable {
    let idToken: String
    /// Throws the extra grant away once the request is sent (contract §3.2).
    let discard: @MainActor @Sendable () async -> Void
    public init(idToken: String, discard: @escaping @MainActor @Sendable () async -> Void) {
        self.idToken = idToken; self.discard = discard
    }
}

public enum AccountDeletionReauthFailure: Error, Equatable {
    case cancelled
    case failed
}

/// One POST channel bound to the bearer that was current when it was made.
/// A replay after the account is fenced must present that same bearer and
/// the same bytes (D1 profile), so neither is ever refreshed or rebuilt.
@MainActor public protocol AccountDeletionSubmission: AnyObject {
    func send(_ body: Data) async throws -> AccountDeletionHTTPReply
    /// The bearer this channel presents, for replay custody across relaunch
    /// (`AccountDeletionPendingRequest`). Nil: the channel can't be resumed
    /// once this flow is gone (a test or scripted channel).
    var replayBearer: String? { get }
}

public extension AccountDeletionSubmission {
    var replayBearer: String? { nil }
}

/// `NativeDomainClient.accountDeletionSubmission()`'s channel.
@MainActor final class NativeAccountDeletionSubmission: AccountDeletionSubmission {
    private let sendBody: @MainActor (Data) async throws -> AccountDeletionHTTPReply
    let replayBearer: String?
    init(bearer: String?, _ sendBody: @escaping @MainActor (Data) async throws -> AccountDeletionHTTPReply) {
        replayBearer = bearer
        self.sendBody = sendBody
    }
    func send(_ body: Data) async throws -> AccountDeletionHTTPReply { try await sendBody(body) }
}

/// A channel rebuilt from custody: the stored bearer and bytes, sent by the
/// signed-out replay client.
@MainActor final class AccountDeletionStoredSubmission: AccountDeletionSubmission {
    private let request: AccountDeletionPendingRequest
    private let replay: AccountDeletionPendingReplay.Send
    init(_ request: AccountDeletionPendingRequest, replay: @escaping AccountDeletionPendingReplay.Send) {
        self.request = request
        self.replay = replay
    }
    var replayBearer: String? { request.bearer }
    func send(_ body: Data) async throws -> AccountDeletionHTTPReply { try await replay(request) }
}

/// The live wiring: the native domain client, the ephemeral MAS sign-in,
/// and Keychain custody. Tests supply a fake.
@MainActor public protocol AccountDeletionService: AnyObject {
    func status() async throws -> AccountDeletionHTTPReply
    func reauthenticate(nonce: String) async throws -> AccountDeletionReauthProof
    func openSubmission() async throws -> AccountDeletionSubmission
    /// Keychain custody of the receipt; must succeed before the app signs out.
    func keep(_ receipt: AccountDeletionReceipt) throws
}

/// Drives `AccountDeletionStep`. Holds the pending body and its submission
/// channel, so "Try again" after an ambiguous answer resends exactly what was
/// sent. Fix round r19: the same bearer and bytes also go to `custody`
/// before the first send, so closing the sheet or relaunching never loses
/// the only way to learn whether a fenced account's request landed. The
/// sheet for the same account resumes at `unconfirmed`, and the signed-out
/// welcome screen offers the replay too (`AccountDeletionPendingReplay`).
@MainActor public final class AccountDeletionFlow {
    public private(set) var step: AccountDeletionStep = .loading {
        didSet { if step != oldValue { onChange?(step) } }
    }
    public var onChange: ((AccountDeletionStep) -> Void)?
    private let service: AccountDeletionService
    private let custody: AccountDeletionPendingCustody?
    private let accountID: String?
    private let replay: AccountDeletionPendingReplay.Send
    private let now: () -> Date
    private let makeKey: () -> String
    /// The sent body and its channel; `record` is its custody record (nil
    /// without custody), `savedAt` when it was first sent or kept.
    private var pending: (body: Data, channel: AccountDeletionSubmission,
                          record: AccountDeletionPendingRequest?, savedAt: Date)?
    private var busy = false

    /// `custody` and `accountID` (the Matrix user ID) together turn on replay
    /// custody, and then custody is required: a request that can't be kept
    /// durably is never sent. Without both, a lost answer is replayable only
    /// while this flow lives, as before (tests and scripted hosts).
    public init(service: AccountDeletionService,
                custody: AccountDeletionPendingCustody? = nil,
                accountID: String? = nil,
                replay: @escaping AccountDeletionPendingReplay.Send = AccountDeletionReplayClient.send,
                now: @escaping () -> Date = { Date() },
                makeKey: @escaping () -> String = { UUID().uuidString.lowercased() }) {
        self.service = service
        self.custody = custody
        self.accountID = accountID.flatMap { $0.isEmpty ? nil : $0 }
        self.replay = replay
        self.now = now
        self.makeKey = makeKey
    }

    /// Reads the status. Called when the sheet opens and on "Try again".
    /// A request in custody for this account comes first: the sheet
    /// resumes at `unconfirmed` with its replay, without a status read (a
    /// fenced account's bearer can no longer read it).
    public func load() async {
        guard !busy else { return }
        if resumeFromCustody() { return }
        busy = true; defer { busy = false }
        step = .loading
        step = await readStatus().map(Self.landing) ?? step
    }

    private func resumeFromCustody() -> Bool {
        guard pending == nil, let custody, let accountID,
              let stored = custody.live(at: now()).first(where: { $0.accountID == accountID }) else { return false }
        // Another account's request stays for the welcome screen.
        pending = (stored.body, AccountDeletionStoredSubmission(stored, replay: replay), stored, stored.savedAt)
        step = .unconfirmed
        return true
    }

    /// Disclosure → confirm.
    public func proceed() {
        guard case let .disclosure(overview) = step else { return }
        step = .confirm(overview)
    }

    /// Confirm: fresh nonce, fresh sign-in, then the request.
    public func confirm() async {
        guard !busy else { return }
        switch step {
        case .confirm, .reauthCancelled, .refused(.reauthRequired), .refused(.wrongAccount), .refused(.failed): break
        default: return
        }
        busy = true; defer { busy = false }
        pending = nil
        // A nonce lasts ten minutes and is single-use: always take a new one.
        guard let read = await readStatus() else { return }
        guard case .none = read.state, !read.reauthNonce.isEmpty else {
            step = Self.landing(read)
            return
        }
        step = .reauthenticating
        let proof: AccountDeletionReauthProof
        do { proof = try await service.reauthenticate(nonce: read.reauthNonce) }
        catch AccountDeletionReauthFailure.cancelled { step = .reauthCancelled; return }
        catch { step = .refused(.failed); return }
        step = .submitting
        let channel: AccountDeletionSubmission
        let body: Data
        do {
            channel = try await service.openSubmission()
            body = try JSONSerialization.data(withJSONObject: [
                "confirmation": "delete_account", "reauthIdToken": proof.idToken, "idempotencyKey": makeKey(),
            ], options: [.sortedKeys])
        } catch {
            await proof.discard()
            step = .refused(.failed)
            return
        }
        // Durable custody before the first byte leaves: the answer may be
        // lost, and once the server fences the account only these bytes on
        // this bearer can recover the receipt. If custody can't be kept (a
        // locked Keychain, a channel without a bearer) nothing is sent, and
        // the person sees "not requested" and can try again.
        let sentAt = now()
        var record: AccountDeletionPendingRequest?
        if let custody, let accountID {
            guard let bearer = channel.replayBearer,
                  let request = AccountDeletionPendingRequest(bearer: bearer, body: body, accountID: accountID,
                                                              savedAt: sentAt) else {
                await proof.discard()
                step = .refused(.failed)
                return
            }
            do { try custody.save(request) } catch {
                await proof.discard()
                step = .refused(.failed)
                return
            }
            record = request
        }
        pending = (body, channel, record, sentAt)
        await send()
        // The extra grant goes once the request has been sent (§3.2). A
        // replay needs only the ID token, which is already in the body.
        await proof.discard()
    }

    /// After `unconfirmed` or a rate limit: resend the same bytes on the same bearer.
    public var canReplay: Bool {
        guard pending != nil else { return false }
        return step == .unconfirmed || step == .refused(.rateLimited)
    }

    public func retry() async {
        guard !busy, canReplay, let held = pending else { return }
        busy = true; defer { busy = false }
        // The sheet may have held the request past the load-time check: past
        // its age the answer can't matter, so drop it rather than send it.
        if now().timeIntervalSince(held.savedAt) > AccountDeletionPendingRequest.maximumAge {
            if let record = held.record { custody?.remove(record) }
            pending = nil
            step = .refused(.failed)
            return
        }
        step = .submitting
        await send()
    }

    private func send() async {
        guard let pending else { step = .refused(.failed); return }
        let reply: AccountDeletionHTTPReply
        do { reply = try await pending.channel.send(pending.body) }
        catch { step = .unconfirmed; return }
        switch AccountDeletionPendingReplay.outcome(reply) {
        case let .accepted(receipt):
            // The request stands either way. Its custody record goes only once
            // the receipt is durably kept: if the receipt can't be saved (a
            // locked Keychain), the welcome screen's replay of the same bytes
            // returns the same request with a new receipt later.
            do {
                try service.keep(receipt)
                if let record = pending.record { custody?.remove(record) }
            } catch {}
            self.pending = nil
            step = .accepted(receipt)
        case let .refused(refusal):
            // Only a rate limit keeps the body: waiting and resending it is safe.
            if refusal != .rateLimited {
                if let record = pending.record { custody?.remove(record) }
                self.pending = nil
            }
            step = .refused(refusal)
        case .unconfirmed:
            step = .unconfirmed
        }
    }

    /// Nil leaves `step` set to the failure it already assigned.
    private func readStatus() async -> AccountDeletionOverview? {
        let reply: AccountDeletionHTTPReply
        do { reply = try await service.status() }
        catch { step = .loadFailed; return nil }
        switch reply.status {
        case 200:
            guard let overview = AccountDeletionWire.overview(reply.body) else { step = .unavailable; return nil }
            return overview
        // Switched off (503 deletion_unavailable) or not deployed (404/405):
        // the server doesn't advertise deletion, so email takes over.
        case 404, 405, 501, 503: step = .unavailable; return nil
        default: step = .loadFailed; return nil
        }
    }

    private static func landing(_ overview: AccountDeletionOverview) -> AccountDeletionStep {
        switch overview.state {
        case .none: return .disclosure(overview)
        case .blocked: return .blocked(overview)
        case .inProgress, .completed: return .alreadyRequested
        }
    }
}

// MARK: - Replay custody (fix round r19)

/// A sent deletion request whose answer may have been lost: the exact bytes
/// and the bearer they went out on, which the server needs together to
/// answer a replay once it has fenced the account (contract §3.4, D1
/// profile). Kept in the Keychain (`AccountDeletionPendingKeychain`) from
/// before the first send until a definite answer, so closing the sheet or
/// relaunching keeps the way to a receipt. Never logged.
public struct AccountDeletionPendingRequest: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let bearer: String
    let body: Data
    /// The Matrix user ID the request is for: the signed-in sheet resumes
    /// only its own account's request.
    public let accountID: String
    /// When it was put in custody.
    public let savedAt: Date

    /// Past the server's 30-day deadline (`completesBy`) the answer can't
    /// matter any more: the account is gone or the request never landed.
    public static let maximumAge: TimeInterval = 30 * 24 * 60 * 60
    static let maximumBodyBytes = 20_480
    static let maximumBearerBytes = 8_192

    /// Records are per account and per request: a second request (or
    /// another account's) never overwrites this one.
    public func isSameRequest(as other: AccountDeletionPendingRequest) -> Bool {
        accountID == other.accountID && body == other.body
    }

    public init?(bearer: String, body: Data, accountID: String, savedAt: Date) {
        guard !bearer.isEmpty, bearer.utf8.count <= Self.maximumBearerBytes,
              !bearer.contains(where: { $0.isWhitespace || $0.isNewline }),
              !body.isEmpty, body.count <= Self.maximumBodyBytes,
              !accountID.isEmpty, accountID.utf8.count <= 512 else { return nil }
        self.bearer = bearer; self.body = body; self.accountID = accountID; self.savedAt = savedAt
    }

    public func isExpired(at date: Date) -> Bool {
        date.timeIntervalSince(savedAt) > Self.maximumAge
    }

    public var description: String { "AccountDeletionPendingRequest(<bearer and body withheld>)" }
    public var debugDescription: String { description }
}

/// Where pending requests live: one record per account and request
/// (`isSameRequest(as:)`). `AccountDeletionPendingKeychain` on the phone;
/// tests use memory.
public protocol AccountDeletionPendingCustody: Sendable {
    /// Adds this request's own record, or replaces the same request's.
    func save(_ request: AccountDeletionPendingRequest) throws
    /// Every readable record, newest first. Empty when there are none or
    /// they can't be read; never throws, so a damaged item can't stop the
    /// welcome screen or the sheet.
    func loadAll() -> [AccountDeletionPendingRequest]
    /// Removes only the record for the same request.
    func remove(_ request: AccountDeletionPendingRequest)
}

public extension AccountDeletionPendingCustody {
    /// The records still worth replaying at `date`, newest first. Expired
    /// ones are removed on the way.
    func live(at date: Date) -> [AccountDeletionPendingRequest] {
        loadAll().filter { request in
            guard request.isExpired(at: date) else { return true }
            remove(request)
            return false
        }
    }
}

/// Replays a request from custody without a session (the account may be
/// fenced and the app signed out), and settles custody by the answer: a
/// receipt is kept and the request dropped; a definite refusal drops it; an
/// ambiguous answer or a rate limit keeps it for another try.
@MainActor public final class AccountDeletionPendingReplay {
    public typealias Send = @MainActor (AccountDeletionPendingRequest) async throws -> AccountDeletionHTTPReply

    public enum Outcome: Sendable, Equatable {
        case accepted(AccountDeletionReceipt)
        case refused(AccountDeletionRefusal)
        case unconfirmed
    }

    private let custody: AccountDeletionPendingCustody
    private let keepReceipt: (AccountDeletionReceipt) throws -> Void
    private let send: Send
    private let now: () -> Date

    public init(custody: AccountDeletionPendingCustody,
                keepReceipt: @escaping (AccountDeletionReceipt) throws -> Void,
                send: @escaping Send = AccountDeletionReplayClient.send,
                now: @escaping () -> Date = { Date() }) {
        self.custody = custody
        self.keepReceipt = keepReceipt
        self.send = send
        self.now = now
    }

    public func replay(_ request: AccountDeletionPendingRequest) async -> Outcome {
        // The welcome sheet may have held it past the load-time check.
        if request.isExpired(at: now()) {
            custody.remove(request)
            return .refused(.failed)
        }
        let reply: AccountDeletionHTTPReply
        do { reply = try await send(request) }
        catch { return .unconfirmed }
        let outcome = Self.outcome(reply)
        switch outcome {
        case let .accepted(receipt):
            // Custody goes only once the receipt is durably kept; otherwise
            // the next replay returns the same request with a new receipt.
            do {
                try keepReceipt(receipt)
                custody.remove(request)
            } catch {}
        case .refused(.rateLimited), .unconfirmed: break
        case .refused: custody.remove(request)
        }
        return outcome
    }

    /// One answer to the deletion request, read the same way by the sheet's
    /// flow and the signed-out replay.
    public static func outcome(_ reply: AccountDeletionHTTPReply) -> Outcome {
        if reply.status == 202 {
            return AccountDeletionWire.receipt(reply.body).map(Outcome.accepted) ?? .unconfirmed
        }
        return AccountDeletionWire.refusal(reply).map(Outcome.refused) ?? .unconfirmed
    }
}

/// The signed-out replay's one POST: the stored bearer and bytes to the
/// fixed deletion route, cookie-free, redirect-refusing and bounded, like
/// `AccountDeletionProgressClient`. Nothing else is ever sent with it.
public enum AccountDeletionReplayClient {
    static let url = URL(string: "https://api.atumplatform.com/api/matrix/v1/account/deletion")!
    static let maximumResponseBytes = 65_536

    static func request(for pending: AccountDeletionPendingRequest) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpBody = pending.body
        request.setValue("Bearer " + pending.bearer, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpShouldHandleCookies = false
        return request
    }

    @MainActor
    public static func send(_ pending: AccountDeletionPendingRequest) async throws -> AccountDeletionHTTPReply {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        let refuser = AccountDeletionProgressClient.RedirectRefuser()
        let session = URLSession(configuration: configuration, delegate: refuser, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request(for: pending))
        guard let http = response as? HTTPURLResponse, data.count <= maximumResponseBytes else {
            throw URLError(.badServerResponse)
        }
        return AccountDeletionHTTPReply(status: http.statusCode, body: data)
    }
}

// MARK: - Signed-out progress

/// Reads progress with the receipt alone (no session).
public enum AccountDeletionProgressRead: Sendable, Equatable {
    case progress(AccountDeletionProgressSnapshot)
    /// 404: the token or request is unknown. Deletion continues regardless.
    case tokenLost
    case unavailable
}

public enum AccountDeletionProgressClient {
    public static let origin = "https://api.atumplatform.com"
    static let statusHeader = "Atum-Deletion-Status"

    public static func url(for receipt: AccountDeletionReceipt) -> URL? {
        URL(string: origin + "/api/public/v1/account-deletion/" + receipt.requestID)
    }

    public static func request(for receipt: AccountDeletionReceipt) -> URLRequest? {
        guard let url = url(for: receipt) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(receipt.statusToken, forHTTPHeaderField: statusHeader)
        request.httpShouldHandleCookies = false
        return request
    }

    public static func interpret(_ reply: AccountDeletionHTTPReply) -> AccountDeletionProgressRead {
        switch reply.status {
        case 200: return AccountDeletionWire.progress(reply.body).map(AccountDeletionProgressRead.progress) ?? .unavailable
        case 404: return .tokenLost
        default: return .unavailable
        }
    }

    /// One bounded, cookie-free, redirect-refusing read.
    public static func read(_ receipt: AccountDeletionReceipt) async -> AccountDeletionProgressRead {
        guard let request = request(for: receipt) else { return .unavailable }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        let refuser = RedirectRefuser()
        let session = URLSession(configuration: configuration, delegate: refuser, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, data.count <= 262_144 else { return .unavailable }
            return interpret(AccountDeletionHTTPReply(status: http.statusCode, body: data))
        } catch {
            return .unavailable
        }
    }

    final class RedirectRefuser: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}
