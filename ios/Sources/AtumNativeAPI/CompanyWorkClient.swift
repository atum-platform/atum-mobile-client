import Foundation

// Transport client for `atum.company-work/1` & `atum.mobile-native-api/1.7` (Mobile M1 v1).
//
// Strict boundaries:
// - Platform `GET /api/matrix/v1/company-capabilities` sends ONLY `Atum-Company-Work: 1`
//   (never `Atum-Company-Invites`, never touches frozen `v1.0.12` capability paths).
// - Mobile M1 v1 ships Read + `Reply` + `Deny` ONLY:
//   NO diff text calls, NO `Stop`, NO `AllowOnce`, NO `Answer`, NO host/company management.
// - Company Door calls carry ONLY `Authorization: AtumCompanyWork <readAssertion>` and
//   NEVER carry the Platform OAuth bearer token.
// - Zero disk persistence, zero cookies, zero redirects, zero HTTP cache.

// MARK: - Injectable HTTP Transport

public protocol CompanyWorkHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Authenticated Platform transport seam for `CompanyWorkClient` so production
/// wiring routes Platform calls directly through `NativeDomainClient` without
/// ever exposing raw OAuth bearer tokens outside `NativeDomainClient`.
public protocol CompanyWorkPlatformTransport: Sendable {
    func sendPlatform(
        url: URL,
        method: String,
        body: Data?,
        headers: [String: String]
    ) async throws -> (Data, HTTPURLResponse)
}

/// Ephemeral URLSession transport with zero disk cache, zero cookies, and strict redirect refusal.
public final class URLSessionCompanyWorkHTTPTransport: NSObject, CompanyWorkHTTPTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private let session: URLSession

    public init(timeoutInterval: TimeInterval = 30) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = timeoutInterval
        config.timeoutIntervalForResource = timeoutInterval * 2
        self.session = URLSession(configuration: config, delegate: nil, delegateQueue: nil)
        super.init()
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse else {
            throw CompanyWorkClientError.unavailable
        }
        return (data, http)
    }

    public func urlSession(_ session: URLSession,
                           task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest,
                           completionHandler: @escaping (URLRequest?) -> Void) {
        // Refuse all HTTP redirects to prevent credential/assertion leakage.
        completionHandler(nil)
    }
}

// MARK: - Client Errors

public enum CompanyWorkClientError: Error, Equatable, Sendable {
    case capabilityOff
    case headerConflict
    case platformRefusal(code: CompanyWorkPlatformRefusalCode, status: Int, minimumAcceptanceEpoch: Int64?)
    case doorRefusal(code: CompanyWorkDoorRefusalCode, status: Int, alreadyResolved: CompanyWorkAlreadyResolvedDetail?)
    case reservedKindNotEnabled(CompanyWorkActionKind)
    case actionUnsupportedOnMobile(CompanyWorkActionKind)
    case assertionExpired
    case assertionNotYetValid
    case invalidAssertionLifetime
    case invalidTicketLifetime
    case invalidReplyText
    case invalidRequest
    case invalidContractResponse(ContractViolation)
    case signerUnavailable
    case unauthorized
    case offline
    case unavailable
    case cancelled
}

// MARK: - Validated Credentials & Action Envelopes (Memory-Only)

public struct CompanyWorkValidatedReadAssertion: Equatable, Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let rawToken: String
    public let endpointURL: URL
    public let header: CompanyWorkJWTHeader
    public let claims: CompanyWorkReadAssertionClaims
    public let expiresAtDate: Date

    public init(response: CompanyWorkMintResponse,
                expectedCompanyID: NativeID,
                expectedDesignationID: NativeID,
                now: Date) throws {
        let nowSeconds = Int64(floor(now.timeIntervalSince1970))
        guard response.claims.company == expectedCompanyID,
              response.claims.designation.id == expectedDesignationID else {
            throw CompanyWorkClientError.invalidContractResponse(.invariant)
        }
        let lifetime = response.claims.exp - response.claims.iat
        guard lifetime >= CompanyWorkContract.assertionLifetimeMinSeconds,
              lifetime <= CompanyWorkContract.assertionLifetimeMaxSeconds else {
            throw CompanyWorkClientError.invalidAssertionLifetime
        }
        // Strict company expiry rule (§6.1): zero clock skew past `exp`.
        guard !response.claims.isExpired(at: nowSeconds) else {
            throw CompanyWorkClientError.assertionExpired
        }
        guard !response.claims.isNotYetValid(at: nowSeconds) else {
            throw CompanyWorkClientError.assertionNotYetValid
        }
        guard let url = URL(string: response.endpoint),
              url.scheme == "https",
              let host = url.host, !host.isEmpty else {
            throw CompanyWorkClientError.invalidContractResponse(.invalidValue)
        }
        self.rawToken = response.assertion
        self.endpointURL = url
        self.header = response.header
        self.claims = response.claims
        self.expiresAtDate = Date(timeIntervalSince1970: TimeInterval(response.claims.exp))
    }

    /// Strict zero-skew expiry check before every Company Door read or mutation (§6.1).
    public func requireFresh(at now: Date) throws {
        let nowSeconds = Int64(floor(now.timeIntervalSince1970))
        if claims.isExpired(at: nowSeconds) {
            throw CompanyWorkClientError.assertionExpired
        }
        if claims.isNotYetValid(at: nowSeconds) {
            throw CompanyWorkClientError.assertionNotYetValid
        }
    }

    public var bindingContext: CompanyWorkActionBindingContext {
        CompanyWorkActionBindingContext(
            company: claims.company,
            designation: claims.designation,
            host: claims.host,
            env: claims.env,
            cgen: claims.cgen,
            inc: claims.inc
        )
    }

    public var description: String {
        "CompanyWorkValidatedReadAssertion(company=\(claims.company.rawValue), exp=\(claims.exp), redacted)"
    }
    public var debugDescription: String { description }
}

public struct CompanyWorkActionBindingContext: Equatable, Hashable, Sendable {
    public let company: NativeID
    public let designation: CompanyWorkDesignationRef
    public let host: CompanyWorkHostRef
    public let env: NativeID
    public let cgen: Int64
    public let inc: Int64

    public init(company: NativeID,
                designation: CompanyWorkDesignationRef,
                host: CompanyWorkHostRef,
                env: NativeID,
                cgen: Int64,
                inc: Int64) {
        self.company = company
        self.designation = designation
        self.host = host
        self.env = env
        self.cgen = cgen
        self.inc = inc
    }
}

public struct CompanyWorkSignedTicketEnvelope<Action: Equatable & Hashable & Sendable>: Equatable, Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let action: Action
    public let signature: String
    public let preimageDigest: String
    public let ticketResponse: CompanyWorkTicketIssueResponse

    public init(action: Action,
                signature: String,
                preimageDigest: String,
                ticketResponse: CompanyWorkTicketIssueResponse) {
        self.action = action
        self.signature = signature
        self.preimageDigest = preimageDigest
        self.ticketResponse = ticketResponse
    }

    public var description: String {
        "CompanyWorkSignedTicketEnvelope(kind=\(ticketResponse.kind.rawValue), ticketId=\(ticketResponse.ticketId.rawValue), redacted)"
    }
    public var debugDescription: String { description }
}

public enum CompanyWorkThreadsPage: Equatable, Hashable, Sendable {
    case first(CompanyWorkThreadsFirstPageResponse)
    case next(CompanyWorkThreadsNextPageResponse)

    public var view: String {
        switch self {
        case let .first(page): return page.view
        case let .next(page): return page.view
        }
    }

    public var threads: [CompanyWorkThreadRow] {
        switch self {
        case let .first(page): return page.threads
        case let .next(page): return page.threads
        }
    }

    public var nextCursor: String? {
        switch self {
        case let .first(page): return page.next
        case let .next(page): return page.next
        }
    }
}

// MARK: - Client Protocol (Injectable for Store & Tests)

public protocol CompanyWorkClientProtocol: Sendable {
    func fetchCapabilities() async throws -> CompanyWorkCapabilitiesResponse
    func fetchWorkSummary(companyID: NativeID) async throws -> CompanyWorkSummaryResponse
    func mintReadAssertion(companyID: NativeID,
                           designationID: NativeID,
                           signer: any CompanyWorkSigner,
                           nonce: String?,
                           now: Date) async throws -> CompanyWorkValidatedReadAssertion
    func issueReplyTicket(context: CompanyWorkActionBindingContext,
                          threadID: String,
                          messageID: NativeID,
                          text: String,
                          actionID: NativeID,
                          signer: any CompanyWorkSigner,
                          now: Date) async throws -> CompanyWorkSignedTicketEnvelope<CompanyWorkReplyAction>
    func issueDenyTicket(context: CompanyWorkActionBindingContext,
                         threadID: String,
                         requestID: String,
                         evidenceSha256: String?,
                         cause: CompanyWorkDenyCause?,
                         actionID: NativeID,
                         signer: any CompanyWorkSigner,
                         now: Date) async throws -> CompanyWorkSignedTicketEnvelope<CompanyWorkDenyAction>
    func fetchDoorStatus(assertion: CompanyWorkValidatedReadAssertion,
                         now: Date) async throws -> CompanyWorkDoorStatusResponse
    func fetchThreads(assertion: CompanyWorkValidatedReadAssertion,
                      group: CompanyWorkThreadGroup,
                      cursor: String?,
                      now: Date) async throws -> CompanyWorkThreadsPage
    func fetchThreadDetail(assertion: CompanyWorkValidatedReadAssertion,
                           threadID: String,
                           olderCursor: String?,
                           now: Date) async throws -> CompanyWorkThreadDetailResponse
    func submitReply(assertion: CompanyWorkValidatedReadAssertion,
                     ticketEnvelope: CompanyWorkSignedTicketEnvelope<CompanyWorkReplyAction>,
                     text: String,
                     now: Date) async throws -> CompanyWorkDoorReplyResponse
    func submitDeny(assertion: CompanyWorkValidatedReadAssertion,
                    ticketEnvelope: CompanyWorkSignedTicketEnvelope<CompanyWorkDenyAction>,
                    now: Date) async throws -> CompanyWorkDoorDenyResponse
}

// MARK: - Concrete Transport Client

public final class CompanyWorkClient: CompanyWorkClientProtocol, Sendable {
    public static let defaultPlatformOrigin = URL(string: "https://api.atumplatform.com")!

    private let platformOrigin: URL
    private let transport: any CompanyWorkHTTPTransport
    private let bearerProvider: (@Sendable () async throws -> String)?
    private let platformTransport: (any CompanyWorkPlatformTransport)?

    public init(platformOrigin: URL = CompanyWorkClient.defaultPlatformOrigin,
                transport: any CompanyWorkHTTPTransport = URLSessionCompanyWorkHTTPTransport(),
                bearerProvider: @escaping @Sendable () async throws -> String) {
        self.platformOrigin = platformOrigin
        self.transport = transport
        self.bearerProvider = bearerProvider
        self.platformTransport = nil
    }

    /// Production initializer backed by `NativeDomainClient` for Platform routes
    /// (exact bearer custody + single-flight 401 refresh + fixed-route allowlist)
    /// and a dedicated ephemeral `doorTransport` for Company Door calls (which
    /// NEVER carry Platform OAuth bearer tokens).
    public init(domainClient: NativeDomainClient,
                doorTransport: any CompanyWorkHTTPTransport = URLSessionCompanyWorkHTTPTransport(),
                isOffline: @escaping @MainActor @Sendable () -> Bool = { false },
                isCurrent: @escaping NativeDispatchGate = { true }) {
        self.platformOrigin = CompanyWorkClient.defaultPlatformOrigin
        self.transport = doorTransport
        self.bearerProvider = nil
        self.platformTransport = NativeDomainCompanyWorkPlatformTransport(
            domainClient: domainClient,
            isOffline: isOffline,
            isCurrent: isCurrent
        )
    }

    // MARK: Platform Routes (`atum.mobile-native-api/1.7`)

    /// `GET /api/matrix/v1/company-capabilities` with `Atum-Company-Work: 1`.
    /// Strictly separate from `v1.0.12` capability calls and NEVER sends `Atum-Company-Invites`.
    public func fetchCapabilities() async throws -> CompanyWorkCapabilitiesResponse {
        let url = platformOrigin.appendingPathComponent("api/matrix/v1/company-capabilities")
        let (data, http) = try await sendPlatformRequest(
            url: url,
            method: "GET",
            body: nil,
            headers: [CompanyWorkContract.capabilityHeaderName: CompanyWorkContract.capabilityHeaderValue]
        )
        if http.statusCode == 400 {
            throw CompanyWorkClientError.headerConflict
        }
        try checkPlatformHTTPStatus(http.statusCode, data: data)
        do {
            return try CompanyWorkCapabilitiesResponse.decode(data)
        } catch let violation as ContractViolation {
            throw CompanyWorkClientError.invalidContractResponse(violation)
        } catch {
            throw CompanyWorkClientError.invalidContractResponse(.invalidValue)
        }
    }

    /// `GET /api/matrix/v1/companies/{companyId}/work`.
    public func fetchWorkSummary(companyID: NativeID) async throws -> CompanyWorkSummaryResponse {
        let url = platformOrigin.appendingPathComponent("api/matrix/v1/companies/\(companyID.rawValue)/work")
        let (data, http) = try await sendPlatformRequest(
            url: url,
            method: "GET",
            body: nil,
            headers: [CompanyWorkContract.contractHeaderName: CompanyWorkContract.contractHeaderValue]
        )
        try checkPlatformHTTPStatus(http.statusCode, data: data)
        do {
            let summary = try CompanyWorkSummaryResponse.decode(data)
            guard summary.companyId == companyID else {
                throw CompanyWorkClientError.invalidContractResponse(.invariant)
            }
            return summary
        } catch let err as CompanyWorkClientError {
            throw err
        } catch let violation as ContractViolation {
            throw CompanyWorkClientError.invalidContractResponse(violation)
        } catch {
            throw CompanyWorkClientError.invalidContractResponse(.invalidValue)
        }
    }

    /// `POST /api/matrix/v1/companies/{companyId}/work/assertion`.
    public func mintReadAssertion(companyID: NativeID,
                                  designationID: NativeID,
                                  signer: any CompanyWorkSigner,
                                  nonce: String? = nil,
                                  now: Date = Date()) async throws -> CompanyWorkValidatedReadAssertion {
        let identity: CompanyWorkClientIdentity
        do {
            identity = try await signer.clientIdentity()
        } catch is CancellationError {
            throw CompanyWorkClientError.cancelled
        } catch {
            throw CompanyWorkClientError.signerUnavailable
        }

        let resolvedNonce = nonce ?? Self.randomNonce()
        let iat = Int64(floor(now.timeIntervalSince1970))
        let mintBody: CompanyWorkMintBody
        let preimage: CompanyWorkCanonicalEnvelope
        do {
            let clientRef = try CompanyWorkMintClientRef(id: identity.deviceID, epoch: identity.enrollmentEpoch)
            mintBody = try CompanyWorkMintBody(
                company: companyID,
                designation: designationID,
                client: clientRef,
                iat: iat,
                nonce: resolvedNonce
            )
            preimage = try CompanyWorkCanonicalAction.mintRequestPreimage(mintBody)
        } catch {
            throw CompanyWorkClientError.invalidRequest
        }

        let signature: String
        do {
            signature = try await signer.signIdentity(preimage: preimage.bytes, reason: "Read company work session")
        } catch is CancellationError {
            throw CompanyWorkClientError.cancelled
        } catch {
            throw CompanyWorkClientError.signerUnavailable
        }

        let payloadData: Data
        do {
            let requestPayload = try CompanyWorkMintRequest(body: mintBody, sig: signature)
            payloadData = try Self.encodeJSON(requestPayload)
        } catch {
            throw CompanyWorkClientError.invalidRequest
        }

        let url = platformOrigin.appendingPathComponent("api/matrix/v1/companies/\(companyID.rawValue)/work/assertion")
        let (data, http) = try await sendPlatformRequest(
            url: url,
            method: "POST",
            body: payloadData,
            headers: [CompanyWorkContract.contractHeaderName: CompanyWorkContract.contractHeaderValue]
        )
        try checkPlatformHTTPStatus(http.statusCode, data: data)

        let decoded: CompanyWorkMintResponse
        do {
            decoded = try CompanyWorkMintResponse.decode(data)
        } catch let violation as ContractViolation {
            throw CompanyWorkClientError.invalidContractResponse(violation)
        } catch {
            throw CompanyWorkClientError.invalidContractResponse(.invalidValue)
        }

        guard decoded.claims.client.kind == .ios,
              decoded.claims.client.id == identity.deviceID,
              decoded.claims.client.epoch == identity.enrollmentEpoch,
              decoded.claims.client.jkt == identity.identityKeyID else {
            throw CompanyWorkClientError.invalidContractResponse(.invariant)
        }
        return try CompanyWorkValidatedReadAssertion(
            response: decoded,
            expectedCompanyID: companyID,
            expectedDesignationID: designationID,
            now: now
        )
    }

    /// Guard helper explicitly refusing reserved (`AllowOnce`, `Answer`) and non-M1 (`Stop`)
    /// action kinds client-side BEFORE signing or issuing any network request.
    public func rejectUnsupportedActionKind(_ kind: CompanyWorkActionKind) throws {
        do {
            try CompanyWorkCanonicalAction.requireMobileM1Enabled(kind)
        } catch let CompanyWorkCanonicalError.reservedKindNotEnabled(reserved) {
            throw CompanyWorkClientError.reservedKindNotEnabled(reserved)
        } catch let CompanyWorkCanonicalError.actionUnsupportedOnMobile(unsupported) {
            throw CompanyWorkClientError.actionUnsupportedOnMobile(unsupported)
        }
    }

    /// `POST /api/matrix/v1/companies/{companyId}/work/tickets` (`Reply` ONLY).
    public func issueReplyTicket(context: CompanyWorkActionBindingContext,
                                 threadID: String,
                                 messageID: NativeID,
                                 text: String,
                                 actionID: NativeID,
                                 signer: any CompanyWorkSigner,
                                 now: Date = Date()) async throws -> CompanyWorkSignedTicketEnvelope<CompanyWorkReplyAction> {
        try rejectUnsupportedActionKind(.reply)

        let textDigest: String
        do {
            textDigest = try CompanyWorkCanonicalAction.replyTextDigest(text)
        } catch {
            throw CompanyWorkClientError.invalidReplyText
        }

        let identity: CompanyWorkClientIdentity
        do {
            identity = try await signer.clientIdentity()
        } catch is CancellationError {
            throw CompanyWorkClientError.cancelled
        } catch {
            throw CompanyWorkClientError.signerUnavailable
        }

        let iat = Int64(floor(now.timeIntervalSince1970))
        let exp = iat + CompanyWorkContract.ticketLifetimeSeconds

        let action: CompanyWorkReplyAction
        let preimage: CompanyWorkCanonicalEnvelope
        do {
            let clientRef = try CompanyWorkActionClientRef(
                id: identity.deviceID,
                epoch: identity.enrollmentEpoch,
                keyPurpose: .identity,
                jkt: identity.identityKeyID
            )
            action = try CompanyWorkReplyAction(
                actionId: actionID,
                company: context.company,
                designation: context.designation,
                host: context.host,
                env: context.env,
                cgen: context.cgen,
                inc: context.inc,
                client: clientRef,
                thread: threadID,
                messageId: messageID,
                textSha256: textDigest,
                iat: iat,
                exp: exp
            )
            preimage = try CompanyWorkCanonicalAction.replyPreimage(action)
        } catch {
            throw CompanyWorkClientError.invalidRequest
        }

        let signature: String
        do {
            signature = try await signer.signIdentity(preimage: preimage.bytes, reason: "Send company work reply")
        } catch is CancellationError {
            throw CompanyWorkClientError.cancelled
        } catch {
            throw CompanyWorkClientError.signerUnavailable
        }

        let bodyData: Data
        do {
            let req = CompanyWorkTicketIssueRequest.reply(action: action, sig: signature)
            bodyData = try Self.encodeJSON(req)
        } catch {
            throw CompanyWorkClientError.invalidRequest
        }

        let ticketResponse = try await sendTicketIssueRequest(
            companyID: context.company,
            bodyData: bodyData,
            expectedKind: .reply,
            expectedActionID: actionID,
            expectedDigest: preimage.sha256Hex
        )

        return CompanyWorkSignedTicketEnvelope(
            action: action,
            signature: signature,
            preimageDigest: preimage.sha256Hex,
            ticketResponse: ticketResponse
        )
    }

    /// `POST /api/matrix/v1/companies/{companyId}/work/tickets` (`Deny` ONLY).
    public func issueDenyTicket(context: CompanyWorkActionBindingContext,
                                threadID: String,
                                requestID: String,
                                evidenceSha256: String? = nil,
                                cause: CompanyWorkDenyCause? = .user,
                                actionID: NativeID,
                                signer: any CompanyWorkSigner,
                                now: Date = Date()) async throws -> CompanyWorkSignedTicketEnvelope<CompanyWorkDenyAction> {
        try rejectUnsupportedActionKind(.deny)

        let identity: CompanyWorkClientIdentity
        do {
            identity = try await signer.clientIdentity()
        } catch is CancellationError {
            throw CompanyWorkClientError.cancelled
        } catch {
            throw CompanyWorkClientError.signerUnavailable
        }

        let iat = Int64(floor(now.timeIntervalSince1970))
        let exp = iat + CompanyWorkContract.ticketLifetimeSeconds

        let action: CompanyWorkDenyAction
        let preimage: CompanyWorkCanonicalEnvelope
        do {
            let clientRef = try CompanyWorkActionClientRef(
                id: identity.deviceID,
                epoch: identity.enrollmentEpoch,
                keyPurpose: .identity,
                jkt: identity.identityKeyID
            )
            action = try CompanyWorkDenyAction(
                actionId: actionID,
                company: context.company,
                designation: context.designation,
                host: context.host,
                env: context.env,
                cgen: context.cgen,
                inc: context.inc,
                client: clientRef,
                thread: threadID,
                request: requestID,
                evidenceSha256: evidenceSha256,
                cause: cause,
                iat: iat,
                exp: exp
            )
            preimage = try CompanyWorkCanonicalAction.denyPreimage(action)
        } catch {
            throw CompanyWorkClientError.invalidRequest
        }

        let signature: String
        do {
            signature = try await signer.signIdentity(preimage: preimage.bytes, reason: "Deny company work request")
        } catch is CancellationError {
            throw CompanyWorkClientError.cancelled
        } catch {
            throw CompanyWorkClientError.signerUnavailable
        }

        let bodyData: Data
        do {
            let req = CompanyWorkTicketIssueRequest.deny(action: action, sig: signature)
            bodyData = try Self.encodeJSON(req)
        } catch {
            throw CompanyWorkClientError.invalidRequest
        }

        let ticketResponse = try await sendTicketIssueRequest(
            companyID: context.company,
            bodyData: bodyData,
            expectedKind: .deny,
            expectedActionID: actionID,
            expectedDigest: preimage.sha256Hex
        )

        return CompanyWorkSignedTicketEnvelope(
            action: action,
            signature: signature,
            preimageDigest: preimage.sha256Hex,
            ticketResponse: ticketResponse
        )
    }

    // MARK: Company Door Routes (`/atum/company/v1/*`, NO Diff, NO Stop, NO Management)

    public func fetchDoorStatus(assertion: CompanyWorkValidatedReadAssertion,
                                now: Date = Date()) async throws -> CompanyWorkDoorStatusResponse {
        try assertion.requireFresh(at: now)
        let url = assertion.endpointURL.appendingPathComponent("atum/company/v1/status")
        let (data, http) = try await sendDoorRequest(url: url, method: "GET", body: nil, assertion: assertion)
        try checkDoorHTTPStatus(http.statusCode, data: data)
        do {
            let status = try CompanyWorkDoorStatusResponse.decode(data)
            guard status.company == assertion.claims.company,
                  status.designation.id == assertion.claims.designation.id else {
                throw CompanyWorkClientError.invalidContractResponse(.invariant)
            }
            return status
        } catch let err as CompanyWorkClientError {
            throw err
        } catch let violation as ContractViolation {
            throw CompanyWorkClientError.invalidContractResponse(violation)
        } catch {
            throw CompanyWorkClientError.invalidContractResponse(.invalidValue)
        }
    }

    /// `GET <endpoint>/atum/company/v1/threads?group=<group>[&cursor=<cursor>]`.
    /// Never sends `ifView`; first page always returns fresh counts and retires older cursors.
    public func fetchThreads(assertion: CompanyWorkValidatedReadAssertion,
                             group: CompanyWorkThreadGroup,
                             cursor: String? = nil,
                             now: Date = Date()) async throws -> CompanyWorkThreadsPage {
        try assertion.requireFresh(at: now)
        var components = URLComponents(
            url: assertion.endpointURL.appendingPathComponent("atum/company/v1/threads"),
            resolvingAgainstBaseURL: false
        )
        var items = [URLQueryItem(name: "group", value: group.rawValue)]
        if let cursor {
            guard (try? CompanyWorkWire.checkedCursorToken(cursor)) != nil else {
                throw CompanyWorkClientError.invalidRequest
            }
            items.append(URLQueryItem(name: "cursor", value: cursor))
        }
        components?.queryItems = items
        guard let url = components?.url else { throw CompanyWorkClientError.invalidRequest }

        let (data, http) = try await sendDoorRequest(url: url, method: "GET", body: nil, assertion: assertion)
        try checkDoorHTTPStatus(http.statusCode, data: data)
        do {
            if cursor == nil {
                return .first(try CompanyWorkThreadsFirstPageResponse.decode(data))
            }
            return .next(try CompanyWorkThreadsNextPageResponse.decode(data))
        } catch let violation as ContractViolation {
            throw CompanyWorkClientError.invalidContractResponse(violation)
        } catch {
            throw CompanyWorkClientError.invalidContractResponse(.invalidValue)
        }
    }

    /// `GET <endpoint>/atum/company/v1/threads/{threadId}[?older=<cursor>]`.
    public func fetchThreadDetail(assertion: CompanyWorkValidatedReadAssertion,
                                  threadID: String,
                                  olderCursor: String? = nil,
                                  now: Date = Date()) async throws -> CompanyWorkThreadDetailResponse {
        try assertion.requireFresh(at: now)
        guard (try? CompanyWorkWire.checkedOpaqueID(threadID)) != nil else {
            throw CompanyWorkClientError.invalidRequest
        }
        let base = assertion.endpointURL
            .appendingPathComponent("atum/company/v1/threads")
            .appendingPathComponent(threadID)
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        if let olderCursor {
            guard (try? CompanyWorkWire.checkedCursorToken(olderCursor)) != nil else {
                throw CompanyWorkClientError.invalidRequest
            }
            components?.queryItems = [URLQueryItem(name: "older", value: olderCursor)]
        }
        guard let url = components?.url else { throw CompanyWorkClientError.invalidRequest }

        let (data, http) = try await sendDoorRequest(url: url, method: "GET", body: nil, assertion: assertion)
        try checkDoorHTTPStatus(http.statusCode, data: data)
        do {
            let detail = try CompanyWorkThreadDetailResponse.decode(data)
            guard detail.row.id == threadID, detail.companyBinding.designation == assertion.claims.designation.id else {
                throw CompanyWorkClientError.invalidContractResponse(.invariant)
            }
            return detail
        } catch let err as CompanyWorkClientError {
            throw err
        } catch let violation as ContractViolation {
            throw CompanyWorkClientError.invalidContractResponse(violation)
        } catch {
            throw CompanyWorkClientError.invalidContractResponse(.invalidValue)
        }
    }

    /// `POST <endpoint>/atum/company/v1/threads/{threadId}/reply`.
    public func submitReply(assertion: CompanyWorkValidatedReadAssertion,
                            ticketEnvelope: CompanyWorkSignedTicketEnvelope<CompanyWorkReplyAction>,
                            text: String,
                            now: Date = Date()) async throws -> CompanyWorkDoorReplyResponse {
        try assertion.requireFresh(at: now)
        let ticket = ticketEnvelope.ticketResponse
        guard ticket.kind == .reply,
              ticket.actionId == ticketEnvelope.action.actionId,
              try CompanyWorkCanonicalAction.replyPreimage(ticketEnvelope.action).sha256Hex == ticket.digest else {
            throw CompanyWorkClientError.invalidRequest
        }
        try validateDoorTicket(ticket, assertion: assertion, now: now)
        let payloadData: Data
        do {
            let req = try CompanyWorkDoorReplyRequest(
                ticket: ticketEnvelope.ticketResponse.ticket,
                action: ticketEnvelope.action,
                sig: ticketEnvelope.signature,
                text: text
            )
            payloadData = try Self.encodeJSON(req)
        } catch {
            throw CompanyWorkClientError.invalidReplyText
        }

        let url = assertion.endpointURL
            .appendingPathComponent("atum/company/v1/threads")
            .appendingPathComponent(ticketEnvelope.action.thread)
            .appendingPathComponent("reply")

        let (data, http) = try await sendDoorRequest(url: url, method: "POST", body: payloadData, assertion: assertion)
        try checkDoorHTTPStatus(http.statusCode, data: data)
        do {
            return try CompanyWorkDoorReplyResponse.decode(data)
        } catch let violation as ContractViolation {
            throw CompanyWorkClientError.invalidContractResponse(violation)
        } catch {
            throw CompanyWorkClientError.invalidContractResponse(.invalidValue)
        }
    }

    /// `POST <endpoint>/atum/company/v1/threads/{threadId}/requests/{requestId}/deny`.
    public func submitDeny(assertion: CompanyWorkValidatedReadAssertion,
                           ticketEnvelope: CompanyWorkSignedTicketEnvelope<CompanyWorkDenyAction>,
                           now: Date = Date()) async throws -> CompanyWorkDoorDenyResponse {
        try assertion.requireFresh(at: now)
        let ticket = ticketEnvelope.ticketResponse
        guard ticket.kind == .deny,
              ticket.actionId == ticketEnvelope.action.actionId,
              try CompanyWorkCanonicalAction.denyPreimage(ticketEnvelope.action).sha256Hex == ticket.digest else {
            throw CompanyWorkClientError.invalidRequest
        }
        try validateDoorTicket(ticket, assertion: assertion, now: now)
        let payloadData: Data
        do {
            let req = try CompanyWorkDoorDenyRequest(
                ticket: ticketEnvelope.ticketResponse.ticket,
                action: ticketEnvelope.action,
                sig: ticketEnvelope.signature
            )
            payloadData = try Self.encodeJSON(req)
        } catch {
            throw CompanyWorkClientError.invalidRequest
        }

        let url = assertion.endpointURL
            .appendingPathComponent("atum/company/v1/threads")
            .appendingPathComponent(ticketEnvelope.action.thread)
            .appendingPathComponent("requests")
            .appendingPathComponent(ticketEnvelope.action.request)
            .appendingPathComponent("deny")

        let (data, http) = try await sendDoorRequest(url: url, method: "POST", body: payloadData, assertion: assertion)
        try checkDoorHTTPStatus(http.statusCode, data: data)
        do {
            return try CompanyWorkDoorDenyResponse.decode(data)
        } catch let violation as ContractViolation {
            throw CompanyWorkClientError.invalidContractResponse(violation)
        } catch {
            throw CompanyWorkClientError.invalidContractResponse(.invalidValue)
        }
    }

    // MARK: Private Transport Helpers

    // Check the destination before disclosing a ticket or reply text. The door
    // independently verifies the signatures and redeems the ticket online.
    private func validateDoorTicket(_ ticket: CompanyWorkTicketIssueResponse,
                                    assertion: CompanyWorkValidatedReadAssertion, now: Date) throws {
        let read = assertion.claims
        let action = ticket.claims
        guard ticket.endpoint == assertion.endpointURL.absoluteString,
              action.company == read.company, action.designation == read.designation,
              action.host == read.host, action.env == read.env, action.inc == read.inc,
              action.cgen == read.cgen, action.client == read.client, action.sub == read.sub,
              read.authority.canReplyOrDeny, now.timeIntervalSince1970 < Double(action.exp) else {
            throw CompanyWorkClientError.invalidRequest
        }
    }

    private func sendTicketIssueRequest(companyID: NativeID,
                                        bodyData: Data,
                                        expectedKind: CompanyWorkActionKind,
                                        expectedActionID: NativeID,
                                        expectedDigest: String) async throws -> CompanyWorkTicketIssueResponse {
        let url = platformOrigin.appendingPathComponent("api/matrix/v1/companies/\(companyID.rawValue)/work/tickets")
        let (data, http) = try await sendPlatformRequest(
            url: url,
            method: "POST",
            body: bodyData,
            headers: [CompanyWorkContract.contractHeaderName: CompanyWorkContract.contractHeaderValue]
        )
        try checkPlatformHTTPStatus(http.statusCode, data: data)
        do {
            let response = try CompanyWorkTicketIssueResponse.decode(data)
            guard response.kind == expectedKind,
                  response.actionId == expectedActionID,
                  response.digest == expectedDigest,
                  response.claims.exp == response.claims.iat + CompanyWorkContract.ticketLifetimeSeconds else {
                throw CompanyWorkClientError.invalidContractResponse(.invariant)
            }
            return response
        } catch let err as CompanyWorkClientError {
            throw err
        } catch let violation as ContractViolation {
            throw CompanyWorkClientError.invalidContractResponse(violation)
        } catch {
            throw CompanyWorkClientError.invalidContractResponse(.invalidValue)
        }
    }

    private func sendPlatformRequest(url: URL,
                                     method: String,
                                     body: Data?,
                                     headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
        if let platformTransport {
            return try await platformTransport.sendPlatform(
                url: url,
                method: method,
                body: body,
                headers: headers
            )
        }
        guard let bearerProvider else {
            throw CompanyWorkClientError.unauthorized
        }
        let token: String
        do {
            token = try await bearerProvider()
        } catch is CancellationError {
            throw CompanyWorkClientError.cancelled
        } catch {
            throw CompanyWorkClientError.unauthorized
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return try await execute(request)
    }

    private func sendDoorRequest(url: URL,
                                 method: String,
                                 body: Data?,
                                 assertion: CompanyWorkValidatedReadAssertion) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        // Company Door NEVER receives the Platform OAuth bearer token (§15.5 L-11).
        request.setValue("\(CompanyWorkContract.authScheme) \(assertion.rawToken)", forHTTPHeaderField: "Authorization")
        request.setValue(CompanyWorkContract.contractHeaderValue, forHTTPHeaderField: CompanyWorkContract.contractHeaderName)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return try await execute(request)
    }

    private func execute(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            try Task.checkCancellation()
            let (data, http) = try await transport.send(request)
            guard data.count <= CompanyWorkContract.maximumResponseBytes else {
                throw CompanyWorkClientError.invalidContractResponse(.invalidValue)
            }
            return (data, http)
        } catch let err as CompanyWorkClientError {
            throw err
        } catch is CancellationError {
            throw CompanyWorkClientError.cancelled
        } catch let urlError as URLError {
            switch urlError.code {
            case .cancelled:
                throw CompanyWorkClientError.cancelled
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
                 .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
                throw CompanyWorkClientError.offline
            default:
                throw CompanyWorkClientError.unavailable
            }
        } catch {
            throw CompanyWorkClientError.unavailable
        }
    }

    private func checkPlatformHTTPStatus(_ status: Int, data: Data) throws {
        if (200..<300).contains(status) { return }
        if status == 401 {
            if let parsed = try? CompanyWorkPlatformErrorResponse.decode(data) {
                throw CompanyWorkClientError.platformRefusal(
                    code: parsed.error,
                    status: status,
                    minimumAcceptanceEpoch: parsed.details?.minimumAcceptanceEpoch
                )
            }
            throw CompanyWorkClientError.unauthorized
        }
        if let parsed = try? CompanyWorkPlatformErrorResponse.decode(data) {
            if parsed.error == .capabilityOff {
                throw CompanyWorkClientError.capabilityOff
            }
            throw CompanyWorkClientError.platformRefusal(
                code: parsed.error,
                status: status,
                minimumAcceptanceEpoch: parsed.details?.minimumAcceptanceEpoch
            )
        }
        throw CompanyWorkClientError.unavailable
    }

    private func checkDoorHTTPStatus(_ status: Int, data: Data) throws {
        if (200..<300).contains(status) { return }
        if let parsed = try? CompanyWorkDoorErrorResponse.decode(data) {
            throw CompanyWorkClientError.doorRefusal(
                code: parsed.error,
                status: status,
                alreadyResolved: parsed.alreadyResolved
            )
        }
        if status == 401 {
            throw CompanyWorkClientError.unauthorized
        }
        throw CompanyWorkClientError.unavailable
    }

    private static func encodeJSON<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    private static func randomNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 18)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: 0...255)
        }
        return Data(bytes).phoneBase64URL
    }
}

private final class NativeDomainCompanyWorkPlatformTransport: CompanyWorkPlatformTransport, @unchecked Sendable {
    private let domainClient: NativeDomainClient
    private let isOffline: @MainActor @Sendable () -> Bool
    private let isCurrent: NativeDispatchGate

    init(domainClient: NativeDomainClient,
         isOffline: @escaping @MainActor @Sendable () -> Bool,
         isCurrent: @escaping NativeDispatchGate) {
        self.domainClient = domainClient
        self.isOffline = isOffline
        self.isCurrent = isCurrent
    }

    func sendPlatform(
        url: URL,
        method: String,
        body: Data?,
        headers: [String: String]
    ) async throws -> (Data, HTTPURLResponse) {
        do {
            let response = try await domainClient.companyWorkPlatformHTTP(
                url: url,
                method: method,
                body: body,
                extraHeaders: headers,
                isCurrent: isCurrent
            )
            guard let http = HTTPURLResponse(
                url: url,
                statusCode: response.status,
                httpVersion: "HTTP/1.1",
                headerFields: response.headers
            ) else {
                throw CompanyWorkClientError.unavailable
            }
            return (response.body, http)
        } catch let error as CompanyWorkClientError {
            throw error
        } catch is CancellationError {
            throw CompanyWorkClientError.cancelled
        } catch is NativeDispatchBlocked {
            throw CompanyWorkClientError.cancelled
        } catch let failure as NativeDomainClientFailure {
            switch failure {
            case .cancelled:
                throw CompanyWorkClientError.cancelled
            case .authenticationRefused:
                throw CompanyWorkClientError.unauthorized
            case .invalidRequest:
                throw CompanyWorkClientError.invalidRequest
            case .invalidResponse, .responseTooLarge:
                throw CompanyWorkClientError.invalidContractResponse(.invalidValue)
            case .transportUnavailable:
                if await MainActor.run(body: isOffline) {
                    throw CompanyWorkClientError.offline
                }
                throw CompanyWorkClientError.unavailable
            case .redirectRefused, .http, .assistantName:
                throw CompanyWorkClientError.unavailable
            }
        } catch {
            throw CompanyWorkClientError.unavailable
        }
    }
}

/// Fail-closed live client bridge for `CompanyWorkStore` so a single stable
/// `CompanyWorkStore` instance follows `LiveAppModel`'s active signed-in
/// `NativeDomainClient` and rejects all calls when signed out or fenced.
public final class CompanyWorkScopedClient: CompanyWorkClientProtocol, @unchecked Sendable {
    public typealias ClientProvider = @MainActor @Sendable () -> (any CompanyWorkClientProtocol)?

    @MainActor public var provider: ClientProvider

    public init(provider: @escaping ClientProvider = { nil }) {
        self.provider = provider
    }

    private func resolveClient(whenUnbound error: CompanyWorkClientError = .unauthorized) async throws -> any CompanyWorkClientProtocol {
        try Task.checkCancellation()
        guard let client = await MainActor.run(body: { self.provider() }) else {
            throw error
        }
        try Task.checkCancellation()
        return client
    }

    public func fetchCapabilities() async throws -> CompanyWorkCapabilitiesResponse {
        try await resolveClient(whenUnbound: .capabilityOff).fetchCapabilities()
    }

    public func fetchWorkSummary(companyID: NativeID) async throws -> CompanyWorkSummaryResponse {
        try await resolveClient().fetchWorkSummary(companyID: companyID)
    }

    public func mintReadAssertion(companyID: NativeID,
                                  designationID: NativeID,
                                  signer: any CompanyWorkSigner,
                                  nonce: String?,
                                  now: Date) async throws -> CompanyWorkValidatedReadAssertion {
        try await resolveClient().mintReadAssertion(
            companyID: companyID,
            designationID: designationID,
            signer: signer,
            nonce: nonce,
            now: now
        )
    }

    public func issueReplyTicket(context: CompanyWorkActionBindingContext,
                                 threadID: String,
                                 messageID: NativeID,
                                 text: String,
                                 actionID: NativeID,
                                 signer: any CompanyWorkSigner,
                                 now: Date) async throws -> CompanyWorkSignedTicketEnvelope<CompanyWorkReplyAction> {
        try await resolveClient().issueReplyTicket(
            context: context,
            threadID: threadID,
            messageID: messageID,
            text: text,
            actionID: actionID,
            signer: signer,
            now: now
        )
    }

    public func issueDenyTicket(context: CompanyWorkActionBindingContext,
                                threadID: String,
                                requestID: String,
                                evidenceSha256: String?,
                                cause: CompanyWorkDenyCause?,
                                actionID: NativeID,
                                signer: any CompanyWorkSigner,
                                now: Date) async throws -> CompanyWorkSignedTicketEnvelope<CompanyWorkDenyAction> {
        try await resolveClient().issueDenyTicket(
            context: context,
            threadID: threadID,
            requestID: requestID,
            evidenceSha256: evidenceSha256,
            cause: cause,
            actionID: actionID,
            signer: signer,
            now: now
        )
    }

    public func fetchDoorStatus(assertion: CompanyWorkValidatedReadAssertion,
                                now: Date) async throws -> CompanyWorkDoorStatusResponse {
        try await resolveClient().fetchDoorStatus(assertion: assertion, now: now)
    }

    public func fetchThreads(assertion: CompanyWorkValidatedReadAssertion,
                             group: CompanyWorkThreadGroup,
                             cursor: String?,
                             now: Date) async throws -> CompanyWorkThreadsPage {
        try await resolveClient().fetchThreads(
            assertion: assertion,
            group: group,
            cursor: cursor,
            now: now
        )
    }

    public func fetchThreadDetail(assertion: CompanyWorkValidatedReadAssertion,
                                  threadID: String,
                                  olderCursor: String?,
                                  now: Date) async throws -> CompanyWorkThreadDetailResponse {
        try await resolveClient().fetchThreadDetail(
            assertion: assertion,
            threadID: threadID,
            olderCursor: olderCursor,
            now: now
        )
    }

    public func submitReply(assertion: CompanyWorkValidatedReadAssertion,
                            ticketEnvelope: CompanyWorkSignedTicketEnvelope<CompanyWorkReplyAction>,
                            text: String,
                            now: Date) async throws -> CompanyWorkDoorReplyResponse {
        try await resolveClient().submitReply(
            assertion: assertion,
            ticketEnvelope: ticketEnvelope,
            text: text,
            now: now
        )
    }

    public func submitDeny(assertion: CompanyWorkValidatedReadAssertion,
                           ticketEnvelope: CompanyWorkSignedTicketEnvelope<CompanyWorkDenyAction>,
                           now: Date) async throws -> CompanyWorkDoorDenyResponse {
        try await resolveClient().submitDeny(
            assertion: assertion,
            ticketEnvelope: ticketEnvelope,
            now: now
        )
    }
}
