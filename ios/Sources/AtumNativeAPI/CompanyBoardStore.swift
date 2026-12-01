import Foundation
import Observation

// The phone's company board view model: the cards of one company's board, the
// open card and its history, and the two edits this slice sends (status and
// "Assign to me"). It holds no authority: each value is the platform's last
// answer, each edit carries the revision it was decided on, and a stale edit
// shows the card as it now stands. Every server call goes through
// `CompanyBoardAPI` (`NativeDomainClient+Board.swift`).
//
// Two kinds of failure are kept apart (review round 2):
// - a DEFINITIVE refusal (403, 404, a card that is not on this board) removes
//   what it refuses at once: the whole board for a board read, the card and its
//   history for a card or history read. Nothing refused stays readable offline.
// - a TRANSIENT failure (no connection, a lost answer, 503, 429, an answer that
//   was not the contract) keeps what is on screen and says it may be out of date.
//
// Answers are fenced. Suspended calls can finish in any order, so each answer is
// applied only when it still belongs: no refusal has wiped the board since it
// was asked (`epoch`), a card never goes back to an older revision, and a
// removal the server confirmed wins over any read that was asked before it.

@available(macOS 14.0, *)
@MainActor @Observable
public final class CompanyBoardStore {
    public enum Phase: Equatable, Sendable {
        case loading
        case loaded
        /// Nothing can be shown. `offline` is the connection; `denied`/`missing`
        /// a refusal (the board was cleared); anything else the board.
        case failed(CompanyBoardFailure)
    }

    /// One line under the board or in the open card, about the last edit.
    public enum Notice: Equatable, Sendable {
        /// Someone changed the card first; the latest version is shown.
        case changed
        /// Someone changed the card first, and the latest version could not be
        /// read: the card shown is out of date. Try again reads it.
        case changedUnread
        /// The edit's answer was lost (no connection, or an ambiguous 503):
        /// Try again sends exactly the same request again.
        case offline
        /// The platform refused the edit (or the card is gone).
        case failed(CompanyBoardFailure)
    }

    /// A card's history (`1.1`).
    public enum ActivityState: Equatable, Sendable {
        case loading
        /// The events read so far, newest first; `more` when the Shell has older ones.
        case loaded([CompanyBoardActivityEvent], more: Bool)
        /// The Shell answered in `1`, which has no history.
        case unsupported
        case failed
    }

    /// What reading one card found.
    public enum CardRead: Equatable, Sendable {
        /// On this board for this viewer; it is shown.
        case found
        /// Definitively not this viewer's to see (403/404/another board): it was removed.
        case refused
        /// The read did not finish (connection, 503, 429): nothing is known yet.
        case unreachable
    }

    public let companyID: String
    public private(set) var phase = Phase.loading
    public private(set) var cards: [CompanyBoardCard] = []
    public private(set) var boardID: String?
    /// The contract the list answered in; commands and card reads use the same one.
    public private(set) var profile = CompanyBoardProfile.v1_1
    /// A refresh failed while cards were shown: they may be out of date.
    public private(set) var isStale = false
    /// The board has more cards than one read follows (`maximumPages`); Show more continues.
    public private(set) var hasMore = false
    /// Counts the board reads that finished; a view keys its revalidation on it.
    public private(set) var snapshot: UInt64 = 0
    /// The card an edit is in flight for.
    public private(set) var busyCardID: String?
    public private(set) var notice: Notice?
    /// The card the notice is about, when it is about one card.
    public private(set) var noticeCardID: String?
    public private(set) var activity = [String: ActivityState]()
    /// Cards opened by a link that the list does not show (filtered out by Mine, or past the list).
    public private(set) var opened = [String: CompanyBoardCard]()
    /// Cards the platform refused to this viewer since they were last seen. A view
    /// closes a card that lands here; a later successful read takes it out.
    public private(set) var refused = Set<String>()

    /// The card whose details are up (the page sets it). It is the only linked card
    /// kept across a board read, and each board read reads it again.
    public var focusedCardID: String? {
        didSet {
            guard focusedCardID != oldValue else { return }
            opened = opened.filter { $0.key == focusedCardID }
        }
    }

    @ObservationIgnored private let api: CompanyBoardAPI
    @ObservationIgnored private var generation: UInt64 = 0
    /// Bumped when a refusal clears the board: answers asked before it are dropped.
    @ObservationIgnored private var epoch: UInt64 = 0
    /// Orders calls by when they were asked.
    @ObservationIgnored private var clock: UInt64 = 0
    /// When the server confirmed each card's removal (`clock`); older reads cannot bring it back.
    @ObservationIgnored private var removedAt = [String: UInt64]()
    @ObservationIgnored private var activityGeneration = [String: UInt64]()
    @ObservationIgnored private var activityCursor = [String: String]()
    @ObservationIgnored private var continuation: Continuation?
    /// An edit whose answer never came: Try again sends exactly this again (same request id).
    @ObservationIgnored private var pending: CompanyBoardCommand?
    @ObservationIgnored private let makeRequestID: () -> String

    /// The list follows at most this many pages (100 cards each) per read.
    public static let maximumPages = 10
    /// A board that changes between pages is read again from the start this many times.
    static let pageRestarts = 1

    public init(companyID: String, api: CompanyBoardAPI,
                makeRequestID: @escaping () -> String = { UUID().uuidString.lowercased() }) {
        self.companyID = companyID
        self.api = api
        self.makeRequestID = makeRequestID
    }

    /// The card by id, from the list or from a link.
    public func card(_ id: String) -> CompanyBoardCard? {
        cards.first(where: { $0.id == id }) ?? opened[id]
    }

    // MARK: Reads

    /// Where a capped read stopped, and what every later page must match.
    private struct Continuation {
        let cursor: String
        let owner: String?
        let boardID: String
        let revision: Int64
        let profile: CompanyBoardProfile
        var seenCursors: Set<String>
    }

    /// The pages of one read, all of one board revision in one profile.
    private struct Snapshot {
        var cards: [CompanyBoardCard] = []
        var boardID: String?
        var revision: Int64?
        var profile: CompanyBoardProfile
        var continuation: Continuation?
    }

    /// The board changed between two pages of one read.
    private struct PageDrift: Error {}
    /// A newer read or a refusal replaced this one.
    private struct Superseded: Error {}

    /// Reads the board (following the cursor), filtered to one owner for Mine.
    /// A transient failure with cards on screen keeps them and marks the board not
    /// up to date; a refusal clears the board.
    public func load(ownerMemberRef: String?) async {
        generation &+= 1
        let mine = generation
        let era = epoch
        let start = tick()
        if cards.isEmpty { phase = .loading }
        var restarts = 0
        while true {
            do {
                let read = try await readPages(Snapshot(profile: profile), owner: ownerMemberRef,
                                               generation: mine, epoch: era)
                publish(read, startedAt: start, appending: false)
                if let focus = focusedCardID, !cards.contains(where: { $0.id == focus }) {
                    // A linked card outside the list is read again under the new scope.
                    _ = await refreshCard(focus)
                }
                return
            } catch is Superseded {
                return
            } catch is PageDrift where restarts < Self.pageRestarts {
                restarts += 1
            } catch {
                guard mine == generation, era == epoch else { return }
                let failure = error is PageDrift ? CompanyBoardFailure.unavailable : Self.failure(error)
                if failure.isRefusal {
                    clearBoard(failure)
                } else if cards.isEmpty {
                    phase = .failed(failure)
                } else {
                    isStale = true
                }
                return
            }
        }
    }

    /// Follows the board past the cap of the last read, from where it stopped. A
    /// board that changed since then is read again from the start.
    public func loadMore() async {
        guard let from = continuation else { return }
        generation &+= 1
        let mine = generation
        let era = epoch
        let start = tick()
        do {
            var seed = Snapshot(profile: from.profile)
            seed.boardID = from.boardID
            seed.revision = from.revision
            seed.continuation = from
            let read = try await readPages(seed, owner: from.owner, generation: mine, epoch: era)
            publish(read, startedAt: start, appending: true)
        } catch is Superseded {
            return
        } catch is PageDrift {
            await load(ownerMemberRef: from.owner)
        } catch {
            guard mine == generation, era == epoch else { return }
            let failure = Self.failure(error)
            if failure.isRefusal { clearBoard(failure) } else { isStale = true }
        }
    }

    /// Reads up to `maximumPages` pages. Every page must name this company and
    /// board, the same board revision and profile, a cursor not seen before and
    /// cards not already read; a different revision or profile is `PageDrift`.
    private func readPages(_ seed: Snapshot, owner: String?, generation mine: UInt64,
                           epoch era: UInt64) async throws -> Snapshot {
        var read = seed
        var seen = seed.continuation?.seenCursors ?? []
        var cursor = seed.continuation?.cursor
        var ids = Set(cards.map(\.id))
        if seed.continuation == nil { ids = [] }
        for _ in 0..<Self.maximumPages {
            let (page, used) = try await api.companyBoardPage(companyID: companyID, cursor: cursor,
                                                              ownerMemberRef: owner, profile: read.profile)
            guard mine == generation, era == epoch else { throw Superseded() }
            guard page.companyID == companyID, read.boardID == nil || read.boardID == page.boardID,
                  page.cards.allSatisfy({ $0.belongs(toCompany: companyID, board: page.boardID) }) else {
                throw CompanyBoardFailure.invalid
            }
            if read.revision != nil || seed.continuation != nil {
                guard page.revision == read.revision, used == read.profile else { throw PageDrift() }
            }
            let fresh = Set(page.cards.map(\.id))
            // A card twice means the board moved under the cursor.
            guard fresh.count == page.cards.count, fresh.isDisjoint(with: ids) else { throw PageDrift() }
            ids.formUnion(fresh)
            read.boardID = page.boardID
            read.revision = page.revision
            read.profile = used
            read.cards += page.cards
            guard let next = page.nextCursor else {
                read.continuation = nil
                return read
            }
            guard seen.insert(next).inserted else { throw CompanyBoardFailure.invalid }
            cursor = next
        }
        // The cap: the rest is offered, never silently dropped.
        if let cursor, let board = read.boardID, let revision = read.revision {
            read.continuation = Continuation(cursor: cursor, owner: owner, boardID: board, revision: revision,
                                             profile: read.profile, seenCursors: seen)
        }
        return read
    }

    private func publish(_ read: Snapshot, startedAt start: UInt64, appending: Bool) {
        let merged = read.cards.compactMap { card -> CompanyBoardCard? in
            if (removedAt[card.id] ?? 0) > start { return nil }
            if let known = self.card(card.id), known.revision > card.revision { return known }
            return card
        }
        for card in merged { refused.remove(card.id) }
        if appending {
            cards += merged.filter { card in !cards.contains(where: { $0.id == card.id }) }
        } else {
            cards = merged
        }
        let listed = Set(cards.map(\.id))
        opened = opened.filter { id, _ in id == focusedCardID && !listed.contains(id) }
        boardID = read.boardID
        profile = read.profile
        continuation = read.continuation
        hasMore = read.continuation != nil
        isStale = false
        phase = .loaded
        snapshot &+= 1
    }

    /// Reads one card again (a link to it, after a conflict, or under a new scope).
    @discardableResult
    public func refreshCard(_ cardID: String) async -> CardRead {
        let era = epoch
        let start = tick()
        do {
            let card = try await api.companyBoardCard(companyID: companyID, cardID: cardID, profile: profile)
            guard era == epoch else { return .refused }
            guard card.belongs(toCompany: companyID, board: boardID, card: cardID) else {
                // Not on this board: as definitive as a 404 for this viewer.
                throw CompanyBoardFailure.missing
            }
            if (removedAt[cardID] ?? 0) > start { return .refused }
            adopt(card, startedAt: start)
            return .found
        } catch {
            guard era == epoch else { return .refused }
            let failure = Self.failure(error)
            if failure.isRefusal {
                confirmRemoval(cardID)
                return .refused
            }
            return .unreachable
        }
    }

    /// Reads the open card's history (`1.1` only), from the newest.
    public func loadActivity(_ cardID: String) async {
        guard profile == .v1_1 else {
            activity[cardID] = .unsupported
            return
        }
        if case .loaded = activity[cardID] {} else { activity[cardID] = .loading }
        await readActivity(cardID, cursor: nil)
    }

    /// Reads the next, older page of the open card's history.
    public func loadMoreActivity(_ cardID: String) async {
        guard profile == .v1_1, let cursor = activityCursor[cardID] else { return }
        await readActivity(cardID, cursor: cursor)
    }

    private func readActivity(_ cardID: String, cursor: String?) async {
        activityGeneration[cardID, default: 0] &+= 1
        let mine = activityGeneration[cardID]
        let era = epoch
        let start = tick()
        do {
            let page = try await api.companyBoardActivity(companyID: companyID, cardID: cardID, cursor: cursor)
            guard era == epoch, mine == activityGeneration[cardID], (removedAt[cardID] ?? 0) <= start else { return }
            guard page.belongs(toCompany: companyID, card: cardID) else { throw CompanyBoardFailure.invalid }
            var events = page.events
            if cursor != nil, case let .loaded(earlier, _) = activity[cardID] {
                events = earlier + page.events.filter { event in !earlier.contains(where: { $0.id == event.id }) }
            }
            activityCursor[cardID] = page.nextCursor
            activity[cardID] = .loaded(events.sorted { $0.at > $1.at }, more: page.nextCursor != nil)
        } catch {
            guard era == epoch, mine == activityGeneration[cardID] else { return }
            if Self.failure(error).isRefusal {
                // The card is no longer this viewer's: its details and history go.
                confirmRemoval(cardID)
                return
            }
            if case .loaded = activity[cardID] { return }
            activity[cardID] = .failed
        }
    }

    // MARK: Edits

    /// Moves a card to `status` (accepting it first when it is Suggested).
    /// Nothing is sent when the policy does not offer that status.
    public func move(_ cardID: String, to status: CompanyBoardStatus, viewer: CompanyBoardViewer) async {
        guard let card = card(cardID),
              CompanyBoardPolicy.statusChoices(for: card, viewer: viewer).contains(status) else { return }
        await send(CompanyBoardCommand(requestID: makeRequestID(), cardID: card.id, expectedRevision: card.revision,
                                       change: CompanyBoardPolicy.change(moving: card, to: status)))
    }

    /// Adds the viewer to the card's owners. Nothing is sent when it is not offered.
    public func assignToMe(_ cardID: String, viewer: CompanyBoardViewer) async {
        guard let card = card(cardID), let change = CompanyBoardPolicy.assigningSelf(card, viewer: viewer) else { return }
        await send(CompanyBoardCommand(requestID: makeRequestID(), cardID: card.id, expectedRevision: card.revision,
                                       change: change))
    }

    /// Try again on the notice: sends the edit whose answer was lost again,
    /// unchanged (the platform replays an exact request instead of applying it
    /// twice), or reads a conflicting card whose latest version could not be read.
    public func retryPending() async {
        if let pending {
            await send(pending)
        } else if notice == .changedUnread, let cardID = noticeCardID {
            switch await refreshCard(cardID) {
            case .found:
                notice = .changed
            case .refused:
                notice = .failed(.missing)
            case .unreachable:
                break
            }
        }
    }

    public func dismissNotice() {
        notice = nil
        noticeCardID = nil
        pending = nil
    }

    private func send(_ command: CompanyBoardCommand) async {
        guard busyCardID == nil else { return }
        busyCardID = command.cardID
        notice = nil
        noticeCardID = nil
        pending = nil
        let era = epoch
        let start = tick()
        defer { if era == epoch { busyCardID = nil } }
        do {
            let outcome = try await api.companyBoardCommand(companyID: companyID, command: command, profile: profile)
            guard era == epoch else { return }
            switch outcome {
            case let .applied(card):
                guard card.belongs(toCompany: companyID, board: boardID, card: command.cardID) else {
                    throw CompanyBoardFailure.invalid
                }
                if (removedAt[card.id] ?? 0) <= start { adopt(card, startedAt: start) }
            case let .conflict(current):
                let read: CardRead
                if let current, current.belongs(toCompany: companyID, board: boardID, card: command.cardID) {
                    adopt(current, startedAt: start)
                    read = .found
                } else {
                    read = await refreshCard(command.cardID)
                    guard era == epoch else { return }
                }
                noticeCardID = command.cardID
                switch read {
                case .found: notice = .changed
                case .refused: notice = .failed(.missing)
                case .unreachable: notice = .changedUnread
                }
            }
        } catch {
            guard era == epoch else { return }
            let failure = Self.failure(error)
            noticeCardID = command.cardID
            switch failure {
            case .offline, .unavailable:
                // The edit may or may not have been applied: keep exactly this request.
                pending = command
                notice = .offline
            case .missing:
                confirmRemoval(command.cardID)
                notice = .failed(.missing)
            case .denied:
                notice = .failed(.denied)
                // The edit was refused; whether the card is still this viewer's is read, not guessed.
                if await refreshCard(command.cardID) == .refused, era == epoch { notice = .failed(.missing) }
            default:
                notice = .failed(failure)
            }
        }
    }

    // MARK: Helpers

    private func tick() -> UInt64 {
        clock &+= 1
        return clock
    }

    /// Shows `card` unless a newer revision is already shown or it was removed since it was asked for.
    private func adopt(_ card: CompanyBoardCard, startedAt start: UInt64) {
        guard (removedAt[card.id] ?? 0) <= start else { return }
        if let known = self.card(card.id), known.revision > card.revision { return }
        refused.remove(card.id)
        if card.archived {
            confirmRemoval(card.id, refusing: false)
            return
        }
        if let index = cards.firstIndex(where: { $0.id == card.id }) {
            cards[index] = card
        } else {
            opened[card.id] = card
        }
    }

    /// The server confirmed the card is gone for this viewer: it leaves the board,
    /// its history goes, and reads asked before now cannot bring it back.
    private func confirmRemoval(_ cardID: String, refusing: Bool = true) {
        removedAt[cardID] = tick()
        cards.removeAll { $0.id == cardID }
        opened[cardID] = nil
        activity[cardID] = nil
        activityCursor[cardID] = nil
        activityGeneration[cardID, default: 0] &+= 1
        if pending?.cardID == cardID { pending = nil }
        if refusing { refused.insert(cardID) }
    }

    /// The board itself was refused: nothing it held stays readable, no queued edit
    /// stays sendable, and no answer asked before now is applied.
    private func clearBoard(_ failure: CompanyBoardFailure) {
        epoch &+= 1
        refused.formUnion(cards.map(\.id))
        refused.formUnion(opened.keys)
        cards = []
        opened = [:]
        activity = [:]
        activityCursor = [:]
        continuation = nil
        hasMore = false
        boardID = nil
        pending = nil
        notice = nil
        noticeCardID = nil
        busyCardID = nil
        isStale = false
        phase = .failed(failure)
    }

    static func failure(_ error: any Error) -> CompanyBoardFailure {
        if let failure = error as? CompanyBoardFailure { return failure }
        if let failure = error as? NativeDomainClientFailure { return CompanyBoardFailure(failure) }
        if error is CancellationError { return .offline }
        if error is URLError { return .offline }
        return .invalid
    }
}
