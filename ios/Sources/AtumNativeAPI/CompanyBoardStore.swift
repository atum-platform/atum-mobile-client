import Foundation
import Observation

// The phone's company board view model: the cards of one company's board, the
// open card and its history, and the two edits this slice sends (status and
// "Assign to me"). It holds no authority: each value is the platform's last
// answer, each edit carries the revision it was decided on, and a stale edit
// shows the card as it now stands. Every server call goes through
// `CompanyBoardAPI` (`NativeDomainClient+Board.swift`).

@available(macOS 14.0, *)
@MainActor @Observable
public final class CompanyBoardStore {
    public enum Phase: Equatable, Sendable {
        case loading
        case loaded
        /// Nothing could be read. `offline` is the connection; anything else the board.
        case failed(CompanyBoardFailure)
    }

    /// One line under the board or in the open card, about the last edit.
    public enum Notice: Equatable, Sendable {
        /// Someone changed the card first; the latest version is shown.
        case changed
        /// The edit could not be sent or its answer was lost; Try again replays it.
        case offline
        /// The platform refused the edit (or the card is gone).
        case failed(CompanyBoardFailure)
    }

    /// A card's history (`1.1`).
    public enum ActivityState: Equatable, Sendable {
        case loading
        case loaded([CompanyBoardActivityEvent])
        /// The Shell answered in `1`, which has no history.
        case unsupported
        case failed
    }

    public let companyID: String
    public private(set) var phase = Phase.loading
    public private(set) var cards: [CompanyBoardCard] = []
    public private(set) var boardID: String?
    /// The contract the list answered in; commands and card reads use the same one.
    public private(set) var profile = CompanyBoardProfile.v1_1
    /// A refresh failed while cards were shown: they may be out of date.
    public private(set) var isStale = false
    /// The card an edit is in flight for.
    public private(set) var busyCardID: String?
    public private(set) var notice: Notice?
    /// The card the notice is about, when it is about one card.
    public private(set) var noticeCardID: String?
    public private(set) var activity = [String: ActivityState]()
    /// Cards opened by a link that the list does not show (filtered out by Mine, or past the list).
    public private(set) var opened = [String: CompanyBoardCard]()

    @ObservationIgnored private let api: CompanyBoardAPI
    @ObservationIgnored private var generation: UInt64 = 0
    /// An edit whose answer never came: Try again sends exactly this again (same request id).
    @ObservationIgnored private var pending: CompanyBoardCommand?
    @ObservationIgnored private let makeRequestID: () -> String

    /// The list follows at most this many pages (100 cards each) per read.
    public static let maximumPages = 10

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

    /// Reads the whole board (following the cursor), filtered to one owner for Mine.
    /// A failure with cards on screen keeps them and marks the board not up to date.
    public func load(ownerMemberRef: String?) async {
        generation &+= 1
        let mine = generation
        if cards.isEmpty { phase = .loading }
        var collected: [CompanyBoardCard] = []
        var cursor: String?
        var answered = profile
        var board: String?
        do {
            for _ in 0..<Self.maximumPages {
                let (page, used) = try await api.companyBoardPage(companyID: companyID, cursor: cursor,
                                                                  ownerMemberRef: ownerMemberRef, profile: answered)
                guard mine == generation else { return }
                guard page.companyID == companyID, board == nil || board == page.boardID,
                      page.cards.allSatisfy({ $0.belongs(toCompany: companyID, board: page.boardID) }) else {
                    throw CompanyBoardFailure.invalid
                }
                board = page.boardID
                answered = used
                collected += page.cards.filter { card in !collected.contains(where: { $0.id == card.id }) }
                guard let next = page.nextCursor else { break }
                cursor = next
            }
            guard mine == generation else { return }
            cards = collected
            boardID = board
            profile = answered
            opened = opened.filter { id, _ in !collected.contains(where: { $0.id == id }) }
            isStale = false
            phase = .loaded
        } catch {
            guard mine == generation else { return }
            let failure = Self.failure(error)
            if cards.isEmpty { phase = .failed(failure) } else { isStale = true }
        }
    }

    /// Reads one card again (a link to it, or after a conflict). True when it is on this board.
    @discardableResult
    public func refreshCard(_ cardID: String) async -> Bool {
        do {
            let card = try await api.companyBoardCard(companyID: companyID, cardID: cardID, profile: profile)
            guard card.belongs(toCompany: companyID, board: boardID, card: cardID) else {
                throw CompanyBoardFailure.invalid
            }
            replace(card)
            return true
        } catch {
            let failure = Self.failure(error)
            if failure == .missing || failure == .denied { remove(cardID) }
            return false
        }
    }

    /// Reads the open card's history (`1.1` only).
    public func loadActivity(_ cardID: String) async {
        guard profile == .v1_1 else {
            activity[cardID] = .unsupported
            return
        }
        if case .loaded = activity[cardID] {} else { activity[cardID] = .loading }
        do {
            let page = try await api.companyBoardActivity(companyID: companyID, cardID: cardID)
            guard page.belongs(toCompany: companyID, card: cardID) else { throw CompanyBoardFailure.invalid }
            activity[cardID] = .loaded(page.events.sorted { $0.at > $1.at })
        } catch {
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

    /// Sends the edit whose answer was lost again, unchanged: the platform replays
    /// an exact request instead of applying it twice.
    public func retryPending() async {
        guard let pending else { return }
        await send(pending)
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
        defer { busyCardID = nil }
        do {
            let outcome = try await api.companyBoardCommand(companyID: companyID, command: command, profile: profile)
            switch outcome {
            case let .applied(card):
                guard card.belongs(toCompany: companyID, board: boardID, card: command.cardID) else {
                    throw CompanyBoardFailure.invalid
                }
                replace(card)
            case let .conflict(current):
                if let current, current.belongs(toCompany: companyID, board: boardID, card: command.cardID) {
                    replace(current)
                } else {
                    await refreshCard(command.cardID)
                }
                notice = .changed
                noticeCardID = command.cardID
            }
        } catch {
            let failure = Self.failure(error)
            noticeCardID = command.cardID
            switch failure {
            case .offline:
                pending = command
                notice = .offline
            case .missing:
                remove(command.cardID)
                notice = .failed(.missing)
            default:
                notice = .failed(failure)
            }
        }
    }

    // MARK: Helpers

    private func replace(_ card: CompanyBoardCard) {
        if let index = cards.firstIndex(where: { $0.id == card.id }) {
            if card.archived { cards.remove(at: index) } else { cards[index] = card }
        } else {
            opened[card.id] = card
        }
        if opened[card.id] != nil { opened[card.id] = card }
    }

    private func remove(_ cardID: String) {
        cards.removeAll { $0.id == cardID }
        opened[cardID] = nil
        activity[cardID] = nil
    }

    static func failure(_ error: any Error) -> CompanyBoardFailure {
        if let failure = error as? CompanyBoardFailure { return failure }
        if let failure = error as? NativeDomainClientFailure { return CompanyBoardFailure(failure) }
        if error is CancellationError { return .offline }
        if error is URLError { return .offline }
        return .invalid
    }
}
