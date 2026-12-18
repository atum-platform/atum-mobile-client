import Combine
import Foundation

/// P-4b: the open Team Space's Marketplace (`atum.company-store/1`), cached per
/// company for one account. Mirrors `CompanyWorkspaceThemeStore`.
///
/// - Only `activeCompanyID`'s answer is ever published; Personal space selects
///   `nil`, so it never shows a Marketplace.
/// - A late answer lands only under its own company's key: switching
///   `A → Personal → B` while A is in flight never shows A's catalog over
///   Personal or B.
/// - A new account, a sign-out or a new client wipes the cache and bumps
///   `generation`, so every answer from the prior scope is dropped.
/// - A refused catalog (403, 404, malformed, foreign) hides the page for that
///   company. A transport failure hides it too, unless an earlier answer is
///   held, which stays on screen marked `refreshFailed`. A failed team read
///   keeps the catalog with no agents.
@MainActor public final class CompanyMarketplaceStore: ObservableObject {
    public enum Entry: Equatable, Sendable {
        case loaded(CompanyMarketplaceSnapshot)
        case unavailable
    }

    @Published public private(set) var activeCompanyID: NativeID?
    @Published public private(set) var active: CompanyMarketplaceSnapshot?
    public private(set) var accountID: String?
    public private(set) var generation: UInt64 = 0

    private var api: (any CompanyMarketplaceAPI)?
    private var cache = [NativeID: Entry]()
    private var reads = [NativeID: Task<Void, Never>]()

    public init() {}

    /// The page shows only for the open company, once its catalog answered with
    /// something to show (never a dead tab).
    public func isAvailable(for companyID: String?) -> Bool {
        snapshot(for: companyID)?.hasContent == true
    }

    /// The snapshot for `companyID`, only while it is the open company.
    public func snapshot(for companyID: String?) -> CompanyMarketplaceSnapshot? {
        guard let companyID, activeCompanyID?.rawValue == companyID else { return nil }
        return active
    }

    /// Binds the account and its client. Any change wipes every cached answer.
    public func bind(accountID: String?, api: (any CompanyMarketplaceAPI)?) {
        let nextAPI = accountID == nil ? nil : api
        guard self.accountID != accountID || self.api !== nextAPI else { return }
        self.accountID = accountID
        self.api = nextAPI
        generation &+= 1
        cache.removeAll()
        for read in reads.values { read.cancel() }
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

    /// Pull to refresh: re-reads the open company and waits for the answer.
    public func refreshNow() async {
        await scheduleRefresh()?.value
    }

    /// Capture the open company and client before yielding. A queued read must
    /// never borrow a replacement account's authorization.
    @discardableResult
    public func scheduleRefresh() -> Task<Void, Never>? {
        guard let companyID = activeCompanyID, let api else { return nil }
        let epoch = generation
        reads[companyID]?.cancel()
        let isCurrent: NativeDispatchGate = { [weak self] in
            self?.generation == epoch && !Task.isCancelled
        }
        let read = Task { @MainActor [weak self] in
            guard isCurrent() else { return }
            defer { if isCurrent() { self?.reads[companyID] = nil } }
            let catalog: CompanyStoreCatalog
            do {
                catalog = try await api.companyStoreCatalog(companyID: companyID, isCurrent: isCurrent)
            } catch {
                guard !Self.isDropped(error), isCurrent(), let self else { return }
                self.recordFailure(companyID, keepsPrior: !(error is CompanyMarketplaceRefused))
                return
            }
            guard isCurrent() else { return }
            var agents: [CompanyStoreAgent] = []
            do {
                agents = try await api.companyStoreAgents(companyID: companyID, isCurrent: isCurrent).agents
            } catch {
                if Self.isDropped(error) { return }
                // The catalog stands on its own; the team section just stays empty.
            }
            guard isCurrent(), let self else { return }
            self.cache[companyID] = .loaded(CompanyMarketplaceSnapshot(catalog: catalog, agents: agents))
            self.publishActive()
        }
        reads[companyID] = read
        return read
    }

    private static func isDropped(_ error: any Error) -> Bool {
        if error is CancellationError || error is NativeDispatchBlocked { return true }
        return (error as? NativeDomainClientFailure) == .cancelled
    }

    private func recordFailure(_ companyID: NativeID, keepsPrior: Bool) {
        if keepsPrior, case var .loaded(snapshot)? = cache[companyID] {
            snapshot.refreshFailed = true
            cache[companyID] = .loaded(snapshot)
        } else {
            cache[companyID] = .unavailable
        }
        publishActive()
    }

    private func publishActive() {
        var next: CompanyMarketplaceSnapshot?
        if let companyID = activeCompanyID, case let .loaded(snapshot)? = cache[companyID] { next = snapshot }
        if active != next { active = next }
    }
}
