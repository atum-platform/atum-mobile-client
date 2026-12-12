import AtumChat
import Foundation
import Observation

/// The standard Account and Settings sections of an integrated app's side
/// panel (account-settings plan, slice 1). Desktop reference:
/// `apps/desktop/src/matrix/app-bots/account-state.ts` (atum-desktop #359).
///
/// Nothing here names an app. Every branch reads a declared catalog property
/// (`link.mode`, `bot.transport_mode`, `bot.guest_enabled`) or a live read,
/// never an app slug, name or URL.
///
/// Three things stay apart (plan §2): the Atum connection (the link between
/// accounts), the chat permission (consent to the disclosure) and the app's
/// own sign-in (which Atum cannot read).
///
/// Mutation outcomes are only confirmed or unknown (plan §4.2, R3-B): there is
/// no "failed, nothing changed", because a lost answer can follow a committed
/// change. A failed read is a read state, never an outcome.
public enum AppManagePolicy {
    /// Plan §4.3: for a Bot API app, withdrawing the chat permission is honest
    /// only once the platform refuses signed pages after withdrawal (migration
    /// 0630). Until the coordinator verifies 0630 live in production, Bot API
    /// apps show their permission state without the Withdraw action. The one
    /// predicate to flip (desktop `BOT_API_WITHDRAW_ENFORCED`); it reads the
    /// declared transport, never an app's identity.
    public static let botAPIWithdrawEnforced = false

    /// While a Disconnect or Withdraw may have reached the platform and no
    /// fresh read has settled it, no page of the app opens from this phone.
    public static func closingPages(_ state: AppPanelPagesPolicy.State) -> AppPanelPagesPolicy.State {
        guard case let .pages(pages) = state else { return state }
        return .pages(pages.map {
            AppPanelPagesPolicy.Page(id: $0.id, label: $0.label, glyph: $0.glyph, opens: false)
        })
    }
}

/// The declared catalog facts the sections read. Nothing identifies the app.
public struct AppManageFacts: Equatable, Hashable, Sendable {
    public enum Transport: Equatable, Hashable, Sendable { case legacyTurn, botAPI }

    public let linkMode: AppLink.Mode
    public let linkState: AppLink.State
    public let hasBot: Bool
    public let transport: Transport
    public let guestEnabled: Bool
    /// The bot's current disclosure version; nil without a bot.
    public let disclosureVersion: Int64?
    public let available: Bool
    public let consent: AppBotDescriptor.Consent?

    public init(app: AppDescriptor) {
        linkMode = app.link.mode
        linkState = app.link.state
        hasBot = app.bot != nil
        transport = app.bot?.transportMode == .botAPI ? .botAPI : .legacyTurn
        guestEnabled = app.bot?.guestEnabled == true
        disclosureVersion = app.bot?.disclosureVersion
        available = app.availability == .available
        consent = app.bot?.consent
    }

    /// The Account section is the Atum connection: only for apps that declare one.
    public var accountShown: Bool { linkMode == .externalAccount }
    /// The Settings section's Permissions screen is the chat permission: only for apps with a bot.
    public var settingsShown: Bool { hasBot }
}

/// What a confirmation is bound to when its dialog opens (plan §4.2 step 1):
/// the account generation and installation, the app, its version and the
/// room. A confirm or an answer under a different binding is dropped and
/// nothing is reported.
public struct AppManageBinding: Equatable, Hashable, Sendable {
    public let accountGeneration: UInt64
    public let accountKey: String
    public let appID: String
    public let appVersionID: String
    public let roomID: String?

    public init(accountGeneration: UInt64, accountKey: String, appID: String, appVersionID: String,
                roomID: String?) {
        self.accountGeneration = accountGeneration
        self.accountKey = accountKey
        self.appID = appID
        self.appVersionID = appVersionID
        self.roomID = roomID
    }

    /// The key the account's action facts are kept under: one account, one app.
    var memoryKey: String { [String(accountGeneration), accountKey, appID].joined(separator: "\u{0}") }
}

/// One live read: in flight, answered, or failed (keeping the last answer it
/// had). `round` names the reconciliation an answer came from; two answers are
/// compared only when they came from the same one (desktop review R1 P1-1).
public enum AppManageRead<Value: Equatable & Sendable>: Equatable, Sendable {
    case loading(cached: Value?)
    case ok(Value, round: Int)
    case failed(cached: Value?)

    public var value: Value? {
        switch self {
        case let .ok(value, _): value
        case let .loading(cached), let .failed(cached): cached
        }
    }

    public var isFresh: Bool {
        if case .ok = self { return true }
        return false
    }

    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    /// The same read, now in flight, keeping what it last knew.
    var reloading: Self { .loading(cached: value) }
    /// The same read, now failed, keeping what it last knew.
    var failing: Self { .failed(cached: value) }
}

/// `POST /apps/{slug}/disconnect`'s answer: the committed link state and, when
/// the platform reports it, the drain of Atum's executor sessions
/// (`matrix-app-links.ts` and `matrix-authority.ts` `proxyCleanup`). Added
/// fields are ignored, as desktop's `disconnectAnswer` does; an unrecognised
/// drain value is `unknown`, never `complete`.
public struct AppDisconnectAnswer: Decodable, Equatable, Sendable {
    public enum State: String, Decodable, Sendable { case neverLinked = "never_linked", unlinked }

    public let state: State
    public let proxyCleanup: AppDisconnectResult.ProxyCleanup

    public init(state: State, proxyCleanup: AppDisconnectResult.ProxyCleanup) {
        self.state = state
        self.proxyCleanup = proxyCleanup
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        state = try c.value("state")
        if let drain = try c.optional("proxyCleanup", as: String.self) {
            proxyCleanup = switch drain {
            case "complete": .complete
            case "pending": .pending
            case "unconfirmed": .unconfirmed
            default: .unknown
            }
        } else {
            proxyCleanup = .notReported
        }
    }
}

/// One Disconnect's four facts, kept apart (plan R3-B1): the POST's outcome
/// (`unlink`), the provider's receipt from the connection read (`receipt`),
/// the executor drain from the POST (`proxyCleanup`) and this phone's own
/// closure (`localCleanup`).
public struct AppDisconnectResult: Equatable, Sendable {
    public enum Unlink: Equatable, Sendable { case unlinked, neverLinked, unknown }
    public enum ProxyCleanup: Equatable, Sendable { case complete, pending, unconfirmed, notReported, unknown }
    public enum LocalCleanup: Equatable, Sendable { case complete, unconfirmed }

    public let unlink: Unlink
    public let proxyCleanup: ProxyCleanup
    public let localCleanup: LocalCleanup
    /// The post-mutation connection read (the receipt), or nil when it failed.
    public let connection: AppConnectionSnapshot.Connection?

    public init(unlink: Unlink, proxyCleanup: ProxyCleanup, localCleanup: LocalCleanup,
                connection: AppConnectionSnapshot.Connection?) {
        self.unlink = unlink
        self.proxyCleanup = proxyCleanup
        self.localCleanup = localCleanup
        self.connection = connection
    }

    /// The provider's receipt of the unlink as the connection read reports it.
    public var receipt: AppConnectionSnapshot.Connection.Cleanup? {
        connection?.state == .unlinked ? connection?.cleanup : nil
    }
}

/// The last Disconnect this account ran for the app.
public struct AppManageDisconnectRecord: Equatable, Sendable {
    public var result: AppDisconnectResult
    /// A read of the link succeeded after the action, so the observed state may be shown.
    public var observedAfter: Bool
    /// The panel that ran the action says how it ended. A record restored after
    /// the panel closed keeps its clean-up facts but announces nothing.
    public var announce: Bool

    public init(result: AppDisconnectResult, observedAfter: Bool, announce: Bool) {
        self.result = result
        self.observedAfter = observedAfter
        self.announce = announce
    }

    /// A new Disconnect replaces the facts of the one before it, except that a
    /// drain an earlier attempt left open stays open until a later answer
    /// confirms that same work.
    public static func merge(_ previous: Self?, _ next: Self) -> Self {
        guard let previous else { return next }
        let earlierOpen = previous.result.proxyCleanup != .complete && previous.result.proxyCleanup != .notReported
        guard next.result.proxyCleanup == .notReported, earlierOpen else { return next }
        var merged = next
        merged.result = AppDisconnectResult(unlink: next.result.unlink,
                                            proxyCleanup: previous.result.proxyCleanup,
                                            localCleanup: next.result.localCleanup,
                                            connection: next.result.connection)
        return merged
    }

    /// What the Disconnect confirmed about clean-up, and only that (R3-B2).
    public var cleanupLine: AppManageCleanupLine? {
        let proxy = result.proxyCleanup
        if proxy == .pending || proxy == .unconfirmed || proxy == .unknown || result.localCleanup == .unconfirmed {
            return .pending
        }
        return proxy == .complete ? .confirmed : nil
    }
}

/// The last Withdraw this account ran for the app. The phone's pages hold no
/// stored data (non-persistent web views), so there is no local clean-up fact
/// beyond the page closure itself.
public struct AppManageWithdrawRecord: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable { case confirmed, unknown }
    public var outcome: Outcome
    public var observedAfter: Bool
    public var announce: Bool

    public init(outcome: Outcome, observedAfter: Bool, announce: Bool) {
        self.outcome = outcome
        self.observedAfter = observedAfter
        self.announce = announce
    }
}

/// Only the work actually confirmed is described (R3-B2).
public enum AppManageCleanupLine: Equatable, Sendable { case confirmed, pending }

public enum AppManageAccountState: String, Equatable, Sendable {
    case connected, finishing, needsAttention, notConnected, notConnectedBotAPI, guest, disconnected
}

/// Plan §4.5, the Atum connection's rows.
public enum AppManageAccountView: Equatable, Sendable {
    case hidden
    case loading
    case cantCheck
    /// The action's outcome could not be confirmed and nothing has been read since.
    case unknown(cleanup: AppManageCleanupLine?)
    case state(Shown)

    public struct Shown: Equatable, Sendable {
        public let state: AppManageAccountState
        /// Shown from a kept answer after a failed read: no destructive action.
        public let stale: Bool
        public let disconnectOffered: Bool
        /// The provider's receipt of an unlink (never cleared by another read).
        public let receipt: AppConnectionSnapshot.Connection.Cleanup?
        /// The last action's own result line.
        public let outcome: Outcome?
        public let cleanup: AppManageCleanupLine?
        /// A read-only Check again: nothing is ever re-sent from here (desktop R1 P1-2).
        public let recheck: Bool

        public enum Outcome: Equatable, Sendable { case done, notDone }
    }
}

public enum AppManagePermissionState: String, Equatable, Sendable { case allowed, notGiven, withdrawn }

/// Plan §4.5, the chat permission's rows.
public enum AppManagePermissionView: Equatable, Sendable {
    case hidden
    case loading
    case cantCheck
    case unknown
    case state(Shown)

    public struct Shown: Equatable, Sendable {
        public let state: AppManagePermissionState
        public let stale: Bool
        public let withdrawOffered: Bool
        public let transport: AppManageFacts.Transport
        public let guest: Bool
        public let disclosureVersion: Int64
        public let outcome: Outcome?

        public enum Outcome: Equatable, Sendable { case done, notDone }
    }
}

public enum AppManageMapping {
    private struct ObservedLink {
        let state: AppConnectionSnapshot.Connection.State
        let readiness: AppConnectionSnapshot.Connection.Readiness
        let available: Bool
        let cleanup: AppConnectionSnapshot.Connection.Cleanup?
    }

    private static func observed(_ connection: AppConnectionSnapshot.Connection) -> ObservedLink {
        ObservedLink(state: connection.state, readiness: connection.readiness,
                     available: connection.available, cleanup: connection.cleanup)
    }

    private static func observed(_ status: AppBotSetupStatus) -> ObservedLink {
        let state: AppConnectionSnapshot.Connection.State = switch status.link.state {
        case .linked: .linked
        case .unlinked: .unlinked
        case .neverLinked: .neverLinked
        }
        let readiness: AppConnectionSnapshot.Connection.Readiness = state != .linked ? .notLinked
            : !status.link.available ? .unavailable : status.link.ready ? .ready : .pending
        return ObservedLink(state: state, readiness: readiness, available: status.link.available, cleanup: nil)
    }

    private static func observed(_ facts: AppManageFacts) -> ObservedLink {
        let state: AppConnectionSnapshot.Connection.State = switch facts.linkState {
        case .linked: .linked
        case .unlinked: .unlinked
        case .neverLinked: .neverLinked
        }
        return ObservedLink(state: state, readiness: state == .linked ? .ready : .notLinked,
                            available: true, cleanup: nil)
    }

    private static func guestReady(_ facts: AppManageFacts, status: AppBotSetupStatus?) -> Bool {
        guard let status, let version = facts.disclosureVersion else { return false }
        return AppStartPolicy.guestReady(status, disclosureVersion: version)
    }

    private static func accountState(_ link: ObservedLink, facts: AppManageFacts,
                                      status: AppBotSetupStatus?) -> AppManageAccountState {
        if link.state == .linked {
            if link.readiness == .unavailable || !link.available { return .needsAttention }
            return link.readiness == .pending ? .finishing : .connected
        }
        if guestReady(facts, status: status) { return .guest }
        if link.state == .unlinked { return .disconnected }
        return facts.transport == .botAPI ? .notConnectedBotAPI : .notConnected
    }

    /// Plan §4.5, Atum connection rows. Disconnect is offered only in the three `linked` rows.
    public static func account(facts: AppManageFacts,
                               status: AppManageRead<AppBotSetupStatus>?,
                               connection: AppManageRead<AppConnectionSnapshot.Connection>?,
                               record: AppManageDisconnectRecord?,
                               busy: Bool) -> AppManageAccountView {
        guard facts.accountShown else { return .hidden }
        if busy { return .loading }
        let cleanup = record?.cleanupLine
        if let record, record.result.unlink == .unknown, !record.observedAfter {
            return .unknown(cleanup: cleanup)
        }

        // The latest read of the link: the connection read (it carries
        // readiness and the provider's receipt), else the bot status, else, for
        // an app without a bot, the catalog. A kept value is stale until the
        // current read completes, and a stale value never offers a destructive action.
        var link: ObservedLink?
        var stale = false
        if let connection, let value = connection.value {
            link = observed(value)
            stale = !connection.isFresh
        } else if connection?.isLoading == true {
            // The connection read is under way: no other source stands in for it.
            return .loading
        } else if let status, let value = status.value {
            link = observed(value)
            // Without the connection read the status is a partial view: shown, never acted on.
            stale = !status.isFresh || connection?.isFailed == true
        } else if !facts.hasBot, connection?.isFailed != true {
            link = observed(facts)
        } else if let record, record.result.unlink != .unknown {
            // Nothing newer is readable, but the Disconnect's own answer committed this state.
            link = ObservedLink(state: record.result.unlink == .unlinked ? .unlinked : .neverLinked,
                                readiness: .notLinked, available: true, cleanup: nil)
        }
        guard let link else {
            let reading = status?.isLoading == true || connection?.isLoading == true
            return reading ? .loading : .cantCheck
        }

        // Two fresh reads of the same reconciliation that disagree about the
        // link: never pick one (plan §4.2 step 7). Reads from different moments are not compared.
        if case let .ok(connectionValue, connectionRound)? = connection,
           case let .ok(statusValue, statusRound)? = status, connectionRound == statusRound,
           observed(connectionValue).state != observed(statusValue).state {
            return .unknown(cleanup: cleanup)
        }

        let state = accountState(link, facts: facts, status: status?.value)
        let linked = link.state == .linked
        let receipt: AppConnectionSnapshot.Connection.Cleanup? =
            link.state == .unlinked && (link.cleanup == .pending || link.cleanup == .unconfirmed) ? link.cleanup : nil
        // "Done" only while the link reads as ended; "couldn't confirm, still
        // connected" only while it reads as linked.
        let outcome: AppManageAccountView.Shown.Outcome? = {
            guard let record, record.announce else { return nil }
            if record.result.unlink == .unknown { return linked ? .notDone : nil }
            return linked ? nil : .done
        }()
        return .state(.init(state: state, stale: stale, disconnectOffered: linked && !stale,
                            receipt: receipt, outcome: outcome, cleanup: cleanup,
                            recheck: !stale && ((cleanup == .pending && !linked) || receipt != nil)))
    }

    /// Plan §4.5, chat permission rows. Withdraw is offered only while accepted at
    /// the current disclosure, subject to §4.3.
    public static func permission(facts: AppManageFacts,
                                  status: AppManageRead<AppBotSetupStatus>?,
                                  record: AppManageWithdrawRecord?,
                                  busy: Bool) -> AppManagePermissionView {
        guard facts.settingsShown else { return .hidden }
        if busy { return .loading }
        if let record, record.outcome == .unknown, !record.observedAfter { return .unknown }
        switch status {
        case nil:
            return .loading
        case let .loading(cached):
            return cached.map { permissionState(facts, $0, stale: true, record: record) } ?? .loading
        case let .failed(cached):
            return cached.map { permissionState(facts, $0, stale: true, record: record) } ?? .cantCheck
        case let .ok(value, _):
            return permissionState(facts, value, stale: false, record: record)
        }
    }

    private static func permissionState(_ facts: AppManageFacts, _ status: AppBotSetupStatus, stale: Bool,
                                        record: AppManageWithdrawRecord?) -> AppManagePermissionView {
        // Accepted at an older disclosure is not the permission this Atum asks for: not given yet.
        let state: AppManagePermissionState = switch status.consent.state {
        case .accepted: status.consent.disclosureVersion == facts.disclosureVersion ? .allowed : .notGiven
        case .revoked: .withdrawn
        case .required: .notGiven
        }
        let allowed = state == .allowed
        let outcome: AppManagePermissionView.Shown.Outcome? = {
            guard let record, record.announce else { return nil }
            if record.outcome == .confirmed { return .done }
            return allowed ? .notDone : nil
        }()
        return .state(.init(state: state, stale: stale,
                            withdrawOffered: allowed && !stale
                                && (facts.transport != .botAPI || AppManagePolicy.botAPIWithdrawEnforced),
                            transport: facts.transport, guest: facts.guestEnabled,
                            disclosureVersion: status.consent.disclosureVersion, outcome: outcome))
    }
}

/// The account's action facts and page closures, outliving one panel open.
/// Keyed by account generation, installation and app; process-local, never
/// persisted. Unknown clean-up stays pending until a later Disconnect confirms
/// it, never cleared by a read (R3-B2).
@available(macOS 14.0, *)
@MainActor @Observable
public final class AppManageMemory {
    private var withdrawals = Set<String>()
    @ObservationIgnored private var disconnects = [String: AppManageDisconnectRecord]()
    @ObservationIgnored private var withdraws = [String: AppManageWithdrawRecord]()

    public init() {}

    /// The phone closed the app's pages because a Disconnect or Withdraw may
    /// have reached the platform (plan §4.2 step 2). Observable: the browser
    /// sheet's authority reads it, so an open page and a launch still minting
    /// are torn down at once.
    public func markWithdrawalPending(_ binding: AppManageBinding) {
        withdrawals.insert(binding.memoryKey)
    }

    public func isWithdrawalPending(_ binding: AppManageBinding) -> Bool {
        withdrawals.contains(binding.memoryKey)
    }

    /// Only a fresh, successful catalog and status read after the action
    /// clears the closure, whatever that read says.
    public func settleWithdrawal(_ binding: AppManageBinding) {
        withdrawals.remove(binding.memoryKey)
    }

    public func disconnect(_ binding: AppManageBinding) -> AppManageDisconnectRecord? { disconnects[binding.memoryKey] }
    public func setDisconnect(_ record: AppManageDisconnectRecord, _ binding: AppManageBinding) {
        disconnects[binding.memoryKey] = record
    }

    public func withdraw(_ binding: AppManageBinding) -> AppManageWithdrawRecord? { withdraws[binding.memoryKey] }
    public func setWithdraw(_ record: AppManageWithdrawRecord, _ binding: AppManageBinding) {
        withdraws[binding.memoryKey] = record
    }

    /// A new account generation: nothing of the previous account's carries over.
    public func reset() {
        withdrawals.removeAll()
        disconnects.removeAll()
        withdraws.removeAll()
    }
}

/// A write that may or may not have left the phone. The session learns from
/// its own dispatch gate whether bytes were sent.
public enum AppManageSend<Answer: Sendable>: Sendable {
    case answered(Answer)
    /// The request failed or its answer could not be read.
    case failed
}

/// What the session needs from the model. Every closure reads live state; none
/// names an app.
@available(macOS 14.0, *)
public struct AppManagePort {
    /// The app's declared catalog facts now; nil when the app left the catalog.
    public var facts: @MainActor () -> AppManageFacts?
    /// The live binding; nil when signed out or the room no longer maps to the app.
    public var binding: @MainActor () -> AppManageBinding?
    public var readConnection: @MainActor () async -> AppConnectionSnapshot.Connection?
    public var readStatus: @MainActor () async -> AppBotSetupStatus?
    /// `POST …/disconnect`, sent only while `gate` holds at dispatch.
    public var disconnect: @MainActor (_ gate: @escaping NativeDispatchGate) async -> AppManageSend<AppDisconnectAnswer>
    /// `DELETE …/bot/consent`, sent only while `gate` holds at dispatch.
    public var withdraw: @MainActor (_ gate: @escaping NativeDispatchGate) async -> AppManageSend<AppBotSetupStatus>
    /// Local closure after the dispatch check passed: cancel a connect attempt
    /// for the app and close its pages on this phone (plan §4.2 step 2).
    public var closeLocalAuthority: @MainActor (AppManageBinding) -> Void
    /// A catalog read begun after the action; true when a fresh catalog landed.
    public var refreshCatalog: @MainActor () async -> Bool
    public var memory: AppManageMemory

    public init(facts: @escaping @MainActor () -> AppManageFacts?,
                binding: @escaping @MainActor () -> AppManageBinding?,
                readConnection: @escaping @MainActor () async -> AppConnectionSnapshot.Connection?,
                readStatus: @escaping @MainActor () async -> AppBotSetupStatus?,
                disconnect: @escaping @MainActor (_ gate: @escaping NativeDispatchGate) async
                    -> AppManageSend<AppDisconnectAnswer>,
                withdraw: @escaping @MainActor (_ gate: @escaping NativeDispatchGate) async
                    -> AppManageSend<AppBotSetupStatus>,
                closeLocalAuthority: @escaping @MainActor (AppManageBinding) -> Void,
                refreshCatalog: @escaping @MainActor () async -> Bool,
                memory: AppManageMemory) {
        self.facts = facts
        self.binding = binding
        self.readConnection = readConnection
        self.readStatus = readStatus
        self.disconnect = disconnect
        self.withdraw = withdraw
        self.closeLocalAuthority = closeLocalAuthority
        self.refreshCatalog = refreshCatalog
        self.memory = memory
    }
}

/// A confirmation dialog's binding, captured when it opens.
public struct AppManageConfirmation: Equatable, Identifiable, Sendable {
    public enum Action: Equatable, Sendable { case disconnect, withdraw }
    public let action: Action
    public let binding: AppManageBinding
    public let id = UUID()
}


/// Whether a write passed its dispatch check (and so may have reached the platform).
@MainActor
private final class AppManageDispatch {
    private(set) var sent = false
    func note() -> Bool {
        defer { sent = true }
        return !sent
    }
}

/// One panel's reads and actions (plan §4.2). Reads carry a ticket: a read
/// begun before an action never lands after it.
@available(macOS 14.0, *)
@MainActor @Observable
public final class AppManageSession {
    public private(set) var connection: AppManageRead<AppConnectionSnapshot.Connection>?
    public private(set) var status: AppManageRead<AppBotSetupStatus>?
    public private(set) var disconnecting = false
    public private(set) var withdrawing = false
    /// The last Disconnect for this account and app. Restored from the
    /// account's memory when the panel opens: its clean-up facts stand, but it
    /// announces no outcome (the outcome line belongs to the moment of the action).
    public private(set) var disconnectRecord: AppManageDisconnectRecord?
    /// The last Withdraw this panel ran.
    public private(set) var withdrawRecord: AppManageWithdrawRecord?
    /// Bumped whenever an outcome is "couldn't confirm", so the view can
    /// announce it as a status.
    public private(set) var unknownAnnouncements = 0
    @ObservationIgnored private var ticket = 0
    @ObservationIgnored private var readBinding: AppManageBinding?
    @ObservationIgnored private let port: AppManagePort

    public init(port: AppManagePort) {
        self.port = port
    }

    /// Changes whenever the panel must read both projections again: a
    /// binding, availability, link or consent change in the catalog (a
    /// Connect or consent made in the chat or on another device).
    public var trigger: AnyHashable? {
        guard let facts = port.facts(), let binding = port.binding() else { return nil }
        return AnyHashable([AnyHashable(facts), AnyHashable(binding)])
    }

    public var facts: AppManageFacts? { port.facts() }

    public var account: AppManageAccountView {
        guard let facts = port.facts() else { return .hidden }
        return AppManageMapping.account(facts: facts, status: facts.hasBot ? status : nil,
                                        connection: connection, record: disconnectRecord,
                                        busy: disconnecting)
    }

    public var permission: AppManagePermissionView {
        guard let facts = port.facts() else { return .hidden }
        return AppManageMapping.permission(facts: facts, status: status, record: withdrawRecord,
                                           busy: withdrawing)
    }

    /// Reads both projections again (panel shown, screen opened, a catalog fact
    /// changed, Retry, Check again). Only reads: nothing is ever re-sent from
    /// here. While the phone keeps the app's pages closed after an action, the
    /// catalog is read again too, so a settled read can open them.
    public func reconcile() async {
        // An action reads both projections itself once its answer is in; a
        // reconciliation started meanwhile (its own catalog read changes the
        // facts) would only take that answer's place.
        guard !disconnecting, !withdrawing else { return }
        guard let binding = port.binding(), let facts = port.facts() else {
            connection = nil
            status = nil
            disconnectRecord = nil
            withdrawRecord = nil
            readBinding = nil
            return
        }
        if readBinding != binding {
            // A new account, app, version or room: nothing read before stands.
            connection = nil
            status = nil
            disconnectRecord = port.memory.disconnect(binding).map {
                AppManageDisconnectRecord(result: $0.result, observedAfter: false, announce: false)
            }
            withdrawRecord = nil
            readBinding = binding
        }
        _ = await read(binding: binding, facts: facts, catalog: port.memory.isWithdrawalPending(binding))
    }

    /// Opens a confirmation bound to what the screen shows now; nil when there is nothing to bind.
    public func confirmation(_ action: AppManageConfirmation.Action) -> AppManageConfirmation? {
        guard let binding = port.binding() else { return nil }
        return AppManageConfirmation(action: action, binding: binding)
    }

    /// The person confirmed Disconnect. Dropped silently (nothing sent, nothing
    /// reported) when the binding no longer holds, at confirm or at dispatch.
    public func disconnect(_ confirmation: AppManageConfirmation) async {
        guard confirmation.action == .disconnect, !disconnecting, !withdrawing else { return }
        let bound = confirmation.binding
        guard port.binding() == bound, let facts = port.facts(), facts.accountShown else {
            await reconcile()
            return
        }
        disconnecting = true
        // A read begun before the action never lands after it.
        ticket &+= 1
        let dispatch = AppManageDispatch()
        let send = await port.disconnect(gate(bound, dispatch))
        guard port.binding() == bound else {
            // The answer arrived under another account, app, version or room: dropped.
            disconnecting = false
            await reconcile()
            return
        }
        let answer: AppDisconnectAnswer? = if case let .answered(value) = send { value } else { nil }
        let unlink: AppDisconnectResult.Unlink = switch answer?.state {
        case .unlinked?: .unlinked
        case .neverLinked?: .neverLinked
        case nil: .unknown
        }
        // A drain the POST did not report is unknown once bytes left the phone,
        // and nothing to claim when they never did.
        let proxy = answer?.proxyCleanup ?? (dispatch.sent ? .unknown : .notReported)
        let reads = await read(binding: bound, facts: facts, catalog: true)
        disconnecting = false
        guard let reads else {
            await reconcile()
            return
        }
        // The phone's own closure runs at dispatch and cannot fail: its pages
        // keep no stored data (non-persistent web views).
        let result = AppDisconnectResult(unlink: unlink, proxyCleanup: proxy, localCleanup: .complete,
                                         connection: reads.connection)
        let record = AppManageDisconnectRecord.merge(
            port.memory.disconnect(bound),
            AppManageDisconnectRecord(result: result, observedAfter: reads.connection != nil, announce: true))
        port.memory.setDisconnect(record, bound)
        disconnectRecord = record
        if unlink == .unknown { unknownAnnouncements &+= 1 }
    }

    /// The person confirmed Withdraw. Same binding rule as Disconnect.
    public func withdraw(_ confirmation: AppManageConfirmation) async {
        guard confirmation.action == .withdraw, !withdrawing, !disconnecting else { return }
        let bound = confirmation.binding
        guard port.binding() == bound, let facts = port.facts(), facts.settingsShown,
              facts.transport != .botAPI || AppManagePolicy.botAPIWithdrawEnforced else {
            await reconcile()
            return
        }
        withdrawing = true
        ticket &+= 1
        let dispatch = AppManageDispatch()
        let send = await port.withdraw(gate(bound, dispatch))
        guard port.binding() == bound else {
            withdrawing = false
            await reconcile()
            return
        }
        let answered: AppBotSetupStatus? = if case let .answered(value) = send { value } else { nil }
        // Confirmed: a status whose consent is no longer accepted. Anything else is unknown.
        let outcome: AppManageWithdrawRecord.Outcome =
            answered.map { $0.consent.state != .accepted } == true ? .confirmed : .unknown
        let reads = await read(binding: bound, facts: facts, catalog: true)
        withdrawing = false
        guard let reads else {
            await reconcile()
            return
        }
        let record = AppManageWithdrawRecord(outcome: outcome, observedAfter: reads.status != nil, announce: true)
        port.memory.setWithdraw(record, bound)
        withdrawRecord = record
        if outcome == .unknown { unknownAnnouncements &+= 1 }
    }

    /// The dispatch check (plan §4.2, desktop R2 P1-5): the binding is checked
    /// right before the bytes leave, and the phone's local closure runs only
    /// when it holds, once, however many times the request is replayed.
    private func gate(_ bound: AppManageBinding, _ dispatch: AppManageDispatch) -> NativeDispatchGate {
        let port = port
        return {
            guard port.binding() == bound else { return false }
            if dispatch.note() {
                port.memory.markWithdrawalPending(bound)
                port.closeLocalAuthority(bound)
            }
            return true
        }
    }

    private struct Reads {
        let connection: AppConnectionSnapshot.Connection?
        let status: AppBotSetupStatus?
    }

    /// One reconciliation: the connection read (when the app declares one), the
    /// status read (when it has a bot) and, after an action, the catalog. Only
    /// the latest ticket lands; nil when a newer read or another binding took
    /// over. The phone's page closure is settled only by a fresh catalog and a
    /// fresh status read, whatever they say; a failed refresh keeps it.
    private func read(binding: AppManageBinding, facts: AppManageFacts, catalog: Bool) async -> Reads? {
        ticket &+= 1
        let round = ticket
        if facts.accountShown { connection = connection?.reloading ?? .loading(cached: nil) }
        if facts.hasBot { status = status?.reloading ?? .loading(cached: nil) }
        async let connectionRead = readConnection(facts.accountShown)
        async let statusRead = readStatus(facts.hasBot)
        async let catalogRead = refreshCatalog(catalog)
        let (connectionValue, statusValue, catalogFresh) = await (connectionRead, statusRead, catalogRead)
        guard round == ticket, port.binding() == binding else { return nil }
        if facts.accountShown {
            connection = connectionValue.map { .ok($0, round: round) } ?? connection?.failing
            // A read of the link after an action: the observed state may now be shown.
            if connectionValue != nil { disconnectRecord?.observedAfter = true }
        }
        if facts.hasBot {
            status = statusValue.map { .ok($0, round: round) } ?? status?.failing
            if statusValue != nil { withdrawRecord?.observedAfter = true }
        }
        if catalog, catalogFresh, !facts.hasBot || statusValue != nil {
            port.memory.settleWithdrawal(binding)
        }
        return Reads(connection: connectionValue, status: statusValue)
    }

    private func readConnection(_ wanted: Bool) async -> AppConnectionSnapshot.Connection? {
        guard wanted else { return nil }
        return await port.readConnection()
    }

    private func readStatus(_ wanted: Bool) async -> AppBotSetupStatus? {
        guard wanted else { return nil }
        return await port.readStatus()
    }

    private func refreshCatalog(_ wanted: Bool) async -> Bool {
        guard wanted else { return false }
        return await port.refreshCatalog()
    }
}
