import Combine
import Foundation

/// Slice T (`T-M`): the open Team Space's logo-derived theme, cached per company
/// for one account.
///
/// - Only `activeCompanyID`'s tokens are ever published; Personal space selects
///   `nil`, so it always paints the neutral Atum Kit palette.
/// - A late answer lands only under its own company's key: switching
///   `A → Personal → B` while A is in flight never paints A's tokens over
///   Personal or B.
/// - A new account, a sign-out or a new client wipes the cache and bumps
///   `generation`, so every answer from the prior scope is dropped.
/// - Every failure (403, 404, transport, malformed or foreign answer) reads as
///   no theme for that company only.
@MainActor public final class CompanyWorkspaceThemeStore: ObservableObject {
    @Published public private(set) var activeCompanyID: NativeID?
    @Published public private(set) var activeTokens: CompanyWorkspaceThemeTokens?
    public private(set) var accountID: String?
    public private(set) var generation: UInt64 = 0

    private var api: (any CompanyWorkspaceThemeAPI)?
    private var cache = [NativeID: CompanyWorkspaceThemeTokens]()
    private var reads = [NativeID: Task<Void, Never>]()

    public init() {}

    /// The tokens to paint for `companyID`, only while it is the open company.
    public func tokens(for companyID: String?) -> CompanyWorkspaceThemeTokens? {
        guard let companyID, activeCompanyID?.rawValue == companyID else { return nil }
        return activeTokens
    }

    /// Binds the account and its client. Any change wipes every cached theme.
    public func bind(accountID: String?, api: (any CompanyWorkspaceThemeAPI)?) {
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
            let tokens: CompanyWorkspaceThemeTokens?
            do {
                let view = try await api.companyWorkspaceTheme(companyID: companyID, isCurrent: isCurrent)
                tokens = view.companyId == companyID ? view.theme.activeTokens : nil
            } catch is CancellationError, is NativeDispatchBlocked, NativeDomainClientFailure.cancelled {
                return
            } catch {
                tokens = nil
            }
            guard isCurrent(), let self else { return }
            self.cache[companyID] = tokens
            self.publishActive()
        }
        reads[companyID] = read
        return read
    }

    private func publishActive() {
        let next = activeCompanyID.flatMap { cache[$0] }
        if activeTokens != next { activeTokens = next }
    }
}
