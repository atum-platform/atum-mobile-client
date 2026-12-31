import Foundation
@testable import AtumNativeAPI

// MARK: - Async Coordination

final class DelayedOutcome<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var startedWaiter: CheckedContinuation<Void, Never>?
    private var resultWaiter: CheckedContinuation<Result<T, any Error>, Never>?
    private var bufferedResult: Result<T, any Error>?

    func waitUntilStarted() async {
        await withCheckedContinuation { continuation in
            let alreadyStarted: Bool = lock.withLock {
                if started { return true }
                startedWaiter = continuation
                return false
            }
            if alreadyStarted { continuation.resume() }
        }
    }

    func waitForResult() async throws -> T {
        let result: Result<T, any Error> = await withCheckedContinuation { continuation in
            let immediate: (CheckedContinuation<Void, Never>?, Result<T, any Error>?) = lock.withLock {
                started = true
                let sw = startedWaiter
                startedWaiter = nil
                if let buffered = bufferedResult { bufferedResult = nil; return (sw, buffered) }
                resultWaiter = continuation
                return (sw, nil)
            }
            immediate.0?.resume()
            if let buffered = immediate.1 { continuation.resume(with: .success(buffered)) }
        }
        return try result.get()
    }

    func resume(with result: Result<T, any Error>) {
        let waiter: CheckedContinuation<Result<T, any Error>, Never>? = lock.withLock {
            if let w = resultWaiter { resultWaiter = nil; return w }
            bufferedResult = result
            return nil
        }
        waiter?.resume(with: .success(result))
    }
}

// MARK: - Chat Memory

@MainActor
final class StubChatMemoryClient: ChatMemoryClientProtocol {
    var listRoomsCallCount = 0
    var fetchRoomCalls: [String] = []
    var setRoomMemoryCalls: [ChatMemorySetRequest] = []

    var fetchCount: Int { fetchRoomCalls.count }
    var setCount: Int { setRoomMemoryCalls.count }
    var lastSetRequest: ChatMemorySetRequest? { setRoomMemoryCalls.last }

    var nextListRooms: (@MainActor () async throws -> ChatMemoryListResponse)?
    var nextFetchRoom: (@MainActor (String) async throws -> ChatMemoryRoom)?
    var nextFetchRoomWithGate: (@MainActor (String, @escaping NativeDispatchGate) async throws -> ChatMemoryRoom)?
    var nextSetRoomMemory: (@MainActor (ChatMemorySetRequest) async throws -> ChatMemoryRoom)?

    var fetch: ChatMemoryRoom?
    var set: (@MainActor (ChatMemorySetRequest) async throws -> ChatMemoryRoom)?
    var listResult: Result<ChatMemoryListResponse, ChatMemoryFailure>?
    var fetchResult: Result<ChatMemoryRoom, ChatMemoryFailure>?
    var setResult: Result<ChatMemoryRoom, ChatMemoryFailure>?

    var suspendNextFetch = false
    var suspendNextSet = false
    private var fetchContinuation: CheckedContinuation<ChatMemoryRoom, any Error>?
    private var setContinuation: CheckedContinuation<ChatMemoryRoom, any Error>?

    func listRooms(isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryListResponse {
        listRoomsCallCount += 1
        guard isCurrent() else { throw ChatMemoryFailure.cancelled }
        if let nextListRooms { return try await nextListRooms() }
        if let listResult { return try listResult.get() }
        throw ChatMemoryFailure.unknown
    }

    func fetchRoom(roomID: String, isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryRoom {
        fetchRoomCalls.append(roomID)
        guard isCurrent() else { throw ChatMemoryFailure.cancelled }
        if suspendNextFetch {
            suspendNextFetch = false
            return try await withCheckedThrowingContinuation { fetchContinuation = $0 }
        }
        if let nextFetchRoomWithGate {
            let handler = nextFetchRoomWithGate
            self.nextFetchRoomWithGate = nil
            return try await handler(roomID, isCurrent)
        }
        if let nextFetchRoom { return try await nextFetchRoom(roomID) }
        if let fetchResult { return try fetchResult.get() }
        if let fetch { return fetch }
        throw ChatMemoryFailure.unknown
    }

    func setRoomMemory(_ request: ChatMemorySetRequest,
                       isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryRoom {
        setRoomMemoryCalls.append(request)
        guard isCurrent() else { throw ChatMemoryFailure.cancelled }
        if suspendNextSet {
            suspendNextSet = false
            return try await withCheckedThrowingContinuation { setContinuation = $0 }
        }
        if let nextSetRoomMemory { return try await nextSetRoomMemory(request) }
        if let set { return try await set(request) }
        if let setResult { return try setResult.get() }
        throw ChatMemoryFailure.unknown
    }

    func resumeSuspendedFetch(with result: Result<ChatMemoryRoom, ChatMemoryFailure>) {
        guard let continuation = fetchContinuation else { return }
        fetchContinuation = nil
        continuation.resume(with: result)
    }

    func resumeSuspendedSet(with result: Result<ChatMemoryRoom, ChatMemoryFailure>) {
        guard let continuation = setContinuation else { return }
        setContinuation = nil
        continuation.resume(with: result)
    }
}

// MARK: - Google Connections & Proposals

@MainActor
final class StubGoogleConnectionAPI: GoogleConnectionAPI {
    var statusCalls = 0
    var lastConnectRequestID: NativeID?
    var disconnectExpectedRevisions: [Int] = []
    var lastDisconnectExpectedRevision: Int? { disconnectExpectedRevisions.last }
    var nextStatus: Result<GoogleConnectionStatus, any Error> = .success(GoogleConnectionStatus(revision: 0, state: .disconnected))
    var nextConnect: Result<GoogleConnectAuthorization, any Error>?
    var nextDisconnect: Result<GoogleDisconnectResponse, any Error>?
    var delayedStatus: DelayedOutcome<GoogleConnectionStatus>?
    var delayedConnect: DelayedOutcome<GoogleConnectAuthorization>?
    var delayedDisconnect: DelayedOutcome<GoogleDisconnectResponse>?

    var status: GoogleConnectionStatus {
        get { (try? nextStatus.get()) ?? GoogleConnectionStatus(revision: 0, state: .disconnected) }
        set { nextStatus = .success(newValue) }
    }

    func googleConnectionStatus(isCurrent: @escaping NativeDispatchGate) async throws -> GoogleConnectionStatus {
        statusCalls += 1
        if let delayed = delayedStatus { delayedStatus = nil; return try await delayed.waitForResult() }
        return try nextStatus.get()
    }

    func beginGoogleConnection(requestID: NativeID,
                               isCurrent: @escaping NativeDispatchGate) async throws -> GoogleConnectAuthorization {
        lastConnectRequestID = requestID
        if let delayed = delayedConnect { delayedConnect = nil; return try await delayed.waitForResult() }
        if let nextConnect { return try nextConnect.get() }
        return try GoogleConnectAuthorization(
            operationId: "20a315b4-c6d7-4e8f-9a0b-1c2d3e4f5a62",
            authorizeUrl: URL(string: "https://accounts.google.com/o/oauth2/v2/auth?state=s")!,
            expiresAt: 1_791_101_400_000
        )
    }

    func disconnectGoogleConnection(requestID: NativeID,
                                    expectedRevision: Int,
                                    isCurrent: @escaping NativeDispatchGate) async throws -> GoogleDisconnectResponse {
        disconnectExpectedRevisions.append(expectedRevision)
        if let delayed = delayedDisconnect { delayedDisconnect = nil; return try await delayed.waitForResult() }
        if let nextDisconnect { return try nextDisconnect.get() }
        return GoogleDisconnectResponse(state: .revoking, operationId: requestID.rawValue, revision: expectedRevision + 1)
    }
}

@MainActor
final class StubGoogleProposalsAPI: GoogleProposalsAPI {
    var nextList: Result<GoogleProposalsResponse, any Error> = .success(GoogleProposalsResponse(proposals: []))
    var delayedList: DelayedOutcome<GoogleProposalsResponse>?
    var delayedDelivery: DelayedOutcome<GoogleProposalReceipt>?
    var delayedApprove: DelayedOutcome<GoogleProposalReceipt>?
    var nextApproveError: GoogleProposalsFailure?
    var nextDeclineError: GoogleProposalsFailure?

    var deliveredCalls: [(String, String)] = []
    var approveCalls: [(String, String)] = []
    var declineCalls: [(String, String)] = []

    var list: [GoogleWriteProposal] {
        get { (try? nextList.get().proposals) ?? [] }
        set { nextList = .success(GoogleProposalsResponse(proposals: newValue)) }
    }
    var delivered: Int { deliveredCalls.count }
    var approved: Int { approveCalls.count }

    func googleProposals(isCurrent: @escaping NativeDispatchGate) async throws -> GoogleProposalsResponse {
        if let delayed = delayedList { delayedList = nil; return try await delayed.waitForResult() }
        return try nextList.get()
    }

    func markGoogleProposalDelivered(proposalId: String,
                                     digest: String,
                                     isCurrent: @escaping NativeDispatchGate) async throws -> GoogleProposalReceipt {
        deliveredCalls.append((proposalId, digest))
        if let delayed = delayedDelivery { delayedDelivery = nil; return try await delayed.waitForResult() }
        return GoogleProposalReceipt(proposalId: proposalId, digest: digest, status: .delivered)
    }

    func approveGoogleProposal(proposalId: String,
                               digest: String,
                               isCurrent: @escaping NativeDispatchGate) async throws -> GoogleProposalReceipt {
        approveCalls.append((proposalId, digest))
        if let err = nextApproveError { nextApproveError = nil; throw err }
        if let delayed = delayedApprove { delayedApprove = nil; return try await delayed.waitForResult() }
        return GoogleProposalReceipt(proposalId: proposalId, digest: digest, status: .confirmed)
    }

    func declineGoogleProposal(proposalId: String,
                               digest: String,
                               isCurrent: @escaping NativeDispatchGate) async throws -> GoogleProposalReceipt {
        declineCalls.append((proposalId, digest))
        if let err = nextDeclineError { nextDeclineError = nil; throw err }
        return GoogleProposalReceipt(proposalId: proposalId, digest: digest, status: .declined)
    }
}

// MARK: - Assistant Reachability

@MainActor
final class StubAssistantReachabilityAPI: AssistantReachabilityAPI {
    private(set) var policyReads = 0
    var policyReadHandler: ((NativeID) async throws -> AssistantAccessPolicy)?
    var policyGate: NativeDispatchGate?
    var policyUpdateHandler: ((NativeID, AssistantAccessPolicyUpdateRequest) async throws -> AssistantAccessPolicy)?
    var listBlocksHandler: ((NativeID) async throws -> AssistantContactBlocksResponse)?
    var blockContactHandler: ((NativeID, AssistantContactBlockRequest) async throws -> AssistantContactBlockResponse)?
    var unblockContactHandler: ((NativeID, AssistantContactUnblockRequest) async throws -> AssistantContactUnblockResponse)?
    var listStrangersHandler: ((NativeID) async throws -> AssistantStrangersListResponse)?
    var approveStrangerHandler: ((NativeID, NativeID, AssistantStrangerApproveRequest) async throws -> AssistantStrangerApproveResponse)?
    var blockStrangerHandler: ((NativeID, NativeID, AssistantStrangerBlockRequest) async throws -> AssistantStrangerBlockResponse)?
    var unblockStrangerHandler: ((NativeID, NativeID) async throws -> AssistantStrangerUnblockResponse)?

    init() {}

    init(policy: AssistantAccessPolicy?, readError: (any Error)? = nil, beforeRead: (() async -> Void)? = nil) {
        self.policyReadHandler = { _ in
            await beforeRead?()
            if let readError { throw readError }
            guard let policy else { throw AssistantReachabilityWireError.unavailable }
            return policy
        }
        self.listBlocksHandler = { _ in AssistantContactBlocksResponse(blocks: []) }
        self.listStrangersHandler = { _ in throw AssistantReachabilityWireError.disabled }
    }

    func readAssistantAccessPolicy(assistantID: NativeID) async throws -> AssistantAccessPolicy {
        policyReads += 1
        guard let handler = policyReadHandler else { throw AssistantReachabilityWireError.unavailable }
        return try await handler(assistantID)
    }

    func updateAssistantAccessPolicy(assistantID: NativeID,
                                     _ request: AssistantAccessPolicyUpdateRequest,
                                     isCurrent: @escaping NativeDispatchGate) async throws -> AssistantAccessPolicy {
        policyGate = isCurrent
        guard let handler = policyUpdateHandler else { throw AssistantReachabilityWireError.unavailable }
        return try await handler(assistantID, request)
    }

    func listAssistantContactBlocks(assistantID: NativeID) async throws -> AssistantContactBlocksResponse {
        guard let handler = listBlocksHandler else { throw AssistantReachabilityWireError.unavailable }
        return try await handler(assistantID)
    }

    func blockAssistantContact(assistantID: NativeID,
                               _ request: AssistantContactBlockRequest,
                               isCurrent: @escaping NativeDispatchGate) async throws -> AssistantContactBlockResponse {
        guard let handler = blockContactHandler else { throw AssistantReachabilityWireError.unavailable }
        return try await handler(assistantID, request)
    }

    func unblockAssistantContact(assistantID: NativeID,
                                 _ request: AssistantContactUnblockRequest,
                                 isCurrent: @escaping NativeDispatchGate) async throws -> AssistantContactUnblockResponse {
        guard let handler = unblockContactHandler else { throw AssistantReachabilityWireError.unavailable }
        return try await handler(assistantID, request)
    }

    func listAssistantStrangers(assistantID: NativeID) async throws -> AssistantStrangersListResponse {
        guard let handler = listStrangersHandler else { throw AssistantReachabilityWireError.unavailable }
        return try await handler(assistantID)
    }

    func approveAssistantStranger(assistantID: NativeID,
                                  sessionID: NativeID,
                                  _ request: AssistantStrangerApproveRequest,
                                  isCurrent: @escaping NativeDispatchGate) async throws -> AssistantStrangerApproveResponse {
        guard let handler = approveStrangerHandler else { throw AssistantReachabilityWireError.unavailable }
        return try await handler(assistantID, sessionID, request)
    }

    func blockAssistantStranger(assistantID: NativeID,
                                sessionID: NativeID,
                                _ request: AssistantStrangerBlockRequest,
                                isCurrent: @escaping NativeDispatchGate) async throws -> AssistantStrangerBlockResponse {
        guard let handler = blockStrangerHandler else { throw AssistantReachabilityWireError.unavailable }
        return try await handler(assistantID, sessionID, request)
    }

    func unblockAssistantStranger(assistantID: NativeID,
                                  sessionID: NativeID,
                                  isCurrent: @escaping NativeDispatchGate) async throws -> AssistantStrangerUnblockResponse {
        guard let handler = unblockStrangerHandler else { throw AssistantReachabilityWireError.unavailable }
        return try await handler(assistantID, sessionID)
    }
}

// MARK: - Company Bot Profile & People Roles

@MainActor
final class StubCompanyBotProfileAPI: CompanyBotProfileAPI {
    var fetchCount = 0
    var writeCount = 0
    var handleWriteCount = 0
    var handleCheckCount = 0

    var profile: CompanyBotProfileView?
    var failure: (any Error)?
    var onFetch: ((NativeID) async throws -> CompanyBotProfileView)?
    var onWrite: ((NativeID, CompanyBotProfileWriteRequest) async throws -> CompanyBotProfileView)?
    var onHandleWrite: ((NativeID, CompanyBotHandleWriteRequest) async throws -> CompanyBotHandleWriteResponse)?
    var onHandleCheck: ((NativeID, String) async throws -> CompanyBotHandleCheckResponse)?

    func companyBotProfile(companyID: NativeID,
                           isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBotProfileView {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        fetchCount += 1
        if let onFetch { return try await onFetch(companyID) }
        if let failure { throw failure }
        guard let profile, profile.companyId == companyID else { throw CompanyBotProfileWireError.unavailable }
        return profile
    }

    func updateCompanyBotProfile(companyID: NativeID,
                                 _ request: CompanyBotProfileWriteRequest,
                                 isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBotProfileView {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        writeCount += 1
        guard let onWrite else { throw CompanyBotProfileWireError.unavailable }
        return try await onWrite(companyID, request)
    }

    func updateCompanyBotHandle(companyID: NativeID,
                                _ request: CompanyBotHandleWriteRequest,
                                isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBotHandleWriteResponse {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        handleWriteCount += 1
        guard let onHandleWrite else { throw CompanyBotProfileWireError.unavailable }
        return try await onHandleWrite(companyID, request)
    }

    func checkCompanyBotHandle(companyID: NativeID,
                               handle: String,
                               isCurrent: @escaping NativeDispatchGate) async throws -> CompanyBotHandleCheckResponse {
        guard isCurrent() else { throw NativeDispatchBlocked() }
        handleCheckCount += 1
        guard let onHandleCheck else { throw CompanyBotProfileWireError.unavailable }
        return try await onHandleCheck(companyID, handle)
    }
}

@MainActor
final class StubCompanyPeopleRolesAPI: CompanyPeopleRolesAPI {
    var onRead: ((NativeID) async throws -> CompanyPeopleRolesResponse)?
    var onPatch: ((NativeID, String, CompanyMemberDescriptionPatchRequest) async throws -> CompanyMemberDescriptionPatchResponse)?

    func companyPeopleRoles(companyID: NativeID,
                            isCurrent: @escaping NativeDispatchGate) async throws -> CompanyPeopleRolesResponse {
        guard isCurrent() else { throw NativeDomainClientFailure.cancelled }
        guard let onRead else { throw CompanyPeopleRolesWireError.unavailable }
        return try await onRead(companyID)
    }

    func updateCompanyMemberDescription(companyID: NativeID,
                                        memberRef: String,
                                        _ request: CompanyMemberDescriptionPatchRequest,
                                        isCurrent: @escaping NativeDispatchGate) async throws
        -> CompanyMemberDescriptionPatchResponse {
        guard isCurrent() else { throw NativeDomainClientFailure.cancelled }
        guard let onPatch else { throw CompanyPeopleRolesWireError.unavailable }
        return try await onPatch(companyID, memberRef, request)
    }
}

// MARK: - Account Deletion

@MainActor
final class StubAccountDeletionService: AccountDeletionService {
    static let idToken = "header.payload.signature"
    var statuses: [AccountDeletionHTTPReply]
    var bearer: String?
    var channelHasBearer = true
    var statusError = false
    var statusReads = 0
    var reauthNonces: [String] = []
    var reauthFailure: AccountDeletionReauthFailure?
    var replies: [Result<AccountDeletionHTTPReply, Error>] = []
    var sent: [Data] = []
    var channelsOpened = 0
    var kept: [AccountDeletionReceipt] = []
    var keepFails = false
    var keepError: any Error = AccountDeletionReceiptKeychainFailure(status: -25308)
    var discarded = 0
    var onFirstSend: (() -> Void)?

    var discards: Int { discarded }

    init(statuses: [AccountDeletionHTTPReply], bearer: String? = nil) {
        self.statuses = statuses
        self.bearer = bearer
    }

    convenience init(status: AccountDeletionHTTPReply, bearer: String? = nil) {
        self.init(statuses: [status], bearer: bearer)
    }

    func status() async throws -> AccountDeletionHTTPReply {
        statusReads += 1
        if statusError { throw URLError(.notConnectedToInternet) }
        return statuses.count > 1 ? statuses.removeFirst() : statuses[0]
    }

    func reauthenticate(nonce: String) async throws -> AccountDeletionReauthProof {
        reauthNonces.append(nonce)
        if let reauthFailure { throw reauthFailure }
        return AccountDeletionReauthProof(idToken: Self.idToken) { [weak self] in self?.discarded += 1 }
    }

    func openSubmission() async throws -> AccountDeletionSubmission {
        channelsOpened += 1
        return Channel(owner: self)
    }

    func keep(_ receipt: AccountDeletionReceipt) throws {
        if keepFails { throw keepError }
        kept.append(receipt)
    }

    @MainActor final class Channel: AccountDeletionSubmission {
        weak var owner: StubAccountDeletionService?
        init(owner: StubAccountDeletionService) { self.owner = owner }
        var replayBearer: String? { owner?.channelHasBearer == false ? nil : owner?.bearer }
        func send(_ body: Data) async throws -> AccountDeletionHTTPReply {
            guard let owner else { throw URLError(.cancelled) }
            if owner.sent.isEmpty { owner.onFirstSend?() }
            owner.sent.append(body)
            return try owner.replies.removeFirst().get()
        }
    }
}
