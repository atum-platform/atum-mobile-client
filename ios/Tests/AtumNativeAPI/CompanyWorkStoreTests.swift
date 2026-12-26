import CryptoKit
import Foundation
import XCTest
@testable import AtumNativeAPI

@MainActor
@available(macOS 14.0, *)
final class CompanyWorkStoreTests: XCTestCase {
    private let companyA = try! NativeID("c1111111-1111-4111-8111-111111111111")
    private let companyB = try! NativeID("c2222222-2222-4222-8222-222222222222")
    private let designationID = try! NativeID("c3333333-3333-4333-8333-333333333333")
    private let homeID = try! NativeID("c4444444-4444-4444-8444-444444444444")
    private let projectID = try! NativeID("c2222222-2222-4222-8222-222222222221")
    private let deviceID = try! NativeID("c6666666-6666-4666-8666-666666666661")
    private let aliceRef = "mref_alice_company_work_test_00000000000001"
    private let bobRef = "mref_bob_company_work_test_0000000000000002"

    // MARK: - Fail-Closed Capability Gate

    func testCapabilityOffKeepsEntryHiddenWithZeroSummaryOrDoorCalls() async throws {
        let client = MockCompanyWorkClient()
        client.capabilitiesResult = .success(.empty)
        let signer = try makeSigner()
        let store = CompanyWorkStore(client: client, signer: signer)

        await store.loadCapabilities(for: companyA)
        XCTAssertEqual(store.entryState, .hidden)

        await store.loadSummary(for: companyA)
        await store.loadThreads()
        XCTAssertEqual(store.entryState, .hidden)
        XCTAssertEqual(client.summaryCallCount, 0)
        XCTAssertEqual(client.mintCallCount, 0)
        XCTAssertEqual(client.threadsCallCount, 0)
    }

    // MARK: - 90-Second Per-View Max Age & Earlier Assertion Expiry

    func testPerViewAgeBoundedByEarlierAssertionExpiryAndNinetySecondCap() async throws {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_797_200_000))
        let client = MockCompanyWorkClient()
        let signer = try makeSigner()
        client.capabilitiesResult = .success(try makeEnabledCapabilities(companyID: companyA))
        client.summaryResult = .success(try makeSummary(companyID: companyA, state: .active, online: true))
        // Assertion expires in 45s (< 90s per-view cap).
        client.mintLifetimeSeconds = 45
        client.threadsResult = .success(.first(try makeFirstPage(threads: [try makeRow(id: "thr_01")])))

        let store = CompanyWorkStore(client: client, signer: signer, clock: { clock.now })
        await store.loadCapabilities(for: companyA)
        await store.loadSummary(for: companyA)
        await store.loadThreads()

        XCTAssertEqual(store.threadListState, .live)
        XCTAssertEqual(store.threads.count, 1)
        store.updateReplyDraft("Draft before expiry", for: "thr_01")

        // At t + 44s: still fresh.
        clock.set(Date(timeIntervalSince1970: 1_797_200_044))
        XCTAssertFalse(store.isViewExpired)
        XCTAssertFalse(store.enforceViewFreshness())
        XCTAssertEqual(store.threads.count, 1)

        // At exact t + 45s (assertion exp, zero skew): expires immediately and wipes view + drafts!
        clock.set(Date(timeIntervalSince1970: 1_797_200_045))
        XCTAssertTrue(store.isViewExpired)
        XCTAssertTrue(store.enforceViewFreshness())
        XCTAssertTrue(store.threads.isEmpty)
        XCTAssertNil(store.activeAssertion)
        XCTAssertEqual(store.replyDraft(for: "thr_01"), "")
        XCTAssertEqual(store.lastWipeReason, .viewExpired)
    }

    func testNinetySecondViewCapEnforcedEvenIfAssertionClearedOrReissued() async throws {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_797_200_000))
        let client = MockCompanyWorkClient()
        let signer = try makeSigner()
        client.capabilitiesResult = .success(try makeEnabledCapabilities(companyID: companyA))
        client.summaryResult = .success(try makeSummary(companyID: companyA, state: .active, online: true))
        client.mintLifetimeSeconds = 60
        client.threadsResult = .success(.first(try makeFirstPage(threads: [try makeRow(id: "thr_01")])))

        let store = CompanyWorkStore(client: client, signer: signer, clock: { clock.now })
        await store.loadCapabilities(for: companyA)
        await store.loadSummary(for: companyA)
        await store.loadThreads()
        XCTAssertEqual(store.effectiveViewExpiry, Date(timeIntervalSince1970: 1_797_200_060))

        // Verify the 90s cap constant directly against RD-7 §10 / Plan §13.
        XCTAssertEqual(CompanyWorkContract.viewMaxAgeSeconds, 90)
        clock.set(Date(timeIntervalSince1970: 1_797_200_090))
        XCTAssertTrue(store.enforceViewFreshness())
        XCTAssertTrue(store.threads.isEmpty)
    }

    // MARK: - Background Wipe, Company Switch, Sign-Out, & Stale-Response Fencing

    func testBackgroundWipeClearsMemoryAndFencesStaleAsyncResponsesAndDraftRestore() async throws {
        let now = Date(timeIntervalSince1970: 1_797_200_000)
        let client = MockCompanyWorkClient()
        let signer = try makeSigner()
        client.capabilitiesResult = .success(try makeEnabledCapabilities(companyID: companyA))
        client.summaryResult = .success(try makeSummary(companyID: companyA, state: .active, online: true))
        client.threadsResult = .success(.first(try makeFirstPage(threads: [try makeRow(id: "thr_01")])))

        let store = CompanyWorkStore(client: client, signer: signer, clock: { now })
        await store.loadCapabilities(for: companyA)
        await store.loadSummary(for: companyA)
        await store.loadThreads()
        XCTAssertEqual(store.threads.count, 1)

        // Start a reply whose submit suspends until we release it after background wipe.
        store.updateReplyDraft("Sensitive company code note", for: "thr_01")
        let gate = AsyncGate()
        client.submitReplyHook = {
            await gate.wait()
            throw CompanyWorkClientError.offline
        }

        let inFlightReply = Task { await store.sendReply(threadID: "thr_01") }
        await gate.waitUntilEntered()

        // App backgrounds while reply is in-flight -> immediate full memory wipe!
        store.handleDidEnterBackground()
        XCTAssertTrue(store.threads.isEmpty)
        XCTAssertNil(store.threadDetail)
        XCTAssertNil(store.activeAssertion)
        XCTAssertNil(store.summary)
        XCTAssertTrue(store.replyDraftsByThread.isEmpty)
        XCTAssertEqual(store.lastWipeReason, .backgrounded)

        // Now let the pre-wipe reply fail with `.offline`:
        // generation fence MUST prevent it from restoring the wiped draft or mutating replyState!
        await gate.release()
        await inFlightReply.value

        XCTAssertTrue(store.replyDraftsByThread.isEmpty, "Pre-wipe failure must NEVER restore cleared reply draft")
        XCTAssertEqual(store.replyState, .idle)
    }

    func testCompanySwitchAndSignOutWipeImmediately() async throws {
        let now = Date(timeIntervalSince1970: 1_797_200_000)
        let client = MockCompanyWorkClient()
        let signer = try makeSigner()
        client.capabilitiesResult = .success(try makeEnabledCapabilities(companyID: companyA))
        client.summaryResult = .success(try makeSummary(companyID: companyA, state: .active, online: true))
        client.threadsResult = .success(.first(try makeFirstPage(threads: [try makeRow(id: "thr_01")])))

        let store = CompanyWorkStore(client: client, signer: signer, clock: { now })
        await store.loadCapabilities(for: companyA)
        await store.loadSummary(for: companyA)
        await store.loadThreads()
        store.updateReplyDraft("Company A secret", for: "thr_01")

        store.switchCompany(to: companyB)
        XCTAssertEqual(store.activeCompanyID, companyB)
        XCTAssertTrue(store.threads.isEmpty)
        XCTAssertTrue(store.replyDraftsByThread.isEmpty)
        XCTAssertEqual(store.entryState, .hidden) // companyB not enabled
        XCTAssertEqual(store.lastWipeReason, .companySwitched)

        store.handleSignOut()
        XCTAssertNil(store.activeCompanyID)
        XCTAssertEqual(store.capabilities, .empty)
        XCTAssertEqual(store.entryState, .hidden)
        XCTAssertEqual(store.lastWipeReason, .signedOut)
    }

    // MARK: - Reply Draft Preservation vs Clear on Success

    func testReplyPreservesDraftOnRecoverableFailureAndClearsOnSuccess() async throws {
        let now = Date(timeIntervalSince1970: 1_797_200_000)
        let client = MockCompanyWorkClient()
        let signer = try makeSigner()
        client.capabilitiesResult = .success(try makeEnabledCapabilities(companyID: companyA))
        client.summaryResult = .success(try makeSummary(companyID: companyA, state: .active, online: true))
        client.threadsResult = .success(.first(try makeFirstPage(threads: [try makeRow(id: "thr_01")])))

        let store = CompanyWorkStore(client: client, signer: signer, clock: { now })
        await store.loadCapabilities(for: companyA)
        await store.loadSummary(for: companyA)
        await store.loadThreads()

        // 1. Offline failure preserves draft text
        store.updateReplyDraft("Please check settlement", for: "thr_01")
        client.submitReplyHook = { throw CompanyWorkClientError.offline }
        await store.sendReply(threadID: "thr_01")
        XCTAssertEqual(store.replyDraft(for: "thr_01"), "Please check settlement")
        XCTAssertEqual(store.replyThreadID, "thr_01")
        store.updateReplyDraft("other thread", for: "thr_02")
        store.updateReplyDraft("", for: "thr_02")
        XCTAssertEqual(store.replyState, .failed(preservedDraft: "Please check settlement", reason: .offline))

        // An ambiguous transport result may already have committed. The retry
        // must present the identical envelope, even if the clock has advanced.
        XCTAssertTrue(store.threads.isEmpty)
        client.submitReplyHook = nil
        await store.sendReply(threadID: "thr_01")
        XCTAssertEqual(client.submittedReplies.count, 2)
        XCTAssertEqual(client.submittedReplies.first, client.submittedReplies.last)
        XCTAssertTrue(store.replyDraftsByThread.isEmpty)

        // 2. Funding refusal preserves draft text with distinct funding state
        store.updateReplyDraft("Please check settlement", for: "thr_01")
        client.issueReplyError = .platformRefusal(code: .fundingUnavailable, status: 402, minimumAcceptanceEpoch: nil)
        await store.sendReply(threadID: "thr_01")
        XCTAssertEqual(store.replyDraft(for: "thr_01"), "Please check settlement")
        XCTAssertEqual(store.replyState, .refusedFunding(.fundingUnavailable))

        // 3. Queue full preserves draft text with distinct queueFull state
        client.issueReplyError = nil
        client.submitReplyHook = { throw CompanyWorkClientError.doorRefusal(code: .queueFull, status: 429, alreadyResolved: nil) }
        await store.sendReply(threadID: "thr_01")
        XCTAssertEqual(store.replyDraft(for: "thr_01"), "Please check settlement")
        XCTAssertEqual(store.replyState, .queueFull)

        // 4. Success clears draft text and transitions to `.queued`
        let msgID = try NativeID("cc111111-1111-4111-8111-111111111111")
        client.submitReplyHook = {
            .recorded(state: .queued, messageId: msgID, runId: "run_02", at: "2026-12-14T01:00:03Z")
        }
        await store.sendReply(threadID: "thr_01")
        XCTAssertEqual(store.replyDraft(for: "thr_01"), "")
        XCTAssertEqual(store.replyState, .queued(position: 1))
        store.handleDidEnterBackground()
        XCTAssertNil(store.replyThreadID)
        XCTAssertEqual(store.replyState, .idle)
    }

    private func readyStore(_ client: MockCompanyWorkClient, clock: MutableTestClock? = nil) async throws -> CompanyWorkStore {
        let now = Date(timeIntervalSince1970: 1_797_200_000)
        client.capabilitiesResult = .success(try makeEnabledCapabilities(companyID: companyA))
        client.summaryResult = .success(try makeSummary(companyID: companyA, state: .active, online: true))
        client.threadsResult = .success(.first(try makeFirstPage(threads: [makeRow(id: "thr_01")])))
        let store = CompanyWorkStore(client: client, signer: try makeSigner(), clock: { clock?.now ?? now })
        await store.loadCapabilities(for: companyA)
        await store.loadSummary(for: companyA)
        return store
    }

    func testDetailDoesNotRenewListOrAcceptForeignHomeAndDenyStopsAtExpiry() async throws {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_797_200_000))
        let client = MockCompanyWorkClient()
        let store = try await readyStore(client, clock: clock)
        await store.loadThreads()
        let loaded = store.viewLoadedAt
        let expiry = store.effectiveViewExpiry
        clock.set(Date(timeIntervalSince1970: 1_797_200_030))
        let row = try makeRow(id: "thr_01")
        for home in [homeID, companyB] {
            client.detailResult = .success(try CompanyWorkThreadDetailResponse(
                view: "v1", companyBinding: .init(designation: designationID, homeId: home),
                row: row, activeRunId: nil, items: [], older: nil,
                events: "abcdefgh." + String(repeating: "a", count: 43)))
            await store.loadThreadDetail(threadID: row.id)
            XCTAssertEqual(store.threadDetail?.companyBinding.homeId, home == homeID ? homeID : nil)
            XCTAssertEqual(store.viewLoadedAt, loaded)
            XCTAssertEqual(store.effectiveViewExpiry, expiry)
        }
        await store.denyRequest(threadID: row.id, requestID: "req_01", generation: store.generation, view: "v1")
        XCTAssertTrue(store.requestOverridesByID.isEmpty, "No Deny after a foreign detail was rejected")
        client.detailResult = .success(try pendingDetail(view: "v1"))
        await store.loadThreadDetail(threadID: row.id)
        await store.denyRequest(threadID: row.id, requestID: "req_01", generation: store.generation, view: "v1")
        XCTAssertEqual(store.requestOverridesByID["req_01"], .recordedDeliveryPending)
        clock.set(try XCTUnwrap(expiry))
        await store.denyRequest(threadID: row.id, requestID: "req_02", generation: store.generation, view: "v1")
        XCTAssertTrue(store.requestOverridesByID.isEmpty)
        XCTAssertNil(store.activeAssertion)
        XCTAssertEqual(client.mintCallCount, 1)
    }

    private func pendingDetail(view: String) throws -> CompanyWorkThreadDetailResponse {
        let request = try CompanyWorkRequestItem(
            id: "req_01", at: "2026-12-14T01:00:00Z", kind: .approval, status: .pending,
            decision: nil, resolver: nil, delivery: nil,
            remote: try CompanyWorkRequestRemoteControls(deny: true, reason: .reviewOnHost))
        return try CompanyWorkThreadDetailResponse(
            view: view, companyBinding: .init(designation: designationID, homeId: homeID),
            row: makeRow(id: "thr_01"), activeRunId: nil, items: [.request(request)], older: nil,
            events: "abcdefgh." + String(repeating: "a", count: 43))
    }

    func testDenyRequiresCurrentConfirmationBeforeAndAfterTicketIssue() async throws {
        let client = MockCompanyWorkClient()
        let store = try await readyStore(client)
        client.detailResult = .success(try pendingDetail(view: "v1"))
        await store.loadThreadDetail(threadID: "thr_01")
        let generation = store.generation
        await store.denyRequest(threadID: "thr_02", requestID: "req_01", generation: generation, view: "v1")
        await store.denyRequest(threadID: "thr_01", requestID: "req_02", generation: generation, view: "v1")
        await store.denyRequest(threadID: "thr_01", requestID: "req_01", generation: generation, view: "v2")
        XCTAssertEqual(client.denyIssueCount, 0)

        let gate = AsyncGate()
        client.denyIssueGate = gate
        let deny = Task {
            await store.denyRequest(threadID: "thr_01", requestID: "req_01", generation: generation, view: "v1")
        }
        await gate.waitUntilEntered()
        client.detailResult = .success(try pendingDetail(view: "v2"))
        await store.loadThreadDetail(threadID: "thr_01")
        await gate.release()
        await deny.value
        XCTAssertEqual(client.denySubmitCount, 0)
        XCTAssertTrue(store.requestOverridesByID.isEmpty)

        store.handleDidEnterBackground()
        await store.loadCapabilities(for: companyA)
        await store.loadSummary(for: companyA)
        await store.loadThreadDetail(threadID: "thr_01")
        XCTAssertEqual(store.threadDetail?.view, "v2")
        await store.denyRequest(threadID: "thr_01", requestID: "req_01", generation: generation, view: "v2")
        XCTAssertEqual(client.denyIssueCount, 1)
        XCTAssertEqual(client.denySubmitCount, 0)
    }

    func testInvalidSummaryCannotLeaveTheOldGrantUsable() async throws {
        let client = MockCompanyWorkClient()
        let store = try await readyStore(client)
        await store.loadThreads()
        store.updateReplyDraft("old", for: "thr_01")
        client.summaryResult = .failure(CompanyWorkClientError.invalidContractResponse(.invalidValue))
        await store.loadSummary(for: companyA)
        await store.sendReply(threadID: "thr_01")
        XCTAssertNil(store.activeAssertion)
        XCTAssertTrue(store.replyDraftsByThread.isEmpty)
        XCTAssertTrue(client.submittedReplies.isEmpty)
        XCTAssertFalse(store.capabilities.isEnabled(for: companyA))
        XCTAssertFalse(store.isEntryVisible(for: companyA))
    }

    func testStructuredRefusalRetiresPreviousAssertionAndDraft() async throws {
        for code in [CompanyWorkPlatformRefusalCode.grantSuperseded, .badHostProof] {
            let client = MockCompanyWorkClient()
            let store = try await readyStore(client)
            await store.loadThreads()
            store.updateReplyDraft("old", for: "thr_01")
            client.issueReplyError = .platformRefusal(code: code, status: 401, minimumAcceptanceEpoch: nil)
            await store.sendReply(threadID: "thr_01")
            XCTAssertNil(store.activeAssertion)
            XCTAssertTrue(store.replyDraftsByThread.isEmpty)
            XCTAssertTrue(store.threads.isEmpty)
            XCTAssertEqual(store.entryState, .denied)
        }
    }

    func testSignerInvalidationCancelsMintBeforeFirstAssertion() async throws {
        for reason in [CompanyWorkStore.WipeReason.accessRevoked, .backgrounded, .accountSwitched, .companySwitched] {
            let client = MockCompanyWorkClient()
            let store = try await readyStore(client)
            let gate = AsyncGate()
            client.mintGate = gate
            let load = Task { await store.loadThreads() }
            await gate.waitUntilEntered()
            switch reason {
            case .accessRevoked: store.invalidateSignerSession()
            case .backgrounded: store.handleDidEnterBackground()
            case .accountSwitched: store.handleAccountSwitch()
            default: store.switchCompany(to: nil)
            }
            await gate.release()
            await load.value
            XCTAssertTrue(client.mintWasCancelled)
            XCTAssertNil(store.activeAssertion)
            XCTAssertEqual(client.threadsCallCount, 0)
            XCTAssertTrue(store.threads.isEmpty)
            XCTAssertEqual(store.isEntryVisible(for: companyA), reason == .accessRevoked)
        }
    }

    func testStaleSummaryCannotSelectAnOldCompany() async throws {
        let client = MockCompanyWorkClient()
        let store = try await readyStore(client)
        for target in [companyB, nil] {
            store.switchCompany(to: target)
            await store.loadSummary(for: companyA)
            XCTAssertEqual(store.activeCompanyID, target)
            XCTAssertFalse(store.isEntryVisible(for: companyA))
            XCTAssertEqual(client.summaryCallCount, 1)
        }
    }

    func testMintMustMatchCompanyHostBeforeDoorDispatch() async throws {
        let client = MockCompanyWorkClient()
        let store = try await readyStore(client)
        client.mintEndpoint = "https://other.atum.test"
        await store.loadThreads()
        XCTAssertNil(store.activeAssertion)
        XCTAssertEqual(client.threadsCallCount, 0)
    }

    func testSignerWipeCannotMaskCapabilityWithdrawal() async throws {
        let client = MockCompanyWorkClient()
        let store = try await readyStore(client)
        await store.loadThreads()
        let gate = AsyncGate()
        client.capabilityGate = gate
        client.capabilitiesResult = .success(.empty)
        let load = Task { await store.loadCapabilities(for: companyA) }
        await gate.waitUntilEntered()
        store.invalidateSignerSession()
        await gate.release()
        await load.value
        XCTAssertFalse(store.isEntryVisible(for: companyA))
        XCTAssertEqual(store.entryState, .hidden)
    }

    func testLateMintCannotRepopulateAfterAccountSwitchOrCancellation() async throws {
        for switchAccount in [true, false] {
            let client = MockCompanyWorkClient()
            let store = try await readyStore(client)
            let gate = AsyncGate()
            client.mintGate = gate
            let load = Task { await store.loadThreads() }
            await gate.waitUntilEntered()
            if switchAccount { store.handleAccountSwitch() } else { load.cancel() }
            await gate.release()
            await load.value
            XCTAssertNil(store.activeAssertion)
            XCTAssertEqual(client.threadsCallCount, 0)
            XCTAssertTrue(store.threads.isEmpty)
        }
    }

    func testLateGroupRefreshCannotOverwriteNewerSelection() async throws {
        let client = MockCompanyWorkClient()
        let store = try await readyStore(client)
        let gate = AsyncGate()
        client.threadsGate = gate
        let first = Task { await store.loadThreads(group: .recent) }
        await gate.waitUntilEntered()
        client.threadsGate = nil
        client.threadsResult = .success(.first(try makeFirstPage(threads: [makeRow(id: "current")])))
        await store.loadThreads(group: .running)
        await gate.release()
        await first.value
        XCTAssertEqual(store.selectedGroup, .running)
        XCTAssertEqual(store.threads.map(\.id), ["current"])
    }

    func testExpiredResponseAndReplyFailureAreDiscardedWithoutAnExplicitTick() async throws {
        for sending in [false, true] {
            let clock = MutableTestClock(Date(timeIntervalSince1970: 1_797_200_000))
            let client = MockCompanyWorkClient()
            let store = try await readyStore(client, clock: clock)
            await store.loadThreads()
            store.updateReplyDraft("private", for: "thr_01")
            let gate = AsyncGate()
            client.threadsGate = gate
            client.submitReplyHook = {
                await gate.wait()
                throw CompanyWorkClientError.offline
            }
            let request = Task {
                if sending { await store.sendReply(threadID: "thr_01") }
                else { await store.loadThreads() }
            }
            await gate.waitUntilEntered()
            clock.set(Date(timeIntervalSince1970: 1_797_200_060))
            await gate.release()
            await request.value
            XCTAssertNil(store.activeAssertion)
            XCTAssertTrue(store.threads.isEmpty)
            XCTAssertTrue(store.replyDraftsByThread.isEmpty)
            XCTAssertEqual(store.replyState, .idle)
            XCTAssertEqual(store.lastWipeReason, .viewExpired)
            store.updateReplyDraft("late binding", for: "thr_01")
            XCTAssertTrue(store.replyDraftsByThread.isEmpty)
        }
    }

    func testCapabilityAndMembershipLossRemoveViewsAndFenceRefresh() async throws {
        for capabilityOff in [false, true] {
            let client = MockCompanyWorkClient()
            let store = try await readyStore(client)
            await store.loadThreads()
            store.updateReplyDraft("private", for: "thr_01")
            let gate = AsyncGate()
            client.threadsGate = gate
            let refresh = Task { await store.loadThreads() }
            await gate.waitUntilEntered()
            if capabilityOff {
                client.capabilitiesResult = .success(.empty)
                await store.loadCapabilities(for: companyA)
                XCTAssertEqual(store.entryState, .hidden)
            } else {
                client.summaryResult = .failure(CompanyWorkClientError.platformRefusal(
                    code: .noProject, status: 403, minimumAcceptanceEpoch: nil))
                await store.loadSummary(for: companyA)
                XCTAssertEqual(store.projectAccessState, .noneForYou)
            }
            await gate.release()
            await refresh.value
            XCTAssertNil(store.summary)
            XCTAssertNil(store.activeAssertion)
            XCTAssertNil(store.threadCounts)
            XCTAssertTrue(store.threads.isEmpty)
            XCTAssertTrue(store.replyDraftsByThread.isEmpty)
        }
    }

    func testDelayedSendNeverOverwritesSubsequentEditOrDoubleSubmits() async throws {
        for success in [true, false] {
            let client = MockCompanyWorkClient()
            let store = try await readyStore(client)
            await store.loadThreads()
            store.updateReplyDraft("sent", for: "thr_01")
            let gate = AsyncGate()
            client.submitReplyHook = {
                await gate.wait()
                if success { return .prunedUnknown }
                throw CompanyWorkClientError.offline
            }
            let send = Task { await store.sendReply(threadID: "thr_01") }
            await gate.waitUntilEntered()
            await store.sendReply(threadID: "thr_01")
            store.updateReplyDraft("new draft", for: "thr_01")
            await gate.release()
            await send.value
            XCTAssertEqual(client.submittedReplies.count, 1)
            XCTAssertEqual(store.replyDraft(for: "thr_01"), "new draft")
            XCTAssertEqual(store.replyState, .idle)
        }
    }

    // MARK: - All Five Distinct States (empty, none_for_you, unavailable, offline, denied)

    func testFiveDistinctStatesNeverCollapse() async throws {
        let now = Date(timeIntervalSince1970: 1_797_200_000)
        let signer = try makeSigner()

        // 1. empty
        do {
            let client = MockCompanyWorkClient()
            client.capabilitiesResult = .success(try makeEnabledCapabilities(companyID: companyA))
            client.summaryResult = .success(try makeSummary(companyID: companyA, state: .active, online: true))
            client.threadsResult = .success(.first(try makeFirstPage(threads: [])))
            let store = CompanyWorkStore(client: client, signer: signer, clock: { now })
            await store.loadCapabilities(for: companyA)
            await store.loadSummary(for: companyA)
            await store.loadThreads()
            XCTAssertEqual(store.projectAccessState, .onProject(projectID: projectID, projectName: "Settlement"))
            XCTAssertEqual(store.threadListState, .empty)
        }

        // 2. none_for_you
        do {
            let client = MockCompanyWorkClient()
            client.capabilitiesResult = .success(try makeEnabledCapabilities(companyID: companyA))
            client.summaryResult = .success(try CompanyWorkSummaryResponse(
                companyId: companyA,
                workEnabled: true,
                callerRole: .member,
                callerAuthority: nil,
                projectAccess: .noneForYou,
                spend: nil,
                host: nil
            ))
            let store = CompanyWorkStore(client: client, signer: signer, clock: { now })
            await store.loadCapabilities(for: companyA)
            await store.loadSummary(for: companyA)
            XCTAssertEqual(store.projectAccessState, .noneForYou)
            XCTAssertNil(store.hostCardState)
            await store.loadThreads()
            XCTAssertEqual(store.threadListState, .denied)
            XCTAssertEqual(client.mintCallCount, 0)
        }

        // 3. unavailable
        do {
            let client = MockCompanyWorkClient()
            client.capabilitiesResult = .success(try makeEnabledCapabilities(companyID: companyA))
            client.summaryResult = .success(try makeSummary(companyID: companyA, state: .active, online: true))
            client.threadsResult = .failure(CompanyWorkClientError.doorRefusal(code: .unavailable, status: 503, alreadyResolved: nil))
            let store = CompanyWorkStore(client: client, signer: signer, clock: { now })
            await store.loadCapabilities(for: companyA)
            await store.loadSummary(for: companyA)
            await store.loadThreads()
            XCTAssertEqual(store.threadListState, .unavailable)
        }

        // 4. offline
        do {
            let client = MockCompanyWorkClient()
            client.capabilitiesResult = .success(try makeEnabledCapabilities(companyID: companyA))
            client.summaryResult = .success(try makeSummary(companyID: companyA, state: .active, online: false))
            let store = CompanyWorkStore(client: client, signer: signer, clock: { now })
            await store.loadCapabilities(for: companyA)
            await store.loadSummary(for: companyA)
            await store.loadThreads()
            XCTAssertEqual(store.hostCardState, .offline(lastSyncAt: "2026-12-14T00:59:50Z"))
            XCTAssertEqual(store.threadListState, .offline)
        }

        // 5. denied
        do {
            let client = MockCompanyWorkClient()
            client.capabilitiesResult = .success(try makeEnabledCapabilities(companyID: companyA))
            client.summaryResult = .failure(CompanyWorkClientError.platformRefusal(code: .notMember, status: 403, minimumAcceptanceEpoch: nil))
            let store = CompanyWorkStore(client: client, signer: signer, clock: { now })
            await store.loadCapabilities(for: companyA)
            await store.loadSummary(for: companyA)
            XCTAssertEqual(store.entryState, .denied)
            XCTAssertEqual(store.projectAccessState, .error)
        }
    }

    // MARK: - §14 Host Card, Actor Resolution, & Request States

    func testHostCardActorResolutionAndRequestStates() throws {
        // Host card states
        XCTAssertEqual(try makeHostCard(state: .active, online: true).cardState, .ready)
        XCTAssertEqual(try makeHostCard(state: .active, online: false).cardState, .offline(lastSyncAt: "2026-12-14T00:59:50Z"))
        XCTAssertEqual(try makeHostCard(state: .suspended, suspendReason: .workOff).cardState, .suspendedWorkOff)
        XCTAssertEqual(try makeHostCard(state: .suspended, suspendReason: .custodianLost).cardState, .suspendedNeedsOwnerOrAdmin)
        XCTAssertEqual(try makeHostCard(state: .released, eraseAuthorized: false).cardState, .releasedSealed)
        XCTAssertEqual(try makeHostCard(state: .released, eraseAuthorized: true).cardState, .eraseAuthorized)
        XCTAssertEqual(try makeHostCard(state: .abandoned).cardState, .lostUnconfirmed)
        XCTAssertEqual(try makeHostCard(state: .erased).cardState, .unavailable)

        // Actor resolution: active member vs removed vs erased vs roster unavailable
        let aliceJSON = """
        {"memberRef":"\(aliceRef)","role":"member","state":"active","self":true,"handle":"alice","displayName":"Alice Chen"}
        """
        let bobJSON = """
        {"memberRef":"\(bobRef)","role":"member","state":"removed","self":false,"handle":null,"displayName":null}
        """
        let alice = try NativeAPI.decode(CompanyMember.self, from: Data(aliceJSON.utf8))
        let bob = try NativeAPI.decode(CompanyMember.self, from: Data(bobJSON.utf8))
        let loadedRoster = CompanyWorkRosterLookup.loaded([alice, bob])

        XCTAssertEqual(loadedRoster.resolve(memberRef: aliceRef), .resolved(displayName: "Alice Chen", memberRef: aliceRef))
        XCTAssertEqual(loadedRoster.resolve(memberRef: bobRef), .formerMember)
        XCTAssertEqual(loadedRoster.resolve(memberRef: nil), .formerMember)
        // Failed roster read MUST be "Unknown member", NOT "Former member" (§6.6)
        XCTAssertEqual(CompanyWorkRosterLookup.unavailable.resolve(memberRef: aliceRef), .unknownMember)
        // S10 erased ref (nil) is still "Former member" even if roster is unavailable
        XCTAssertEqual(CompanyWorkRosterLookup.unavailable.resolve(memberRef: nil), .formerMember)

        // Request state matrix
        let store = CompanyWorkStore(client: MockCompanyWorkClient(), signer: try makeSigner())

        let pendingDeny = try CompanyWorkRequestItem(
            id: "req_1", at: "2026-12-14T01:00:00Z", kind: .approval, status: .pending,
            decision: nil, resolver: nil, delivery: nil,
            remote: try CompanyWorkRequestRemoteControls(deny: true, reason: .reviewOnHost)
        )
        XCTAssertEqual(store.requestState(for: pendingDeny, viewerMemberRef: aliceRef, roster: loadedRoster), .denyAvailable)

        let pendingReadOnly = try CompanyWorkRequestItem(
            id: "req_2", at: "2026-12-14T01:00:00Z", kind: .approval, status: .pending,
            decision: nil, resolver: nil, delivery: nil,
            remote: try CompanyWorkRequestRemoteControls(deny: false, reason: .notGranted)
        )
        XCTAssertEqual(store.requestState(for: pendingReadOnly, viewerMemberRef: aliceRef, roster: loadedRoster), .readOnly)

        let pendingQuestion = try CompanyWorkRequestItem(
            id: "req_3", at: "2026-12-14T01:00:00Z", kind: .question, status: .pending,
            decision: nil, resolver: nil, delivery: nil,
            remote: try CompanyWorkRequestRemoteControls(deny: false, reason: .reviewOnHost)
        )
        XCTAssertEqual(store.requestState(for: pendingQuestion, viewerMemberRef: aliceRef, roster: loadedRoster), .reviewOnHost)

        let deniedByYou = try CompanyWorkRequestItem(
            id: "req_4", at: "2026-12-14T01:00:00Z", kind: .approval, status: .resolved,
            decision: .deny, resolver: .member(ref: aliceRef, role: .member), delivery: .delivered,
            remote: try CompanyWorkRequestRemoteControls(deny: false, reason: nil)
        )
        XCTAssertEqual(store.requestState(for: deniedByYou, viewerMemberRef: aliceRef, roster: loadedRoster), .deniedByYou)

        let resolvedByTeammate = try CompanyWorkRequestItem(
            id: "req_5", at: "2026-12-14T01:00:00Z", kind: .approval, status: .resolved,
            decision: .deny, resolver: .member(ref: aliceRef, role: .member), delivery: .delivered,
            remote: try CompanyWorkRequestRemoteControls(deny: false, reason: nil)
        )
        XCTAssertEqual(
            store.requestState(for: resolvedByTeammate, viewerMemberRef: bobRef, roster: loadedRoster),
            .resolvedByTeammate(.resolved(displayName: "Alice Chen", memberRef: aliceRef))
        )

        let resolvedAtHost = try CompanyWorkRequestItem(
            id: "req_6", at: "2026-12-14T01:00:00Z", kind: .approval, status: .resolved,
            decision: .allowOnce, resolver: .hostLocal, delivery: .delivered,
            remote: try CompanyWorkRequestRemoteControls(deny: false, reason: nil)
        )
        XCTAssertEqual(store.requestState(for: resolvedAtHost, viewerMemberRef: aliceRef, roster: loadedRoster), .resolvedAtHost)

        let resolverUnknown = try CompanyWorkRequestItem(
            id: "req_7", at: "2026-12-14T01:00:00Z", kind: .approval, status: .resolved,
            decision: .other, resolver: .unknown, delivery: .delivered,
            remote: try CompanyWorkRequestRemoteControls(deny: false, reason: nil)
        )
        XCTAssertEqual(store.requestState(for: resolverUnknown, viewerMemberRef: aliceRef, roster: loadedRoster), .resolverUnknown)

        let deliveryFailed = try CompanyWorkRequestItem(
            id: "req_8", at: "2026-12-14T01:00:00Z", kind: .approval, status: .resolved,
            decision: .deny, resolver: .member(ref: aliceRef, role: .member), delivery: .failed,
            remote: try CompanyWorkRequestRemoteControls(deny: false, reason: nil)
        )
        XCTAssertEqual(store.requestState(for: deliveryFailed, viewerMemberRef: aliceRef, roster: loadedRoster), .deliveryFailed)

        let expired = try CompanyWorkRequestItem(
            id: "req_9", at: "2026-12-14T01:00:00Z", kind: .approval, status: .expired,
            decision: nil, resolver: nil, delivery: nil,
            remote: try CompanyWorkRequestRemoteControls(deny: false, reason: nil)
        )
        XCTAssertEqual(store.requestState(for: expired, viewerMemberRef: aliceRef, roster: loadedRoster), .expired)
    }

    // MARK: - Helpers

    private func makeSigner() throws -> PhoneApprovalCompanyWorkSigner {
        let ks = SoftwareP256KeyStore()
        try ks.create(.identity)
        return try PhoneApprovalCompanyWorkSigner(deviceID: deviceID, enrollmentEpoch: 4, keyStore: ks)
    }

    private func makeEnabledCapabilities(companyID: NativeID) throws -> CompanyWorkCapabilitiesResponse {
        CompanyWorkCapabilitiesResponse(companies: [
            companyID: try CompanyWorkCapabilityEntry(entitled: true, enabled: true, allowOnce: false)
        ])
    }

    private func makeHostCard(state: CompanyWorkDesignationState,
                              suspendReason: CompanyWorkSuspendReason? = nil,
                              eraseAuthorized: Bool = false,
                              online: Bool = true) throws -> CompanyWorkHostCard {
        try CompanyWorkHostCard(
            designationId: designationID,
            designationEpoch: 2,
            agen: 5,
            homeId: homeID,
            companyProjectId: projectID,
            projectName: "Settlement",
            state: state,
            suspendReason: suspendReason,
            eraseAuthorized: eraseAuthorized,
            memberAuthority: .reply,
            lastSyncAt: "2026-12-14T00:59:50Z",
            online: online,
            endpoint: "https://cw-host-a.work-tunnel.atum.test"
        )
    }

    private func makeSummary(companyID: NativeID,
                             state: CompanyWorkDesignationState,
                             online: Bool) throws -> CompanyWorkSummaryResponse {
        try CompanyWorkSummaryResponse(
            companyId: companyID,
            workEnabled: true,
            callerRole: .member,
            callerAuthority: state == .active ? .reply : nil,
            projectAccess: .onProject,
            spend: nil,
            host: try makeHostCard(state: state, online: online)
        )
    }

    private func makeRow(id: String) throws -> CompanyWorkThreadRow {
        try CompanyWorkThreadRow(
            id: id,
            title: "Fix gateway settlement",
            project: "atum-platform",
            branch: "feat/fix",
            state: .idle,
            steps: 3,
            elapsedMs: 1200,
            updatedAt: "2026-12-14T01:00:00Z",
            diff: nil,
            pending: nil,
            pendingCount: 0
        )
    }

    private func makeFirstPage(threads: [CompanyWorkThreadRow]) throws -> CompanyWorkThreadsFirstPageResponse {
        try CompanyWorkThreadsFirstPageResponse(
            view: "v1:cf999999-9999-4999-8999-999999999999:3:14:8:600926fb516f93fa3e10ffa799345f442491b0ad2fdf284bc194aa5e93e95d75",
            counts: try CompanyWorkThreadCounts(needsYou: 0, running: 0, recent: Int64(threads.count)),
            threads: threads,
            next: nil
        )
    }
}

// MARK: - Mock Client & Async Gate

private final class MockCompanyWorkClient: CompanyWorkClientProtocol, @unchecked Sendable {
    var capabilitiesResult: Result<CompanyWorkCapabilitiesResponse, Error> = .success(.empty)
    var summaryResult: Result<CompanyWorkSummaryResponse, Error> = .failure(CompanyWorkClientError.unavailable)
    var threadsResult: Result<CompanyWorkThreadsPage, Error> = .failure(CompanyWorkClientError.unavailable)
    var detailResult: Result<CompanyWorkThreadDetailResponse, Error> = .failure(CompanyWorkClientError.unavailable)
    var mintGate: AsyncGate?
    var mintWasCancelled = false
    var mintEndpoint: String?
    var capabilityGate: AsyncGate?
    var threadsGate: AsyncGate?
    var denyIssueGate: AsyncGate?
    var denyIssueCount = 0
    var denySubmitCount = 0
    var submittedReplies: [CompanyWorkSignedTicketEnvelope<CompanyWorkReplyAction>] = []
    var mintLifetimeSeconds: Int64 = 60
    var issueReplyError: CompanyWorkClientError?
    var submitReplyHook: (@Sendable () async throws -> CompanyWorkDoorReplyResponse)?

    var summaryCallCount = 0
    var mintCallCount = 0
    var threadsCallCount = 0

    func fetchCapabilities() async throws -> CompanyWorkCapabilitiesResponse {
        await capabilityGate?.wait()
        return try capabilitiesResult.get()
    }

    func fetchWorkSummary(companyID: NativeID) async throws -> CompanyWorkSummaryResponse {
        summaryCallCount += 1
        return try summaryResult.get()
    }

    func mintReadAssertion(companyID: NativeID,
                           designationID: NativeID,
                           signer: any CompanyWorkSigner,
                           nonce: String?,
                           now: Date) async throws -> CompanyWorkValidatedReadAssertion {
        mintCallCount += 1
        await mintGate?.wait()
        mintWasCancelled = Task.isCancelled
        let identity = try await signer.clientIdentity()
        let iat = Int64(floor(now.timeIntervalSince1970))
        let exp = iat + mintLifetimeSeconds
        let data = try CompanyWorkContractTests.makeSyntheticMintResponseJSON(
            iat: iat,
            exp: exp,
            companyID: companyID.rawValue,
            designationID: designationID.rawValue,
            clientID: identity.deviceID.rawValue,
            keyID: identity.identityKeyID
        )
        var mint = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        if let mintEndpoint { mint["endpoint"] = mintEndpoint }
        let response = try CompanyWorkMintResponse.decode(JSONSerialization.data(withJSONObject: mint))
        return try CompanyWorkValidatedReadAssertion(
            response: response,
            expectedCompanyID: companyID,
            expectedDesignationID: designationID,
            now: now
        )
    }

    func issueReplyTicket(context: CompanyWorkActionBindingContext,
                          threadID: String,
                          messageID: NativeID,
                          text: String,
                          actionID: NativeID,
                          signer: any CompanyWorkSigner,
                          now: Date) async throws -> CompanyWorkSignedTicketEnvelope<CompanyWorkReplyAction> {
        if let issueReplyError { throw issueReplyError }
        let identity = try await signer.clientIdentity()
        let iat = Int64(floor(now.timeIntervalSince1970))
        let exp = iat + CompanyWorkContract.ticketLifetimeSeconds
        let digest = try CompanyWorkCanonicalAction.replyTextDigest(text)
        let action = try CompanyWorkReplyAction(
            actionId: actionID,
            company: context.company,
            designation: context.designation,
            host: context.host,
            env: context.env,
            cgen: context.cgen,
            inc: context.inc,
            client: try CompanyWorkActionClientRef(id: identity.deviceID, epoch: identity.enrollmentEpoch, keyPurpose: .identity, jkt: identity.identityKeyID),
            thread: threadID,
            messageId: messageID,
            textSha256: digest,
            iat: iat,
            exp: exp
        )
        let preimage = try CompanyWorkCanonicalAction.replyPreimage(action)
        let sig = try await signer.signIdentity(preimage: preimage.bytes, reason: "test")
        let ticketID = try NativeID("cb111111-1111-4111-8111-111111111111")
        let ticketResp = try makeSyntheticTicketResponse(
            kind: .reply,
            ticketID: ticketID,
            actionID: actionID,
            digest: preimage.sha256Hex,
            context: context,
            identity: identity,
            iat: iat,
            exp: exp
        )
        return CompanyWorkSignedTicketEnvelope(action: action, signature: sig, preimageDigest: preimage.sha256Hex, ticketResponse: ticketResp)
    }

    func issueDenyTicket(context: CompanyWorkActionBindingContext,
                         threadID: String,
                         requestID: String,
                         evidenceSha256: String?,
                         cause: CompanyWorkDenyCause?,
                         actionID: NativeID,
                         signer: any CompanyWorkSigner,
                         now: Date) async throws -> CompanyWorkSignedTicketEnvelope<CompanyWorkDenyAction> {
        denyIssueCount += 1
        await denyIssueGate?.wait()
        let identity = try await signer.clientIdentity()
        let iat = Int64(floor(now.timeIntervalSince1970))
        let exp = iat + CompanyWorkContract.ticketLifetimeSeconds
        let action = try CompanyWorkDenyAction(
            actionId: actionID,
            company: context.company,
            designation: context.designation,
            host: context.host,
            env: context.env,
            cgen: context.cgen,
            inc: context.inc,
            client: try CompanyWorkActionClientRef(id: identity.deviceID, epoch: identity.enrollmentEpoch, keyPurpose: .identity, jkt: identity.identityKeyID),
            thread: threadID,
            request: requestID,
            evidenceSha256: evidenceSha256,
            cause: cause,
            iat: iat,
            exp: exp
        )
        let preimage = try CompanyWorkCanonicalAction.denyPreimage(action)
        let sig = try await signer.signIdentity(preimage: preimage.bytes, reason: "test")
        let ticketID = try NativeID("cb222222-2222-4222-8222-222222222222")
        let ticketResp = try makeSyntheticTicketResponse(
            kind: .deny,
            ticketID: ticketID,
            actionID: actionID,
            digest: preimage.sha256Hex,
            context: context,
            identity: identity,
            iat: iat,
            exp: exp
        )
        return CompanyWorkSignedTicketEnvelope(action: action, signature: sig, preimageDigest: preimage.sha256Hex, ticketResponse: ticketResp)
    }

    func fetchDoorStatus(assertion: CompanyWorkValidatedReadAssertion, now: Date) async throws -> CompanyWorkDoorStatusResponse {
        throw CompanyWorkClientError.unavailable
    }

    func fetchThreads(assertion: CompanyWorkValidatedReadAssertion,
                      group: CompanyWorkThreadGroup,
                      cursor: String?,
                      now: Date) async throws -> CompanyWorkThreadsPage {
        try assertion.requireFresh(at: now)
        threadsCallCount += 1
        let result = threadsResult
        await threadsGate?.wait()
        return try result.get()
    }

    func fetchThreadDetail(assertion: CompanyWorkValidatedReadAssertion,
                           threadID: String,
                           olderCursor: String?,
                           now: Date) async throws -> CompanyWorkThreadDetailResponse {
        try assertion.requireFresh(at: now)
        return try detailResult.get()
    }

    func submitReply(assertion: CompanyWorkValidatedReadAssertion,
                     ticketEnvelope: CompanyWorkSignedTicketEnvelope<CompanyWorkReplyAction>,
                     text: String,
                     now: Date) async throws -> CompanyWorkDoorReplyResponse {
        try assertion.requireFresh(at: now)
        submittedReplies.append(ticketEnvelope)
        if let submitReplyHook {
            return try await submitReplyHook()
        }
        return .recorded(state: .started, messageId: ticketEnvelope.action.messageId, runId: "run_01", at: "2026-12-14T01:00:02Z")
    }

    func submitDeny(assertion: CompanyWorkValidatedReadAssertion,
                    ticketEnvelope: CompanyWorkSignedTicketEnvelope<CompanyWorkDenyAction>,
                    now: Date) async throws -> CompanyWorkDoorDenyResponse {
        try assertion.requireFresh(at: now)
        denySubmitCount += 1
        return .recorded(request: ticketEnvelope.action.request, at: "2026-12-14T01:00:04Z", delivery: .pending)
    }

    private func makeSyntheticTicketResponse(kind: CompanyWorkActionKind,
                                             ticketID: NativeID,
                                             actionID: NativeID,
                                             digest: String,
                                             context: CompanyWorkActionBindingContext,
                                             identity: CompanyWorkClientIdentity,
                                             iat: Int64,
                                             exp: Int64) throws -> CompanyWorkTicketIssueResponse {
        let key = P256.Signing.PrivateKey()
        let x963 = key.publicKey.x963Representation
        let x = x963.subdata(in: 1..<33).phoneBase64URL
        let y = x963.subdata(in: 33..<65).phoneBase64URL
        let jkt = PhoneEnrollment.keyID(spki: key.publicKey.derRepresentation)

        let header: [String: Any] = [
            "alg": "EdDSA",
            "typ": "atum-company-work+jwt",
            "kid": "VjdyI7ZhZrL7AxXeQ4z-Yi2IHUEzqhazeBogRLX7FMw"
        ]
        let stampedAt = "2026-12-14T01:00:00Z"
        let claims: [String: Any] = [
            "iss": "https://api.atum.test",
            "aud": "atum-company-work:\(context.host.id.rawValue)",
            "sub": "mref_alice_company_work_test_00000000000001",
            "iat": iat,
            "exp": exp,
            "jti": "c9999999-9999-4999-8999-999999999992",
            "space": "company",
            "purpose": kind.rawValue,
            "company": context.company.rawValue,
            "cgen": context.cgen,
            "inc": context.inc,
            "host": ["id": context.host.id.rawValue, "epoch": context.host.epoch, "link": context.host.link],
            "designation": ["id": context.designation.id.rawValue, "epoch": context.designation.epoch, "agen": context.designation.agen],
            "env": context.env.rawValue,
            "authority": "reply",
            "client": ["kind": "ios", "id": identity.deviceID.rawValue, "epoch": identity.enrollmentEpoch, "jkt": jkt],
            "act": ["ticket": ticketID.rawValue, "actionId": actionID.rawValue, "digest": digest],
            "actor": ["ref": "mref_alice_company_work_test_00000000000001", "role": "member", "authority": "reply"],
            "cnf": ["purpose": "identity", "jkt": jkt, "jwk": ["kty": "EC", "crv": "P-256", "x": x, "y": y]],
            "stampedAt": stampedAt
        ]
        let compact = try CompanyWorkContractTests.assembleCompactToken(header: header, payload: claims)
        let response: [String: Any] = [
            "ticket": compact,
            "ticketId": ticketID.rawValue,
            "actionId": actionID.rawValue,
            "kind": kind.rawValue,
            "digest": digest,
            "expiresAt": exp,
            "stampedAt": stampedAt,
            "endpoint": "https://cw-host-a.work-tunnel.atum.test"
        ]
        let data = try JSONSerialization.data(withJSONObject: response, options: [.sortedKeys])
        return try CompanyWorkTicketIssueResponse.decode(data)
    }
}

private final class MutableTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date) {
        self.current = initial
    }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func set(_ value: Date) {
        lock.lock()
        defer { lock.unlock() }
        current = value
    }
}

private actor AsyncGate {
    private var entered = false
    private var released = false
    private var enteredContinuations: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuations: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        entered = true
        for c in enteredContinuations { c.resume() }
        enteredContinuations.removeAll()
        if released { return }
        await withCheckedContinuation { cont in
            releaseContinuations.append(cont)
        }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { cont in
            enteredContinuations.append(cont)
        }
    }

    func release() {
        released = true
        for c in releaseContinuations { c.resume() }
        releaseContinuations.removeAll()
    }
}
