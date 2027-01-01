import AtumChat
import CryptoKit
import Foundation
import Observation

/// Both Work hosts use the same account capability. Only the server can grant it.
public protocol MobileWorkPlatformAPI: AnyObject, Sendable {
    @MainActor func meWithWorkCapabilities(
        for account: OIDCRestoredAccount?, dispatchGate: @escaping NativeDispatchGate
    ) async throws -> MobileWorkNativeMeResponse
}

extension NativeDomainClient: MobileWorkPlatformAPI {}

/// Preserve the on-disk deletion marker for existing installations. The
/// phone approval keys are shared with Company Work.
public struct MobileWorkPendingWipeStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let keyPrefix: String

    public init(
        defaults: UserDefaults = .standard,
        keyPrefix: String = "atum.mobile-work.pending-key-wipe.v1."
    ) {
        self.defaults = defaults
        self.keyPrefix = keyPrefix
    }

    public static func ownerDigest(for owner: String) -> String {
        SHA256.hash(data: Data(owner.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func storageKey(for owner: String) -> String {
        keyPrefix + Self.ownerDigest(for: owner)
    }

    public func isWipePending(for owner: String) -> Bool {
        defaults.bool(forKey: storageKey(for: owner))
    }

    public func markWipePending(for owner: String) {
        defaults.set(true, forKey: storageKey(for: owner))
    }

    public func clearWipePending(for owner: String) {
        defaults.removeObject(forKey: storageKey(for: owner))
    }
}

/// Personal Work needs one account read. The selected host owns its own
/// connection and content. Changing clients or going offline cancels the read.
@available(macOS 14.0, *)
@MainActor @Observable
public final class MobileWorkStore {
    public private(set) var accountID: String?
    public private(set) var accountGeneration: UInt64 = 0
    public private(set) var capabilities: MobileWorkMeCapabilities?

    @ObservationIgnored private var platform: (any MobileWorkPlatformAPI)?
    @ObservationIgnored private var owner: OIDCRestoredAccount?
    @ObservationIgnored private(set) var probe: Task<Void, Never>?
    private let pendingWipeStore: MobileWorkPendingWipeStore

    public init(pendingWipeStore: MobileWorkPendingWipeStore = .init()) {
        self.pendingWipeStore = pendingWipeStore
    }

    public func reset() {
        accountGeneration &+= 1
        probe?.cancel()
        probe = nil
        accountID = nil
        owner = nil
        platform = nil
        capabilities = nil
    }

    /// Coalesce the initial shell and sign-in callbacks. A rebind after an
    /// inconclusive response may retry. The client reconciles the OIDC account.
    public func bind(accountID: String, account: OIDCRestoredAccount, platform: any MobileWorkPlatformAPI,
                     onAccessDenied: @escaping @MainActor () -> Void) {
        if self.accountID != accountID || owner != account || self.platform !== platform {
            reset()
            self.accountID = accountID
            owner = account
            self.platform = platform
        }
        guard probe == nil, capabilities == nil else { return }
        let generation = accountGeneration
        let allowed: NativeDispatchGate = { [weak self] in
            self?.accountGeneration == generation && !Task.isCancelled
        }
        probe = Task { [weak self] in
            guard allowed() else { return }
            let me = try? await platform.meWithWorkCapabilities(for: account, dispatchGate: allowed)
            guard let self, allowed() else { return }
            self.probe = nil
            self.apply(me, onAccessDenied: onAccessDenied)
        }
    }

    private func apply(_ me: MobileWorkNativeMeResponse?, onAccessDenied: @MainActor () -> Void) {
        // The shell's beta flag can come from a previous session. Require the
        // live answer for the bound principal to agree before exposing Work.
        guard let me, let owner, me.principal == owner.principal,
              me.issuer == owner.issuer, me.subject == owner.subject else {
            capabilities = nil
            return
        }
        guard me.betaFeatures,
              MobileWorkCapabilityGate.evaluate(me: me, accountSignedIn: true, space: .personal).isEnabled else {
            capabilities = nil
            // Missing capabilities can mean negotiation is still unavailable.
            // Only an explicit negative answer authorizes destructive cleanup.
            if !me.betaFeatures || (me.capabilities != nil && me.capabilities?.account.workRelay?.entitled != true) {
                onAccessDenied()
            }
            return
        }
        capabilities = me.capabilities
    }

    public func isKeyWipePending(for owner: String) -> Bool {
        pendingWipeStore.isWipePending(for: owner)
    }

    /// Write ahead of the first vault attempt so a process exit cannot lose
    /// an owed key deletion. Keep a different account bound.
    @discardableResult
    public func wipeForAccountDeletion(owner: String, vault: any PhoneApprovalKeyVault) -> Bool {
        pendingWipeStore.markWipePending(for: owner)
        if accountID == owner || self.owner?.principal.rawValue == owner { reset() }
        return retryPendingKeyWipe(owner: owner, vault: vault)
    }

    @discardableResult
    public func retryPendingKeyWipe(owner: String, vault: any PhoneApprovalKeyVault) -> Bool {
        guard isKeyWipePending(for: owner) else { return true }
        guard vault.wipe(owner: owner) || vault.wipe(owner: owner) else { return false }
        pendingWipeStore.clearWipePending(for: owner)
        return true
    }
}
