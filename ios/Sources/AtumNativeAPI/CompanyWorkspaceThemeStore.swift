import Foundation
import Observation

/// What a theme write came to, for the settings notice.
public enum CompanyWorkspaceThemeWriteOutcome: Equatable, Sendable {
    /// Saved and published at once (Team Space re-tints).
    case saved(CompanyWorkspaceTheme)
    /// Not an owner or admin (or writes are off on this server).
    case forbidden
    /// The logo or theme moved elsewhere; the theme is being re-read.
    case conflict
    /// Not sent, unreadable or lost; a sent write is re-read, never replayed.
    case failed
}

/// Slice T: the open Team Space's logo-derived theme, cached per company for
/// one account; `T-M2` adds the owner/admin write.
///
/// - Only `activeCompanyID`'s theme is ever published; Personal space selects
///   `nil`, so it always paints the neutral Atum Kit palette.
/// - A late answer lands only under its own company's key: switching
///   `A → Personal → B` while A is in flight never paints A's tokens over
///   Personal or B.
/// - A new account, a sign-out or a new client wipes the cache and bumps
///   `generation`, so every answer from the prior scope is dropped.
/// - Every read failure (403, 404, transport, malformed or foreign answer)
///   reads as no theme for that company only, unless a write saved a newer
///   theme while the read was in flight (Desktop `workspace-theme.ts:168`).
/// - Revisions only move forward: an answer with an older `avatarRevision` or
///   `themeRevision` than the cached one is dropped (Desktop `:154`).
/// - A write is sent once. A conflict or a lost answer (which may have
///   committed) re-reads the theme instead of replaying the write.
@available(macOS 14.0, *)
@MainActor @Observable public final class CompanyWorkspaceThemeStore {
    public private(set) var activeCompanyID: NativeID?
    public private(set) var activeTheme: CompanyWorkspaceTheme?
    /// Always `activeTheme?.activeTokens`: what Team Space paints.
    public private(set) var activeTokens: CompanyWorkspaceThemeTokens?
    /// The company whose write is in flight (at most one at a time).
    public private(set) var writingCompanyID: NativeID?
    public private(set) var accountID: String?
    public private(set) var generation: UInt64 = 0

    @ObservationIgnored private var api: (any CompanyWorkspaceThemeAPI)?
    @ObservationIgnored private var cache = [NativeID: CompanyWorkspaceTheme]()
    @ObservationIgnored private var reads = [NativeID: Task<Void, Never>]()
    /// Bumped by every saved write, so a read that started before it cannot erase it.
    @ObservationIgnored private var savedWrites = [NativeID: UInt64]()

    public init() {}

    /// The tokens to paint for `companyID`, only while it is the open company.
    public func tokens(for companyID: String?) -> CompanyWorkspaceThemeTokens? {
        theme(for: companyID)?.activeTokens
    }

    /// The theme (any state) of `companyID`, only while it is the open company.
    /// Nil until `/theme` answers, and on an older server or any unreadable answer.
    public func theme(for companyID: String?) -> CompanyWorkspaceTheme? {
        guard let companyID, activeCompanyID?.rawValue == companyID else { return nil }
        return activeTheme
    }

    /// Check the scope captured by a settings action before asynchronous logo work.
    public func isCurrent(companyID: String, generation: UInt64) -> Bool {
        self.generation == generation && activeCompanyID?.rawValue == companyID
    }

    /// Binds the account and its client. Any change wipes every cached theme.
    public func bind(accountID: String?, api: (any CompanyWorkspaceThemeAPI)?) {
        let nextAPI = accountID == nil ? nil : api
        guard self.accountID != accountID || self.api !== nextAPI else { return }
        self.accountID = accountID
        self.api = nextAPI
        generation &+= 1
        cache.removeAll()
        savedWrites.removeAll()
        for read in reads.values { read.cancel() }
        reads.removeAll()
        writingCompanyID = nil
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
        let writesBefore = savedWrites[companyID, default: 0]
        reads[companyID]?.cancel()
        let isCurrent: NativeDispatchGate = { [weak self] in
            self?.generation == epoch && !Task.isCancelled
        }
        let read = Task { @MainActor [weak self] in
            guard isCurrent() else { return }
            defer { if isCurrent() { self?.reads[companyID] = nil } }
            let theme: CompanyWorkspaceTheme?
            do {
                let view = try await api.companyWorkspaceTheme(companyID: companyID, isCurrent: isCurrent)
                theme = view.companyId == companyID ? view.theme : nil
            } catch is CancellationError, is NativeDispatchBlocked, NativeDomainClientFailure.cancelled {
                return
            } catch {
                theme = nil
            }
            guard isCurrent(), let self else { return }
            if let theme {
                self.adopt(theme, companyID: companyID)
            } else if self.savedWrites[companyID, default: 0] == writesBefore {
                // A delayed refusal must not erase a write saved meanwhile.
                self.cache[companyID] = nil
                self.publishActive()
            }
        }
        reads[companyID] = read
        return read
    }

    /// Owners and admins: sets or resets the open company's theme against the
    /// cached revisions. Only the open company of this account and client, with
    /// a theme already read, can be written, one write at a time; an answer that
    /// lands after the account, client or open company changed is dropped.
    public func write(companyID: NativeID, action: CompanyWorkspaceThemeWriteAction,
                      requestID: String = UUID().uuidString) async -> CompanyWorkspaceThemeWriteOutcome {
        let epoch = generation
        guard accountID != nil, activeCompanyID == companyID, writingCompanyID == nil,
              let current = cache[companyID], let api,
              let request = try? CompanyWorkspaceThemeWriteRequest(
                  requestId: requestID, expectedAvatarRevision: current.avatarRevision,
                  expectedThemeRevision: current.themeRevision, action: action)
        else { return .failed }
        let isCurrent: NativeDispatchGate = { [weak self] in
            self?.generation == epoch && self?.activeCompanyID == companyID
        }
        writingCompanyID = companyID
        let result: Result<CompanyWorkspaceThemeWriteResult, any Error>
        do {
            result = .success(try await api.updateCompanyWorkspaceTheme(companyID: companyID, request: request,
                                                                        isCurrent: isCurrent))
        } catch {
            result = .failure(error)
        }
        // A rebind already cleared the flag (and everything else) for its new scope.
        guard generation == epoch else { return .failed }
        writingCompanyID = nil
        // Another company is open now; its next select re-reads this one's theme.
        guard activeCompanyID == companyID else { return .failed }
        switch result {
        case let .success(.saved(view)):
            guard view.companyId == companyID else {
                scheduleRefresh()
                return .failed
            }
            savedWrites[companyID, default: 0] &+= 1
            adopt(view.theme, companyID: companyID)
            return .saved(view.theme)
        case .success(.forbidden):
            return .forbidden
        case .success(.conflict):
            scheduleRefresh()
            return .conflict
        case .failure:
            // A lost answer may have committed: read the revisions, never replay.
            scheduleRefresh()
            return .failed
        }
    }

    /// Stores `theme` unless the cached one is newer on either revision.
    private func adopt(_ theme: CompanyWorkspaceTheme, companyID: NativeID) {
        if let prior = cache[companyID],
           prior.avatarRevision > theme.avatarRevision || prior.themeRevision > theme.themeRevision {
            return
        }
        cache[companyID] = theme
        publishActive()
    }

    private func publishActive() {
        let next = activeCompanyID.flatMap { cache[$0] }
        if activeTheme != next { activeTheme = next }
        let tokens = next?.activeTokens
        if activeTokens != tokens { activeTokens = tokens }
    }
}
