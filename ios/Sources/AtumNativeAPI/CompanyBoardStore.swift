import Foundation
import Observation

/// What one company's Board draws: its open (unarchived) cards, in the
/// server's order, with any card this phone changed since folded in.
public struct CompanyBoardSnapshot: Equatable, Sendable {
    public let board: CompanyBoardSummary
    public internal(set) var cards: [CompanyBoardCard]
    /// A later refresh failed in transport; the last good board stays on screen.
    public internal(set) var refreshFailed = false

    public init(board: CompanyBoardSummary, cards: [CompanyBoardCard]) {
        self.board = board
        self.cards = cards.filter { !$0.archived }
    }

    public func card(id: String) -> CompanyBoardCard? { cards.first { $0.id == id } }

    /// The cards shown, all or only the viewer's own (Mine).
    public func cards(owner: String?) -> [CompanyBoardCard] {
        guard let owner else { return cards }
        return cards.filter { $0.isOwned(by: owner) }
    }

    /// One column's cards, all or the viewer's own.
    public func cards(in column: CompanyBoardColumn, owner: String?) -> [CompanyBoardCard] {
        cards(owner: owner).filter { $0.status == column }
    }

    /// Board order; Suggested only while it holds a card (desktop hides an empty one).
    public func columns(owner: String?) -> [CompanyBoardColumn] {
        CompanyBoardColumn.allCases.filter { $0 != .suggested || !cards(in: .suggested, owner: owner).isEmpty }
    }

    /// Inserts a new card on top, replaces a known one in place (never with an
    /// older revision), and drops one that is now archived.
    mutating func reconcile(_ card: CompanyBoardCard) {
        if let index = cards.firstIndex(where: { $0.cardID == card.cardID }) {
            guard card.revision >= cards[index].revision else { return }
            if card.archived { cards.remove(at: index) } else { cards[index] = card }
        } else if !card.archived {
            cards.insert(card, at: 0)
        }
    }
}

/// What the Board page draws for the open company.
public enum CompanyBoardState: Equatable, Sendable {
    /// The first read is in flight.
    case loading
    /// Refused (403, 404, malformed), never read, or the first read failed.
    case unavailable
    case loaded(CompanyBoardSnapshot)
}

/// What a Board command did, for the page to say.
public enum CompanyBoardMutationOutcome: Equatable, Sendable {
    case applied(CompanyBoardCard)
    /// Someone else changed the card first; the board now shows `currentCard`.
    case conflict(CompanyBoardCard)
    /// Refused, malformed or not sent; nothing changed.
    case failed
    /// The account, client or company changed while it was in flight.
    case dropped
}

/// Team Space › Board (`atum.company-board/1.1`), cached per company for one
/// account. Mirrors `CompanyMarketplaceStore` and `CompanyWorkspaceThemeStore`.
///
/// - Only `activeCompanyID`'s board is ever published; Personal space selects
///   `nil`, so it never shows a board.
/// - A late answer lands only under its own company's key: switching
///   `A → Personal → B` while A is in flight never shows A's cards over
///   Personal or B. A command's answer lands under the company it was sent to.
/// - A new account, a sign-out or a new client wipes every cached board,
///   cancels reads in flight and bumps `generation`, so every answer from the
///   prior scope is dropped.
/// - A refusal hides the board (the honest unavailable state). A transient
///   outage keeps the last good board and sets `refreshFailed`; a first read
///   that fails shows unavailable.
@available(macOS 14.0, *)
@MainActor @Observable public final class CompanyBoardStore {
    public enum Entry: Equatable, Sendable {
        case loaded(CompanyBoardSnapshot)
        case unavailable
    }

    public private(set) var activeCompanyID: NativeID?
    public private(set) var active: Entry?
    /// The open company's first read is in flight (nothing cached yet).
    public private(set) var activeLoading = false
    public private(set) var accountID: String?
    public private(set) var generation: UInt64 = 0

    @ObservationIgnored private var api: (any CompanyBoardAPI)?
    @ObservationIgnored private var cache = [NativeID: Entry]()
    private struct Read {
        let id: UUID
        let task: Task<Void, Never>
        // Only changes concurrent with this read survive omission from its pages.
        var changed = Set<NativeID>()
    }
    @ObservationIgnored private var reads = [NativeID: Read]()
    /// Cards this phone archived, by revision, so an older page cannot bring one back.
    @ObservationIgnored private var archived = [NativeID: [NativeID: Int64]]()

    public init() {}

    /// The open company's board, only while `companyID` is the open company.
    public func state(for companyID: String?) -> CompanyBoardState {
        guard let companyID, activeCompanyID?.rawValue == companyID else { return .unavailable }
        switch active {
        case let .loaded(snapshot)?: return .loaded(snapshot)
        case .unavailable?: return .unavailable
        case nil: return activeLoading ? .loading : .unavailable
        }
    }

    public func snapshot(for companyID: String?) -> CompanyBoardSnapshot? {
        if case let .loaded(snapshot) = state(for: companyID) { return snapshot }
        return nil
    }

    /// Binds the account and its client. Any change wipes every cached board.
    public func bind(accountID: String?, api: (any CompanyBoardAPI)?) {
        let nextAPI = accountID == nil ? nil : api
        guard self.accountID != accountID || self.api !== nextAPI else { return }
        self.accountID = accountID
        self.api = nextAPI
        generation &+= 1
        cache.removeAll()
        archived.removeAll()
        for read in reads.values { read.task.cancel() }
        reads.removeAll()
        activeCompanyID = nil
        publishActive()
    }

    public func signOut() { bind(accountID: nil, api: nil) }

    /// The company Team Space shows, or `nil` for Personal space.
    public func select(companyID: NativeID?) {
        let resolved = accountID == nil ? nil : companyID
        if activeCompanyID != resolved { activeCompanyID = resolved }
        publishActive()
    }

    /// Capture the page's generation when constructing a SwiftUI action, before queuing it.
    public func isCurrent(companyID: String, generation: UInt64) -> Bool {
        generation == self.generation && activeCompanyID?.rawValue == companyID
    }

    /// Pull to refresh: re-reads the open company's board and waits for it.
    public func refreshNow() async {
        guard !Task.isCancelled, let read = scheduleRefresh() else { return }
        await withTaskCancellationHandler {
            await read.value
        } onCancel: {
            read.cancel()
        }
    }

    /// A refresh action retained by SwiftUI must still belong to its original page.
    public func refreshNow(for companyID: String, generation: UInt64) async {
        guard isCurrent(companyID: companyID, generation: generation) else { return }
        await refreshNow()
    }

    /// Reads every page of the open company's board (open cards, 100 a page,
    /// up to `CompanyBoardContract.maximumPages`). The company, client and
    /// generation are captured before yielding, so a queued read never borrows
    /// a replacement account's authorization.
    @discardableResult
    public func scheduleRefresh() -> Task<Void, Never>? {
        guard let companyID = activeCompanyID, let api else { return nil }
        let epoch = generation
        let readID = UUID()
        reads[companyID]?.task.cancel()
        let isCurrent: NativeDispatchGate = { [weak self] in
            self?.reads[companyID]?.id == readID && self?.generation == epoch && !Task.isCancelled
        }
        let read = Task { @MainActor [weak self] in
            defer {
                if let self, self.reads[companyID]?.id == readID {
                    self.reads[companyID] = nil
                    self.publishActive()
                }
            }
            guard isCurrent() else { return }
            var board: CompanyBoardSummary?
            var cards = [CompanyBoardCard]()
            var seen = Set<NativeID>()
            var cursor: String?
            do {
                for _ in 0..<CompanyBoardContract.maximumPages {
                    let page = try await api.companyBoardPage(companyID: companyID, cursor: cursor,
                                                              isCurrent: isCurrent)
                    guard isCurrent() else { return }
                    // Every page must be the same board.
                    if let board, board.boardID != page.board.boardID { throw CompanyBoardRefused() }
                    board = board ?? page.board
                    for card in page.cards where seen.insert(card.cardID).inserted { cards.append(card) }
                    guard let next = page.nextCursor, next != cursor else { break }
                    cursor = next
                }
            } catch {
                guard !Self.isDropped(error), isCurrent(), let self else { return }
                self.recordFailure(companyID, keepsPrior: Self.isTransient(error))
                return
            }
            guard isCurrent(), let self, let board else { return }
            self.land(CompanyBoardSnapshot(board: board, cards: cards), for: companyID)
        }
        reads[companyID] = Read(id: readID, task: read)
        publishActive()
        return read
    }

    // MARK: Cards

    /// A board link names a card not on the open board yet: read it alone.
    /// Returns nil when it cannot be read or the scope moved on.
    public func loadCard(companyID: NativeID, cardID: NativeID) async -> CompanyBoardCard? {
        guard let api, activeCompanyID == companyID, !Task.isCancelled,
              case .loaded? = cache[companyID] else { return nil }
        let epoch = generation
        let isCurrent: NativeDispatchGate = { [weak self] in
            self?.generation == epoch && self?.activeCompanyID == companyID && !Task.isCancelled
        }
        do {
            let card = try await api.companyBoardCard(companyID: companyID, cardID: cardID, isCurrent: isCurrent)
            guard isCurrent(), card.companyID == companyID, card.cardID == cardID else { return nil }
            reconcile(card, in: companyID)
            return snapshot(for: companyID.rawValue)?.card(id: cardID.rawValue)
        } catch {
            if generation == epoch { handleDenial(error, in: companyID) }
            return nil
        }
    }

    // MARK: Commands

    public func createCard(title: String) async -> CompanyBoardMutationOutcome {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return await dispatch { _ in .create(title: title) }
    }

    /// Edits title, description, status or priority at the card's current revision.
    public func patchCard(_ card: CompanyBoardCard, _ patch: CompanyBoardPatch) async -> CompanyBoardMutationOutcome {
        // Do not silently rebase a text draft over a teammate's intervening edit.
        if let current = snapshot(for: card.companyID.rawValue)?.card(id: card.id),
           current.revision != card.revision,
           (patch.title != nil && current.title != card.title
            || patch.description != nil && current.description != card.description) {
            return .conflict(current)
        }
        return await send(card) { .patch(expectedRevision: $0, patch) }
    }

    /// Accepts a Suggested card into To do (or In progress, Blocked).
    public func acceptCard(_ card: CompanyBoardCard,
                           status: CompanyBoardColumn = .toDo) async -> CompanyBoardMutationOutcome {
        await send(card) { .accept(expectedRevision: $0, status: status) }
    }

    public func toggleChecklistItem(_ card: CompanyBoardCard,
                                    item: CompanyBoardChecklistItem) async -> CompanyBoardMutationOutcome {
        await send(card) { .checklist(expectedRevision: $0, .setDone(itemID: item.itemID, done: !item.done)) }
    }

    public func addChecklistItem(_ card: CompanyBoardCard, text: String) async -> CompanyBoardMutationOutcome {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let current = snapshot(for: card.companyID.rawValue)?.card(id: card.id) else { return .failed }
        return await send(current) {
            .checklist(expectedRevision: $0, .add(itemID: CompanyBoardCommand.newID(), text: text,
                                                 order: current.checklist.count))
        }
    }

    public func archiveCard(_ card: CompanyBoardCard) async -> CompanyBoardMutationOutcome {
        await send(card) { .archive(expectedRevision: $0) }
    }

    /// The card at the revision this phone holds now, so a command never sends a
    /// revision older than the board it was tapped on.
    private func send(_ card: CompanyBoardCard,
                      _ operation: @escaping (Int64) -> CompanyBoardCommand.Operation) async
        -> CompanyBoardMutationOutcome {
        guard card.companyID == activeCompanyID,
              let current = snapshot(for: card.companyID.rawValue)?.card(id: card.id) else { return .failed }
        return await dispatch(cardID: current.cardID) { _ in operation(current.revision) }
    }

    private func dispatch(cardID: NativeID = CompanyBoardCommand.newID(),
                      _ operation: (NativeID) -> CompanyBoardCommand.Operation) async -> CompanyBoardMutationOutcome {
        guard let companyID = activeCompanyID, let api, case .loaded? = cache[companyID],
              let command = try? CompanyBoardCommand(cardID: cardID, operation: operation(cardID)) else {
            return .failed
        }
        let epoch = generation
        // A dismissed sheet must not stop a command it already sent; only a new scope drops it.
        let isCurrent: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.generation == epoch && self.snapshot(for: companyID.rawValue) != nil
        }
        let result: CompanyBoardCommandResult
        do {
            result = try await api.companyBoardCommand(companyID: companyID, command: command, isCurrent: isCurrent)
        } catch {
            guard generation == epoch else { return .dropped }
            handleDenial(error, in: companyID)
            return activeCompanyID == companyID ? .failed : .dropped
        }
        guard generation == epoch else { return .dropped }
        guard result.card.companyID == companyID, result.card.cardID == cardID else { return .failed }
        reconcile(result.card, in: companyID)
        guard isCurrent() else { return .dropped }
        switch result {
        case let .applied(card, _): return .applied(card)
        case let .conflict(card, _, _): return .conflict(card)
        }
    }

    // MARK: Cache

    private func reconcile(_ card: CompanyBoardCard, in companyID: NativeID) {
        guard case var .loaded(snapshot)? = cache[companyID], card.boardID == snapshot.board.boardID,
              card.revision > (archived[companyID]?[card.cardID] ?? 0),
              card.revision >= (snapshot.card(id: card.id)?.revision ?? 0) else { return }
        if card.archived { archived[companyID, default: [:]][card.cardID] = card.revision }
        reads[companyID]?.changed.insert(card.cardID)
        snapshot.reconcile(card)
        cache[companyID] = .loaded(snapshot)
        publishActive()
    }

    /// A fresh board replaces the cached one, except that a card this phone has
    /// already seen at a newer revision (or archived) keeps that state.
    private func land(_ fresh: CompanyBoardSnapshot, for companyID: NativeID) {
        var next = fresh
        if case let .loaded(previous)? = cache[companyID], previous.board.boardID == fresh.board.boardID {
            let known = Dictionary(uniqueKeysWithValues: previous.cards.map { ($0.cardID, $0) })
            next.cards = next.cards.map { card in
                guard let newer = known[card.cardID], newer.revision > card.revision else { return card }
                return newer
            }
            if let changed = reads[companyID]?.changed, !changed.isEmpty {
                let listed = Set(fresh.cards.map(\.cardID))
                next.cards.insert(contentsOf: previous.cards.filter {
                    changed.contains($0.cardID) && !listed.contains($0.cardID)
                }, at: 0)
            }
        }
        let gone = archived[companyID] ?? [:]
        next.cards.removeAll { card in gone[card.cardID].map { $0 >= card.revision } ?? false }
        cache[companyID] = .loaded(next)
        publishActive()
    }

    private static func isDropped(_ error: any Error) -> Bool {
        if error is CancellationError || error is NativeDispatchBlocked { return true }
        return (error as? NativeDomainClientFailure) == .cancelled || (error as? URLError)?.code == .cancelled
    }

    private static func isTransient(_ error: any Error) -> Bool {
        error is URLError || (error as? NativeDomainClientFailure) == .transportUnavailable
    }

    private func handleDenial(_ error: any Error, in companyID: NativeID) {
        guard (error as? CompanyBoardRefused)?.accessDenied == true else { return }
        reads.removeValue(forKey: companyID)?.task.cancel()
        recordFailure(companyID, keepsPrior: false)
    }

    private func recordFailure(_ companyID: NativeID, keepsPrior: Bool) {
        if keepsPrior, case var .loaded(snapshot)? = cache[companyID] {
            snapshot.refreshFailed = true
            cache[companyID] = .loaded(snapshot)
        } else {
            cache[companyID] = .unavailable
            archived[companyID] = nil
        }
        publishActive()
    }

    private func publishActive() {
        var next: Entry?
        var loading = false
        if let companyID = activeCompanyID {
            next = cache[companyID]
            loading = next == nil && reads[companyID] != nil
        }
        if active != next { active = next }
        if activeLoading != loading { activeLoading = loading }
    }
}
