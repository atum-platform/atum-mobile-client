import AtumChat
import Foundation

/// Failure metadata intentionally excludes request credentials and response
/// bodies. Callers may inspect the typed HTTP envelope without receiving server
/// text that could be accidentally rendered or logged.
public enum NativeDomainClientFailure: Error, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    case invalidRequest, invalidResponse, responseTooLarge, redirectRefused
    case transportUnavailable, cancelled, authenticationRefused
    case http(NativeHTTPFailure)
    case assistantName(AssistantNameRefusal)

    public var description: String {
        switch self {
        case .invalidRequest: return "NativeDomainClientFailure.invalidRequest"
        case .invalidResponse: return "NativeDomainClientFailure.invalidResponse"
        case .responseTooLarge: return "NativeDomainClientFailure.responseTooLarge"
        case .redirectRefused: return "NativeDomainClientFailure.redirectRefused"
        case .transportUnavailable: return "NativeDomainClientFailure.transportUnavailable"
        case .cancelled: return "NativeDomainClientFailure.cancelled"
        case .authenticationRefused: return "NativeDomainClientFailure.authenticationRefused"
        case let .http(failure): return "NativeDomainClientFailure.http(" + failure.response.error.rawValue + ")"
        case let .assistantName(refusal): return "NativeDomainClientFailure.assistantName(" + refusal.rawValue + ")"
        }
    }
    public var debugDescription: String { description }
}

/// One roster read plus the optional A38 acknowledgement. The ack echoes the
/// zone this caller sent or is absent; it is never another owner's value.
/// Rechecked right before a write's bytes go out, at the first send and at
/// the resend after a 401 refresh: a token read or a forced refresh can take
/// long enough for the caller's preconditions (open checkout, the signed-in
/// account, the live client) to change. `false` sends nothing.
public typealias NativeDispatchGate = @MainActor @Sendable () -> Bool

/// A dispatch gate said no: nothing was sent for this attempt.
public struct NativeDispatchBlocked: Error, Equatable, Sendable {
    public init() {}
}

public struct AgentsRead: Sendable {
    public let response: AgentsResponse
    public let timeZoneAck: String?
}

/// Main-process-only client for explicit operations on the fixed native domain
/// API. Credential custody supplies authorization; SwiftUI receives typed
/// domain values and safe failures.
@MainActor public final class NativeDomainClient: CompanyWorkspaceAPI, CompanyConversationsAPI, CompanyPrivateCosAPI, CompanyOnboardingAPI, CompanyInvitesAPI, ApplePurchasesAPI {
    private static let baseURL = URL(string: "https://api.atumplatform.com/api/matrix/v1")!
    private static let lookGalleryURL = baseURL.appendingPathComponent("looks/gallery")
    private static let scheduleStopOrigin = "https://api.atumplatform.com"
    private static let agentsURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/agents")!
    private static let openAgentCatalogURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/agents?catalog=open")!
    private static let agentModelBootstrapURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/agents/model-bootstrap")!
    private static let agentLifecycleURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/agents/lifecycle")!
    private static let appsURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/apps")!
    private static let officialAccountsURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/official-accounts")!
    private static let storeCatalogURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/store/catalog")!
    private static let walletURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/wallet")!
    private static let walletProjectionHeader = "X-Atum-Wallet-Projection"
    private static let walletProjectionVersion = "1.4"
    private static let walletHistoryURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/wallet/history")!
    private static let aliasLookupURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/aliases/lookup")!
    private static let aliasSearchURL = baseURL.appendingPathComponent("aliases/search")
    private static let aliasCheckURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/aliases/check")!
    private static let aliasContactsURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/aliases/contacts")!
    private static let aliasCurrentURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/aliases/current")!
    private static let aliasClaimURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/aliases/claim")!
    private static let aliasRenameURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/aliases/rename")!
    private static let assistantURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/assistant")!
    private static let cloudDisclosureURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/cloud/disclosure")!
    private static let companiesURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/companies")!
    private static let companyCapabilitiesURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/company-capabilities")!
    private static let inviteLinkPreviewURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/invite-links/preview")!
    private static let inviteLinkRedeemURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/invite-links/redeem")!
    private static let privateCosCapabilityURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/cloud/controller/company-private-cos")!
    /// The subscription status reads desktop's model picker uses (owner-scoped GETs).
    private static let chatGPTRelayURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/chatgpt-relay")!
    private static let providerConnectionsURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/provider-connections")!
    private static let driveAccountURL = DriveContract.accountURL
    /// REL-DEL: atum.account-deletion/1 native routes (GET status, POST request).
    private static let accountDeletionURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/account/deletion")!
    /// REQ-AGENT-INCOGNITO-01: atum.chat-memory/1 native routes (GET list/room, PUT toggle).
    private static let chatMemoryURL = ChatMemoryContract.endpointURL
    /// REQ-CONTACT-MANAGEMENT-01: atum.contacts/1 personal contacts routes.
    private static let personalContactsURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/contacts")!
    /// REQ-A-TALKS-TO-B-BOT-INITIATOR-01: POST /api/matrix/v1/public-agents/start.
    private static let publicAgentsStartURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/public-agents/start")!
    /// REQ-MOBILE-WORK-GRAFT-NAV-01: Work mobile-sync routes (hosts + assertion).
    private static let workMobileSyncHostsURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/work/mobile-sync/hosts")!
    private static let workMobileSyncAssertionURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/work/mobile-sync/assertion")!
    /// The Shell's host routes for an agent's desk (W4-E3, desktop #51).
    private static let hostDeskURL = URL(string: "https://api.atumplatform.com" + HostAgentDesk.deskPath)!
    private static let hostControlURL = URL(string: "https://api.atumplatform.com" + HostAgentDesk.controlPath)!

    typealias Authorization = @MainActor @Sendable (_ forceRefresh: Bool) async throws -> String
    /// The stored bearer while it is still valid, never a refresh (nil when
    /// one would be needed). Only polls read through it.
    typealias StoredAuthorization = @MainActor @Sendable () -> String?
    /// Revalidates the live desk context on the main actor before each POST.
    public typealias DeskSendCheck = @MainActor @Sendable () -> Bool
    public typealias AuthenticationFailureObserver = @MainActor @Sendable (any Error) -> Void
    private let authorization: @MainActor @Sendable (MatrixBearerRejection?) async throws -> String
    private let storedAuthorization: StoredAuthorization
    private let authenticationFailureObserver: AuthenticationFailureObserver
    private let combinedRejectionObserver: (@MainActor @Sendable (MatrixBearerRecovery, any Error) -> Void)?
    private let protocolClasses: [URLProtocol.Type]?

    /// The caller supplies the opaque, Keychain-backed domain grant and its
    /// already-hardened exchange. No token is returned from this API.
    public init(refresh: OIDCGrantRefresh,
                preflight: @escaping OIDCGrantRefresh.Preflight = {},
                exchange: @escaping OIDCGrantRefresh.Exchange,
                onAuthenticationFailure: @escaping AuthenticationFailureObserver = { _ in }) {
        authorization = { rejected in
            if rejected != nil {
                return try await refresh.refresh(now: Date(), preflight: preflight, exchange: exchange)
            }
            return try await refresh.accessToken(now: Date(), preflight: preflight, exchange: exchange)
        }
        // A poll's bearer must outlive its request with a margin, so the
        // request itself never meets an expired token mid-flight.
        storedAuthorization = {
            refresh.storedAccessTokenWithoutRefresh(now: Date(), minimumValidity: Self.pollBearerMargin)
        }
        authenticationFailureObserver = onAuthenticationFailure
        combinedRejectionObserver = nil
        protocolClasses = nil
    }

    /// Read the current Matrix bearer for Shell and Drive. The existing
    /// Matrix renewal owner rotates it for both services, including the NSE.
    ///
    /// An expired stored bearer (the phone slept past its 300 s lifetime) is
    /// renewed once through `renewExpiredBearer` (default: the same journaled
    /// `refreshRejectedBearer` a 401 uses, rejecting the expired token so a
    /// successor another caller already stored is reused, never spent again).
    /// Every request that meets the same expired bearer joins that one
    /// renewal (`MobileSharedFlight`); `onExpiredBearerRenewal` reports how
    /// many shared it. Before 1.0.19 each request failed at once with
    /// `OIDCGrantFailure.storageUnavailable`, which on a foreground return
    /// failed the whole domain read herd (agents, apps, Store, wallet).
    public init(combinedStore: MatrixSessionKeychain, marker: OIDCInstallationMarker,
                isCurrent: @escaping @MainActor @Sendable () -> Bool,
                refreshRejectedBearer: (@MainActor @Sendable (MatrixBearerRejection) async throws -> String)? = nil,
                renewExpiredBearer: (@MainActor @Sendable (MatrixBearerRejection) async throws -> String)? = nil,
                onExpiredBearerRenewal: (@MainActor @Sendable (_ callers: Int, _ failure: (any Error)?) -> Void)? = nil,
                onBearerRejection: (@MainActor @Sendable (MatrixBearerRecovery, any Error) -> Void)? = nil,
                onAuthenticationFailure: @escaping AuthenticationFailureObserver = { _ in }) {
        storedAuthorization = {
            guard isCurrent(), let ticket = try? combinedStore.resume(marker: marker),
                  ticket.usesCombinedGrant,
                  ticket.session.expiresAt > Date().addingTimeInterval(Self.pollBearerMargin) else { return nil }
            return ticket.session.accessToken
        }
        let renew = renewExpiredBearer ?? refreshRejectedBearer
        let expiredRenewal = MobileSharedFlight<String>(onSettled: { callers, failure in
            onExpiredBearerRenewal?(callers, failure)
        })
        authorization = { rejected in
            guard isCurrent() else { throw CancellationError() }
            if let rejected {
                guard let refreshRejectedBearer else { throw NativeDomainClientFailure.authenticationRefused }
                let token = try await refreshRejectedBearer(rejected)
                guard isCurrent() else { throw CancellationError() }
                return token
            }
            // A renewal in progress is journaling a spend: join it rather
            // than reopening custody mid-write (`refreshRequired`).
            if renew != nil, let shared = try await expiredRenewal.joinIfRunning() {
                guard isCurrent() else { throw CancellationError() }
                return shared
            }
            let ticket = try combinedStore.resume(marker: marker)
            guard ticket.usesCombinedGrant else { throw OIDCGrantFailure.storageUnavailable }
            if ticket.session.expiresAt > Date() { return ticket.session.accessToken }
            guard let renew else { throw OIDCGrantFailure.storageUnavailable }
            let expired = MatrixBearerRejection(accessToken: ticket.session.accessToken)
            let token = try await expiredRenewal.run { try await renew(expired) }
            guard isCurrent() else { throw CancellationError() }
            return token
        }
        authenticationFailureObserver = onAuthenticationFailure
        combinedRejectionObserver = onBearerRejection
        protocolClasses = nil
    }

    /// Test-only transport and credential seam. It has no caller-supplied
    /// origin and is internal to this module's testable build.
    init(testAuthorization: @escaping Authorization, protocolClasses: [URLProtocol.Type],
         testStoredAuthorization: @escaping StoredAuthorization = { nil },
         onAuthenticationFailure: @escaping AuthenticationFailureObserver = { _ in }) {
        authorization = { try await testAuthorization($0 != nil) }
        storedAuthorization = testStoredAuthorization
        authenticationFailureObserver = onAuthenticationFailure
        combinedRejectionObserver = nil
        self.protocolClasses = protocolClasses
    }

    /// How long a poll's stored bearer must stay valid (seconds).
    static let pollBearerMargin: TimeInterval = 60

    private static let applePaths = ["products", "account-token", "transactions"].map {
        "/api/matrix/v1/store/apple/" + $0
    }

    /// Sign-in already reads /me to establish the binding. A restored grant
    /// can read it again and reconcile the answer against that same binding.
    public func me(for account: OIDCRestoredAccount) async throws -> OIDCMe {
        let result = try await response(url: MASHTTP.domainMeURL, method: "GET", body: nil,
                                        maximumRequestBodyBytes: 0, maximumResponseBodyBytes: 262_144,
                                        reportsAuthenticationFailure: false,
                                        // Optional presentation read: a 401 keeps the cached flag and
                                        // never forces a grant rotation that a retired client could
                                        // race against its replacement (W4-Z1 review r1).
                                        retriesUnauthenticated: false)
        let me = try decode(OIDCMe.self, data: result.body)
        try account.reconcile(me)
        return me
    }

    /// RD-7 P-0 (`atum.mobile-native-api/1.6`): reads `/me` with
    /// `x-atum-capabilities: 1`, reconciles against `account` when provided,
    /// and decodes the header-gated `capabilities` block fail-closed.
    public func meWithWorkCapabilities(
        for account: OIDCRestoredAccount? = nil,
        dispatchGate: @escaping NativeDispatchGate = { true }
    ) async throws -> MobileWorkNativeMeResponse {
        let result = try await response(
            url: MASHTTP.domainMeURL, method: "GET", body: nil,
            maximumRequestBodyBytes: 0, maximumResponseBodyBytes: 262_144,
            extraHeaders: [MobileWorkContract.capabilitiesHeader: MobileWorkContract.capabilitiesHeaderValue],
            reportsAuthenticationFailure: false,
            retriesUnauthenticated: false,
            dispatchGate: dispatchGate
        )
        if let account {
            let oidcMe = try decode(OIDCMe.self, data: result.body)
            try account.reconcile(oidcMe)
        }
        do { return try MobileWorkNativeMeResponse.decode(result.body) }
        catch { throw NativeDomainClientFailure.invalidResponse }
    }

    public func appleProducts() async throws -> AppleProductsResponse {
        try await appleRequest(AppleProductsResponse.self, operation: "products", body: nil)
    }

    public func appleAccountToken() async throws -> AppleAccountTokenResponse {
        try await appleRequest(AppleAccountTokenResponse.self, operation: "account-token", body: nil)
    }

    public func appleTransaction(_ input: AppleTransactionRequest) async throws -> AppleTransactionResponse {
        try await appleRequest(AppleTransactionResponse.self, operation: "transactions",
                               body: JSONEncoder().encode(input))
    }

    private func appleRequest<T: Decodable>(_ type: T.Type, operation: String, body: Data?) async throws -> T {
        let url = Self.baseURL.appendingPathComponent("store/apple/" + operation)
        guard Self.applePaths.contains(url.path), (operation == "transactions") == (body != nil)
        else { throw NativeDomainClientFailure.invalidRequest }
        var rejected: MatrixBearerRejection?
        for _ in 0..<2 {
            let token = try await authorize(rejecting: rejected)
            try requireActiveTask()
            let result = try await perform(url: url, token: token, method: body == nil ? "GET" : "POST",
                                           body: body, maximumRequestBodyBytes: 16_512,
                                           maximumResponseBodyBytes: 65_536)
            try requireActiveTask()
            if (200..<300).contains(result.status) { return try decode(type, data: result.body) }
            let failure = try decode(ApplePurchaseError.self, data: result.body)
            guard result.status == failure.error.status else { throw NativeDomainClientFailure.invalidResponse }
            if failure.error == .unauthenticated {
                if rejected == nil {
                    rejected = MatrixBearerRejection(accessToken: token)
                    continue
                }
                reportTerminalRejection(token)
            }
            throw failure
        }
        throw NativeDomainClientFailure.authenticationRefused
    }

    public func agents() async throws -> AgentsResponse {
        try await agents(timeZone: nil).response
    }

    /// The roster read may report the device time
    /// zone (A38). The report is best effort: an invalid value is omitted
    /// rather than failing the read, and the acknowledgement is exposed only
    /// to the caller that sent a value.
    public func agents(timeZone: String?) async throws -> AgentsRead {
        var headers: [String: String] = [:]
        if let timeZone, OwnerTimeZoneContract.isValid(timeZone) {
            headers[OwnerTimeZoneContract.requestHeader] = timeZone
        }
        let result = try await requestWithHeaders(AgentsResponse.self, url: Self.agentsURL,
                                                  method: "GET", body: nil,
                                                  acceptsAssistantNameRefusal: false,
                                                  extraHeaders: headers)
        return AgentsRead(response: result.value,
                          timeZoneAck: Self.header(OwnerTimeZoneContract.acknowledgementHeader,
                                                   in: result.headers))
    }

    /// `atum.agent-lifecycle/1`: whether this account may create a cloud
    /// assistant from the phone and which consent version to report. The phone
    /// never invents a capability or a disclosure version.
    public func agentLifecycleCapability() async throws -> AgentLifecycleCapability {
        try await read(AgentLifecycleCapability.self, url: Self.agentLifecycleURL)
    }

    /// One durable operation identified by the caller's account-scoped UUID.
    /// Begin creates the identity/runtime/room; resume observes the same
    /// operation after a retry, termination or foreground return. Both are the
    /// one closed route and both echo the same request ID.
    public func beginAgentLifecycle(_ input: AgentLifecycleBegin) async throws -> AgentLifecycleSnapshot {
        let snapshot = try await agentLifecycleOperation(input)
        guard snapshot.requestID == input.requestId else { throw NativeDomainClientFailure.invalidResponse }
        return snapshot
    }

    public func resumeAgentLifecycle(_ input: AgentLifecycleResume) async throws -> AgentLifecycleSnapshot {
        let snapshot = try await agentLifecycleOperation(input)
        guard snapshot.requestID == input.requestId else { throw NativeDomainClientFailure.invalidResponse }
        return snapshot
    }

    /// The active Cloud disclosure version, for the sign-in sentence the person
    /// was shown. A read that fails or answers outside the contract is `nil`:
    /// placement then keeps today's Mac-first behaviour, and sign-in never
    /// blocks on consent discovery.
    public func cloudDisclosureVersion() async -> Int64? {
        do { return try await read(CloudDisclosureResponse.self, url: Self.cloudDisclosureURL).version }
        catch { return nil }
    }

    /// Stops one cloud turn through the same MAS-authorized, bounded transport
    /// as the other native calls. Only a strictly correlated 200 is confirmed.
    public func cloudStop(_ input: CloudTurnStop.Request) async throws -> CloudTurnStop.Response {
        let body: Data
        do { body = try input.body() }
        catch { throw NativeDomainClientFailure.invalidRequest }
        let response = try await response(
            url: Self.baseURL.appendingPathComponent("cloud/stop"), method: "POST", body: body,
            maximumRequestBodyBytes: 4_096, maximumResponseBodyBytes: 262_144
        )
        do { return try CloudTurnStop.response(response.body, for: input) }
        catch { throw NativeDomainClientFailure.invalidResponse }
    }

    /// One agent's native schedule through the Shell's host desk route
    /// (desktop `requestHostDesk`). Any status but a contract-exact 200 throws.
    public func hostDeskSchedule(agent: NativeID, canSend: DeskSendCheck? = nil) async throws -> HostAgentDesk.Schedule {
        let data = try await hostDesk(agent: agent, read: .schedule, canSend: canSend)
        do { return try HostAgentDesk.schedule(data) }
        catch { throw NativeDomainClientFailure.invalidResponse }
    }

    /// One folder of an agent's own files on its cloud computer: listing only.
    /// The Shell's read admission (429) throws `HostAgentDesk.ReadBusy`.
    public func hostDeskFiles(agent: NativeID, path: String?,
                              canSend: DeskSendCheck? = nil) async throws -> HostAgentDesk.Files {
        let data = try await hostDesk(agent: agent, read: .files(path: path), canSend: canSend)
        do { return try HostAgentDesk.files(data, for: path) }
        catch { throw NativeDomainClientFailure.invalidResponse }
    }

    private func hostDesk(agent: NativeID, read: HostAgentDesk.Read, canSend: DeskSendCheck?) async throws -> Data {
        let body: Data
        do { body = try HostAgentDesk.deskBody(agent: agent, read: read) }
        catch { throw NativeDomainClientFailure.invalidRequest }
        let response = try await performAuthorized(
            url: Self.hostDeskURL, body: body,
            extraHeaders: [HostAgentDesk.bridgeHeader: HostAgentDesk.bridgeVersion],
            maximumResponseBodyBytes: HostAgentDesk.maximumDeskBytes, canSend: canSend)
        if response.status == 429 { throw HostAgentDesk.ReadBusy() }
        guard response.status == 200 else {
            throw response.status >= 500 ? NativeDomainClientFailure.transportUnavailable
                : NativeDomainClientFailure.invalidResponse
        }
        return response.body
    }

    /// Pause / Resume or one routine on or off (desktop `requestHostAgentControl`).
    /// A stopped runtime (409) and the shared cooldown (429) are their own outcomes.
    public func hostAgentControl(agent: NativeID, _ control: HostAgentDesk.Control,
                                 canSend: DeskSendCheck? = nil) async -> HostAgentDesk.ControlOutcome {
        guard let body = try? control.body(agent: agent) else { return .failed }
        do {
            let response = try await performAuthorized(
                url: Self.hostControlURL, body: body,
                extraHeaders: [HostAgentDesk.bridgeHeader: HostAgentDesk.bridgeVersion],
                maximumResponseBodyBytes: HostAgentDesk.maximumControlBytes, canSend: canSend)
            switch response.status {
            case 200:
                guard let reply = try? HostAgentDesk.controlReply(response.body, for: control) else { return .failed }
                return .changed(reply.changed)
            case 409: return .stopped
            case 429: return .busy
            default: return .failed
            }
        } catch NativeDomainClientFailure.cancelled {
            return .cancelled
        } catch {
            return .failed
        }
    }

    public func cloudScheduleStop(_ input: CloudScheduleStop.Request,
                                  onRouteUnavailable: @MainActor () -> Void = {}) async throws -> AssistantTurnStopResult {
        let body: Data
        do { body = try input.body() }
        catch { throw NativeDomainClientFailure.invalidRequest }
        let url = URL(string: Self.scheduleStopOrigin + CloudScheduleStop.path)!
        let receipt = try await performAuthorized(url: url, body: body, extraHeaders: [
            "Origin": Self.scheduleStopOrigin, CloudScheduleStop.bridgeHeader: CloudScheduleStop.bridgeVersion
        ], maximumResponseBodyBytes: 4_096)
        // Only a definitive denial withdraws this execution's Stop; a 503 is
        // transient: refused band, Stop offered again (review r1).
        if [403, 404].contains(receipt.status) { onRouteUnavailable() }
        do { return try CloudScheduleStop.result(status: receipt.status, data: receipt.body, for: input) }
        catch { throw NativeDomainClientFailure.invalidResponse }
    }

    /// First sign-in: the platform creates this account's default assistant and
    /// starter Protons if they are missing. Every step is idempotent, so a
    /// failure is simply retried by the next sign-in. `{disclosureVersion}`
    /// additionally asks the platform to place that assistant in the cloud
    /// (`atum.cloud-first-use/1.1` A1, vendored at `c18386519c28`) — the
    /// consent the person was shown at sign-in; `nil` sends `{}`, which keeps
    /// the Mac-first behaviour exactly.
    ///
    /// The production Shell that predates the versioned body refuses it with a
    /// 4xx. That refusal is not an error: the same request is retried exactly
    /// once with `{}`, so an old and a new Shell both work.
    public func ensureAssistant(disclosureVersion: Int64?, timeZone: String? = nil) async throws {
        let version = disclosureVersion.flatMap { (1...Int64(Int32.max)).contains($0) ? $0 : nil }
        let versionedBody = version.flatMap { Data("{\"disclosureVersion\":\($0)}".utf8) }
        var headers: [String: String] = [:]
        if let timeZone, OwnerTimeZoneContract.isValid(timeZone) {
            headers[OwnerTimeZoneContract.requestHeader] = timeZone
        }
        var response = try await performAuthorized(url: Self.assistantURL,
                                                   body: versionedBody ?? Data("{}".utf8),
                                                   extraHeaders: headers)
        if versionedBody != nil, response.status == 400 || response.status == 422 {
            response = try await performAuthorized(url: Self.assistantURL, body: Data("{}".utf8),
                                                   extraHeaders: headers)
        }
        guard response.status == 200 else { throw NativeDomainClientFailure.http(try httpFailure(response)) }
        _ = try decode(AssistantProvisionResponse.self, data: response.body)
    }

    /// Reads the eligible, server-authored app projection. It does not issue a
    /// launch, connect a provider, or make a Matrix room available.
    public func apps() async throws -> AppCatalogResponse {
        try await requestWithHeaders(
            AppCatalogResponse.self, url: Self.appsURL, method: "GET", body: nil,
            acceptsAssistantNameRefusal: false, maximumResponseBodyBytes: 1_048_576,
            extraHeaders: [LookPackContract.negotiationHeader: LookPackContract.negotiationValue]
        ).value
    }

    /// Older platforms may omit this optional collection. Callers keep
    /// their last good account-scoped gallery when the read is unavailable.
    public func lookGallery() async throws -> LookGallery? {
        let result = try await response(
            url: Self.lookGalleryURL, method: "GET", body: nil,
            maximumRequestBodyBytes: 0, maximumResponseBodyBytes: 1_048_576,
            extraHeaders: [LookPackContract.negotiationHeader: LookPackContract.negotiationValue],
            acceptedStatuses: [200, 404], reportsAuthenticationFailure: false
        )
        guard result.status == 200 else { return nil }
        return try decode(LookGallery.self, data: result.body)
    }

    /// Asset URLs are derived from a validated digest on the fixed public
    /// route. The bounded transport refuses redirects, credentials and cookies.
    nonisolated static func fetchLookAssetBytes(
        _ variant: LookAssetVariant, protocolClasses: [URLProtocol.Type]? = nil
    ) async throws -> Data {
        guard variant.isSupportedRaster else { throw NativeDomainClientFailure.invalidRequest }
        let url = URL(string: "https://api.atumplatform.com/api/matrix/v1/look-assets/" + variant.sha256)!
        var request = URLRequest(url: url)
        request.setValue(variant.mime.rawValue, forHTTPHeaderField: "Accept")
        let operation = NativeDomainBoundedOperation(
            request: request, protocolClasses: protocolClasses, timeout: 20,
            maximumBodyBytes: variant.bytes, expectedMediaType: variant.mime.rawValue
        )
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in operation.start(continuation) }
        } onCancel: {
            operation.cancel()
        }
        guard result.status == 200 else { throw NativeDomainClientFailure.invalidResponse }
        return result.body
    }

    /// The platform's official accounts: who the Founder is and which accounts
    /// carry a mark. Preparation no longer reads a principal, email or identity
    /// lookup; only the closed answer above becomes state.
    public func officialAccounts() async throws -> OfficialAccountsResponse {
        try await read(OfficialAccountsResponse.self, url: Self.officialAccountsURL,
                       maximumResponseBodyBytes: 32_768)
    }

    /// The app's workspace manifest, with its declared panel pages. The
    /// platform serves it at `/apps/{slug}/manifest` (desktop
    /// `electron/matrix/account.ts` `appRequest`), and adds the optional
    /// `app_panel` sibling only for the `atum.app-panel/1` negotiation header.
    public func appWorkspace(slug: String) async throws -> AppWorkspaceSnapshot {
        try await appWorkspace(slug: slug, intakeDispatchGate: nil)
    }

    private func appWorkspace(slug: String, intakeDispatchGate: NativeDispatchGate?) async throws -> AppWorkspaceSnapshot {
        var headers = [
            AppPanelContract.negotiationHeader: AppPanelContract.profile,
            LookPackContract.negotiationHeader: LookPackContract.negotiationValue,
            AppBotChatChipsContract.negotiationHeader: AppBotChatChipsContract.profile,
        ]
        if intakeDispatchGate != nil { headers[ProviderDirectIntake.negotiationHeader] = ProviderDirectIntake.profile }
        let snapshot = try await requestWithHeaders(
            AppWorkspaceSnapshot.self, url: try appURL(slug, suffix: "manifest"),
            method: "GET", body: nil, acceptsAssistantNameRefusal: false,
            extraHeaders: headers, dispatchGate: intakeDispatchGate
        ).value
        guard snapshot.slug == slug else { throw NativeDomainClientFailure.invalidResponse }
        return snapshot
    }

    /// Bot API 1.3: the app bot's composer chips for this one-to-one chat
    /// (`GET /apps/{slug}/bot/chips?room_id=`). `Accept-Language` picks the
    /// operator-reviewed route labels' language.
    public func appBotChatChips(slug: String, roomID: String, locale: String) async throws -> AppBotChatChipsResponse {
        try await requestWithHeaders(
            AppBotChatChipsResponse.self, url: try appBotChatChipsURL(slug: slug, roomID: roomID),
            method: "GET", body: nil, acceptsAssistantNameRefusal: false,
            maximumResponseBodyBytes: 32_768,
            extraHeaders: ["Accept-Language": AppBotChatChipsContract.language(locale)]
        ).value
    }

    /// Bot API 1.3: dismiss one chip (`POST /apps/{slug}/bot/chips/dismiss`).
    /// A `409 revision_mismatch` is an answer, not an error.
    public func dismissAppBotChatChip(slug: String,
                                      value: AppBotChatChipsDismissRequest) async throws -> AppBotChatChipsDismissOutcome {
        let body: Data
        do { body = try JSONEncoder().encode(value) }
        catch { throw NativeDomainClientFailure.invalidRequest }
        let result = try await response(url: try appURL(slug, suffix: "bot/chips/dismiss"), method: "POST", body: body,
                                        maximumRequestBodyBytes: 4_096, maximumResponseBodyBytes: 4_096,
                                        acceptedStatuses: [200, 409])
        if result.status == 409 {
            return .revisionMismatch(revision: try decode(AppBotChatChipsRevisionMismatch.self, data: result.body).revision)
        }
        let decoded = try decode(AppBotChatChipsDismissResponse.self, data: result.body)
        return decoded.dismissed ? .dismissed(revision: decoded.revision) : .notDismissed(revision: decoded.revision)
    }

    private func appBotChatChipsURL(slug: String, roomID: String) throws -> URL {
        guard AppBotChatChipsContract.isRoomID(roomID),
              var components = URLComponents(url: try appURL(slug, suffix: "bot/chips"), resolvingAgainstBaseURL: false),
              let encoded = roomID.addingPercentEncoding(withAllowedCharacters: Self.queryValueCharacters) else {
            throw NativeDomainClientFailure.invalidRequest
        }
        components.percentEncodedQuery = "room_id=" + encoded
        guard let url = components.url else { throw NativeDomainClientFailure.invalidRequest }
        return url
    }

    /// RFC 3986 unreserved characters only: everything else in a room ID is
    /// percent-encoded.
    private static let queryValueCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    public func appBotStatus(slug: String) async throws -> AppBotSetupStatus {
        try await read(AppBotSetupStatus.self, url: try appURL(slug, suffix: "bot"))
    }

    /// Records only the displayed version and locale. Provenance is derived
    /// from the admitted iOS MAS client and is intentionally not representable
    /// in this request type.
    public func acceptAppBotConsent(slug: String,
                                    value: AppBotConsentRequest) async throws -> AppBotSetupStatus {
        try await acceptAppBotConsent(slug: slug, value: value, dispatchGate: nil)
    }

    public func acceptAppBotConsent(slug: String, value: AppBotConsentRequest,
                                    dispatchGate: NativeDispatchGate?) async throws -> AppBotSetupStatus {
        let body: Data
        do { body = try JSONEncoder().encode(value) }
        catch { throw NativeDomainClientFailure.invalidRequest }
        let status = try await request(AppBotSetupStatus.self,
                                       url: try appURL(slug, suffix: "bot/consent"),
                                       method: "POST", body: body,
                                       acceptsAssistantNameRefusal: false, dispatchGate: dispatchGate)
        guard status.consent.state == .accepted,
              status.consent.disclosureVersion == value.disclosureVersion,
              status.consent.locale == value.locale else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return status
    }

    /// The platform's canonical-room arbitration for an app bot's chat. A 404
    /// (or an explicit `not_found`) is the older Shell without the route and
    /// answers `.routeAbsent`; any other refusal is an error, never a fallback.
    public func startAppBot(slug: String, value: AppBotStartRequest) async throws -> AppBotStartResult {
        try await startAppBot(slug: slug, value: value, dispatchGate: nil)
    }

    public func startAppBot(slug: String, value: AppBotStartRequest,
                            dispatchGate: NativeDispatchGate?) async throws -> AppBotStartResult {
        let body: Data
        do { body = try JSONEncoder().encode(value) }
        catch { throw NativeDomainClientFailure.invalidRequest }
        let response = try await performAuthorized(url: try appURL(slug, suffix: "bot/start"), body: body,
                                                   dispatchGate: dispatchGate)
        switch response.status {
        case 200:
            let answer = try decode(AppBotStartAnswer.self, data: response.body)
            return answer == .notFound ? .routeAbsent : .answer(answer)
        case 404:
            return .routeAbsent
        default:
            throw NativeDomainClientFailure.http(try httpFailure(response))
        }
    }

    public func appConnection(slug: String) async throws -> AppConnectionSnapshot {
        let snapshot = try await read(AppConnectionSnapshot.self,
                                      url: try appURL(slug, suffix: "connection"))
        guard snapshot.app == slug else { throw NativeDomainClientFailure.invalidResponse }
        return snapshot
    }

    /// Ends the Atum connection to the person's account in the app
    /// (`POST /apps/{slug}/disconnect`, account-settings plan slice 1). The
    /// body is exactly `{}`: the platform derives the owner from the admitted
    /// client and refuses any field. The answer is the committed link state;
    /// a thrown error after the dispatch gate passed means the outcome is
    /// unknown, never that nothing changed.
    public func disconnectApp(slug: String, dispatchGate: NativeDispatchGate? = nil) async throws
        -> AppDisconnectAnswer {
        try await request(AppDisconnectAnswer.self, url: try appURL(slug, suffix: "disconnect"),
                          method: "POST", body: Self.disconnectBody,
                          acceptsAssistantNameRefusal: false, dispatchGate: dispatchGate)
    }

    /// Withdraws the chat permission (`DELETE /apps/{slug}/bot/consent`,
    /// admitted for iOS since mobile-native-api v1.3). The platform reads a
    /// zero-byte body; the transport needs a non-nil body for any non-GET, so
    /// it is an empty `Data()`. The answer is the status after the revoke;
    /// the caller classifies it (still accepted is not a confirmation).
    public func revokeAppBotConsent(slug: String, dispatchGate: NativeDispatchGate? = nil) async throws
        -> AppBotSetupStatus {
        try await request(AppBotSetupStatus.self, url: try appURL(slug, suffix: "bot/consent"),
                          method: "DELETE", body: Data(),
                          acceptsAssistantNameRefusal: false, dispatchGate: dispatchGate)
    }

    static let disconnectBody = Data("{}".utf8)

    /// The client-side method rule for the app account routes: Disconnect is
    /// only a `POST` of exactly `{}`; the consent route is only a `POST` with a
    /// body (agree) or a zero-byte `DELETE` (withdraw); the connection is only
    /// read. Anything else is refused before it is sent.
    static func admitsAppManageMethod(suffix: String?, method: String, body: Data?) -> Bool {
        switch suffix {
        case "disconnect": return method == "POST" && body == disconnectBody
        case "bot/consent": return (method == "POST" && body?.isEmpty == false)
            || (method == "DELETE" && body?.isEmpty == true)
        case "connection": return method == "GET" && body == nil
        default: return true
        }
    }

    public func beginAppConnection(slug: String,
                                   value: AppLinkConnectRequest,
                                   dispatchGate: NativeDispatchGate? = nil) async throws -> AppLinkConnectResponse {
        let body: Data
        do { body = try JSONEncoder().encode(value) }
        catch { throw NativeDomainClientFailure.invalidRequest }
        let connection = try await request(AppLinkConnectResponse.self,
                                           url: try appURL(slug, suffix: "connect"),
                                           method: "POST", body: body,
                                           acceptsAssistantNameRefusal: false, dispatchGate: dispatchGate)
        guard dispatchGate?() != false else { throw NativeDispatchBlocked() }
        return connection
    }

    public func confirmAppConnection(slug: String,
                                     value: AppLinkConfirmRequest,
                                     dispatchGate: NativeDispatchGate? = nil) async throws -> AppLinkConfirmResponse {
        let body: Data
        do { body = try JSONEncoder().encode(value) }
        catch { throw NativeDomainClientFailure.invalidRequest }
        return try await request(AppLinkConfirmResponse.self,
                                 url: try appURL(slug, suffix: "connect/confirm"),
                                 method: "POST", body: body,
                                 acceptsAssistantNameRefusal: false, dispatchGate: dispatchGate)
    }

    /// The next authenticated setup read establishes the outcome of this
    /// confirmation, including when its reply was lost or refused.
    public func confirmAppConnectionForIntake(slug: String, value: AppLinkConfirmRequest,
                                             isCurrent: @escaping NativeDispatchGate) async throws {
        do {
            _ = try await confirmAppConnection(slug: slug, value: value, dispatchGate: isCurrent)
        } catch {
            try requireActiveTask()
            guard isCurrent() else { throw NativeDispatchBlocked() }
        }
    }

    public func appIntake(slug: String, dispatchGate: NativeDispatchGate? = nil) async throws -> AppIntakeStatus {
        try await request(AppIntakeStatus.self, url: try appURL(slug, suffix: "bot/intake"),
                          method: "GET", body: nil, acceptsAssistantNameRefusal: false, dispatchGate: dispatchGate)
    }

    public func submitAppIntake(slug: String, value: AppIntakeSubmission,
                                dispatchGate: @escaping NativeDispatchGate) async throws -> AppIntakeStatus {
        let body: Data
        do { body = try JSONEncoder().encode(value) }
        catch { throw NativeDomainClientFailure.invalidRequest }
        let response = try await response(url: try appURL(slug, suffix: "bot/intake"),
                                          method: "POST", body: body,
                                          maximumRequestBodyBytes: 16_384,
                                          maximumResponseBodyBytes: 262_144,
                                          acceptedStatuses: [200, 400, 409], dispatchGate: dispatchGate)
        if response.status == 200 { return try decode(AppIntakeStatus.self, data: response.body) }
        if response.status == 400 {
            let failure: AppIntakeErrorResponse
            do { failure = try NativeAPI.decode(AppIntakeErrorResponse.self, from: response.body) }
            catch { throw NativeDomainClientFailure.invalidResponse }
            throw AppIntakeSubmissionFailure.invalid(field: failure.field)
        }
        if response.status == 409,
           (try? NativeAPI.decode(DirectIntakeRequiredResponse.self, from: response.body)) != nil {
            throw AppIntakeSubmissionFailure.directIntakeRequired
        }
        throw NativeDomainClientFailure.http(try httpFailure(response))
    }

    public func providerIntakeSetup(app: AppDescriptor,
                                    copyTerms: AppCopyTermsState = .absent,
                                    isCurrent: @escaping NativeDispatchGate) async throws -> ProviderIntakeSetup {
        guard app.intakeProfile == ProviderDirectIntake.profile,
              AppOnboardingPolicy.hasRequiredLegalURL(for: app, copyTerms: copyTerms) else {
            throw NativeDomainClientFailure.invalidRequest
        }
        let setup = try await request(ProviderIntakeSetupResponse.self,
            url: try appURL(app.app, suffix: "bot/intake/setup"), method: "GET", body: nil,
            acceptsAssistantNameRefusal: false, maximumResponseBodyBytes: 4_096, dispatchGate: isCurrent)
        guard isCurrent() else { throw NativeDispatchBlocked() }
        guard setup.appVersionID.rawValue == app.appVersionID.rawValue else { throw NativeDomainClientFailure.invalidResponse }
        return setup.state
    }

    /// The manifest supplies the approved HTTPS origin and the grant must
    /// echo it. Read it fresh in the context of this catalog version.
    public func beginProviderIntake(app: AppDescriptor, initiationID: NativeID,
                                    locale: AppBotConsentLocale, copyTerms: AppCopyTermsState = .absent,
                                    resuming: ProviderIntakeSession? = nil,
                                    isCurrent: @escaping NativeDispatchGate) async throws -> ProviderIntakeSession {
        guard app.intakeProfile == ProviderDirectIntake.profile,
              AppOnboardingPolicy.hasRequiredLegalURL(for: app, copyTerms: copyTerms) else {
            throw NativeDomainClientFailure.invalidRequest
        }
        let workspace = try await appWorkspace(slug: app.app, intakeDispatchGate: isCurrent)
        guard workspace.appVersionID == app.appVersionID, workspace.intakeProfile == app.intakeProfile,
              let origin = workspace.webOrigin,
              let registeredOrigin = try? ProviderDirectIntake.origin(origin.absoluteString),
              registeredOrigin.host != Self.baseURL.host else {
            throw NativeDomainClientFailure.invalidResponse
        }
        let body = try JSONEncoder().encode(ProviderDirectIntake.AuthorityRequest(
            appVersionID: app.appVersionID.rawValue, initiationID: initiationID, locale: locale
        ))
        let response = try await response(url: try appURL(app.app, suffix: "bot/intake/authority"),
            method: "POST", body: body, maximumRequestBodyBytes: 4_096, maximumResponseBodyBytes: 16_384,
            dispatchGate: isCurrent)
        // The closed authority envelope is the only intake response that
        // carries a credential. Its schema admits one scoped token.
        guard let authority = try? NativeAPI.decode(
            ProviderDirectIntake.Authority.self, from: response.body, forbidden: []
        ) else { throw NativeDomainClientFailure.invalidResponse }
        let now = Date()
        guard isCurrent() else { throw NativeDispatchBlocked() }
        guard authority.origin == registeredOrigin,
              authority.binding.appVersionID.rawValue == app.appVersionID.rawValue,
              authority.binding.initiationID == initiationID,
              authority.issuedAt <= now.addingTimeInterval(30), authority.expiresAt > now else {
            throw NativeDomainClientFailure.invalidResponse
        }
        if let resuming {
            guard resuming.slug == app.app, resuming.locale == locale,
                  resuming.authority.binding == authority.binding, resuming.authority.origin == authority.origin else {
                throw NativeDomainClientFailure.invalidResponse
            }
        }
        return ProviderIntakeSession(slug: app.app, locale: locale, authority: authority)
    }

    public func providerIntake(_ session: ProviderIntakeSession,
                               isCurrent: NativeDispatchGate) async throws -> ProviderIntakeState {
        try await providerIntakeResponse(session, body: nil, submittedForm: nil, isCurrent: isCurrent)
    }

    public func submitProviderIntake(_ session: ProviderIntakeSession, form: ProviderIntakeForm,
                                     values: [String: String],
                                     isCurrent: NativeDispatchGate) async throws -> ProviderIntakeState {
        guard form.binding == session.authority.binding, form.locale == session.locale else {
            throw NativeDomainClientFailure.invalidRequest
        }
        let body = try JSONEncoder().encode(form.submission(values))
        return try await providerIntakeResponse(session, body: body, submittedForm: form, isCurrent: isCurrent)
    }

    public func completeProviderIntake(_ session: ProviderIntakeSession, receipt: ProviderIntakeReceipt,
                                       isCurrent: @escaping NativeDispatchGate) async throws -> ProviderIntakeCompletion {
        let binding = session.authority.binding
        guard receipt.binding == binding else { throw NativeDomainClientFailure.invalidRequest }
        let body = try JSONEncoder().encode(ProviderDirectIntake.CompletionRequest(
            binding: binding, receipt: receipt.value
        ))
        let result = try await response(url: try appURL(session.slug, suffix: "bot/intake/complete"),
            method: "POST", body: body, maximumRequestBodyBytes: 4_096, maximumResponseBodyBytes: 16_384,
            acceptedStatuses: [200, 409],
            dispatchGate: isCurrent)
        guard isCurrent() else { throw NativeDispatchBlocked() }
        if result.status == 409 {
            _ = try decode(ProviderDirectIntake.CompletionPending.self, data: result.body)
            return .roomPending
        }
        let completion = try decode(ProviderDirectIntake.Completion.self, data: result.body)
        guard completion.binding == binding else { throw NativeDomainClientFailure.invalidResponse }
        return .ready(completion.roomID)
    }

    /// The receipt is the only authority to finish setup. Start-chat binds a
    /// canonical room if needed, then the identical receipt goes back to Atum.
    public func redeemProviderIntake(_ session: ProviderIntakeSession, receipt: ProviderIntakeReceipt,
                                     app: AppDescriptor, chats: some AppBotChatPort,
                                     account: UUID, journal: ProviderIntakeRoomStartJournal,
                                     isCurrent: @escaping NativeDispatchGate) async throws -> MatrixRoomID {
        guard app.app == session.slug, app.appVersionID.rawValue == session.authority.binding.appVersionID.rawValue,
              app.intakeProfile == ProviderDirectIntake.profile, let bot = app.bot else {
            throw NativeDomainClientFailure.invalidRequest
        }
        let binding = session.authority.binding
        let appID = app.appID.rawValue
        func finish(_ room: MatrixRoomID) throws -> MatrixRoomID {
            try journal.clear(account: account, appID: appID, binding: binding)
            return room
        }
        switch try await completeProviderIntake(session, receipt: receipt, isCurrent: isCurrent) {
        case .ready(let room): return try finish(room)
        case .roomPending:
            let requestID = try journal.requestID(account: account, appID: appID, binding: binding)
            do {
                guard let started = try await AppBotRoomArbitration.resolve(
                    app: app, bot: bot, requestID: requestID, backend: self, chats: chats,
                    retryDelays: [], sleep: { _ in },
                    dispatchGate: isCurrent, requiresPlatform: true
                ), case .ready(let room) = try await completeProviderIntake(session, receipt: receipt, isCurrent: isCurrent),
                    room.rawValue == started else { throw NativeDomainClientFailure.invalidResponse }
                return try finish(room)
            } catch let failure as AppStartFailure {
                if case .platformUnavailable = failure, isCurrent() {
                    try journal.clear(account: account, appID: appID, binding: binding)
                }
                throw failure
            }
        }
    }

    private func providerIntakeResponse(_ session: ProviderIntakeSession, body: Data?,
                                        submittedForm: ProviderIntakeForm?,
                                        isCurrent: NativeDispatchGate) async throws -> ProviderIntakeState {
        try requireActiveTask()
        guard isCurrent() else { throw NativeDispatchBlocked() }
        guard session.authority.expiresAt > Date(), (body?.count ?? 0) <= 131_072,
              let url = URL(string: session.authority.origin.absoluteString + ProviderDirectIntake.path) else {
            throw NativeDomainClientFailure.invalidRequest
        }
        // No call to the platform authorization provider or automatic 401
        // replay. Values exist only in this ephemeral provider request.
        var request = URLRequest(url: url)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        request.setValue("Bearer " + session.authority.token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue(session.locale.rawValue, forHTTPHeaderField: "Accept-Language")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let operation = NativeDomainBoundedOperation(
            request: request, protocolClasses: protocolClasses, timeout: 15, maximumBodyBytes: 131_072
        )
        let response = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { operation.start($0) }
        } onCancel: {
            operation.cancel()
        }
        try requireActiveTask()
        guard isCurrent() else { throw NativeDispatchBlocked() }
        guard response.status == 200 || (submittedForm != nil && [400, 409].contains(response.status)) else {
            throw NativeDomainClientFailure.invalidResponse
        }
        let result = try decode(ProviderIntakeResponse.self, data: response.body)
        guard result.binding == session.authority.binding else { throw NativeDomainClientFailure.invalidResponse }
        switch (response.status, result.outcome) {
        case (200, .state(.complete(let receipt))):
            return .complete(receipt)
        case (200, .state(.form(let form))) where form.locale == session.locale:
            return .form(form)
        case (409, .state(.form(let form))) where form.locale == session.locale
                && form.schemaRevision != submittedForm?.schemaRevision:
            return .form(form)
        case (400, .invalid(let field)) where field == nil || submittedForm?.fields.contains(where: {
            $0.name == field
        }) == true:
            throw AppIntakeSubmissionFailure.invalid(field: field)
        default:
            throw NativeDomainClientFailure.invalidResponse
        }
    }

    public func launchApp(slug: String, value: AppLaunchRequest) async throws -> AppLaunchResponse {
        guard AppOnboardingPolicy.allowsLaunch(slug: slug, routeID: value.routeID) else {
            throw NativeDomainClientFailure.invalidRequest
        }
        let body: Data
        do { body = try JSONEncoder().encode(value) }
        catch { throw NativeDomainClientFailure.invalidRequest }
        return try await request(AppLaunchResponse.self,
                                 url: try appURL(slug, suffix: "launch"),
                                 method: "POST", body: body,
                                 acceptsAssistantNameRefusal: false)
    }

    /// Only the five native-admitted Store operations; topups/tasks and the
    /// desktop-only per-purchase status route are intentionally absent.
    public func storeEntitlements() async throws -> StoreEntitlementsResponse {
        try await storeRead(StoreEntitlementsResponse.self, path: "entitlements")
    }

    public func storePurchases() async throws -> StorePurchasesResponse {
        try await storeRead(StorePurchasesResponse.self, path: "purchases")
    }

    public func acquireStoreItem(_ attempt: StorePurchaseAttempt,
                                 dispatchGate: NativeDispatchGate? = nil) async throws -> StorePurchaseResult {
        let data = try await storeData(url: Self.baseURL.appendingPathComponent("store/purchases"),
            method: "POST", body: attempt.body, extraHeaders: [
                StoreWire.capabilitiesHeader: StoreWire.capabilities,
                "Idempotency-Key": attempt.idempotencyKey.rawValue
            ], dispatchGate: dispatchGate)
        let result = try StoreWire.decode(StorePurchaseResult.self, from: data)
        try attempt.validate(result)
        return result
    }

    public func cancelStoreSubscription(_ id: NativeID) async throws -> StoreEntitlement {
        let data = try await storeData(url: Self.baseURL.appendingPathComponent("store/entitlements/" + id.rawValue + "/cancel"),
            method: "POST", body: Data("{}".utf8), extraHeaders: [StoreWire.capabilitiesHeader: StoreWire.capabilities])
        let result = try StoreWire.decode(StoreEntitlement.self, from: data)
        guard result.id == id, result.subscription?.state == .cancelled else { throw NativeDomainClientFailure.invalidResponse }
        return result
    }

    private func storeRead<T: Decodable>(_ type: T.Type, path: String) async throws -> T {
        let data = try await storeData(url: Self.baseURL.appendingPathComponent("store/" + path),
            method: "GET", body: nil, extraHeaders: [StoreWire.capabilitiesHeader: StoreWire.capabilities])
        return try StoreWire.decode(type, from: data)
    }

    private func storeData(url: URL, method: String, body: Data?, extraHeaders: [String: String],
                           dispatchGate: NativeDispatchGate? = nil) async throws -> Data {
        try await response(url: url, method: method, body: body,
            maximumRequestBodyBytes: 4096, maximumResponseBodyBytes: 1_048_576,
            extraHeaders: extraHeaders, dispatchGate: dispatchGate).body
    }

    public func storeCatalog() async throws -> StoreCatalogResponse {
        try await storeRead(StoreCatalogResponse.self, path: "catalog")
    }

    /// REL-DEL: the deletion status read, raw, for the flow's tolerant reader
    /// (`AccountDeletionWire`). A 503 means the server has deletion switched
    /// off. One 401 refresh, as other reads.
    public func accountDeletionStatus() async throws -> AccountDeletionHTTPReply {
        try requireActiveTask()
        let token = try await authorize()
        try requireActiveTask()
        var result = try await perform(url: Self.accountDeletionURL, token: token, method: "GET", body: nil,
                                       maximumRequestBodyBytes: 0, maximumResponseBodyBytes: 262_144)
        if result.status == 401 {
            let refreshed = try await authorize(rejecting: MatrixBearerRejection(accessToken: token))
            try requireActiveTask()
            result = try await perform(url: Self.accountDeletionURL, token: refreshed, method: "GET", body: nil,
                                       maximumRequestBodyBytes: 0, maximumResponseBodyBytes: 262_144)
            if result.status == 401 { reportTerminalRejection(refreshed) }
        }
        return AccountDeletionHTTPReply(status: result.status, body: result.body)
    }

    /// REL-DEL: a POST channel bound to the bearer current now. The D1 profile
    /// recovers a lost answer only for the original bearer and exact body,
    /// so the channel never refreshes, never reports a 401 (the account is
    /// fenced once accepted) and keeps this client alive for replays. The
    /// bearer stays inside the channel.
    public func accountDeletionSubmission() async throws -> AccountDeletionSubmission {
        try requireActiveTask()
        let token = try await authorize()
        try requireActiveTask()
        return NativeAccountDeletionSubmission(bearer: token) { body in
            let result = try await self.perform(url: Self.accountDeletionURL, token: token, method: "POST", body: body,
                                                maximumRequestBodyBytes: 20_480, maximumResponseBodyBytes: 65_536)
            return AccountDeletionHTTPReply(status: result.status, body: result.body)
        }
    }

    public func wallet() async throws -> WalletResponse {
        try await requestWithHeaders(WalletResponse.self, url: Self.walletURL,
                                     method: "GET", body: nil, acceptsAssistantNameRefusal: false,
                                     extraHeaders: [Self.walletProjectionHeader: Self.walletProjectionVersion]).value
    }

    /// Starts or observes this signed-in account's personal Drive mapping.
    /// The domain bearer is used only at Shell; the returned server URL never
    /// carries file authority.
    public func driveAccount() async throws -> DriveAccount {
        let response = try await performAuthorized(url: Self.driveAccountURL,
                                                   body: Data("{}".utf8))
        guard response.status == 200 else {
            throw NativeDomainClientFailure.http(try httpFailure(response))
        }
        return try DriveAccount.decode(response.body)
    }

    /// Resolves one exact public handle through the owner-bound directory.
    /// The typed handle keeps arbitrary query strings out of the bearer
    /// transport; the response is still only a lookup, never room authority.
    public func aliasLookup(handle: NativeHandle) async throws -> AliasLookupResponse {
        var components = URLComponents(url: Self.aliasLookupURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "handle", value: handle.rawValue)]
        guard let url = components.url else { throw NativeDomainClientFailure.invalidRequest }
        let response = try await read(AliasLookupResponse.self, url: url)
        switch response {
        case let .assigned(value):
            guard value.handle == handle else { throw NativeDomainClientFailure.invalidResponse }
        case let .unassigned(returned, _):
            guard returned == handle else { throw NativeDomainClientFailure.invalidResponse }
        }
        return response
    }

    /// Resolves one exact email through the authenticated alias directory.
    public func aliasSearch(email: String) async throws -> AliasSearchResponse {
        guard let email = NativeEmailAddress.normalized(email) else {
            throw NativeDomainClientFailure.invalidRequest
        }
        let body = try JSONEncoder().encode(["email": email])
        return try await request(AliasSearchResponse.self, url: Self.aliasSearchURL, method: "POST", body: body,
                                 acceptsAssistantNameRefusal: false,
                                 maximumRequestBodyBytes: 4_096, maximumResponseBodyBytes: 4_096)
    }

    /// Whether `handle` could be this assistant's (desktop's handle editor
    /// and create sheet check as typing pauses). Only a well-formed handle is
    /// sent; the platform still decides availability and reserved names.
    public func aliasCheck(handle: NativeHandle, assistantID: NativeID) async throws -> AgentAliasCheck {
        var components = URLComponents(url: Self.aliasCheckURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "handle", value: handle.rawValue),
                                 URLQueryItem(name: "assistantId", value: assistantID.rawValue)]
        guard let url = components.url else { throw NativeDomainClientFailure.invalidRequest }
        let check = try await read(AgentAliasCheck.self, url: url, maximumResponseBodyBytes: 4_096)
        if let returned = check.handle, returned != handle { throw NativeDomainClientFailure.invalidResponse }
        return check
    }

    /// Whether `handle` could be the signed-in person's own (Settings › Account
    /// › Public handle). No assistant selector: the bearer names the person.
    /// Advisory only; the claim or rename can still lose to someone else.
    public func aliasCheck(handle: NativeHandle) async throws -> AgentAliasCheck {
        var components = URLComponents(url: Self.aliasCheckURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "handle", value: handle.rawValue)]
        guard let url = components.url else { throw NativeDomainClientFailure.invalidRequest }
        let check = try await read(AgentAliasCheck.self, url: url, maximumResponseBodyBytes: 4_096)
        if let returned = check.handle, returned != handle { throw NativeDomainClientFailure.invalidResponse }
        return check
    }

    /// The signed-in human's handle. No assistant selector; the bearer names the owner.
    public func aliasCurrent() async throws -> AliasCurrentResponse {
        let result = try await response(url: Self.aliasCurrentURL, method: "GET", body: nil,
                                        maximumRequestBodyBytes: 0, maximumResponseBodyBytes: 4_096,
                                        reportsAuthenticationFailure: false)
        return try decode(AliasCurrentResponse.self, data: result.body)
    }

    /// One answer per requested identity, in request order. Version 2 carries
    /// directory revisions; older servers can be queried with a legacy request.
    public func aliasContacts(_ input: AliasContactsRequest) async throws -> AliasContactsResponse {
        let body = try JSONEncoder().encode(input)
        let wire = try await response(url: Self.aliasContactsURL, method: "POST", body: body,
                                      maximumRequestBodyBytes: 16_384, maximumResponseBodyBytes: 32_768,
                                      reportsAuthenticationFailure: false)
        let result = try decode(AliasContactsResponse.self, data: wire.body)
        guard result.contacts.map({ $0.matrixUser.rawValue }) == input.matrixUsers,
              (result.revision != nil) == (input.schemaVersion != nil) else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return result
    }

    /// This assistant's assigned handle, or `.none`.
    public func aliasCurrent(assistantID: NativeID) async throws -> AliasCurrentResponse {
        var components = URLComponents(url: Self.aliasCurrentURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "assistantId", value: assistantID.rawValue)]
        guard let url = components.url else { throw NativeDomainClientFailure.invalidRequest }
        return try await read(AliasCurrentResponse.self, url: url, maximumResponseBodyBytes: 4_096)
    }

    /// Gives an assistant without a handle its first one. The request ID
    /// makes a resend after a lost answer a replay, never a second claim.
    public func aliasClaim(_ input: AgentAliasClaimRequest,
                           isCurrent: NativeDispatchGate = { true }) async throws -> AgentAliasAssignment {
        let assignment = try await aliasChange(input, url: Self.aliasClaimURL, isCurrent: isCurrent)
        guard assignment.handle == input.handle, assignment.previous == nil else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return assignment
    }

    /// Changes an assistant's handle (once every 30 days; the old one stays
    /// held for 30 days). A refusal inside the wait is `limit` with its wait.
    public func aliasRename(_ input: AgentAliasRenameRequest,
                            isCurrent: NativeDispatchGate = { true }) async throws -> AgentAliasAssignment {
        let assignment = try await aliasChange(input, url: Self.aliasRenameURL, isCurrent: isCurrent)
        guard assignment.handle == input.handle, assignment.previous == input.from else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return assignment
    }

    /// Gives the signed-in person their first handle. Same idempotency as an
    /// assistant's: a resend with the same request ID is a replay.
    public func aliasClaim(_ input: PersonAliasClaimRequest,
                           isCurrent: NativeDispatchGate = { true }) async throws -> AgentAliasAssignment {
        let assignment = try await aliasChange(input, url: Self.aliasClaimURL, isCurrent: isCurrent)
        guard assignment.handle == input.handle, assignment.previous == nil else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return assignment
    }

    /// Changes the signed-in person's handle (once per rolling 30 days; the
    /// old one is held for them for 30 days and stops resolving at once).
    public func aliasRename(_ input: PersonAliasRenameRequest,
                            isCurrent: NativeDispatchGate = { true }) async throws -> AgentAliasAssignment {
        let assignment = try await aliasChange(input, url: Self.aliasRenameURL, isCurrent: isCurrent)
        guard assignment.handle == input.handle, assignment.previous == input.from else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return assignment
    }

    private func aliasChange<T: Encodable>(_ input: T, url: URL,
                                           isCurrent: NativeDispatchGate = { true }) async throws -> AgentAliasAssignment {
        let body: Data
        do { body = try JSONEncoder().encode(input) }
        catch { throw NativeDomainClientFailure.invalidRequest }
        return try await request(AgentAliasAssignment.self, url: url, method: "POST", body: body,
                                 acceptsAssistantNameRefusal: false,
                                 maximumRequestBodyBytes: 4_096, maximumResponseBodyBytes: 4_096,
                                 isCurrent: isCurrent)
    }

    /// Retires one of the owner's assistants for good (desktop
    /// `retireAgent`, platform `DELETE agents/{id}`). The platform refuses
    /// the primary. Nothing is changed on the phone until this returns.
    public func retireAgent(assistantID: NativeID,
                            isCurrent: NativeDispatchGate = { true }) async throws -> AgentRetirement {
        guard let url = URL(string: Self.agentsURL.absoluteString + "/" + assistantID.rawValue) else {
            throw NativeDomainClientFailure.invalidRequest
        }
        let retired = try await request(AgentRetirement.self, url: url, method: "DELETE", body: Data(),
                                        acceptsAssistantNameRefusal: false,
                                        maximumRequestBodyBytes: 0, maximumResponseBodyBytes: 4_096,
                                        isCurrent: isCurrent)
        guard retired.id == assistantID else { throw NativeDomainClientFailure.invalidResponse }
        return retired
    }

    /// Probes and reads the company directory under `Atum-Company-Wire: 1.1`.
    /// A v1 answer is returned as `.v1`, never widened into the 1.1 shapes.
    public func companyList() async throws -> CompanyRead<CompanyList> {
        try CompanyWorkspaceWire.decodeList(try await companyData(url: Self.companiesURL,
                                                                  method: "GET", body: nil))
    }

    public func companySnapshot(companyID: NativeID) async throws -> CompanyRead<CompanySnapshot> {
        try CompanyWorkspaceWire.decodeSnapshot(
            try await companyData(url: try companyURL(companyID), method: "GET", body: nil))
    }

    public func companyChannels(companyID: NativeID) async throws -> CompanyRead<CompanyChannelDirectory> {
        try CompanyWorkspaceWire.decodeChannelDirectory(
            try await companyData(url: try companyURL(companyID, suffix: "channels"),
                                  method: "GET", body: nil))
    }

    /// Desktop's unversioned GET view, scoped to the requested company.
    public func companyChannelAgent(companyID: NativeID) async throws -> CompanyChannelAgent {
        let agent = try await read(CompanyChannelAgent.self, url: try companyURL(companyID, suffix: "ai"),
                                  maximumResponseBodyBytes: 4_096)
        guard agent.companyID == companyID else { throw NativeDomainClientFailure.invalidResponse }
        return agent
    }

    public func acceptCompanyInvitation(companyID: NativeID, requestID: NativeID,
                                        invitationID: NativeID) async throws -> CompanySnapshot {
        let body: Data
        do {
            body = try JSONEncoder().encode(CompanyAcceptRequest(requestId: requestID,
                                                                 invitationId: invitationID))
        } catch {
            throw CompanyAPIError.invalid
        }
        let data = try await companyData(url: try companyURL(companyID, suffix: "accept"),
                                         method: "POST", body: body)
        let snapshot = try CompanyWorkspaceWire.decodeSnapshotV11(data)
        guard snapshot.company.id == companyID else { throw CompanyAPIError.invalid }
        return snapshot
    }

    public func leaveCompany(companyID: NativeID, requestID: NativeID) async throws -> CompanyLeaveAcknowledgement {
        let body: Data
        do {
            body = try JSONEncoder().encode(CompanyLeaveRequest(requestId: requestID))
        } catch {
            throw CompanyAPIError.invalid
        }
        let data = try await companyData(url: try companyURL(companyID, suffix: "leave"),
                                         method: "POST", body: body)
        let acknowledgement = try CompanyWorkspaceWire.decodeLeave(data)
        guard acknowledgement.companyId == companyID else { throw CompanyAPIError.invalid }
        return acknowledgement
    }

    /// `POST /companies` under `Atum-Company-Wire: 1.1`. The answer is the new
    /// company's first snapshot. A v1 answer (a rolled-back Shell) is a
    /// `CompanyWireRefusal`, never shown as a mistake in the name. The name is
    /// sent exactly as `CompanyName` shapes it, and the platform, not this
    /// client, decides who may create.
    public func createCompany(requestID: NativeID, displayName: String) async throws -> CompanySnapshot {
        guard let name = CompanyName.normalized(displayName), name == displayName else {
            throw CompanyAPIError.invalid
        }
        let body: Data
        do {
            body = try JSONEncoder().encode(CompanyCreateRequest(requestId: requestID, displayName: name))
        } catch {
            throw CompanyAPIError.invalid
        }
        let data = try await companyData(url: Self.companiesURL, method: "POST", body: body)
        return try CompanyWorkspaceWire.decodeSnapshotV11(data)
    }

    // MARK: Company invitations, invite links and channel create (TS-11, TS-13)

    /// `GET /company-capabilities` under wire 1.3 with `Atum-Company-Invites: 1`.
    public func companyInviteReadiness() async throws -> CompanyInviteReadiness {
        try decodeConversationAnswer(
            try await companyData(url: Self.companyCapabilitiesURL, method: "GET", body: nil, wire: .v1_3,
                                  extraHeaders: [CompanyInviteReadiness.profileHeader: CompanyInviteReadiness.profile])
        ) { try NativeAPI.decode(CompanyInviteReadiness.self, from: $0) }
    }

    /// Whether this install invites an existing account picked from the people
    /// directory (wire 1.10). A refused probe, or the 1.3 capability message,
    /// is "not available".
    public func companyDirectoryInvitations() async throws -> Bool {
        try decodeConversationAnswer(
            try await companyData(url: Self.companyCapabilitiesURL, method: "GET", body: nil, wire: .v1_10)
        ) { try NativeAPI.decode(CompanyDirectoryInvitationCapability.self, from: $0).available }
    }

    /// Invite an existing account picked from the people directory (wire 1.10):
    /// the platform resolves the Matrix user ID itself; the answer names no ID.
    public func inviteToCompany(companyID: NativeID, requestID: NativeID,
                                memberMatrixUser: NativeMatrixUser) async throws {
        let body = try conversationBody(CompanyDirectoryInvitationRequest(requestId: requestID,
                                                                         memberMatrixUser: memberMatrixUser))
        let answer = try decodeConversationAnswer(
            try await companyData(url: try companyURL(companyID, suffix: "invitations"),
                                  method: "POST", body: body, wire: .v1_10)
        ) { try NativeAPI.decode(CompanyInvitationCreateAnswer.self, from: $0) }
        guard answer.companyId == companyID, answer.schema == .directory else { throw CompanyAPIError.invalid }
    }

    /// One invitation by handle: the 1.1 `invite` (answered with the company's
    /// snapshot) or, on C1, the 1.3 durable invitation.
    public func inviteToCompany(companyID: NativeID, requestID: NativeID, handle: String,
                                method: CompanyInviteMethod) async throws {
        let checked: String
        do { checked = try CompanyHandle.checked(handle) } catch { throw CompanyAPIError.invalid }
        switch method {
        case .legacy:
            let body = try conversationBody(CompanyLegacyInviteRequest(requestId: requestID, memberHandle: checked))
            let data = try await companyData(url: try companyURL(companyID, suffix: "invite"),
                                             method: "POST", body: body)
            let snapshot = try CompanyWorkspaceWire.decodeSnapshotV11(data)
            guard snapshot.company.id == companyID else { throw CompanyAPIError.invalid }
        case .admin:
            let body = try conversationBody(CompanyInvitationCreateRequest(requestId: requestID, memberHandle: checked))
            let answer = try decodeConversationAnswer(
                try await companyData(url: try companyURL(companyID, suffix: "invitations"),
                                      method: "POST", body: body, wire: .v1_3)
            ) { try NativeAPI.decode(CompanyInvitationCreateAnswer.self, from: $0) }
            guard answer.companyId == companyID, answer.schema == .handle, answer.targetHandle == checked else {
                throw CompanyAPIError.invalid
            }
        }
    }

    public func companyInviteLinks(companyID: NativeID) async throws -> [CompanyInviteLinkSummary] {
        try decodeConversationAnswer(
            try await companyData(url: try companyURL(companyID, suffix: "invite-links"),
                                  method: "GET", body: nil, wire: .v1_2)
        ) { try CompanyInviteWire.decodeLinkList($0) }
    }

    public func createCompanyInviteLink(companyID: NativeID, requestID: NativeID) async throws
        -> CompanyInviteLinkCreated {
        let body = try conversationBody(CompanyInviteLinkCreateRequest(requestId: requestID))
        let created = try decodeConversationAnswer(
            try await companyData(url: try companyURL(companyID, suffix: "invite-links"),
                                  method: "POST", body: body, wire: .v1_2)
        ) { try CompanyInviteWire.decodeLinkCreated($0) }
        if case let .created(secret) = created, secret.companyId != companyID { throw CompanyAPIError.invalid }
        return created
    }

    public func revokeCompanyInviteLink(companyID: NativeID, linkID: NativeID, requestID: NativeID) async throws {
        let body = try conversationBody(CompanyInviteLinkRevokeRequest(requestId: requestID))
        let data = try await companyData(url: try companyURL(companyID, suffix: "invite-links/" + linkID.rawValue + "/revoke"),
                                         method: "POST", body: body, wire: .v1_2)
        try decodeConversationAnswer(data) { try CompanyInviteWire.decodeRevoked($0, linkID: linkID) }
    }

    public func previewCompanyInviteLink(token: CompanyInviteLinkToken) async throws -> CompanyInviteLinkPreview {
        let body = try conversationBody(CompanyInviteLinkPreviewRequest(token: token))
        return try decodeConversationAnswer(
            try await companyData(url: Self.inviteLinkPreviewURL, method: "POST", body: body, wire: .v1_2)
        ) { try NativeAPI.decode(CompanyInviteLinkPreview.self, from: $0) }
    }

    public func redeemCompanyInviteLink(requestID: NativeID, token: CompanyInviteLinkToken) async throws
        -> CompanyInviteLinkRedeemed {
        let body = try conversationBody(CompanyInviteLinkRedeemRequest(requestId: requestID, token: token))
        return try decodeConversationAnswer(
            try await companyData(url: Self.inviteLinkRedeemURL, method: "POST", body: body, wire: .v1_2)
        ) { try NativeAPI.decode(CompanyInviteLinkRedeemed.self, from: $0) }
    }

    /// `POST /companies/{id}/channels` under wire 1.1 (the desktop's flat create).
    public func createCompanyChannel(companyID: NativeID, requestID: NativeID,
                                     displayName: String) async throws -> CompanyChannelEntry {
        guard let name = CompanyChannelName.normalized(displayName), name == displayName else {
            throw CompanyAPIError.invalid
        }
        let body = try conversationBody(CompanyChannelCreateRequest(requestId: requestID, displayName: name))
        let data = try await companyData(url: try companyURL(companyID, suffix: "channels"),
                                         method: "POST", body: body)
        guard case let .v1_1(entry) = try CompanyWorkspaceWire.decodeChannelSnapshot(data) else {
            throw CompanyWireRefusal.v1Answer
        }
        guard entry.channel.companyId == companyID else { throw CompanyAPIError.invalid }
        return entry
    }

    // MARK: Company conversations (wire 1.5)

    /// `GET /company-capabilities` under `Atum-Company-Wire: 1.3`: whether this
    /// server and tenant have company DMs and group DMs on.
    public func companyCapabilities() async throws -> CompanyCapabilities {
        try decodeConversationAnswer(
            try await companyData(url: Self.companyCapabilitiesURL, method: "GET", body: nil, wire: .v1_3)
        ) { try CompanyConversationWire.decodeCapabilities($0) }
    }

    public func companyConversations(companyID: NativeID) async throws -> CompanyConversationDirectory {
        let answer = try await companyAnswer(url: try companyURL(companyID, suffix: "conversations"),
                                             method: "GET", body: nil, wire: .v1_5)
        var directory = try decodeConversationAnswer(answer.body) { try CompanyConversationWire.decodeDirectory($0) }
        guard directory.conversations.allSatisfy({ $0.companyId == companyID }) else {
            throw CompanyAPIError.invalid
        }
        directory.groupConversion = answer.headers[CompanyConversationConvertRequest.header.lowercased()] == "true"
        return directory
    }

    /// Group DM addendum: the group keeps its room and becomes a private channel
    /// with one more person. The receipt must name the same ID and room.
    public func convertCompanyConversation(companyID: NativeID, conversationID: NativeID,
                                           request: CompanyConversationConvertRequest) async throws
        -> CompanyConversationConvertAnswer {
        let body = try conversationBody(request)
        let url = try companyURL(companyID, suffix: "conversations/" + conversationID.rawValue + "/convert")
        let answer = try decodeConversationAnswer(
            try await companyData(url: url, method: "POST", body: body, wire: .v1_5)
        ) { try NativeAPI.decode(CompanyConversationConvertAnswer.self, from: $0) }
        guard answer.channelId == conversationID else { throw CompanyAPIError.invalid }
        return answer
    }

    public func openCompanyConversation(companyID: NativeID, requestID: NativeID,
                                        participantMemberRefs: [String]) async throws -> CompanyConversationAnswer {
        guard ConversationPeople.isWellFormed(participantMemberRefs) else { throw CompanyAPIError.invalid }
        let body = try conversationBody(CompanyConversationOpenRequest(
            requestId: requestID, participantMemberRefs: participantMemberRefs))
        let answer = try decodeConversationAnswer(
            try await companyData(url: try companyURL(companyID, suffix: "conversations"),
                                  method: "POST", body: body, wire: .v1_5)
        ) { try CompanyConversationWire.decodeAnswer($0) }
        guard CompanyConversationBinding.holds(answer, companyID: companyID,
                                               requestedRefs: participantMemberRefs) else {
            throw CompanyAPIError.invalid
        }
        return answer
    }

    public func expandCompanyConversation(companyID: NativeID, sourceConversationID: NativeID,
                                          requestID: NativeID,
                                          participantMemberRefs: [String]) async throws -> CompanyConversationAnswer {
        guard ConversationPeople.isWellFormed(participantMemberRefs), participantMemberRefs.count >= 3 else {
            throw CompanyAPIError.invalid
        }
        let body = try conversationBody(CompanyConversationExpandRequest(
            requestId: requestID, sourceConversationId: sourceConversationID,
            participantMemberRefs: participantMemberRefs))
        let url = try companyURL(companyID, suffix: "conversations/" + sourceConversationID.rawValue + "/expand")
        let answer = try decodeConversationAnswer(
            try await companyData(url: url, method: "POST", body: body, wire: .v1_5)
        ) { try CompanyConversationWire.decodeAnswer($0) }
        guard CompanyConversationBinding.holds(answer, companyID: companyID,
                                               requestedRefs: participantMemberRefs,
                                               sourceID: sourceConversationID) else {
            throw CompanyAPIError.invalid
        }
        return answer
    }

    public func setCompanyConversationHidden(companyID: NativeID, conversationID: NativeID, requestID: NativeID,
                                             hidden: Bool) async throws -> CompanyConversationHiddenAnswer {
        let body = try conversationBody(CompanyConversationHiddenRequest(requestId: requestID, hidden: hidden))
        let url = try companyURL(companyID, suffix: "conversations/" + conversationID.rawValue + "/hidden")
        let answer = try decodeConversationAnswer(
            try await companyData(url: url, method: "POST", body: body, wire: .v1_5)
        ) { try CompanyConversationWire.decodeHidden($0) }
        guard CompanyConversationBinding.holds(answer, conversationID: conversationID, hidden: hidden) else {
            throw CompanyAPIError.invalid
        }
        return answer
    }

    func conversationBody<T: Encodable>(_ value: T) throws -> Data {
        do { return try JSONEncoder().encode(value) }
        catch { throw CompanyAPIError.invalid }
    }

    /// An answer that is not the closed shape (an unknown key, a forged digest,
    /// the wrong schema) is `.invalid`: a refusal, never data.
    func decodeConversationAnswer<T>(_ data: Data, _ decode: (Data) throws -> T) throws -> T {
        do { return try decode(data) }
        catch { throw CompanyAPIError.invalid }
    }

    public func companyPrivateCosCapability() async throws -> CompanyPrivateCosCapability {
        try NativeAPI.decode(CompanyPrivateCosCapability.self, from:
            try await companyData(url: Self.privateCosCapabilityURL, method: "GET", body: nil, wire: .v1_3))
    }

    public func companyPrivateCosView(companyID: NativeID) async throws -> CompanyPrivateCosView {
        let view = try NativeAPI.decode(CompanyPrivateCosView.self, from:
            try await companyData(url: try companyURL(companyID, suffix: "private-cos"),
                                  method: "GET", body: nil, wire: .v1_3))
        guard view.pair.companyPrincipal == companyID else { throw CompanyAPIError.invalid }
        return view
    }

    /// Ensure: 200 is a bound v1 view, 202 the v1.1 asynchronous preparing view.
    public func ensureCompanyPrivateCos(companyID: NativeID,
                                        request: CompanyPrivateCosEnsureRequest) async throws -> CompanyPrivateCosView {
        let body: Data
        do { body = try JSONEncoder().encode(request) }
        catch { throw CompanyAPIError.invalid }
        let data = try await companyData(url: try companyURL(companyID, suffix: "private-cos"),
                                         method: "POST", body: body, wire: .v1_3,
                                         acceptedStatuses: [200, 202])
        let view: CompanyPrivateCosView
        do { view = try NativeAPI.decode(CompanyPrivateCosView.self, from: data) }
        catch { throw CompanyAPIError.invalid }
        guard view.pair.companyPrincipal == companyID else { throw CompanyAPIError.invalid }
        return view
    }

    // MARK: S4 owner-DM onboarding (`atum.company-s4-onboarding/1`)

    /// `GET /api/matrix/v1/companies/{companyId}/onboarding`: read-only S4 convergence status.
    /// Returns `nil` for non-fatal fallback on `404` or `503`.
    public func companyOnboardingStatus(companyID: NativeID) async throws -> CompanyOwnerDmOnboardingStatus? {
        let url: URL
        do { url = try companyURL(companyID, suffix: "onboarding") }
        catch { throw CompanyAPIError.invalid }
        guard isCompanyOnboardingPath(url.path) else { throw CompanyAPIError.invalid }
        let reply: NativeDomainHTTPResponse
        do {
            reply = try await response(
                url: url, method: "GET", body: nil,
                acceptsAssistantNameRefusal: false,
                maximumRequestBodyBytes: 0,
                maximumResponseBodyBytes: CompanyOwnerDmOnboardingContract.maximumResponseBodyBytes,
                acceptedStatuses: [200, 404, 503],
                allowNonJSONStatuses: [404, 503]
            )
        } catch let failure as NativeDomainClientFailure {
            throw CompanyAPIError(failure)
        }
        guard reply.status == 200 else { return nil }
        let status: CompanyOwnerDmOnboardingStatus
        do { status = try NativeAPI.decode(CompanyOwnerDmOnboardingStatus.self, from: reply.body) }
        catch { throw CompanyAPIError.invalid }
        guard status.companyId == companyID else { throw CompanyAPIError.invalid }
        return status
    }

    /// `POST /api/matrix/v1/companies/{companyId}/onboarding`: retries post-create onboarding ONLY
    /// with exact closed JSON body `{"schemaVersion": 1, "requestId": "<uuid>", "action": "retry"}`.
    /// Returns `nil` for non-fatal fallback on `404` or `503`.
    public func retryCompanyOnboarding(companyID: NativeID,
                                       requestID: NativeID) async throws -> CompanyOwnerDmOnboardingStatus? {
        let url: URL
        let body: Data
        do {
            url = try companyURL(companyID, suffix: "onboarding")
            body = try JSONEncoder().encode(CompanyOwnerDmOnboardingRetryRequest(requestId: requestID))
        } catch {
            throw CompanyAPIError.invalid
        }
        guard isCompanyOnboardingPath(url.path) else { throw CompanyAPIError.invalid }
        let reply: NativeDomainHTTPResponse
        do {
            reply = try await response(
                url: url, method: "POST", body: body,
                acceptsAssistantNameRefusal: false,
                maximumRequestBodyBytes: CompanyOwnerDmOnboardingContract.maximumRequestBodyBytes,
                maximumResponseBodyBytes: CompanyOwnerDmOnboardingContract.maximumResponseBodyBytes,
                acceptedStatuses: [200, 404, 503],
                allowNonJSONStatuses: [404, 503]
            )
        } catch let failure as NativeDomainClientFailure {
            throw CompanyAPIError(failure)
        }
        guard reply.status == 200 else { return nil }
        let status: CompanyOwnerDmOnboardingStatus
        do { status = try NativeAPI.decode(CompanyOwnerDmOnboardingStatus.self, from: reply.body) }
        catch { throw CompanyAPIError.invalid }
        guard status.companyId == companyID else { throw CompanyAPIError.invalid }
        return status
    }

    /// Internal (not private) so the channel-admission client module in its own file uses the same transport.
    func companyData(url: URL, method: String, body: Data?,
                             wire: CompanyWire = .v1_1,
                             acceptedStatuses: Set<Int> = [200],
                             extraHeaders: [String: String] = [:]) async throws -> Data {
        try await companyAnswer(url: url, method: method, body: body, wire: wire,
                                acceptedStatuses: acceptedStatuses, extraHeaders: extraHeaders).body
    }

    /// `companyData` plus the answer's response headers, for the Team Space
    /// capability flags a read carries in a header (`Atum-Group-DM-Conversion`,
    /// `Atum-Channel-Publish-Exposes-Prior-History`). Header names are lowercased.
    func companyAnswer(url: URL, method: String, body: Data?, wire: CompanyWire = .v1_1,
                       acceptedStatuses: Set<Int> = [200],
                       extraHeaders: [String: String] = [:]) async throws -> (body: Data, headers: [String: String]) {
        do {
            let answer = try await response(url: url, method: method, body: body,
                                            acceptsAssistantNameRefusal: false, companyWire: wire,
                                            maximumRequestBodyBytes: 4_096,
                                            maximumResponseBodyBytes: CompanyWorkspaceWire.maximumBytes,
                                            extraHeaders: extraHeaders,
                                            acceptedStatuses: acceptedStatuses)
            let headers = answer.headers.reduce(into: [String: String]()) { $0[$1.key.lowercased()] = $1.value }
            return (answer.body, headers)
        } catch let failure as NativeDomainClientFailure {
            throw CompanyAPIError(failure)
        } catch let refusal as CompanyWireRefusal {
            throw refusal
        }
    }

    /// Creates only the platform registry/MAS identity. Callers must not call
    /// this a usable assistant until a definition, answering runtime and
    /// canonical Matrix conversation have their own authoritative success.
    public func createAgent(_ input: AgentCreateRequest) async throws -> AgentsResponse.Agent {
        try await createAgentPlaced(input).agent
    }

    /// `createAgent` with the platform's `cloud_placement`, so a listing hire
    /// can tell a placed assistant from one whose chat is still being set up.
    ///
    /// `dispatchGate` is asked right before each send (the first, and the
    /// resend after a 401 refresh); when it says no, nothing goes out and
    /// `NativeDispatchBlocked` is thrown, so a paid hire never leaves after
    /// its checkout closed or its account changed mid-authorization.
    public func createAgentPlaced(_ input: AgentCreateRequest,
                                  dispatchGate: NativeDispatchGate? = nil) async throws -> AgentCreateResponse {
        let body: Data
        do { body = try JSONEncoder().encode(input) }
        catch { throw NativeDomainClientFailure.invalidRequest }
        let created = try await request(AgentCreateResponse.self, url: Self.agentsURL,
                                        method: "POST", body: body,
                                        acceptsAssistantNameRefusal: true,
                                        dispatchGate: dispatchGate)
        let agent = created.agent
        guard !agent.isDefault, agent.status == .active, agent.matrixUser != nil
        else { throw NativeDomainClientFailure.invalidResponse }
        return created
    }

    /// The open listings this person can hire (platform 0535), for the
    /// new-assistant sheet's shelf (desktop `listMatrixOpenAgents`). Hired
    /// with `createAgent` and the listing's id.
    public func openAgentListings() async throws -> [OpenAgentListing] {
        try await read(OpenAgentCatalog.self, url: Self.openAgentCatalogURL).listings
    }

    public func agentDefinition(assistantID: NativeID) async throws -> AgentDefinitionSnapshot {
        try await read(AgentDefinitionSnapshot.self, url: try agentDefinitionURL(assistantID))
    }

    public func writeAgentDefinition(assistantID: NativeID,
                                     value: AgentDefinitionWrite,
                                     isCurrent: NativeDispatchGate = { true }) async throws -> AgentDefinitionSnapshot {
        let body: Data
        do { body = try JSONEncoder().encode(value) }
        catch { throw NativeDomainClientFailure.invalidRequest }
        let snapshot = try await request(AgentDefinitionSnapshot.self,
                                         url: try agentDefinitionURL(assistantID),
                                         method: "PUT", body: body,
                                         acceptsAssistantNameRefusal: true,
                                         isCurrent: isCurrent)
        guard snapshot.assistant.id == assistantID, snapshot.definition != nil
        else { throw NativeDomainClientFailure.invalidResponse }
        return snapshot
    }

    public func writeAgentAvatar(assistantID: NativeID,
                                 value: AgentAvatarWrite,
                                 isCurrent: NativeDispatchGate = { true }) async throws -> AgentDefinitionSnapshot {
        let body: Data
        do { body = try JSONEncoder().encode(value) }
        catch { throw NativeDomainClientFailure.invalidRequest }
        let snapshot = try await request(AgentDefinitionSnapshot.self,
                                         url: try agentURL(assistantID, suffix: "avatar"),
                                         method: "PUT", body: body,
                                         acceptsAssistantNameRefusal: false,
                                         maximumRequestBodyBytes: 2_800_000,
                                         isCurrent: isCurrent)
        guard snapshot.assistant.id == assistantID,
              snapshot.assistant.principal == value.targetPrincipal else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return snapshot
    }

    public func agentPresentation(assistantID: NativeID) async throws -> AgentPresentationSnapshot {
        let snapshot = try await read(AgentPresentationSnapshot.self,
                                      url: try agentURL(assistantID, suffix: "presentation"))
        guard snapshot.assistantID == assistantID else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return snapshot
    }

    public func writeAgentPresentation(assistantID: NativeID,
                                       value: AgentPresentationWrite,
                                       isCurrent: NativeDispatchGate = { true }) async throws -> AgentPresentationSnapshot {
        let body: Data
        do { body = try JSONEncoder().encode(value) }
        catch { throw NativeDomainClientFailure.invalidRequest }
        let snapshot = try await request(AgentPresentationSnapshot.self,
                                         url: try agentURL(assistantID, suffix: "presentation"),
                                         method: "PUT", body: body,
                                         acceptsAssistantNameRefusal: false,
                                         maximumRequestBodyBytes: 4_096,
                                         isCurrent: isCurrent)
        guard snapshot.assistantID == assistantID else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return snapshot
    }

    public func agentRoutines(assistantID: NativeID) async throws -> AgentRoutinesSnapshot {
        let snapshot = try await read(AgentRoutinesSnapshot.self,
                                      url: try agentURL(assistantID, suffix: "routines"),
                                      maximumResponseBodyBytes: 4_500_000)
        guard snapshot.assistantID == assistantID else { throw NativeDomainClientFailure.invalidResponse }
        return snapshot
    }

    public func createAgentRoutine(assistantID: NativeID,
                                   value: AgentRoutineCreate,
                                   isCurrent: NativeDispatchGate = { true }) async throws -> AgentRoutine {
        let result = try await agentRoutineMutation(assistantID: assistantID, value: value, isCurrent: isCurrent)
        guard case let .routine(routine) = result else { throw NativeDomainClientFailure.invalidResponse }
        return routine
    }

    public func updateAgentRoutine(assistantID: NativeID,
                                   value: AgentRoutineUpdate,
                                   isCurrent: NativeDispatchGate = { true }) async throws -> AgentRoutine {
        let result = try await agentRoutineMutation(assistantID: assistantID, value: value, isCurrent: isCurrent)
        guard case let .routine(routine) = result, routine.id == value.routineId else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return routine
    }

    public func runAgentRoutine(assistantID: NativeID,
                                value: AgentRoutineAction,
                                isCurrent: NativeDispatchGate = { true }) async throws -> AgentRoutine {
        guard value.operation == .run else { throw NativeDomainClientFailure.invalidRequest }
        let result = try await agentRoutineMutation(assistantID: assistantID, value: value, isCurrent: isCurrent)
        guard case let .routine(routine) = result, routine.id == value.routineId else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return routine
    }

    public func deleteAgentRoutine(assistantID: NativeID,
                                   value: AgentRoutineAction,
                                   isCurrent: NativeDispatchGate = { true }) async throws {
        guard value.operation == .delete else { throw NativeDomainClientFailure.invalidRequest }
        let result = try await agentRoutineMutation(assistantID: assistantID, value: value, isCurrent: isCurrent)
        guard case let .deleted(id, revision) = result,
              id == value.routineId, revision == value.expectedRevision else {
            throw NativeDomainClientFailure.invalidResponse
        }
    }

    public func agentRoutineRuns(assistantID: NativeID,
                                 routineID: NativeID) async throws -> AgentRoutineRunsSnapshot {
        let snapshot = try await read(AgentRoutineRunsSnapshot.self,
                                      url: try agentRoutineRunsURL(assistantID, routineID))
        guard snapshot.routineID == routineID else { throw NativeDomainClientFailure.invalidResponse }
        return snapshot
    }

    public func managedModels(agentPrincipal: NativeID) async throws -> ManagedModelSnapshot {
        let snapshot = try await read(ManagedModelSnapshot.self,
                                      url: try agentURL(agentPrincipal, suffix: "models"))
        guard snapshot.agentPrincipal == agentPrincipal else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return snapshot
    }

    public func writeManagedModel(agentPrincipal: NativeID, value: ManagedModelWrite,
                                  isCurrent: NativeDispatchGate = { true }) async throws -> ManagedModelSnapshot {
        let snapshot = try await putModelChoice(
            ManagedModelSnapshot.self, url: agentURL(agentPrincipal, suffix: "model-choice"),
            value: value, isCurrent: isCurrent
        )
        guard snapshot.agentPrincipal == agentPrincipal else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return snapshot
    }

    /// The managed and Work choices share a revision. An effort-only change
    /// must keep the revision at which the picker observed no Work selection.
    public func writeManagedModelEffort(agentPrincipal: NativeID, value: ManagedModelWrite,
                                        work: WorkModelSelectionSnapshot, isCurrent: NativeDispatchGate) async throws
        -> ManagedModelSnapshot {
        guard work.permitsCloudEffortWrite(at: value.expectedRevision) else {
            throw ContractViolation.invalidValue
        }
        return try await writeManagedModel(agentPrincipal: agentPrincipal, value: value, isCurrent: isCurrent)
    }

    /// Reads the server's one default per agent destination. The snapshot is
    /// display-safe but remains server authority: the phone never fabricates
    /// a Mac, recommendation, cap, spend state, or saved choice.
    public func managedModelDestinations(agentPrincipal: NativeID) async throws
        -> ManagedModelDestinationSnapshot {
        let snapshot = try await read(
            ManagedModelDestinationSnapshot.self,
            url: try agentURL(agentPrincipal, suffix: "model-destinations")
        )
        guard snapshot.agentPrincipal == agentPrincipal else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return snapshot
    }

    /// Writes exactly one destination choice under the provider's revision
    /// and policy fences. Only the decoded response may be shown as saved.
    public func writeManagedModelDestination(agentPrincipal: NativeID,
                                             value: ManagedModelDestinationWrite,
                                             isCurrent: NativeDispatchGate = { true }) async throws
        -> ManagedModelDestinationSnapshot {
        let snapshot = try await putModelChoice(
            ManagedModelDestinationSnapshot.self,
            url: agentURL(agentPrincipal, suffix: "model-destinations"), value: value, isCurrent: isCurrent
        )
        guard snapshot.agentPrincipal == agentPrincipal else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return snapshot
    }

    /// Switches the cloud destination to one subscription model (1.4 / 1.5),
    /// fenced like the Atum write. The platform accepts only a connected
    /// subscription and a model it serves now; a refusal changes nothing.
    public func writeManagedModelSubscription(agentPrincipal: NativeID,
                                              value: ManagedModelSubscriptionWrite,
                                              isCurrent: NativeDispatchGate = { true }) async throws
        -> ManagedModelDestinationSnapshot {
        let snapshot = try await putModelChoice(
            ManagedModelDestinationSnapshot.self,
            url: agentURL(agentPrincipal, suffix: "model-destinations"), value: value, isCurrent: isCurrent
        )
        guard snapshot.agentPrincipal == agentPrincipal else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return snapshot
    }

    private func putModelChoice<Snapshot: Decodable, Write: Encodable>(
        _ type: Snapshot.Type, url: URL, value: Write, isCurrent: NativeDispatchGate
    ) async throws -> Snapshot {
        let body: Data
        do { body = try JSONEncoder().encode(value) }
        catch { throw NativeDomainClientFailure.invalidRequest }
        let result = try await response(url: url, method: "PUT", body: body,
                                        maximumRequestBodyBytes: 262_144,
                                        maximumResponseBodyBytes: 262_144, acceptedStatuses: [200, 409],
                                        isCurrent: isCurrent)
        if result.status == 409 {
            if let conflict = try? NativeAPI.decode(ManagedModelFenceConflictResponse.self, from: result.body) {
                throw conflict.reason
            }
            throw NativeDomainClientFailure.http(try httpFailure(result))
        }
        return try decode(type, data: result.body)
    }

    /// `atum.chatgpt-relay/1`: whether an owner Mac relays its ChatGPT plan
    /// to the cloud now, and the models it relays. Owner-scoped by the bearer.
    public func chatGPTRelayStatus() async throws -> ChatGPTRelayStatus {
        try await read(ChatGPTRelayStatus.self, url: Self.chatGPTRelayURL)
    }

    /// `atum.provider-connections/1`: the account-wide OpenCode Go connection.
    /// The status never carries the key.
    public func providerConnectionsStatus() async throws -> ProviderConnectionsStatus {
        try await read(ProviderConnectionsStatus.self, url: Self.providerConnectionsURL)
    }

    /// `atum.agent-model-bootstrap/1` (`REQ-SUBSCRIPTION-RELAY-10X-01` Slice 3B):
    /// consolidated single-call model bootstrap (`cloudOffer`, `destinations`,
    /// `workSelection`, `planEligibility` with live-ranked machines, optional
    /// `homePlacementSummary`, and optional `accountSnapshot`).
    ///
    /// - `200 OK`: decodes and validates the full batch (`withoutSecrets` + Zod invariants).
    /// - `304 Not Modified`: returns `.notModified`.
    /// - `404 Not Found` / `501 Not Implemented`: returns `.unsupported` so callers fall back
    ///   seamlessly to Slice 3A's parallelized legacy endpoints until Platform deploys `0606`.
    public func agentModelBootstrap(
        principals: [NativeID] = [],
        includeAccount: Bool = true,
        sinceRevision: Int64? = nil,
        etag: String? = nil,
        isCurrent: NativeDispatchGate = { true }
    ) async throws -> ModelBootstrapFetchOutcome {
        var uniquePrincipals: [NativeID] = []
        var seenPrincipals = Set<NativeID>()
        for principal in principals where seenPrincipals.insert(principal).inserted {
            uniquePrincipals.append(principal)
        }
        guard uniquePrincipals.count <= AgentModelBootstrapContract.maxAgents else {
            throw NativeDomainClientFailure.invalidRequest
        }
        if let sinceRevision, !(0...NativeAPI.maximumInteger).contains(sinceRevision) {
            throw NativeDomainClientFailure.invalidRequest
        }
        var components = URLComponents(url: Self.agentModelBootstrapURL, resolvingAgainstBaseURL: false)
        var queryItems: [URLQueryItem] = []
        if !uniquePrincipals.isEmpty {
            queryItems.append(URLQueryItem(name: "principals",
                                           value: uniquePrincipals.map(\.rawValue).joined(separator: ",")))
        }
        if includeAccount {
            queryItems.append(URLQueryItem(name: "includeAccount", value: "1"))
        }
        if let sinceRevision {
            queryItems.append(URLQueryItem(name: "sinceRevision", value: String(sinceRevision)))
        }
        if !queryItems.isEmpty {
            components?.queryItems = queryItems
        }
        guard let url = components?.url else {
            throw NativeDomainClientFailure.invalidRequest
        }
        var headers: [String: String] = [:]
        if let etag, Self.isValidETagHeader(etag) {
            headers["If-None-Match"] = etag
        }
        let result = try await response(
            url: url,
            method: "GET",
            body: nil,
            maximumRequestBodyBytes: 0,
            maximumResponseBodyBytes: AgentModelBootstrapContract.maxResponseBytes,
            extraHeaders: headers,
            acceptedStatuses: [200, 304, 404, 501],
            allowNonJSONStatuses: [404, 501],
            isCurrent: isCurrent
        )
        switch result.status {
        case 404, 501:
            return .unsupported
        case 304:
            return .notModified
        case 200:
            let wire: AgentModelBootstrapWire
            do {
                wire = try AgentModelBootstrapWire.decode(from: result.body)
            } catch {
                throw NativeDomainClientFailure.invalidResponse
            }
            let responseETag = Self.header("ETag", in: result.headers).flatMap {
                Self.isValidETagHeader($0) ? $0 : nil
            }
            do {
                return .batch(try wire.toBatchResponse(etag: responseETag, now: .now))
            } catch {
                throw NativeDomainClientFailure.invalidResponse
            }
        default:
            throw NativeDomainClientFailure.invalidResponse
        }
    }

    private static func isValidETagHeader(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 256 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x20 && scalar.value <= 0x7E
        }
    }

    /// `atum.account-connections/1`: every plan and connection of the account
    /// and the Macs each plan is on. The desktop's own read
    /// (`account_connections_read` on device-services), over the same
    /// owner-authenticated transport the phone registry uses. The body names
    /// no owner; Shell takes it from the bearer.
    ///
    /// `.poll` (the connect sheet's follow-up reads) never rotates the grant:
    /// it sends only a stored bearer that is still valid, never refreshes an
    /// expired one, never replays a 401 and reports no authentication
    /// failure. When a refresh would be needed it fails without a request,
    /// and the next foreground read renews the token.
    public func accountConnections(_ mode: AccountConnectionsReadMode = .foreground) async throws -> AccountConnections {
        let body = try await phoneDeviceServices(request: AccountConnectionsContract.requestBody,
                                                 rotation: mode == .foreground)
        guard body.count <= AccountConnectionsContract.maximumResponseBytes else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return try decode(AccountConnections.self, data: body)
    }

    /// Optional owner read. Use the current bearer without rotation or replay,
    /// including when the operation is unavailable on an older server.
    public func workPlanReadiness() async -> WorkPlanReadinessRead {
        guard let result = try? await phoneDeviceServicesResponse(request: WorkPlanReadinessContract.requestBody,
                                                                  rotation: false) else { return .unavailable }
        // The legacy route can reject the operation without a recognizable error body.
        if [400, 404, 405, 501].contains(result.status) { return .unsupported }
        guard [200, 201].contains(result.status),
              result.body.count <= AccountConnectionsContract.maximumResponseBytes,
              let snapshot = try? decode(WorkPlanReadiness.self, data: result.body) else { return .unavailable }
        return .available(snapshot)
    }

    /// The assistant's Work choice and the revision that fences its next write.
    /// Shell takes the owner from the bearer.
    public func workSelection(
        agentPrincipal: NativeID, isCurrent: NativeDispatchGate = { true }
    ) async throws -> WorkModelSelectionSnapshot {
        let request = try JSONEncoder().encode(WorkModelSelectionReadRequest(agentPrincipal: agentPrincipal))
        let answer = try await phoneDeviceServices(request: request, workSelectionEffort: true, isCurrent: isCurrent)
        return try decode(WorkModelSelectionSnapshot.self, data: answer)
    }

    public func workPlanEligibility(
        agentPrincipal: NativeID, isCurrent: NativeDispatchGate = { true }
    ) async throws -> WorkPlanEligibilitySnapshot {
        let request = try JSONEncoder().encode(WorkPlanEligibilityReadRequest(agentPrincipal: agentPrincipal))
        let answer = try await phoneDeviceServices(request: request, isCurrent: isCurrent)
        return try decode(WorkPlanEligibilitySnapshot.self, data: answer)
    }

    /// Model-specific relay facts from the same owner-authenticated read as desktop.
    public func workPlanMachines(
        plan: AccountPlan, isCurrent: NativeDispatchGate = { true }
    ) async throws -> [WorkPlanMachine] {
        let request = try JSONEncoder().encode(WorkPlanMachinesReadRequest(provider: plan.rawValue))
        let answer = try await phoneDeviceServices(request: request, isCurrent: isCurrent)
        guard answer.count <= AccountConnectionsContract.maximumResponseBytes else {
            throw NativeDomainClientFailure.invalidResponse
        }
        let snapshot = try decode(WorkPlanMachinesSnapshot.self, data: answer)
        return try snapshot.machines(for: plan, now: .now)
    }

    /// Whether the owner's assistants use this plan now: the account consent
    /// in the same owner read as the Mac facts (desktop `readPlanConsent`).
    public func workPlanConsent(
        plan: AccountPlan, isCurrent: NativeDispatchGate = { true }
    ) async throws -> Bool {
        let request = try JSONEncoder().encode(WorkPlanMachinesReadRequest(provider: plan.rawValue))
        let answer = try await phoneDeviceServices(request: request, isCurrent: isCurrent)
        guard answer.count <= AccountConnectionsContract.maximumResponseBytes else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return try decode(WorkPlanMachinesSnapshot.self, data: answer).consentOn(for: plan)
    }

    /// Stop using (desktop `revokePlanConsent`): revokes the account consent
    /// for one plan on every Mac. Only the platform's `off` record for that
    /// plan returns; anything else throws, so the row is read again.
    public func revokeWorkPlanConsent(
        plan: AccountPlan, isCurrent: NativeDispatchGate = { true }
    ) async throws {
        let request = try JSONEncoder().encode(WorkPlanConsentRevokeRequest(provider: plan.rawValue))
        let answer = try await phoneDeviceServices(request: request, isCurrent: isCurrent)
        guard answer.count <= AccountConnectionsContract.maximumResponseBytes else {
            throw NativeDomainClientFailure.invalidResponse
        }
        let record = try decode(WorkPlanConsentRecord.self, data: answer)
        guard record.provider == plan, record.state == .off else { throw NativeDomainClientFailure.invalidResponse }
    }

    /// The signed-in owner's account-wide Work consent.
    public func readWorkAccountConsent(
        isCurrent: NativeDispatchGate = { true }
    ) async throws -> WorkAccountConsentRecord {
        try await workAccountConsent(WorkAccountConsentReadRequest(), isCurrent: isCurrent)
    }

    /// Allow Work across the account and optionally resume one paused plan.
    public func setWorkAccountConsent(
        alsoWhenScheduled: Bool, resumePlan: WorkAccountConsentRecord.Plan? = nil,
        isCurrent: NativeDispatchGate = { true }
    ) async throws -> WorkAccountConsentRecord {
        let record = try await workAccountConsent(WorkAccountConsentSetRequest(
            alsoWhenScheduled: alsoWhenScheduled, resumePlan: resumePlan?.workRelayID
        ), isCurrent: isCurrent)
        guard record.state == .on, record.alsoWhenScheduled == alsoWhenScheduled,
              resumePlan.map({ !record.pausedPlans.contains($0) }) ?? true else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return record
    }

    /// Turn off account-wide Work consent and return the server's off record.
    public func revokeWorkAccountConsent(
        isCurrent: NativeDispatchGate = { true }
    ) async throws -> WorkAccountConsentRecord {
        let record = try await workAccountConsent(WorkAccountConsentRevokeRequest(), isCurrent: isCurrent)
        guard record.state == .off else { throw NativeDomainClientFailure.invalidResponse }
        return record
    }

    private func workAccountConsent(
        _ request: some Encodable, isCurrent: NativeDispatchGate
    ) async throws -> WorkAccountConsentRecord {
        let answer = try await phoneDeviceServices(request: JSONEncoder().encode(request), isCurrent: isCurrent)
        guard answer.count <= AccountConnectionsContract.maximumResponseBytes else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return try decode(WorkAccountConsentRecord.self, data: answer)
    }

    /// A single compare-and-swap. The picker owns the eligibility and retry
    /// decision and can withdraw it even while authorization is pending.
    public func setWorkSelection(
        agentPrincipal: NativeID, selection: WorkModelSelection, expectedRevision: Int64,
        isCurrent: NativeDispatchGate
    ) async throws -> WorkModelSelectionWriteResult {
        guard (0...NativeAPI.maximumInteger).contains(expectedRevision) else {
            throw NativeDomainClientFailure.invalidRequest
        }
        let request = try JSONEncoder().encode(WorkModelSelectionWriteRequest(
            agentPrincipal: agentPrincipal, expectedRevision: expectedRevision, selection: selection
        ))
        do {
            let answer = try await phoneDeviceServices(request: request, isCurrent: isCurrent)
            let reply = try decode(WorkModelSelectionWriteReply.self, data: answer)
            // Writing the already-saved choice can return the same revision.
            guard reply.snapshot.revision >= expectedRevision, reply.snapshot.selection == selection else {
                throw NativeDomainClientFailure.invalidResponse
            }
            return .saved(reply.snapshot)
        } catch let refusal as PhoneRegistryError where refusal.error == .conflict {
            return .conflict
        }
    }

    // MARK: Mac priority (REQ-MULTIMAC-T3-FAILOVER-01)

    /// The owner's saved Mac order. Every failure throws
    /// `WorkRelayPriorityFailure`; none reads as an empty (Automatic) order.
    public func workRelayPriority(
        isCurrent: @escaping NativeDispatchGate = { true }
    ) async throws -> WorkRelayPriority {
        let answer = try await workPriorityCall(WorkRelayPriorityReadRequest(), isCurrent: isCurrent)
        guard answer.status == 200 else { throw WorkRelayPriorityFailure(status: answer.status) }
        return try decodeWorkPriority(answer.body)
    }

    /// Saves the whole order at the revision it was read with. A stale
    /// revision writes nothing and answers `.conflict`; it is never resent.
    public func setWorkRelayPriority(
        _ order: [NativeID], expectedRevision: Int64, isCurrent: @escaping NativeDispatchGate = { true }
    ) async throws -> WorkRelayPriorityWriteResult {
        guard (0...NativeAPI.maximumInteger).contains(expectedRevision), WorkRelayPriority.isValid(order) else {
            throw WorkRelayPriorityFailure.invalid
        }
        let answer = try await workPriorityCall(
            WorkRelayPrioritySetRequest(expectedRevision: expectedRevision, deviceOrder: order), isCurrent: isCurrent)
        if answer.status == 409 { return .conflict }
        guard answer.status == 200 else { throw WorkRelayPriorityFailure(status: answer.status) }
        let saved = try decodeWorkPriority(answer.body)
        guard saved.deviceOrder == order, saved.revision >= expectedRevision else {
            throw WorkRelayPriorityFailure.unavailable
        }
        return .saved(saved)
    }

    /// The owner's active Macs by name, from the account's device registry.
    public func workMacs(isCurrent: @escaping NativeDispatchGate = { true }) async throws -> [WorkMac] {
        let answer = try await phoneDeviceServices(isCurrent: isCurrent)
        guard let directory = try? JSONDecoder().decode(WorkMacDirectory.self, from: answer) else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return directory.macs
    }

    /// Whether the platform says this Mac is company-only. An answer about
    /// another Mac, or none, throws: the caller then knows nothing.
    public func workMacIsCompanyOnly(
        _ id: NativeID, isCurrent: @escaping NativeDispatchGate = { true }
    ) async throws -> Bool {
        let request = try JSONEncoder().encode(WorkFloorReadRequest(deviceServiceId: id))
        let fact = try decode(WorkFloorCompanyFact.self,
                              data: await phoneDeviceServices(request: request, isCurrent: isCurrent))
        guard fact.deviceServiceId == id else { throw NativeDomainClientFailure.invalidResponse }
        return fact.companyHost
    }

    /// The Mac this assistant is pinned to, or nil when it follows the order.
    public func workSelectionPin(
        agentPrincipal: NativeID, isCurrent: @escaping NativeDispatchGate = { true }
    ) async throws -> NativeID? {
        let request = try JSONEncoder().encode(WorkModelSelectionReadRequest(agentPrincipal: agentPrincipal))
        let answer = try await phoneDeviceServices(request: request, workSelectionDevice: true, isCurrent: isCurrent)
        return try decode(WorkSelectionPinSnapshot.self, data: answer).deviceServiceID
    }

    private func workPriorityCall(_ request: some Encodable,
                                  isCurrent: @escaping NativeDispatchGate) async throws -> NativeDomainHTTPResponse {
        do {
            let answer = try await phoneDeviceServicesResponse(request: JSONEncoder().encode(request), rotation: true,
                                                               isCurrent: isCurrent)
            guard isCurrent() else { throw WorkRelayPriorityFailure.cancelled }
            return answer
        } catch let failure as WorkRelayPriorityFailure {
            throw failure
        } catch NativeDomainClientFailure.cancelled {
            throw WorkRelayPriorityFailure.cancelled
        } catch NativeDomainClientFailure.authenticationRefused {
            throw WorkRelayPriorityFailure.unauthenticated
        } catch {
            throw isCurrent() && !Task.isCancelled ? WorkRelayPriorityFailure.unavailable : .cancelled
        }
    }

    private func decodeWorkPriority(_ body: Data) throws -> WorkRelayPriority {
        guard let value = try? NativeAPI.decode(WorkRelayPriority.self, from: body) else {
            throw WorkRelayPriorityFailure.unavailable
        }
        return value
    }

    // MARK: ChatGPT with Google data (Shell training-confirmation r3)

    /// The account's one-time training-off confirmation. Any answer other than
    /// a readable 200 throws: a failed read never counts as confirmed.
    public func chatGPTTraining() async throws -> ChatGPTTrainingStatus {
        let answer = try await trainingConfirmationCall(method: "GET", body: nil)
        guard answer.status == 200 else { throw NativeDomainClientFailure.invalidResponse }
        return try ChatGPTTrainingStatus.decode(answer.body)
    }

    /// POST only after the person ticked the box and pressed Confirm, for the
    /// connection the card read; never automatic and never retried here.
    public func confirmChatGPTTraining(
        connectionID: String, isCurrent: @MainActor () -> Bool = { true }
    ) async -> ChatGPTTrainingConfirmResult {
        guard ChatGPTTrainingStatus.isUUID(connectionID),
              let body = try? JSONEncoder().encode(ChatGPTTrainingConfirmRequest(connectionID: connectionID)),
              let answer = try? await trainingConfirmationCall(method: "POST", body: body, isCurrent: isCurrent)
        else { return .unavailable }
        if answer.status == 409 { return .stale }
        // A 200 counts only as a complete current record for the connection
        // this press named; any other answer is not this confirmation.
        guard answer.status == 200, let status = try? ChatGPTTrainingStatus.decode(answer.body),
              status.current, status.connectionID == connectionID else { return .unavailable }
        return .confirmed(status)
    }

    /// The Shell route answers `{"state": …}` refusals, not the domain error
    /// envelope, so the caller reads the status itself. One refresh after a
    /// 401, as `s1Request` does; a second 401 is only "unavailable" here and
    /// never signs the phone out.
    private func trainingConfirmationCall(method: String, body: Data?,
                                          isCurrent: @MainActor () -> Bool = { true }) async throws
        -> NativeDomainHTTPResponse {
        try requireActiveTask()
        let headers = [ChatGPTTraining.contractHeader: ChatGPTTraining.contract]
        let token = try await authorize(reportsAuthenticationFailure: false)
        try requireActiveTask()
        let first = try await perform(url: ChatGPTTraining.url, token: token,
                                      method: method, body: body,
                                      maximumRequestBodyBytes: 1_024,
                                      maximumResponseBodyBytes: ChatGPTTraining.maximumResponseBytes,
                                      extraHeaders: headers, isCurrent: isCurrent)
        try requireActiveTask()
        guard first.status == 401 else { return first }
        let refreshed = try await authorize(rejecting: MatrixBearerRejection(accessToken: token),
                                            reportsAuthenticationFailure: false)
        try requireActiveTask()
        return try await perform(url: ChatGPTTraining.url, token: refreshed, method: method, body: body,
                                 maximumRequestBodyBytes: 1_024,
                                 maximumResponseBodyBytes: ChatGPTTraining.maximumResponseBytes,
                                 extraHeaders: headers, isCurrent: isCurrent)
    }

    // MARK: Agent home (`atum.agent-home/2.5`)

    /// The narrow owner projection: authoritative home, current reachability,
    /// real named Macs and exact 2.5 capability negotiation.
    public func agentHome(agentPrincipal: NativeID) async throws -> AgentHomeSnapshot {
        let snapshot = try await agentHomeRead(AgentHomeSnapshot.self,
                                               url: try agentHomeURL(agentPrincipal, suffix: "owner"))
        guard snapshot.agentPrincipal == agentPrincipal else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return snapshot
    }

    /// A sanitized platform projection of one Mac's catalog. There is no
    /// provider discovery, account reference or credential route on the phone.
    public func agentHomeCatalog(agentPrincipal: NativeID, deviceServiceID: NativeID) async throws
        -> AgentHomeMacCatalog {
        let catalog = try await agentHomeRead(
            AgentHomeMacCatalog.self,
            url: try agentHomeURL(agentPrincipal, suffix: "catalogs/" + deviceServiceID.rawValue),
            maximumResponseBodyBytes: AgentHomeContract.maximumCatalogResponseBytes
        )
        guard catalog.agentPrincipal == agentPrincipal,
              catalog.deviceServiceID == deviceServiceID else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return catalog
    }

    public func agentHomeModelApplication(agentPrincipal: NativeID) async throws
        -> AgentHomeModelApplication {
        let value = try await agentHomeRead(AgentHomeModelApplication.self,
                                            url: try agentHomeURL(agentPrincipal,
                                                                  suffix: "owner/model-choice/application"))
        guard value.agentPrincipal == agentPrincipal else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return value
    }

    // The four owner writes take the bearer request ID from the caller. A retry
    // of one logical operation passes the SAME `requestID` together with the
    // same `input.idempotencyKey` (see `AgentHomeOwnerWrites`); neither is made
    // again until the owner starts another operation.

    public func preflightAgentHomeMove(_ input: AgentHomePreflightInput, requestID: NativeID,
                                         isCurrent: NativeDispatchGate = { true }) async throws
        -> AgentHomeMovePreflight {
        let request = AgentHomePreflightRequest(
            meta: AgentHomeOwnerMeta(requestID: requestID), input: input
        )
        return try await agentHomeRequest(AgentHomeMovePreflight.self,
                                          agentPrincipal: input.agentPrincipal,
                                          suffix: "owner/preflight", body: request,
                                          isCurrent: isCurrent)
    }

    public func moveAgentHome(_ input: AgentHomeMoveInput, requestID: NativeID,
                              isCurrent: NativeDispatchGate = { true }) async throws
        -> AgentHomeMoveCommandResult {
        let request = AgentHomeMoveRequest(meta: AgentHomeOwnerMeta(requestID: requestID), input: input)
        return try await agentHomeRequest(AgentHomeMoveCommandResult.self,
                                          agentPrincipal: input.agentPrincipal,
                                          suffix: "owner/moves", body: request,
                                          acceptedStatuses: [200, 202, 409],
                                          isCurrent: isCurrent)
    }

    public func cancelAgentHomeMove(_ input: AgentHomeCancelInput, requestID: NativeID) async throws
        -> AgentHomeMoveCommandResult {
        let request = AgentHomeCancelRequest(meta: AgentHomeOwnerMeta(requestID: requestID), input: input)
        return try await agentHomeRequest(AgentHomeMoveCommandResult.self,
                                          agentPrincipal: input.agentPrincipal,
                                          suffix: "owner/moves", body: request, method: "DELETE",
                                          acceptedStatuses: [200, 409])
    }

    public func agentHomeMoveProgress(agentPrincipal: NativeID, moveID: NativeID) async throws
        -> AgentHomeMoveProgress {
        let value = try await agentHomeRead(AgentHomeMoveProgress.self,
                                            url: try agentHomeURL(agentPrincipal,
                                                                  suffix: "owner/moves/" + moveID.rawValue))
        guard value.agentPrincipal == agentPrincipal, value.moveID == moveID else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return value
    }

    public func writeAgentHomeModelChoice(_ input: AgentHomeModelChoiceInput, requestID: NativeID,
                                          isCurrent: NativeDispatchGate = { true }) async throws
        -> AgentHomeModelChoiceResult {
        let request = AgentHomeModelChoiceWrite(meta: AgentHomeOwnerMeta(requestID: requestID),
                                                input: input)
        return try await agentHomeRequest(AgentHomeModelChoiceResult.self,
                                          agentPrincipal: input.agentPrincipal,
                                          suffix: "owner/model-choice", body: request,
                                          method: "PUT", acceptedStatuses: [200, 409],
                                          isCurrent: isCurrent)
    }

    /// `before` is an opaque server cursor. It is neither decoded nor rebuilt
    /// from a history row, and the client sends no default `limit` parameter.
    public func walletHistory(limit: Int? = nil, before: String? = nil) async throws -> WalletHistoryResponse {
        guard limit.map({ (1...100).contains($0) }) ?? true else { throw NativeDomainClientFailure.invalidRequest }
        if let before {
            guard before.unicodeScalars.count <= 256, before.unicodeScalars.count >= 1,
                  before.unicodeScalars.allSatisfy({ scalar in
                      (scalar.value >= 65 && scalar.value <= 90) ||
                      (scalar.value >= 97 && scalar.value <= 122) ||
                      (scalar.value >= 48 && scalar.value <= 57) || scalar == "_" || scalar == "-"
                  }) else { throw NativeDomainClientFailure.invalidRequest }
        }
        var components = URLComponents(url: Self.walletHistoryURL, resolvingAgainstBaseURL: false)!
        var query: [URLQueryItem] = []
        if let limit { query.append(URLQueryItem(name: "limit", value: String(limit))) }
        if let before { query.append(URLQueryItem(name: "before", value: before)) }
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw NativeDomainClientFailure.invalidRequest }
        return try await read(WalletHistoryResponse.self, url: url)
    }

    private func read<T: Decodable>(_ type: T.Type, url: URL,
                                    maximumResponseBodyBytes: Int = 262_144) async throws -> T {
        try await request(type, url: url, method: "GET", body: nil,
                          acceptsAssistantNameRefusal: false,
                          maximumResponseBodyBytes: maximumResponseBodyBytes)
    }

    private func agentHomeRead<T: Decodable>(_ type: T.Type, url: URL,
                                             maximumResponseBodyBytes: Int = 262_144) async throws -> T {
        let result = try await requestWithHeaders(
            type, url: url, method: "GET", body: nil,
            acceptsAssistantNameRefusal: false,
            maximumResponseBodyBytes: maximumResponseBodyBytes,
            extraHeaders: agentHomeHeaders
        )
        try validateAgentHomeWire(result.headers)
        return result.value
    }

    private func agentHomeRequest<T: Decodable, Body: Encodable>(
        _ type: T.Type, agentPrincipal: NativeID, suffix: String, body value: Body,
        method: String = "POST", acceptedStatuses: Set<Int> = [200],
        isCurrent: NativeDispatchGate = { true }
    ) async throws -> T {
        let body: Data
        do { body = try JSONEncoder().encode(value) }
        catch { throw NativeDomainClientFailure.invalidRequest }
        let result = try await requestWithHeaders(
            type, url: try agentHomeURL(agentPrincipal, suffix: suffix),
            method: method, body: body,
            acceptsAssistantNameRefusal: false,
            maximumRequestBodyBytes: 65_536,
            maximumResponseBodyBytes: 262_144,
            extraHeaders: agentHomeHeaders,
            acceptedStatuses: acceptedStatuses,
            isCurrent: isCurrent
        )
        try validateAgentHomeWire(result.headers)
        return result.value
    }

    private var agentHomeHeaders: [String: String] {
        [AgentHomeContract.wireHeader: AgentHomeContract.wireVersion]
    }

    private func validateAgentHomeWire(_ headers: [String: String]) throws {
        guard Self.header(AgentHomeContract.wireHeader, in: headers) == AgentHomeContract.profile else {
            throw NativeDomainClientFailure.invalidResponse
        }
    }

    private func request<T: Decodable>(_ type: T.Type, url: URL, method: String, body: Data?,
                                       acceptsAssistantNameRefusal: Bool,
                                       maximumRequestBodyBytes: Int = 262_144,
                                       maximumResponseBodyBytes: Int = 262_144,
                                       acceptedStatuses: Set<Int> = [200],
                                       dispatchGate: NativeDispatchGate? = nil,
                                       isCurrent: NativeDispatchGate = { true }) async throws -> T {
        try await requestWithHeaders(type, url: url, method: method, body: body,
                                     acceptsAssistantNameRefusal: acceptsAssistantNameRefusal,
                                     maximumRequestBodyBytes: maximumRequestBodyBytes,
                                     maximumResponseBodyBytes: maximumResponseBodyBytes,
                                     acceptedStatuses: acceptedStatuses,
                                     dispatchGate: dispatchGate,
                                     isCurrent: isCurrent).value
    }

    private func requestWithHeaders<T: Decodable>(_ type: T.Type, url: URL, method: String, body: Data?,
                                                  acceptsAssistantNameRefusal: Bool,
                                                  maximumRequestBodyBytes: Int = 262_144,
                                                  maximumResponseBodyBytes: Int = 262_144,
                                                  extraHeaders: [String: String] = [:],
                                                  acceptedStatuses: Set<Int> = [200],
                                                  dispatchGate: NativeDispatchGate? = nil,
                                                  isCurrent: NativeDispatchGate = { true })
        async throws -> (value: T, headers: [String: String]) {
        let response = try await response(url: url, method: method, body: body,
                                          acceptsAssistantNameRefusal: acceptsAssistantNameRefusal,
                                          companyWire: nil,
                                          maximumRequestBodyBytes: maximumRequestBodyBytes,
                                          maximumResponseBodyBytes: maximumResponseBodyBytes,
                                          extraHeaders: extraHeaders,
                                          acceptedStatuses: acceptedStatuses,
                                          dispatchGate: dispatchGate,
                                          isCurrent: isCurrent)
        return (try decode(type, data: response.body), response.headers)
    }

    private func response(url: URL, method: String, body: Data?,
                          acceptsAssistantNameRefusal: Bool = false, companyWire: CompanyWire? = nil,
                          maximumRequestBodyBytes: Int,
                          maximumResponseBodyBytes: Int,
                          extraHeaders: [String: String] = [:],
                          acceptedStatuses: Set<Int> = [200],
                          allowNonJSONStatuses: Set<Int> = [],
                          reportsAuthenticationFailure: Bool = true,
                          retriesUnauthenticated: Bool = true,
                          dispatchGate: NativeDispatchGate? = nil,
                          isCurrent: NativeDispatchGate = { true }) async throws -> NativeDomainHTTPResponse {
        do { try Task.checkCancellation() }
        catch { throw NativeDomainClientFailure.cancelled }
        let firstToken = try await authorize(reportsAuthenticationFailure: reportsAuthenticationFailure,
                                             isCurrent: isCurrent)
        try requireActiveTask()
        let first = try await perform(url: url, token: firstToken, method: method, body: body,
                                      companyWire: companyWire,
                                      maximumRequestBodyBytes: maximumRequestBodyBytes,
                                      maximumResponseBodyBytes: maximumResponseBodyBytes,
                                      extraHeaders: extraHeaders, allowNonJSONStatuses: allowNonJSONStatuses,
                                      dispatchGate: dispatchGate, isCurrent: isCurrent)
        try requireActiveTask()
        if acceptedStatuses.contains(first.status) { return first }
        if first.status == 422, acceptsAssistantNameRefusal {
            throw NativeDomainClientFailure.assistantName(try assistantNameRefusal(first.body))
        }
        let firstFailure = try httpFailure(first, requiresClosedFields: companyWire != nil)
        guard firstFailure.response.error == .unauthenticated, retriesUnauthenticated else {
            throw NativeDomainClientFailure.http(firstFailure)
        }

        // A domain 401 is the only automatic retry. The coordinator enforces
        // single-flight rotation and persists the replacement before exposure.
        try requireActiveTask()
        let refreshedToken = try await authorize(rejecting: MatrixBearerRejection(accessToken: firstToken),
                                                 reportsAuthenticationFailure: reportsAuthenticationFailure,
                                                 isCurrent: isCurrent)
        try requireActiveTask()
        let second = try await perform(url: url, token: refreshedToken, method: method, body: body,
                                       companyWire: companyWire,
                                       maximumRequestBodyBytes: maximumRequestBodyBytes,
                                       maximumResponseBodyBytes: maximumResponseBodyBytes,
                                       extraHeaders: extraHeaders, allowNonJSONStatuses: allowNonJSONStatuses,
                                       dispatchGate: dispatchGate, isCurrent: isCurrent)
        try requireActiveTask()
        if acceptedStatuses.contains(second.status) { return second }
        if second.status == 422, acceptsAssistantNameRefusal {
            throw NativeDomainClientFailure.assistantName(try assistantNameRefusal(second.body))
        }
        let failure = NativeDomainClientFailure.http(
            try httpFailure(second, requiresClosedFields: companyWire != nil)
        )
        if reportsAuthenticationFailure, isCurrent(),
           case let .http(http) = failure, http.response.error == .unauthenticated {
            reportTerminalRejection(refreshedToken, error: failure)
        }
        throw failure
    }

    /// `POST` with the same single-flight 401 refresh as `request`, but
    /// returning the raw response so a caller can answer a refused body
    /// itself (the assistant placement retries a 4xx with the empty body).
    private func performAuthorized(url: URL, body: Data, extraHeaders: [String: String] = [:],
                                   maximumResponseBodyBytes: Int = 262_144,
                                   canSend: DeskSendCheck? = nil,
                                   dispatchGate: NativeDispatchGate? = nil) async throws -> NativeDomainHTTPResponse {
        do { try Task.checkCancellation() }
        catch { throw NativeDomainClientFailure.cancelled }
        let firstToken = try await authorize()
        try requireActiveTask()
        let first = try await perform(url: url, token: firstToken, method: "POST", body: body,
                                      maximumRequestBodyBytes: 4_096, maximumResponseBodyBytes: maximumResponseBodyBytes,
                                      extraHeaders: extraHeaders, canSend: canSend, dispatchGate: dispatchGate)
        try requireActiveTask()
        guard first.status == 401 else { return first }

        // A domain 401 is the only automatic retry. The coordinator enforces
        // single-flight rotation and persists the replacement before exposure.
        let refreshedToken = try await authorize(rejecting: MatrixBearerRejection(accessToken: firstToken))
        try requireActiveTask()
        let second = try await perform(url: url, token: refreshedToken, method: "POST", body: body,
                                       maximumRequestBodyBytes: 4_096, maximumResponseBodyBytes: maximumResponseBodyBytes,
                                       extraHeaders: extraHeaders, canSend: canSend, dispatchGate: dispatchGate)
        try requireActiveTask()
        if second.status == 401 {
            reportTerminalRejection(refreshedToken)
        }
        return second
    }

    func authorize(rejecting rejected: MatrixBearerRejection? = nil, reportsAuthenticationFailure: Bool = true,
                   isCurrent: NativeDispatchGate = { true }) async throws -> String {
        guard isCurrent() else { throw NativeDomainClientFailure.cancelled }
        do {
            return try await authorization(rejected)
        } catch {
            if reportsAuthenticationFailure, isCurrent() {
                if let rejected, let combinedRejectionObserver { combinedRejectionObserver(.refresh(rejected), error) }
                else { authenticationFailureObserver(error) }
            }
            throw error
        }
    }

    func reportDriveRejection(_ token: String) {
        reportTerminalRejection(token)
    }

    private func reportTerminalRejection(_ token: String,
                                         error: any Error = NativeDomainClientFailure.authenticationRefused) {
        if let combinedRejectionObserver {
            combinedRejectionObserver(.reuseSuccessor(MatrixBearerRejection(accessToken: token)), error)
        }
        else { authenticationFailureObserver(error) }
    }

    private func requireActiveTask() throws {
        do { try Task.checkCancellation() }
        catch { throw NativeDomainClientFailure.cancelled }
    }

    private func decode<T: Decodable>(_ type: T.Type, data: Data) throws -> T {
        do { return try NativeAPI.decode(type, from: data) }
        catch { throw NativeDomainClientFailure.invalidResponse }
    }

    private func httpFailure(_ response: NativeDomainHTTPResponse,
                             requiresClosedFields: Bool = false) throws -> NativeHTTPFailure {
        do {
            return try NativeHTTPFailure(status: response.status, headers: response.headers, body: response.body,
                                         requiresClosedFields: requiresClosedFields)
        }
        catch { throw NativeDomainClientFailure.invalidResponse }
    }

    private func assistantNameRefusal(_ data: Data) throws -> AssistantNameRefusal {
        do { return try NativeAPI.decode(AssistantNameRefusalResponse.self, from: data).error }
        catch { throw NativeDomainClientFailure.invalidResponse }
    }

    /// Owner-authenticated phone registry transport (device-service 1.3).
    /// A collection GET carries `Atum-Device-Service-Version` (`listVersion`
    /// by default, which lists phones as well as Macs; the server's default
    /// list is Macs only). The Work selection read can negotiate effort support.
    /// `controllerKeys` reads the public pinned controller keys.
    func phoneDeviceServices(request: Data? = nil, revoking id: UUID? = nil,
                             listVersion: String = PhoneRegistryContract.listVersion,
                             controllerKeys: Bool = false, rotation: Bool = true,
                             workSelectionEffort: Bool = false, workSelectionDevice: Bool = false,
                             isCurrent: NativeDispatchGate = { true }) async throws -> Data {
        let result = try await phoneDeviceServicesResponse(request: request, revoking: id, listVersion: listVersion,
                                                           controllerKeys: controllerKeys, rotation: rotation,
                                                           workSelectionEffort: workSelectionEffort,
                                                           workSelectionDevice: workSelectionDevice,
                                                           isCurrent: isCurrent)
        guard result.status == 200 || (result.status == 201 && id == nil && request != nil) else {
            // A proxy's non-JSON 5xx page is an outage, not a refusal.
            guard let failure = try? JSONDecoder().decode(PhoneRegistryError.self, from: result.body) else {
                throw result.status >= 500 ? NativeDomainClientFailure.transportUnavailable
                    : NativeDomainClientFailure.invalidResponse
            }
            guard failure.error.rawValue == "matrix_\(result.status)" else { throw NativeDomainClientFailure.invalidResponse }
            throw failure
        }
        return result.body
    }

    private func phoneDeviceServicesResponse(request: Data?, revoking id: UUID? = nil,
                                             listVersion: String = PhoneRegistryContract.listVersion,
                                             controllerKeys: Bool = false, rotation: Bool,
                                             workSelectionEffort: Bool = false, workSelectionDevice: Bool = false,
                                             isCurrent: NativeDispatchGate = { true }) async throws
        -> NativeDomainHTTPResponse {
        let root = Self.baseURL.appendingPathComponent("device-services")
        let url = controllerKeys ? Self.baseURL.appendingPathComponent("cloud/controller-keys")
            : (id.map { root.appendingPathComponent($0.uuidString.lowercased()) } ?? root)
        let method = id != nil ? "DELETE" : (request == nil ? "GET" : "POST")
        var headers = method == "GET" && !controllerKeys ? [PhoneRegistryContract.versionHeader: listVersion] : [:]
        if workSelectionEffort { headers[WorkModelSelectionSnapshot.effortHeader] = "1" }
        if workSelectionDevice { headers[WorkSelectionPinSnapshot.deviceHeader] = "1" }
        let token: String
        if rotation {
            token = try await authorize(isCurrent: isCurrent)
        } else {
            guard let stored = storedAuthorization() else { throw NativeDomainClientFailure.authenticationRefused }
            token = stored
        }
        try requireActiveTask()
        var result = try await perform(url: url, token: token, method: method,
            body: method == "GET" ? nil : (request ?? Data()),
            maximumRequestBodyBytes: 32_768, maximumResponseBodyBytes: 1_000_000,
            extraHeaders: headers, isCurrent: isCurrent)
        // Without rotation a 401 is final: no refresh, no replay, no report.
        if result.status == 401, !rotation { throw NativeDomainClientFailure.authenticationRefused }
        if result.status == 401 {
            try requireActiveTask()
            let refreshed = try await authorize(rejecting: MatrixBearerRejection(accessToken: token), isCurrent: isCurrent)
            try requireActiveTask()
            result = try await perform(url: url, token: refreshed, method: method,
                body: method == "GET" ? nil : (request ?? Data()),
                maximumRequestBodyBytes: 32_768, maximumResponseBodyBytes: 1_000_000,
                extraHeaders: headers, isCurrent: isCurrent)
            if result.status == 401, isCurrent() {
                reportTerminalRejection(refreshed)
            }
        }
        try requireActiveTask()
        return result
    }

    /// Fixed-origin, no-redirect, single-flight-401-refresh transport for RD-7
    /// P-1 phone routes (`/api/matrix/v1/work/phone/*`), enforcing `dispatchGate`
    /// before both initial dispatch and 401 replay.
    func workPhoneResponse(
        url: URL, method: String, body: Data?,
        maximumRequestBodyBytes: Int = 65_536,
        maximumResponseBodyBytes: Int = 262_144,
        dispatchGate: @escaping NativeDispatchGate = { true }
    ) async throws -> (status: Int, headers: [String: String], body: Data) {
        do { try Task.checkCancellation() }
        catch { throw NativeDomainClientFailure.cancelled }
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        let headers = [MobileWorkContract.workPhoneHeader: MobileWorkContract.workPhoneHeaderValue]
        let firstToken = try await authorize(isCurrent: dispatchGate)
        try requireActiveTask()
        let first = try await perform(
            url: url, token: firstToken, method: method, body: body,
            maximumRequestBodyBytes: maximumRequestBodyBytes,
            maximumResponseBodyBytes: maximumResponseBodyBytes,
            extraHeaders: headers,
            dispatchGate: dispatchGate, isCurrent: dispatchGate
        )
        try requireActiveTask()
        if first.status != 401 {
            return (first.status, first.headers, first.body)
        }
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        let refreshedToken = try await authorize(
            rejecting: MatrixBearerRejection(accessToken: firstToken),
            isCurrent: dispatchGate
        )
        try requireActiveTask()
        let second = try await perform(
            url: url, token: refreshedToken, method: method, body: body,
            maximumRequestBodyBytes: maximumRequestBodyBytes,
            maximumResponseBodyBytes: maximumResponseBodyBytes,
            extraHeaders: headers,
            dispatchGate: dispatchGate, isCurrent: dispatchGate
        )
        try requireActiveTask()
        if second.status == 401, dispatchGate() {
            reportTerminalRejection(refreshedToken)
        }
        return (second.status, second.headers, second.body)
    }

    /// Fixed-origin, no-redirect, single-flight-401-refresh transport for
    /// `/api/matrix/v1/work/mobile-sync/hosts` and `/api/matrix/v1/work/mobile-sync/assertion`.
    /// Uses standard MAS Bearer custody (no phone enrollment, no custom contract header, no cookies).
    func workMobileSyncHTTP(
        route: WorkMobileSyncPlatformRoute,
        body: Data?,
        dispatchGate: @escaping NativeDispatchGate = { true }
    ) async throws -> (status: Int, headers: [String: String], body: Data) {
        let url: URL
        let method: String
        let maxRequestBytes: Int
        switch route {
        case .hosts:
            guard body == nil else { throw NativeDomainClientFailure.invalidRequest }
            url = Self.workMobileSyncHostsURL
            method = "GET"
            maxRequestBytes = 0
        case .assertion:
            guard let body, !body.isEmpty, body.count <= 4_096 else {
                throw NativeDomainClientFailure.invalidRequest
            }
            url = Self.workMobileSyncAssertionURL
            method = "POST"
            maxRequestBytes = 4_096
        }
        try requireActiveTask()
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        let nonJSONStatuses = Set([400, 401, 403, 404, 409, 429]).union(500...599)
        let firstToken = try await authorize(isCurrent: dispatchGate)
        try requireActiveTask()
        let first = try await perform(
            url: url, token: firstToken, method: method, body: body,
            maximumRequestBodyBytes: maxRequestBytes,
            maximumResponseBodyBytes: 262_144,
            allowNonJSONStatuses: nonJSONStatuses,
            dispatchGate: dispatchGate, isCurrent: dispatchGate
        )
        try requireActiveTask()
        if first.status != 401 {
            return (first.status, first.headers, first.body)
        }
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        let refreshedToken = try await authorize(
            rejecting: MatrixBearerRejection(accessToken: firstToken),
            isCurrent: dispatchGate
        )
        try requireActiveTask()
        let second = try await perform(
            url: url, token: refreshedToken, method: method, body: body,
            maximumRequestBodyBytes: maxRequestBytes,
            maximumResponseBodyBytes: 262_144,
            allowNonJSONStatuses: nonJSONStatuses,
            dispatchGate: dispatchGate, isCurrent: dispatchGate
        )
        try requireActiveTask()
        if second.status == 401, dispatchGate() {
            reportTerminalRejection(refreshedToken)
        }
        return (second.status, second.headers, second.body)
    }

    /// Owner-authenticated transport for `atum.chat-memory/1` (`GET`/`PUT /api/matrix/v1/chat-memory`).
    /// Reuses single-flight 401 refresh, ephemeral cookie-free URLSession, redirect refusal,
    /// same-origin URL validation, and `NativeDispatchGate` cancellation safety.
    func performChatMemoryRequest(url: URL, method: String, body: Data?,
                                  isCurrent: @escaping NativeDispatchGate = { true }) async throws
        -> (status: Int, headers: [String: String], body: Data) {
        guard ["GET", "PUT"].contains(method), url.path == Self.chatMemoryURL.path else {
            throw NativeDomainClientFailure.invalidRequest
        }
        try requireActiveTask()
        guard isCurrent() else { throw NativeDomainClientFailure.cancelled }
        let nonJSONStatuses = Set([401]).union(500...599)
        let firstToken = try await authorize(isCurrent: isCurrent)
        try requireActiveTask()
        let first = try await perform(url: url, token: firstToken, method: method, body: body,
                                      maximumRequestBodyBytes: 4_096, maximumResponseBodyBytes: 1_048_576,
                                      allowNonJSONStatuses: nonJSONStatuses,
                                      dispatchGate: isCurrent, isCurrent: isCurrent)
        try requireActiveTask()
        guard first.status == 401 else {
            return (first.status, first.headers, first.body)
        }
        let refreshedToken = try await authorize(rejecting: MatrixBearerRejection(accessToken: firstToken),
                                                 isCurrent: isCurrent)
        try requireActiveTask()
        let second = try await perform(url: url, token: refreshedToken, method: method, body: body,
                                       maximumRequestBodyBytes: 4_096, maximumResponseBodyBytes: 1_048_576,
                                       allowNonJSONStatuses: nonJSONStatuses,
                                       dispatchGate: isCurrent, isCurrent: isCurrent)
        try requireActiveTask()
        if second.status == 401, isCurrent() {
            reportTerminalRejection(refreshedToken)
        }
        return (second.status, second.headers, second.body)
    }

    private func perform(url: URL, token: String, method: String,
                         body: Data?, companyWire: CompanyWire? = nil, maximumRequestBodyBytes: Int,
                         maximumResponseBodyBytes: Int,
                         extraHeaders: [String: String] = [:],
                         allowNonJSONStatuses: Set<Int> = [],
                         canSend: DeskSendCheck? = nil,
                         dispatchGate: NativeDispatchGate? = nil,
                         workspaceAdminRoute: CompanyWorkspaceAdminRoute? = nil,
                         isCurrent: @MainActor () -> Bool = { true }) async throws -> NativeDomainHTTPResponse {
        guard isApprovedURL(url), isBearerToken(token), ["DELETE", "GET", "PATCH", "POST", "PUT"].contains(method),
              method != "PATCH" || isPersonalContactItemPath(url.path) || isCompanyMemberDescriptionPath(url.path),
              url.path != Self.personalContactsURL.path || ["GET", "POST"].contains(method),
              !isPersonalContactItemPath(url.path) || ["GET", "PATCH", "DELETE"].contains(method),
              !isCompanyPeopleRolesPath(url.path) || (method == "GET" && body == nil),
              !isCompanyMemberDescriptionPath(url.path) || (method == "PATCH" && body != nil),
              !isCompanyBotProfilePath(url.path) || (method == "GET" && body == nil) || (method == "POST" && body != nil),
              !isCompanyBotHandlePath(url.path) || (method == "POST" && body != nil),
              !isCompanyThemePath(url.path) || (method == "GET" && body == nil) || (method == "PUT" && body != nil),
              !isCompanyOnboardingPath(url.path) || (companyWire == nil && extraHeaders.isEmpty
                  && ((method == "GET" && body == nil) || (method == "POST" && body != nil))),
              companyWorkspaceAdminRoute(url.path).map({ route in
                  // Workspace administration is reachable only through `companyWorkspaceAdminHTTP`,
                  // never through the general company transport (`companyData`/`companyAnswer`).
                  route == workspaceAdminRoute
                      && route.method == method && route.wire == companyWire && extraHeaders.isEmpty
                      && (method == "GET") == (body == nil)
              }) ?? (workspaceAdminRoute == nil),
              !isCompanyStorePath(url.path) || (method == "GET" && body == nil && companyWire == nil
                  && extraHeaders == [CompanyStoreContract.headerName: CompanyStoreContract.headerValue]),
              !isCompanyBoardPath(url.path) || (companyWire == nil
                  && extraHeaders == [CompanyBoardContract.headerName: CompanyBoardContract.headerValue]
                  && (url.path.hasSuffix("/board/commands") ? (method == "POST" && body != nil)
                                                            : (method == "GET" && body == nil))),
              !isCompanyBotHandleCheckPath(url.path) || (method == "GET" && body == nil),
              !isCompanyWorkPath(url.path)
                  || (url.path.hasSuffix("/work") ? (method == "GET" && body == nil) : (method == "POST" && body != nil)),
              !isBareAgentPath(url.path) || (method == "DELETE" && body?.isEmpty == true),
              !GoogleConnectionContract.isApprovedPath(url.path)
                  || (GoogleConnectionContract.admitsMethod(path: url.path, method: method, body: body)
                      && extraHeaders.isEmpty),
              !GoogleProposalsContract.isApprovedPath(url.path)
                  || (GoogleProposalsContract.admitsMethod(path: url.path, method: method, body: body)
                      && extraHeaders == [GoogleProposalsContract.contractHeader: GoogleProposalsContract.contractVersion]),
              admitsAgentReachabilityMethod(path: url.path, method: method, body: body),
              admitsPublicAgentStartMethod(path: url.path, method: method, body: body),
              appPathSuffix(url.path) != "bot/chips" || (method == "GET" && body == nil),
              appPathSuffix(url.path) != "bot/chips/dismiss" || method == "POST",
              Self.admitsAppManageMethod(suffix: appPathSuffix(url.path), method: method, body: body),
              maximumRequestBodyBytes >= 0, (body?.count ?? 0) <= maximumRequestBodyBytes,
              (0...4_500_000).contains(maximumResponseBodyBytes),
              (method == "GET") == (body == nil),
              extraHeaders.allSatisfy({ name, value in
                  if url.path == CloudScheduleStop.path, method == "POST" {
                      return (name == "Origin" && value == Self.scheduleStopOrigin)
                          || (name == CloudScheduleStop.bridgeHeader && value == CloudScheduleStop.bridgeVersion)
                  }
                  if name == Self.walletProjectionHeader {
                      return method == "GET" && url == Self.walletURL && value == Self.walletProjectionVersion
                  }
                  if url.path.hasPrefix(Self.baseURL.path + "/store/") {
                      if name == StoreWire.capabilitiesHeader { return value == StoreWire.capabilities }
                      if name == "Idempotency-Key" {
                          return url.path == Self.baseURL.path + "/store/purchases" && method == "POST"
                              && (try? NativeID(value)) != nil
                      }
                  }
                  if name == PhoneRegistryContract.versionHeader {
                      return method == "GET" && url.path == Self.baseURL.path + "/device-services"
                          && [PhoneRegistryContract.listVersion, PhoneRegistryContract.probeVersion].contains(value)
                  }
                  if name == WorkModelSelectionSnapshot.effortHeader || name == WorkSelectionPinSnapshot.deviceHeader {
                      return method == "POST" && url.path == Self.baseURL.path + "/device-services" && value == "1"
                  }
                  if name == OwnerTimeZoneContract.requestHeader {
                      return OwnerTimeZoneContract.isValid(value)
                  }
                  // The host bridge header is shared with the ChatGPT training route,
                  // so the desk rule governs only the desk's own two paths.
                  if name == HostAgentDesk.bridgeHeader,
                     url.path == Self.hostDeskURL.path || url.path == Self.hostControlURL.path {
                      return value == HostAgentDesk.bridgeVersion && method == "POST"
                  }
                  if name == AppPanelContract.negotiationHeader {
                      return value == AppPanelContract.profile && method == "GET"
                          && isAppPath(url.path) && url.path.hasSuffix("/manifest")
                  }
                  if name == ProviderDirectIntake.negotiationHeader {
                      return value == ProviderDirectIntake.profile && method == "GET"
                          && isAppPath(url.path) && url.path.hasSuffix("/manifest")
                  }
                  if name == AppBotChatChipsContract.negotiationHeader {
                      return value == AppBotChatChipsContract.profile && method == "GET"
                          && isAppPath(url.path) && url.path.hasSuffix("/manifest")
                  }
                  if name == "Accept-Language" {
                      return ["vi", "en"].contains(value) && method == "GET"
                          && appPathSuffix(url.path) == "bot/chips"
                  }
                  if name == LookPackContract.negotiationHeader {
                      return value == LookPackContract.negotiationValue && method == "GET"
                          && (url == Self.appsURL || url == Self.lookGalleryURL
                              || (isAppPath(url.path) && url.path.hasSuffix("/manifest")))
                  }
                  if name == GoogleProposalsContract.contractHeader,
                     GoogleProposalsContract.isApprovedPath(url.path) {
                      return value == GoogleProposalsContract.contractVersion
                          && GoogleProposalsContract.admitsMethod(path: url.path, method: method, body: body)
                  }
                  if name == ChatGPTTraining.contractHeader {
                      return value == ChatGPTTraining.contract && url.path == ChatGPTTraining.url.path
                          && ["GET", "POST"].contains(method)
                  }
                  // Company channel command 1.1: a create with its people, or a direct add.
                  if name == CompanyChannelCommand.profileHeader {
                      return value == CompanyChannelCommand.profile && method == "POST" && companyWire == .v1_4
                          && isCompanyPath(url.path)
                          && (url.path.hasSuffix("/channels") || url.path.hasSuffix("/members"))
                  }
                  // P-4b: the company Store profile, on its two read-only GETs only.
                  if name == CompanyStoreContract.headerName {
                      return value == CompanyStoreContract.headerValue && method == "GET"
                          && isCompanyStorePath(url.path) && companyWire == nil
                  }
                  // Team Space › Board 1.1: its page, card and commands routes only.
                  if name == CompanyBoardContract.headerName {
                      return value == CompanyBoardContract.headerValue && isCompanyBoardPath(url.path)
                          && companyWire == nil
                  }
                  if name == CompanyInviteReadiness.profileHeader {
                      return value == CompanyInviteReadiness.profile && method == "GET"
                          && url.path == Self.companyCapabilitiesURL.path && companyWire == .v1_3
                  }
                  if name == "If-None-Match" {
                      return method == "GET" && url.path == Self.agentModelBootstrapURL.path
                          && Self.isValidETagHeader(value)
                  }
                  if name == MobileWorkContract.capabilitiesHeader {
                      return method == "GET" && url.path == MASHTTP.domainMeURL.path
                          && value == MobileWorkContract.capabilitiesHeaderValue
                  }
                  if name == MobileWorkContract.workPhoneHeader {
                      return isWorkPhonePath(url.path) && value == MobileWorkContract.workPhoneHeaderValue
                  }
                  if name == CompanyWorkContract.capabilityHeaderName {
                      return value == CompanyWorkContract.capabilityHeaderValue && method == "GET"
                          && url.path == Self.companyCapabilitiesURL.path && companyWire == nil
                          && !extraHeaders.keys.contains(CompanyInviteReadiness.profileHeader)
                  }
                  if name == CompanyWorkContract.contractHeaderName {
                      return value == CompanyWorkContract.contractHeaderValue && isCompanyWorkPath(url.path)
                          && companyWire == nil
                  }
                  return name == AgentHomeContract.wireHeader && value == AgentHomeContract.wireVersion
              })
        else { throw NativeDomainClientFailure.invalidRequest }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        for (name, value) in extraHeaders { request.setValue(value, forHTTPHeaderField: name) }
        if let companyWire { request.setValue(companyWire.rawValue, forHTTPHeaderField: CompanyWire.headerName) }
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let operation = NativeDomainBoundedOperation(request: request, protocolClasses: protocolClasses,
                                                     timeout: url.path == CloudScheduleStop.path ? 40 : 15,
                                                     maximumBodyBytes: maximumResponseBodyBytes,
                                                     allowNonJSONStatuses: allowNonJSONStatuses)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Keep the context checks and URLSession start in one main-actor turn.
                // Authorization may have suspended, so check on every dispatch, including a 401 replay.
                guard canSend?() != false, isCurrent() else {
                    continuation.resume(throwing: NativeDomainClientFailure.cancelled)
                    return
                }
                if let dispatchGate, !dispatchGate() {
                    continuation.resume(throwing: NativeDispatchBlocked())
                    return
                }
                operation.start(continuation)
            }
        } onCancel: {
            operation.cancel()
        }
    }

    /// Both Google APIs use the same MAS owner and one 401 replay. Only proposal
    /// routes receive the host-bridge header. Recheck the owner before each dispatch.
    func googleHTTP(url: URL, method: String, body: Data?, isCurrent: @escaping NativeDispatchGate)
        async throws -> (status: Int, body: Data) {
        let proposal = GoogleProposalsContract.isApprovedPath(url.path)
        guard isApprovedURL(url), url.query == nil,
              proposal ? GoogleProposalsContract.admitsMethod(path: url.path, method: method, body: body)
                       : GoogleConnectionContract.admitsMethod(path: url.path, method: method, body: body)
        else { throw NativeDomainClientFailure.invalidRequest }

        let headers = proposal ? [GoogleProposalsContract.contractHeader: GoogleProposalsContract.contractVersion] : [:]
        let requestLimit = proposal ? GoogleProposalsContract.maximumRequestBodyBytes : GoogleConnectionContract.maximumRequestBodyBytes
        let responseLimit = proposal ? GoogleProposalsContract.maximumResponseBytes : GoogleConnectionContract.maximumResponseBytes
        var rejection: MatrixBearerRejection?
        while true {
            try requireActiveTask()
            guard isCurrent() else { throw NativeDispatchBlocked() }
            let token = try await authorize(rejecting: rejection, isCurrent: isCurrent)
            try requireActiveTask()
            let result = try await perform(url: url, token: token, method: method, body: body,
                                           maximumRequestBodyBytes: requestLimit, maximumResponseBodyBytes: responseLimit,
                                           extraHeaders: headers, allowNonJSONStatuses: Set([401, 403, 404, 409]).union(500...599),
                                           isCurrent: isCurrent)
            try requireActiveTask()
            guard isCurrent() else { throw NativeDispatchBlocked() }
            if result.status != 401 { return (result.status, result.body) }
            if rejection != nil {
                reportTerminalRejection(token)
                return (result.status, result.body)
            }
            rejection = MatrixBearerRejection(accessToken: token)
        }
    }

    /// Internal (not private) so `NativeDomainClient+PersonalContacts.swift` reuses
    /// the exact bearer custody, 401 refresh, and fixed-route transport.
    func personalContactsHTTP(contactId: NativeID?, method: String, body: Data?,
                              isCurrent: NativeDispatchGate = { true }) async throws
        -> (status: Int, headers: [String: String], body: Data) {
        let url: URL
        if let contactId {
            guard let itemURL = URL(string: Self.personalContactsURL.absoluteString + "/" + contactId.rawValue),
                  isPersonalContactItemPath(itemURL.path) else {
                throw NativeDomainClientFailure.invalidRequest
            }
            url = itemURL
        } else {
            url = Self.personalContactsURL
        }
        try requireActiveTask()
        let token = try await authorize(isCurrent: isCurrent)
        try requireActiveTask()
        var result = try await perform(url: url, token: token, method: method, body: body,
                                       maximumRequestBodyBytes: PersonalContactsContract.maximumRequestBodyBytes,
                                       maximumResponseBodyBytes: PersonalContactsContract.maximumResponseBodyBytes,
                                       isCurrent: isCurrent)
        try requireActiveTask()
        if result.status == 401 {
            let refreshed = try await authorize(rejecting: MatrixBearerRejection(accessToken: token),
                                                isCurrent: isCurrent)
            try requireActiveTask()
            result = try await perform(url: url, token: refreshed, method: method, body: body,
                                       maximumRequestBodyBytes: PersonalContactsContract.maximumRequestBodyBytes,
                                       maximumResponseBodyBytes: PersonalContactsContract.maximumResponseBodyBytes,
                                       isCurrent: isCurrent)
            try requireActiveTask()
            if result.status == 401, isCurrent() {
                reportTerminalRejection(refreshed)
            }
        }
        return (result.status, result.headers, result.body)
    }

    /// Internal (not private) so `NativeDomainClient+AssistantReachability.swift`
    /// reuses the exact bearer custody, 401 refresh, redirect refusal, and
    /// fixed-route allowlist transport.
    func assistantReachabilityHTTP(assistantID: NativeID,
                                   subpath: String,
                                   method: String,
                                   body: Data?,
                                   maximumRequestBodyBytes: Int,
                                   isCurrent: @escaping NativeDispatchGate = { true }) async throws
        -> (status: Int, headers: [String: String], body: Data) {
        guard let url = URL(string: Self.baseURL.absoluteString + "/agents/" + assistantID.rawValue + "/" + subpath),
              isAgentPath(url.path),
              admitsAgentReachabilityMethod(path: url.path, method: method, body: body) else {
            throw NativeDomainClientFailure.invalidRequest
        }
        try requireActiveTask()
        guard isCurrent() else { throw NativeDomainClientFailure.cancelled }
        let nonJSONStatuses = Set([401, 403, 404]).union(500...599)
        let token = try await authorize(isCurrent: isCurrent)
        try requireActiveTask()
        var result = try await perform(url: url, token: token, method: method, body: body,
                                       maximumRequestBodyBytes: maximumRequestBodyBytes,
                                       maximumResponseBodyBytes: AssistantReachabilityContract.maximumResponseBodyBytes,
                                       allowNonJSONStatuses: nonJSONStatuses,
                                       dispatchGate: isCurrent, isCurrent: isCurrent)
        try requireActiveTask()
        if result.status == 401 {
            let refreshed = try await authorize(rejecting: MatrixBearerRejection(accessToken: token),
                                                isCurrent: isCurrent)
            try requireActiveTask()
            result = try await perform(url: url, token: refreshed, method: method, body: body,
                                       maximumRequestBodyBytes: maximumRequestBodyBytes,
                                       maximumResponseBodyBytes: AssistantReachabilityContract.maximumResponseBodyBytes,
                                       allowNonJSONStatuses: nonJSONStatuses,
                                       dispatchGate: isCurrent, isCurrent: isCurrent)
            try requireActiveTask()
            if result.status == 401, isCurrent() {
                reportTerminalRejection(refreshed)
            }
        }
        return (result.status, result.headers, result.body)
    }

    /// Internal (not private) so `NativeDomainClient+AssistantReachability.swift`
    /// reuses the exact bearer custody, single-flight 401 refresh, redirect
    /// refusal, and fixed-route allowlist transport for
    /// `POST /api/matrix/v1/public-agents/start`.
    func publicAgentStartHTTP(body: Data,
                              isCurrent: @escaping NativeDispatchGate = { true }) async throws
        -> (status: Int, headers: [String: String], body: Data) {
        let url = Self.publicAgentsStartURL
        guard admitsPublicAgentStartRequest(url: url, method: "POST", body: body) else {
            throw NativeDomainClientFailure.invalidRequest
        }
        try requireActiveTask()
        guard isCurrent() else { throw NativeDomainClientFailure.cancelled }
        let nonJSONStatuses = Set([401, 403, 404, 429]).union(500...599)
        let token = try await authorize(isCurrent: isCurrent)
        try requireActiveTask()
        var result = try await perform(url: url, token: token, method: "POST", body: body,
                                       maximumRequestBodyBytes: AssistantReachabilityContract.maximumPublicAgentStartRequestBodyBytes,
                                       maximumResponseBodyBytes: AssistantReachabilityContract.maximumResponseBodyBytes,
                                       allowNonJSONStatuses: nonJSONStatuses,
                                       dispatchGate: isCurrent, isCurrent: isCurrent)
        try requireActiveTask()
        if result.status == 401 {
            guard isCurrent() else { throw NativeDomainClientFailure.cancelled }
            let refreshed = try await authorize(rejecting: MatrixBearerRejection(accessToken: token),
                                                isCurrent: isCurrent)
            try requireActiveTask()
            result = try await perform(url: url, token: refreshed, method: "POST", body: body,
                                       maximumRequestBodyBytes: AssistantReachabilityContract.maximumPublicAgentStartRequestBodyBytes,
                                       maximumResponseBodyBytes: AssistantReachabilityContract.maximumResponseBodyBytes,
                                       allowNonJSONStatuses: nonJSONStatuses,
                                       dispatchGate: isCurrent, isCurrent: isCurrent)
            try requireActiveTask()
            if result.status == 401, isCurrent() {
                reportTerminalRejection(refreshed)
            }
        }
        return (result.status, result.headers, result.body)
    }

    func companyURL(_ companyID: NativeID, suffix: String? = nil) throws -> URL {
        var value = Self.companiesURL.absoluteString + "/" + companyID.rawValue
        if let suffix { value += "/" + suffix }
        guard let url = URL(string: value) else { throw NativeDomainClientFailure.invalidRequest }
        return url
    }

    /// Internal (not private) so `NativeDomainClient+CompanyPeopleRoles.swift` reuses
    /// the exact bearer custody, single-flight 401 refresh, and fixed-route transport.
    func companyPeopleRolesHTTP(companyID: NativeID,
                                memberRef: String?,
                                method: String,
                                body: Data?,
                                isCurrent: NativeDispatchGate = { true }) async throws
        -> (status: Int, headers: [String: String], body: Data) {
        let url: URL
        if let memberRef {
            guard (try? CompanyMemberRef.checked(memberRef)) != nil,
                  let candidate = try? companyURL(companyID, suffix: "people/" + memberRef + "/description"),
                  isCompanyMemberDescriptionPath(candidate.path) else {
                throw NativeDomainClientFailure.invalidRequest
            }
            url = candidate
        } else {
            guard let candidate = try? companyURL(companyID, suffix: "people-roles"),
                  isCompanyPeopleRolesPath(candidate.path) else {
                throw NativeDomainClientFailure.invalidRequest
            }
            url = candidate
        }
        let maxRequestBytes = method == "GET" ? 0 : CompanyPeopleRolesContract.maximumRequestBodyBytes
        try requireActiveTask()
        let token = try await authorize(isCurrent: isCurrent)
        try requireActiveTask()
        var result = try await perform(url: url, token: token, method: method, body: body,
                                       maximumRequestBodyBytes: maxRequestBytes,
                                       maximumResponseBodyBytes: CompanyPeopleRolesContract.maximumResponseBodyBytes,
                                       isCurrent: isCurrent)
        try requireActiveTask()
        if result.status == 401 {
            let refreshed = try await authorize(rejecting: MatrixBearerRejection(accessToken: token),
                                                isCurrent: isCurrent)
            try requireActiveTask()
            result = try await perform(url: url, token: refreshed, method: method, body: body,
                                       maximumRequestBodyBytes: maxRequestBytes,
                                       maximumResponseBodyBytes: CompanyPeopleRolesContract.maximumResponseBodyBytes,
                                       isCurrent: isCurrent)
            try requireActiveTask()
            if result.status == 401, isCurrent() {
                reportTerminalRejection(refreshed)
            }
        }
        return (result.status, result.headers, result.body)
    }

    enum CompanyBotProfileRoute {
        case profile
        case handle
        case handleCheck(handle: String)
    }

    /// Internal (not private) so `NativeDomainClient+CompanyBotProfile.swift` reuses
    /// the exact bearer custody, single-flight 401 refresh, redirect refusal, and
    /// `NativeDispatchGate` on the allowlisted `atum.company-bot-profile/1` routes.
    func companyBotProfileHTTP(companyID: NativeID,
                               route: CompanyBotProfileRoute,
                               method: String,
                               body: Data?,
                               isCurrent: @escaping NativeDispatchGate = { true }) async throws
        -> (status: Int, headers: [String: String], body: Data) {
        let url: URL
        let maxRequestBytes: Int
        switch route {
        case .profile:
            guard let candidate = try? companyURL(companyID, suffix: "bot-profile"),
                  isCompanyBotProfilePath(candidate.path) else {
                throw NativeDomainClientFailure.invalidRequest
            }
            url = candidate
            maxRequestBytes = method == "GET" ? 0 : CompanyBotProfileContract.maximumRequestBodyBytes
        case .handle:
            guard let candidate = try? companyURL(companyID, suffix: "bot-profile/handle"),
                  isCompanyBotHandlePath(candidate.path) else {
                throw NativeDomainClientFailure.invalidRequest
            }
            url = candidate
            maxRequestBytes = CompanyBotProfileContract.maximumHandleRequestBodyBytes
        case let .handleCheck(handle):
            guard CompanyBotProfileContract.isValidHandleCheckQuery(handle),
                  let base = try? companyURL(companyID, suffix: "bot-profile/handle/check"),
                  var components = URLComponents(url: base, resolvingAgainstBaseURL: false),
                  let encoded = handle.addingPercentEncoding(withAllowedCharacters: Self.queryValueCharacters) else {
                throw NativeDomainClientFailure.invalidRequest
            }
            components.percentEncodedQuery = "handle=" + encoded
            guard let candidate = components.url, isCompanyBotHandleCheckPath(candidate.path) else {
                throw NativeDomainClientFailure.invalidRequest
            }
            url = candidate
            maxRequestBytes = 0
        }

        try requireActiveTask()
        guard isCurrent() else { throw NativeDispatchBlocked() }
        let token = try await authorize(isCurrent: isCurrent)
        try requireActiveTask()
        var result = try await perform(url: url, token: token, method: method, body: body,
                                       maximumRequestBodyBytes: maxRequestBytes,
                                       maximumResponseBodyBytes: CompanyBotProfileContract.maximumResponseBodyBytes,
                                       allowNonJSONStatuses: [401, 403, 404],
                                       dispatchGate: isCurrent,
                                       isCurrent: isCurrent)
        try requireActiveTask()
        if result.status == 401 {
            let refreshed = try await authorize(rejecting: MatrixBearerRejection(accessToken: token),
                                                isCurrent: isCurrent)
            try requireActiveTask()
            result = try await perform(url: url, token: refreshed, method: method, body: body,
                                       maximumRequestBodyBytes: maxRequestBytes,
                                       maximumResponseBodyBytes: CompanyBotProfileContract.maximumResponseBodyBytes,
                                       allowNonJSONStatuses: [401, 403, 404],
                                       dispatchGate: isCurrent,
                                       isCurrent: isCurrent)
            try requireActiveTask()
            if result.status == 401, isCurrent() {
                reportTerminalRejection(refreshed)
            }
        }
        return (result.status, result.headers, result.body)
    }

    /// Slice T: `GET /companies/{id}/theme`, with the same bearer custody, single
    /// 401 refresh, redirect refusal and `NativeDispatchGate`.
    func companyWorkspaceThemeHTTP(companyID: NativeID,
                                   isCurrent: @escaping NativeDispatchGate) async throws
        -> (status: Int, headers: [String: String], body: Data) {
        try await companyWorkspaceThemeExchange(companyID: companyID, method: "GET", body: nil,
                                                maximumRequestBodyBytes: 0,
                                                allowNonJSONStatuses: [401, 403, 404], isCurrent: isCurrent)
    }

    /// Slice T (`T-M2`): `PUT /companies/{id}/theme` (owners and admins), the same
    /// fixed route and custody. A 401 is answered before the write is applied, so
    /// its one replay with a refreshed bearer carries the same `requestId`.
    func companyWorkspaceThemeWriteHTTP(companyID: NativeID, body: Data,
                                        isCurrent: @escaping NativeDispatchGate) async throws
        -> (status: Int, headers: [String: String], body: Data) {
        guard !body.isEmpty, body.count <= CompanyWorkspaceThemeContract.maximumRequestBodyBytes else {
            throw NativeDomainClientFailure.invalidRequest
        }
        return try await companyWorkspaceThemeExchange(companyID: companyID, method: "PUT", body: body,
                                                       maximumRequestBodyBytes: CompanyWorkspaceThemeContract.maximumRequestBodyBytes,
                                                       allowNonJSONStatuses: [401, 403, 404, 409],
                                                       isCurrent: isCurrent)
    }

    private func companyWorkspaceThemeExchange(companyID: NativeID, method: String, body: Data?,
                                               maximumRequestBodyBytes: Int, allowNonJSONStatuses: Set<Int>,
                                               isCurrent: @escaping NativeDispatchGate) async throws
        -> (status: Int, headers: [String: String], body: Data) {
        guard let url = try? companyURL(companyID, suffix: "theme"), isCompanyThemePath(url.path) else {
            throw NativeDomainClientFailure.invalidRequest
        }
        try requireActiveTask()
        guard isCurrent() else { throw NativeDispatchBlocked() }
        var token = try await authorize(isCurrent: isCurrent)
        for attempt in 0..<2 {
            try requireActiveTask()
            let result = try await perform(url: url, token: token, method: method, body: body,
                                           maximumRequestBodyBytes: maximumRequestBodyBytes,
                                           maximumResponseBodyBytes: CompanyWorkspaceThemeContract.maximumResponseBodyBytes,
                                           allowNonJSONStatuses: allowNonJSONStatuses,
                                           dispatchGate: isCurrent, isCurrent: isCurrent)
            try requireActiveTask()
            guard result.status == 401 else { return (result.status, result.headers, result.body) }
            if attempt == 1 {
                if isCurrent() { reportTerminalRejection(token) }
                return (result.status, result.headers, result.body)
            }
            token = try await authorize(rejecting: MatrixBearerRejection(accessToken: token), isCurrent: isCurrent)
        }
        throw NativeDomainClientFailure.invalidResponse
    }

    /// Workspace settings: `GET /administration` and `POST /policy` under
    /// `Atum-Company-Wire: 1.3`, `POST /set-avatar` under `1.8`, and the owner's
    /// `POST /role-change` and `POST /ownership/transfer` under `1.3`. Fixed routes only,
    /// the same bearer custody, one 401 refresh (a 401 is answered before anything
    /// is applied, so its single replay carries the same `requestId`), redirect
    /// refusal and `NativeDispatchGate`. Any other status is returned as is and
    /// never retried.
    func companyWorkspaceAdminHTTP(companyID: NativeID, route: CompanyWorkspaceAdminRoute, body: Data?,
                                   isCurrent: @escaping NativeDispatchGate) async throws
        -> (status: Int, headers: [String: String], body: Data) {
        guard let url = try? companyURL(companyID, suffix: route.rawValue),
              companyWorkspaceAdminRoute(url.path) == route,
              (route.method == "GET") == (body == nil),
              body.map({ !$0.isEmpty && $0.count <= CompanyWorkspaceAdminContract.maximumRequestBodyBytes }) ?? true
        else { throw NativeDomainClientFailure.invalidRequest }
        try requireActiveTask()
        guard isCurrent() else { throw NativeDispatchBlocked() }
        var token = try await authorize(isCurrent: isCurrent)
        for attempt in 0..<2 {
            try requireActiveTask()
            let result = try await perform(url: url, token: token, method: route.method, body: body,
                                           companyWire: route.wire,
                                           maximumRequestBodyBytes: body == nil ? 0
                                               : CompanyWorkspaceAdminContract.maximumRequestBodyBytes,
                                           maximumResponseBodyBytes: route.maximumResponseBodyBytes,
                                           allowNonJSONStatuses: [401, 403, 404, 409],
                                           dispatchGate: isCurrent, workspaceAdminRoute: route,
                                           isCurrent: isCurrent)
            try requireActiveTask()
            guard result.status == 401 else { return (result.status, result.headers, result.body) }
            if attempt == 1 {
                if isCurrent() { reportTerminalRejection(token) }
                return (result.status, result.headers, result.body)
            }
            token = try await authorize(rejecting: MatrixBearerRejection(accessToken: token), isCurrent: isCurrent)
        }
        throw NativeDomainClientFailure.invalidResponse
    }

    /// P-4b: `GET /companies/{id}/store/catalog` and `GET /companies/{id}/agents`
    /// with `X-Atum-Company-Store: 1` (read only on the phone), with the same bearer
    /// custody, single 401 refresh, redirect refusal and `NativeDispatchGate`.
    func companyStoreHTTP(companyID: NativeID, suffix: String, maximumResponseBodyBytes: Int,
                          isCurrent: @escaping NativeDispatchGate) async throws
        -> (status: Int, headers: [String: String], body: Data) {
        guard ["store/catalog", "agents"].contains(suffix),
              let url = try? companyURL(companyID, suffix: suffix), isCompanyStorePath(url.path) else {
            throw NativeDomainClientFailure.invalidRequest
        }
        let transient: Set<Int> = [408, 429, 500, 502, 503, 504]
        try requireActiveTask()
        guard isCurrent() else { throw NativeDispatchBlocked() }
        var token = try await authorize(isCurrent: isCurrent)
        for attempt in 0..<2 {
            try requireActiveTask()
            let result = try await perform(url: url, token: token, method: "GET", body: nil,
                                           maximumRequestBodyBytes: 0,
                                           maximumResponseBodyBytes: maximumResponseBodyBytes,
                                           extraHeaders: [CompanyStoreContract.headerName: CompanyStoreContract.headerValue],
                                           allowNonJSONStatuses: transient.union([401, 403, 404]),
                                           dispatchGate: isCurrent, isCurrent: isCurrent)
            try requireActiveTask()
            guard isCurrent() else { throw NativeDispatchBlocked() }
            if transient.contains(result.status) {
                throw NativeDomainClientFailure.transportUnavailable
            }
            guard result.status == 401 else { return (result.status, result.headers, result.body) }
            if attempt == 1 {
                if isCurrent() { reportTerminalRejection(token) }
                return (result.status, result.headers, result.body)
            }
            token = try await authorize(rejecting: MatrixBearerRejection(accessToken: token), isCurrent: isCurrent)
        }
        throw NativeDomainClientFailure.invalidResponse
    }

    /// Team Space › Board 1.1 (`X-Atum-Company-Board: 1.1`): the page read, one
    /// card read and the commands write, nothing else. Same bearer custody,
    /// single 401 refresh, redirect refusal and `NativeDispatchGate` as the Store
    /// read. A timeout, rate limit or server outage is a transport failure; a
    /// 403 or 404 is final at the response headers (`CompanyBoardRefused`).
    func companyBoardHTTP(companyID: NativeID, route: CompanyBoardRoute, body: Data?,
                          isCurrent: @escaping NativeDispatchGate) async throws
        -> (status: Int, headers: [String: String], body: Data) {
        guard let base = try? companyURL(companyID, suffix: route.suffix), isCompanyBoardPath(base.path),
              (route.method == "GET") == (body == nil),
              (body?.count ?? 0) <= CompanyBoardContract.maximumRequestBodyBytes,
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw NativeDomainClientFailure.invalidRequest
        }
        components.queryItems = route.queryItems
        guard let url = components.url, isApprovedURL(url) else { throw NativeDomainClientFailure.invalidRequest }
        let transient: Set<Int> = [408, 429, 500, 502, 503, 504]
        try requireActiveTask()
        guard isCurrent() else { throw NativeDispatchBlocked() }
        var token = try await authorize(isCurrent: isCurrent)
        for attempt in 0..<2 {
            try requireActiveTask()
            let result = try await perform(url: url, token: token, method: route.method, body: body,
                                           maximumRequestBodyBytes: CompanyBoardContract.maximumRequestBodyBytes,
                                           maximumResponseBodyBytes: route.maximumResponseBodyBytes,
                                           extraHeaders: [CompanyBoardContract.headerName: CompanyBoardContract.headerValue],
                                           allowNonJSONStatuses: transient.union([400, 401, 403, 404, 409]),
                                           dispatchGate: isCurrent, isCurrent: isCurrent)
            try requireActiveTask()
            guard isCurrent() else { throw NativeDispatchBlocked() }
            if transient.contains(result.status) {
                throw NativeDomainClientFailure.transportUnavailable
            }
            guard result.status == 401 else { return (result.status, result.headers, result.body) }
            if attempt == 1 {
                if isCurrent() { reportTerminalRejection(token) }
                return (result.status, result.headers, result.body)
            }
            token = try await authorize(rejecting: MatrixBearerRejection(accessToken: token), isCurrent: isCurrent)
        }
        throw NativeDomainClientFailure.invalidResponse
    }

    /// Fixed-origin, no-redirect, single-flight-401-refresh transport for
    /// Team Space › Work (`atum.company-work/1`) Platform routes:
    /// `GET /company-capabilities` (`Atum-Company-Work: 1` ONLY) and
    /// `/companies/{id}/work`, `/work/assertion`, `/work/tickets`
    /// (`x-atum-company-work-contract: 1`). Never sends `Atum-Company-Invites`
    /// and never leaks the Platform OAuth bearer token outside `NativeDomainClient`.
    func companyWorkPlatformHTTP(
        url: URL,
        method: String,
        body: Data?,
        extraHeaders: [String: String],
        isCurrent: @escaping NativeDispatchGate = { true }
    ) async throws -> (status: Int, headers: [String: String], body: Data) {
        let isCapabilities = url.path == Self.companyCapabilitiesURL.path
            && method == "GET" && body == nil
            && extraHeaders == [CompanyWorkContract.capabilityHeaderName: CompanyWorkContract.capabilityHeaderValue]
        let isWorkRoute = isCompanyWorkPath(url.path)
            && extraHeaders == [CompanyWorkContract.contractHeaderName: CompanyWorkContract.contractHeaderValue]
            && (url.path.hasSuffix("/work") ? (method == "GET" && body == nil) : (method == "POST" && body != nil))
        // URL.path decodes escapes and drops a trailing slash. Require the
        // canonical spelling before touching OAuth, including on capability reads.
        guard isCapabilities || isWorkRoute,
              url.absoluteString == "https://api.atumplatform.com" + url.path else {
            throw NativeDomainClientFailure.invalidRequest
        }
        try requireActiveTask()
        guard isCurrent() else { throw NativeDomainClientFailure.cancelled }
        let maxRequestBytes = method == "GET" ? 0 : 65_536
        let nonJSONStatuses = Set([401]).union(500...599)
        let firstToken = try await authorize(isCurrent: isCurrent)
        try requireActiveTask()
        var result = try await perform(
            url: url,
            token: firstToken,
            method: method,
            body: body,
            maximumRequestBodyBytes: maxRequestBytes,
            maximumResponseBodyBytes: CompanyWorkContract.maximumResponseBytes,
            extraHeaders: extraHeaders,
            allowNonJSONStatuses: nonJSONStatuses,
            dispatchGate: isCurrent,
            isCurrent: isCurrent
        )
        try requireActiveTask()
        // Structured Company Work 401 refusals (`bad_host_proof`, `grant_superseded`)
        // are contract refusals, not an expired OAuth bearer.
        if result.status == 401, (try? CompanyWorkPlatformErrorResponse.decode(result.body)) == nil {
            guard isCurrent() else { throw NativeDomainClientFailure.cancelled }
            let refreshed = try await authorize(
                rejecting: MatrixBearerRejection(accessToken: firstToken),
                isCurrent: isCurrent
            )
            try requireActiveTask()
            result = try await perform(
                url: url,
                token: refreshed,
                method: method,
                body: body,
                maximumRequestBodyBytes: maxRequestBytes,
                maximumResponseBodyBytes: CompanyWorkContract.maximumResponseBytes,
                extraHeaders: extraHeaders,
                allowNonJSONStatuses: nonJSONStatuses,
                dispatchGate: isCurrent,
                isCurrent: isCurrent
            )
            try requireActiveTask()
            if result.status == 401, (try? CompanyWorkPlatformErrorResponse.decode(result.body)) == nil, isCurrent() {
                reportTerminalRejection(refreshed)
            }
        }
        return (result.status, result.headers, result.body)
    }

    private func agentDefinitionURL(_ assistantID: NativeID) throws -> URL {
        try agentURL(assistantID, suffix: "definition")
    }

    private func agentLifecycleOperation<T: Encodable>(_ value: T) async throws -> AgentLifecycleSnapshot {
        let body: Data
        do { body = try JSONEncoder().encode(value) }
        catch { throw NativeDomainClientFailure.invalidRequest }
        return try await request(AgentLifecycleSnapshot.self,
                                 url: Self.agentLifecycleURL,
                                 method: "POST", body: body,
                                 acceptsAssistantNameRefusal: true,
                                 maximumRequestBodyBytes: 4_096)
    }

    private func agentRoutineMutation<T: Encodable>(assistantID: NativeID,
                                                     value: T,
                                                     isCurrent: NativeDispatchGate = { true }) async throws -> AgentRoutineMutationResult {
        let body: Data
        do { body = try JSONEncoder().encode(value) }
        catch { throw NativeDomainClientFailure.invalidRequest }
        return try await request(AgentRoutineMutationResult.self,
                                 url: try agentURL(assistantID, suffix: "routines"),
                                 method: "POST", body: body,
                                 acceptsAssistantNameRefusal: false,
                                 isCurrent: isCurrent)
    }

    private func agentRoutineRunsURL(_ assistantID: NativeID, _ routineID: NativeID) throws -> URL {
        guard let url = URL(string: Self.baseURL.absoluteString + "/agents/" + assistantID.rawValue
                            + "/routines/" + routineID.rawValue + "/runs") else {
            throw NativeDomainClientFailure.invalidRequest
        }
        return url
    }

    private func agentURL(_ id: NativeID, suffix: String) throws -> URL {
        guard ["definition", "avatar", "presentation", "models", "model-choice",
               "model-destinations", "routines"].contains(suffix),
              let url = URL(string: Self.baseURL.absoluteString + "/agents/" + id.rawValue + "/" + suffix)
        else { throw NativeDomainClientFailure.invalidRequest }
        return url
    }

    private func agentHomeURL(_ id: NativeID, suffix: String? = nil) throws -> URL {
        let tail = suffix.map { "/" + $0 } ?? ""
        guard let url = URL(string: Self.baseURL.absoluteString + "/agents/" + id.rawValue + "/home" + tail),
              isAgentPath(url.path) else { throw NativeDomainClientFailure.invalidRequest }
        return url
    }

    private func appURL(_ slug: String, suffix: String? = nil) throws -> URL {
        _ = try checkedString(slug, minimum: 1, maximum: 64, pattern: "[a-z][a-z0-9_-]{0,63}")
        let tail = suffix.map { "/" + $0 } ?? ""
        guard [nil, "bot", "bot/consent", "bot/intake", "bot/intake/setup", "bot/intake/authority", "bot/intake/complete",
               "bot/start", "bot/chips", "bot/chips/dismiss", "connection", "connect",
               "connect/confirm", "disconnect", "launch", "manifest"].contains(suffix),
              let url = URL(string: Self.appsURL.absoluteString + "/" + slug + tail) else {
            throw NativeDomainClientFailure.invalidRequest
        }
        return url
    }

    /// `includeArchived=false&limit=100[&cursor=…]`, each once and in that order.
    static func isCompanyBoardPageQuery(_ query: [URLQueryItem], raw: String?) -> Bool {
        guard query.count == 2 || query.count == 3,
              query[0] == URLQueryItem(name: "includeArchived", value: "false"),
              query[1] == URLQueryItem(name: "limit", value: String(CompanyBoardContract.pageLimit)) else {
            return false
        }
        var expected = "includeArchived=false&limit=\(CompanyBoardContract.pageLimit)"
        if query.count == 3 {
            guard query[2].name == "cursor", let cursor = query[2].value,
                  CompanyBoardContract.isCursor(cursor) else { return false }
            expected += "&cursor=" + cursor
        }
        return raw == expected
    }

    private func isApprovedURL(_ url: URL) -> Bool {
        guard url.scheme == "https", url.host == "api.atumplatform.com", url.port == nil,
              url.user == nil, url.password == nil, url.fragment == nil else { return false }
        // The Shell routes outside the domain prefix, each by its exact path.
        if url.path == Self.hostDeskURL.path || url.path == Self.hostControlURL.path { return url.query == nil }
        if url.path == CloudScheduleStop.path { return url.query == nil }
        if url.path == ChatGPTTraining.url.path { return url.query == nil }
        if GoogleProposalsContract.isApprovedPath(url.path) { return url.query == nil }
        if url.path == Self.publicAgentsStartURL.path { return url == Self.publicAgentsStartURL }
        guard url.path.hasPrefix(Self.baseURL.path + "/") else { return false }
        let phoneRoot = Self.baseURL.path + "/device-services"
        let phoneTail = String(url.path.dropFirst((phoneRoot + "/").count))
        if url.path == phoneRoot || (url.path.hasPrefix(phoneRoot + "/") && UUID(uuidString: phoneTail) != nil) { return url.query == nil }
        if url.path == Self.baseURL.path + "/cloud/controller-keys" { return url.query == nil }
        let allowedPaths = [MASHTTP.domainMeURL.path, Self.agentsURL.path, Self.agentModelBootstrapURL.path,
                            Self.agentLifecycleURL.path,
                            Self.appsURL.path, Self.lookGalleryURL.path, Self.officialAccountsURL.path,
                            Self.storeCatalogURL.path,
                            Self.walletURL.path, Self.walletHistoryURL.path, Self.aliasLookupURL.path, Self.aliasSearchURL.path,
                            Self.aliasCheckURL.path, Self.aliasCurrentURL.path, Self.aliasContactsURL.path,
                            Self.aliasClaimURL.path, Self.aliasRenameURL.path,
                            Self.assistantURL.path, Self.cloudDisclosureURL.path, CloudTurnStop.path,
                            Self.companiesURL.path, Self.companyCapabilitiesURL.path,
                            Self.inviteLinkPreviewURL.path, Self.inviteLinkRedeemURL.path,
                            Self.driveAccountURL.path, Self.privateCosCapabilityURL.path,
                            Self.chatGPTRelayURL.path, Self.providerConnectionsURL.path,
                            Self.accountDeletionURL.path, Self.chatMemoryURL.path, Self.personalContactsURL.path,
                            Self.workMobileSyncHostsURL.path, Self.workMobileSyncAssertionURL.path,
                            GoogleConnectionContract.statusURL.path,
                            GoogleConnectionContract.connectURL.path,
                            GoogleConnectionContract.disconnectURL.path]
        let storeRoot = Self.baseURL.path + "/store/"
        let storeTail = String(url.path.dropFirst(storeRoot.count))
        let storeParts = storeTail.split(separator: "/", omittingEmptySubsequences: false)
        let nativeStorePath = url.path.hasPrefix(storeRoot) && (
            ["catalog", "entitlements", "purchases"].contains(storeTail)
            || (storeParts.count == 3 && storeParts[0] == "entitlements" && storeParts[2] == "cancel"
                && (try? NativeID(String(storeParts[1]))) != nil))
        let dynamicAgentPath = isAgentPath(url.path)
        let dynamicCompanyPath = isCompanyPath(url.path)
        let dynamicAppPath = isAppPath(url.path)
        let dynamicWorkPhonePath = isWorkPhonePath(url.path)
        let dynamicPersonalContactPath = isPersonalContactItemPath(url.path)
        guard allowedPaths.contains(url.path) || Self.applePaths.contains(url.path) || dynamicAgentPath || dynamicCompanyPath || dynamicAppPath || dynamicPersonalContactPath || nativeStorePath || dynamicWorkPhonePath
        else { return false }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        let query = components.queryItems ?? []
        // Bot API 1.3 chips: exactly one `room_id`, a Matrix room ID.
        if dynamicAppPath, appPathSuffix(url.path) == "bot/chips" {
            guard query.count == 1, query[0].name == "room_id", let roomID = query[0].value else { return false }
            return AppBotChatChipsContract.isRoomID(roomID)
        }
        // `atum.company-bot-profile/1`: advisory handle check takes exactly one `handle` query parameter.
        if dynamicCompanyPath, isCompanyBotHandleCheckPath(url.path) {
            guard query.count == 1, query[0].name == "handle",
                  let handle = query[0].value,
                  CompanyBotProfileContract.isValidHandleCheckQuery(handle) else { return false }
            return true
        }
        // Board 1.1 page: its fixed open-cards query, a full page and an optional cursor.
        if dynamicCompanyPath, url.path.hasSuffix("/board"), isCompanyBoardPath(url.path) {
            return Self.isCompanyBoardPageQuery(query, raw: url.query)
        }
        if dynamicAgentPath || dynamicCompanyPath || dynamicAppPath || dynamicPersonalContactPath || dynamicWorkPhonePath { return url.query == nil }
        // `/agents` takes exactly one fixed query: the open catalog (0535).
        if url.path == Self.agentsURL.path, url.query != nil { return url.query == "catalog=open" }
        if url.path == Self.agentModelBootstrapURL.path {
            if query.isEmpty { return url.query == nil }
            guard Set(query.map(\.name)).count == query.count,
                  query.allSatisfy({ ["principals", "includeAccount", "sinceRevision"].contains($0.name)
                      && $0.value != nil }) else { return false }
            for item in query {
                guard let value = item.value else { return false }
                switch item.name {
                case "principals":
                    let parts = value.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
                    guard !parts.isEmpty, parts.count <= AgentModelBootstrapContract.maxAgents,
                          Set(parts).count == parts.count,
                          parts.allSatisfy({ (try? NativeID($0)) != nil }) else { return false }
                case "includeAccount":
                    guard value == "0" || value == "1" else { return false }
                case "sinceRevision":
                    guard let rev = Int64(value), String(rev) == value,
                          (0...NativeAPI.maximumInteger).contains(rev) else { return false }
                default:
                    return false
                }
            }
            return true
        }
        if url.path == Self.aliasLookupURL.path {
            guard query.count == 1, query[0].name == "handle", let value = query[0].value,
                  (try? NativeHandle(value)) != nil else { return false }
            return true
        }
        if url.path == Self.aliasCheckURL.path {
            // The person's own check names only the handle; an assistant's
            // also names that assistant.
            guard (1...2).contains(query.count), query[0].name == "handle",
                  let handle = query[0].value, (try? NativeHandle(handle)) != nil else { return false }
            if query.count == 1 { return true }
            guard query[1].name == "assistantId",
                  let assistant = query[1].value, (try? NativeID(assistant)) != nil else { return false }
            return true
        }
        if url.path == Self.aliasCurrentURL.path {
            if query.isEmpty { return url.query == nil }
            guard query.count == 1, query[0].name == "assistantId", let value = query[0].value,
                  (try? NativeID(value)) != nil else { return false }
            return true
        }
        if url.path == Self.chatMemoryURL.path {
            if query.isEmpty { return url.query == nil }
            guard query.count == 1, query[0].name == "roomId", let value = query[0].value else { return false }
            return ChatMemoryContract.isCanonicalRoomID(value)
        }
        guard url.path == Self.walletHistoryURL.path else { return url.query == nil }
        guard query.count <= 2, Set(query.map(\.name)).count == query.count,
              query.allSatisfy({ ["limit", "before"].contains($0.name) && $0.value != nil }) else { return false }
        for item in query {
            if item.name == "limit" {
                guard let value = item.value, let limit = Int(value), String(limit) == value, (1...100).contains(limit) else { return false }
            } else if item.name == "before" {
                guard let value = item.value, value.unicodeScalars.count >= 1, value.unicodeScalars.count <= 256,
                      value.unicodeScalars.allSatisfy({ scalar in
                          (scalar.value >= 65 && scalar.value <= 90) ||
                          (scalar.value >= 97 && scalar.value <= 122) ||
                          (scalar.value >= 48 && scalar.value <= 57) || scalar == "_" || scalar == "-"
                      }) else { return false }
            }
        }
        return true
    }

    private func isWorkPhonePath(_ path: String) -> Bool {
        let prefix = Self.baseURL.path + "/work/phone/"
        guard path.hasPrefix(prefix) else { return false }
        let parts = path.dropFirst(prefix.count)
            .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts == ["registration"] { return true }
        if parts.count == 2, parts[0] == "registration", (try? NativeID(parts[1])) != nil { return true }
        if parts.count == 2, (try? NativeID(parts[0])) != nil, ["hosts", "assertion"].contains(parts[1]) {
            return true
        }
        return false
    }

    private func isPersonalContactItemPath(_ path: String) -> Bool {
        let prefix = Self.personalContactsURL.path + "/"
        guard path.hasPrefix(prefix) else { return false }
        let tail = String(path.dropFirst(prefix.count))
        return !tail.contains("/") && (try? NativeID(tail)) != nil
    }

    private func isCompanyPath(_ path: String) -> Bool {
        let prefix = Self.companiesURL.path + "/"
        guard path.hasPrefix(prefix) else { return false }
        let parts = path.dropFirst(prefix.count)
            .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, (try? NativeID(first)) != nil else { return false }
        if parts.count == 1 { return true }
        if parts.count == 2 {
            return ["accept", "leave", "channels", "conversations", "private-cos", "onboarding", "invite", "invitations",
                    "invite-links", "ai", "email-invitations", "people-roles", "bot-profile", "work",
                    "theme", "agents", "board", "administration", "policy", "set-avatar",
                    "role-change"].contains(parts[1])
        }
        // Team Space › People (wire 1.3): ownership/transfer, owner only, through
        // `companyWorkspaceAdminHTTP` alone (`perform` fences the general transport).
        if parts[1] == "ownership" {
            return parts.count == 3 && parts[2] == "transfer"
        }
        // Team Space › Board (`atum.company-board/1.1`): board/commands and board/cards/{id}.
        if parts[1] == "board" {
            return isCompanyBoardPath(path)
        }
        // Team Space › Marketplace (`atum.company-store/1`, P-4b): store/catalog only.
        if parts[1] == "store" {
            return parts.count == 3 && parts[2] == "catalog"
        }
        // Team Space Named Bot (`atum.company-bot-profile/1`):
        // bot-profile/handle and bot-profile/handle/check
        if parts[1] == "bot-profile" {
            if parts.count == 3 { return parts[2] == "handle" }
            return parts.count == 4 && parts[2] == "handle" && parts[3] == "check"
        }
        // Team Space › Work (`atum.company-work/1`, Mobile M1c):
        // work/assertion and work/tickets (work itself handled above).
        if parts[1] == "work" {
            return parts.count == 3 && ["assertion", "tickets"].contains(parts[2])
        }
        // Team Space People & Roles (REQ-CONTACT-MANAGEMENT-01 Slice 3A):
        // people/{memberRef}/description
        if parts[1] == "people" {
            return parts.count == 4 && (try? CompanyMemberRef.checked(parts[2])) != nil && parts[3] == "description"
        }
        // Team Space wave 1 (wire 1.4/1.6): channels/browse, channels/{id} and
        // channels/{id}/{members|join|leave|invite|accept|decline|cancel|remove|update-metadata|archive|restore|
        // set-visibility}.
        if parts[1] == "channels" {
            if parts.count == 3 { return parts[2] == "browse" || (try? NativeID(parts[2])) != nil }
            return parts.count == 4 && (try? NativeID(parts[2])) != nil
                && ["members", "join", "leave", "invite", "accept", "decline", "cancel", "remove",
                    "update-metadata", "archive", "restore", "set-visibility"].contains(parts[3])
        }
        // invite-links/{id}/revoke (wire 1.2)
        if parts[1] == "invite-links" {
            return parts.count == 4 && (try? NativeID(parts[2])) != nil && parts[3] == "revoke"
        }
        // conversations/{id} and conversations/{id}/expand|hidden|convert (convert: group DM addendum)
        guard parts[1] == "conversations", (try? NativeID(parts[2])) != nil else { return false }
        if parts.count == 3 { return true }
        return parts.count == 4 && ["expand", "hidden", "convert"].contains(parts[3])
    }

    private func isCompanyWorkPath(_ path: String) -> Bool {
        let prefix = Self.companiesURL.path + "/"
        guard path.hasPrefix(prefix) else { return false }
        let parts = path.dropFirst(prefix.count)
            .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, (try? NativeID(parts[0])) != nil, parts[1] == "work" else { return false }
        if parts.count == 2 { return true }
        return parts.count == 3 && ["assertion", "tickets"].contains(parts[2])
    }

    private func isCompanyPeopleRolesPath(_ path: String) -> Bool {
        let prefix = Self.companiesURL.path + "/"
        guard path.hasPrefix(prefix) else { return false }
        let parts = path.dropFirst(prefix.count)
            .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 2 && (try? NativeID(parts[0])) != nil && parts[1] == "people-roles"
    }

    private func isCompanyMemberDescriptionPath(_ path: String) -> Bool {
        let prefix = Self.companiesURL.path + "/"
        guard path.hasPrefix(prefix) else { return false }
        let parts = path.dropFirst(prefix.count)
            .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 4 && (try? NativeID(parts[0])) != nil
            && parts[1] == "people"
            && (try? CompanyMemberRef.checked(parts[2])) != nil
            && parts[3] == "description"
    }

    private func isCompanyBotProfilePath(_ path: String) -> Bool {
        let prefix = Self.companiesURL.path + "/"
        guard path.hasPrefix(prefix) else { return false }
        let parts = path.dropFirst(prefix.count)
            .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 2 && (try? NativeID(parts[0])) != nil && parts[1] == "bot-profile"
    }

    /// Workspace settings: exactly `companies/{id}/administration`, `/policy`, `/set-avatar`,
    /// `/role-change` and `/ownership/transfer`.
    private func companyWorkspaceAdminRoute(_ path: String) -> CompanyWorkspaceAdminRoute? {
        let prefix = Self.companiesURL.path + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let parts = path.dropFirst(prefix.count)
            .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard (2...3).contains(parts.count), (try? NativeID(parts[0])) != nil else { return nil }
        return CompanyWorkspaceAdminRoute(rawValue: parts.dropFirst().joined(separator: "/"))
    }

    private func isCompanyThemePath(_ path: String) -> Bool {
        let prefix = Self.companiesURL.path + "/"
        guard path.hasPrefix(prefix) else { return false }
        let parts = path.dropFirst(prefix.count)
            .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 2 && (try? NativeID(parts[0])) != nil && parts[1] == "theme"
    }

    private func isCompanyOnboardingPath(_ path: String) -> Bool {
        let prefix = Self.companiesURL.path + "/"
        guard path.hasPrefix(prefix) else { return false }
        let parts = path.dropFirst(prefix.count)
            .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 2 && (try? NativeID(parts[0])) != nil && parts[1] == "onboarding"
    }

    /// Board 1.1: exactly `companies/{id}/board`, `companies/{id}/board/cards/{cardId}`
    /// and `companies/{id}/board/commands`.
    private func isCompanyBoardPath(_ path: String) -> Bool {
        let prefix = Self.companiesURL.path + "/"
        guard path.hasPrefix(prefix) else { return false }
        let parts = path.dropFirst(prefix.count)
            .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, (try? NativeID(parts[0])) != nil, parts[1] == "board" else { return false }
        switch parts.count {
        case 2: return true
        case 3: return parts[2] == "commands"
        case 4: return parts[2] == "cards" && (try? NativeID(parts[3])) != nil
        default: return false
        }
    }

    /// P-4b: exactly `companies/{id}/store/catalog` and `companies/{id}/agents`.
    private func isCompanyStorePath(_ path: String) -> Bool {
        let prefix = Self.companiesURL.path + "/"
        guard path.hasPrefix(prefix) else { return false }
        let parts = path.dropFirst(prefix.count)
            .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, (try? NativeID(first)) != nil else { return false }
        return parts == [first, "store", "catalog"] || parts == [first, "agents"]
    }

    private func isCompanyBotHandlePath(_ path: String) -> Bool {
        let prefix = Self.companiesURL.path + "/"
        guard path.hasPrefix(prefix) else { return false }
        let parts = path.dropFirst(prefix.count)
            .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 3 && (try? NativeID(parts[0])) != nil
            && parts[1] == "bot-profile" && parts[2] == "handle"
    }

    private func isCompanyBotHandleCheckPath(_ path: String) -> Bool {
        let prefix = Self.companiesURL.path + "/"
        guard path.hasPrefix(prefix) else { return false }
        let parts = path.dropFirst(prefix.count)
            .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 4 && (try? NativeID(parts[0])) != nil
            && parts[1] == "bot-profile" && parts[2] == "handle" && parts[3] == "check"
    }

    private func isAgentPath(_ path: String) -> Bool {
        let prefix = Self.baseURL.path + "/agents/"
        guard path.hasPrefix(prefix) else { return false }
        let tail = path.dropFirst(prefix.count)
        let parts = tail.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // `agents/{id}` alone is the retire route; `perform` admits it for DELETE only.
        if parts.count == 1 { return (try? NativeID(parts[0])) != nil }
        guard parts.count >= 2, (try? NativeID(parts[0])) != nil else { return false }
        if parts[1] == "home" { return isAgentHomePath(Array(parts.dropFirst(2))) }
        if parts.count == 2 {
            return ["definition", "avatar", "presentation", "models", "model-choice",
                    "model-destinations", "routines", "access-policy", "strangers"].contains(parts[1])
        }
        if parts.count == 3, parts[1] == "contacts" {
            return ["blocks", "block", "unblock"].contains(parts[2])
        }
        if parts.count == 4, parts[1] == "strangers",
           (try? NativeID(parts[2])) != nil,
           ["approve", "block", "unblock"].contains(parts[3]) {
            return true
        }
        return parts.count == 4 && parts[1] == "routines" && parts[3] == "runs"
            && (try? NativeID(parts[2])) != nil
    }

    /// Strict HTTP method & body gate for assistant access-policy, contact-block,
    /// and strangers-to-bot routes (`REQ-AGENT-DEFAULT-REACHABILITY-01` Wave W4).
    private func admitsAgentReachabilityMethod(path: String, method: String, body: Data?) -> Bool {
        let prefix = Self.baseURL.path + "/agents/"
        guard path.hasPrefix(prefix) else { return true }
        let parts = path.dropFirst(prefix.count)
            .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, (try? NativeID(parts[0])) != nil else { return true }
        if parts.count == 2 {
            switch parts[1] {
            case "access-policy":
                return (method == "GET" && body == nil) || (method == "PUT" && body?.isEmpty == false)
            case "strangers":
                return method == "GET" && body == nil
            default:
                return true
            }
        }
        if parts.count == 3, parts[1] == "contacts" {
            switch parts[2] {
            case "blocks":
                return method == "GET" && body == nil
            case "block", "unblock":
                return method == "POST" && body?.isEmpty == false
            default:
                return true
            }
        }
        if parts.count == 4, parts[1] == "strangers", (try? NativeID(parts[2])) != nil {
            switch parts[3] {
            case "approve", "block", "unblock":
                return method == "POST" && body?.isEmpty == false
            default:
                return true
            }
        }
        return true
    }

    /// Strict HTTP method & body gate for `POST /api/matrix/v1/public-agents/start`
    /// (`REQ-A-TALKS-TO-B-BOT-INITIATOR-01`).
    func admitsPublicAgentStartMethod(path: String, method: String, body: Data?) -> Bool {
        guard path == Self.publicAgentsStartURL.path else { return true }
        guard method == "POST", let body else { return false }
        return (1...AssistantReachabilityContract.maximumPublicAgentStartRequestBodyBytes).contains(body.count)
    }

    /// Combined URL, path, query, method, and body allowlist gate for
    /// `POST /api/matrix/v1/public-agents/start`.
    func admitsPublicAgentStartRequest(url: URL, method: String, body: Data?) -> Bool {
        isApprovedURL(url)
            && url.path == Self.publicAgentsStartURL.path
            && admitsPublicAgentStartMethod(path: url.path, method: method, body: body)
    }

    /// `agents/{id}` with nothing after it: only the retire DELETE uses it.
    private func isBareAgentPath(_ path: String) -> Bool {
        let prefix = Self.baseURL.path + "/agents/"
        guard path.hasPrefix(prefix) else { return false }
        let tail = path.dropFirst(prefix.count)
        return !tail.contains("/") && (try? NativeID(String(tail))) != nil
    }

    private func isAgentHomePath(_ tail: [String]) -> Bool {
        if tail == ["owner"] || tail == ["owner", "preflight"]
            || tail == ["owner", "moves"] || tail == ["owner", "model-choice"]
            || tail == ["owner", "model-choice", "application"] { return true }
        if tail.count == 2, tail[0] == "catalogs" { return (try? NativeID(tail[1])) != nil }
        if tail.count == 3, tail[0] == "owner", tail[1] == "moves" {
            return (try? NativeID(tail[2])) != nil
        }
        return false
    }

    private static func header(_ name: String, in headers: [String: String]) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    private func isAppPath(_ path: String) -> Bool {
        guard let suffix = appPathSuffix(path) else { return false }
        return ["", "bot", "bot/consent", "bot/intake", "bot/intake/setup", "bot/intake/authority", "bot/intake/complete",
                "bot/start", "bot/chips", "bot/chips/dismiss", "connection", "connect",
                "connect/confirm", "disconnect", "launch", "manifest"].contains(suffix)
    }

    /// The path after `/apps/{slug}/` for a well-formed app slug; nil for any
    /// other path.
    private func appPathSuffix(_ path: String) -> String? {
        let prefix = Self.appsURL.path + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let parts = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        guard let slug = parts.first,
              (try? checkedString(slug, minimum: 1, maximum: 64,
                                  pattern: "[a-z][a-z0-9_-]{0,63}")) != nil else { return nil }
        return parts.dropFirst().joined(separator: "/")
    }

    private func isBearerToken(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 8_192 && !value.unicodeScalars.contains {
            CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
        }
    }
}

public extension PhoneRegistryError {
    /// Shell's structured refusal for a consent-gated Work selection write.
    var isWorkConsentRequired: Bool {
        error == .forbidden && details?.reason == "work_consent_required"
    }
}

// Reuse the bounded, redirect-refusing transport without invoking MAS authorization.
/// No platform bearer or shared credentials are sent to the desktop.
extension WorkMobileSyncClient {
    static func sendTunnelRequest(
        _ request: URLRequest, protocolClasses: [URLProtocol.Type]?, maximumBodyBytes: Int,
        dispatchGate: @escaping NativeDispatchGate
    ) async throws -> (status: Int, headers: [String: String], body: Data) {
        let operation = NativeDomainBoundedOperation(
            request: request, protocolClasses: protocolClasses, timeout: 15,
            maximumBodyBytes: maximumBodyBytes, allowNonJSONStatuses: Set([204]).union(400...599)
        )
        let response: NativeDomainHTTPResponse = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled, dispatchGate() else {
                    continuation.resume(throwing: NativeDomainClientFailure.cancelled)
                    return
                }
                operation.start(continuation)
            }
        } onCancel: {
            operation.cancel()
        }
        return (response.status, response.headers, response.body)
    }
}

private struct NativeDomainHTTPResponse: Sendable {
    let status: Int
    let headers: [String: String]
    let body: Data
}

/// One bounded ephemeral read. JSON callers may retain a non-200 body to
/// decode the frozen error envelope.
private final class NativeDomainBoundedOperation: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let request: URLRequest
    private let protocolClasses: [URLProtocol.Type]?
    private let maximumBodyBytes: Int
    private let timeout: TimeInterval
    private let expectedMediaType: String
    private let allowNonJSONStatuses: Set<Int>
    private var session: URLSession?
    private var task: URLSessionTask?
    private var continuation: CheckedContinuation<NativeDomainHTTPResponse, any Error>?
    private var status: Int?
    private var headers: [String: String] = [:]
    private var bytes = Data()
    private var acceptedResponse = false
    private var finished = false

    init(request: URLRequest, protocolClasses: [URLProtocol.Type]?, timeout: TimeInterval,
         maximumBodyBytes: Int, expectedMediaType: String = "application/json",
         allowNonJSONStatuses: Set<Int> = []) {
        self.request = request
        self.protocolClasses = protocolClasses
        self.timeout = timeout
        self.maximumBodyBytes = maximumBodyBytes
        self.expectedMediaType = expectedMediaType
        self.allowNonJSONStatuses = allowNonJSONStatuses
    }

    func start(_ continuation: CheckedContinuation<NativeDomainHTTPResponse, any Error>) {
        let task: URLSessionTask? = lock.withLock {
            guard !finished else { return nil }
            self.continuation = continuation
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            config.urlCredentialStorage = nil
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            config.timeoutIntervalForRequest = timeout
            config.timeoutIntervalForResource = max(30, timeout)
            config.waitsForConnectivity = false
            if let protocolClasses { config.protocolClasses = protocolClasses }
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
            self.session = session
            var input = request
            input.httpShouldHandleCookies = false
            input.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            let task = session.dataTask(with: input)
            self.task = task
            return task
        }
        guard let task else {
            continuation.resume(throwing: NativeDomainClientFailure.cancelled)
            return
        }
        task.resume()
    }

    func cancel() { finish(.failure(NativeDomainClientFailure.cancelled)) }

    private func finish(_ result: Result<NativeDomainHTTPResponse, any Error>) {
        let completion: (CheckedContinuation<NativeDomainHTTPResponse, any Error>?, URLSession?)? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            let values = (continuation, session)
            continuation = nil
            session = nil
            task = nil
            status = nil
            headers.removeAll(keepingCapacity: false)
            bytes.removeAll(keepingCapacity: false)
            return values
        }
        guard let completion else { return }
        completion.1?.invalidateAndCancel()
        completion.0?.resume(with: result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
        finish(.failure(NativeDomainClientFailure.redirectRefused))
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completionHandler)
    }

    private func handle(_ challenge: URLAuthenticationChallenge,
                        _ completion: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completion(.performDefaultHandling, nil)
        } else {
            completion(.cancelAuthenticationChallenge, nil)
            finish(.failure(NativeDomainClientFailure.authenticationRefused))
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse, response.url == request.url else {
            completionHandler(.cancel)
            finish(.failure(NativeDomainClientFailure.invalidResponse))
            return
        }
        // An interrupted error body must never turn an explicit access denial
        // into a transport outage that would keep a cached Marketplace visible.
        if (response.statusCode == 403 || response.statusCode == 404),
           request.value(forHTTPHeaderField: CompanyStoreContract.headerName) == CompanyStoreContract.headerValue {
            completionHandler(.cancel)
            finish(.failure(CompanyMarketplaceRefused()))
            return
        }
        // The Board's denials are final at the headers too: a truncated error body
        // must not read as an outage that keeps a cached board on screen.
        if (response.statusCode == 403 || response.statusCode == 404),
           request.value(forHTTPHeaderField: CompanyBoardContract.headerName) == CompanyBoardContract.headerValue {
            completionHandler(.cancel)
            finish(.failure(CompanyBoardRefused(accessDenied: true)))
            return
        }
        // RFC 9110: 304 Not Modified carries no message body and may omit Content-Type.
        // Selected status codes (e.g. 404/501 on optional bootstrap endpoints) may also return
        // proxy/CDN HTML or empty bodies.
        if response.statusCode != 304 && !allowNonJSONStatuses.contains(response.statusCode) {
            guard let contentType = response.value(forHTTPHeaderField: "Content-Type"),
                  let mediaType = contentType.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first,
                  mediaType.trimmingCharacters(in: .whitespacesAndNewlines)
                      .caseInsensitiveCompare(expectedMediaType) == .orderedSame else {
                completionHandler(.cancel)
                finish(.failure(NativeDomainClientFailure.invalidResponse))
                return
            }
        }
        if let rawLength = response.value(forHTTPHeaderField: "Content-Length") {
            guard !rawLength.isEmpty, rawLength.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let length = Int64(rawLength) else {
                completionHandler(.cancel)
                finish(.failure(NativeDomainClientFailure.invalidResponse))
                return
            }
            guard length <= maximumBodyBytes else {
                completionHandler(.cancel)
                finish(.failure(NativeDomainClientFailure.responseTooLarge))
                return
            }
        }
        let responseHeaders = response.allHeaderFields.reduce(into: [String: String]()) { values, pair in
            guard let key = pair.key as? String, let value = pair.value as? String else { return }
            values[key] = value
        }
        lock.withLock {
            guard !finished else { return }
            status = response.statusCode
            headers = responseHeaders
            acceptedResponse = true
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let oversized = lock.withLock {
            guard !finished else { return false }
            guard data.count <= maximumBodyBytes, bytes.count <= maximumBodyBytes - data.count else { return true }
            bytes.append(data)
            return false
        }
        if oversized { finish(.failure(NativeDomainClientFailure.responseTooLarge)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if error != nil {
            finish(.failure(NativeDomainClientFailure.transportUnavailable))
            return
        }
        let result: Result<NativeDomainHTTPResponse, any Error> = lock.withLock {
            guard acceptedResponse, let status else { return .failure(NativeDomainClientFailure.invalidResponse) }
            return .success(NativeDomainHTTPResponse(status: status, headers: headers, body: bytes))
        }
        finish(result)
    }
}
