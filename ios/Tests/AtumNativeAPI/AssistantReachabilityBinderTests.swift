import Foundation
import XCTest
@testable import AtumChat
@testable import AtumNativeAPI

/// W4 `M3b`: the shell's binder over `AssistantReachabilityStore` — account
/// switch, client renewal, sign-out teardown — and the store-to-entry bindings.
@MainActor
@available(macOS 14.0, *)
final class AssistantReachabilityBinderTests: XCTestCase {
    private let assistantA = try! NativeID("11111111-1111-4111-8111-1111111111a1")
    private let assistantB = try! NativeID("22222222-2222-4222-8222-2222222222b2")
    private let owner1 = "@owner1:chat.example"
    private let owner2 = "@owner2:chat.example"

    func testActivateBindsAndMissingInputTearsDown() async {
        let binder = AssistantReachabilityBinder()
        let api = BinderFakeAPI(policy: try! policy(revision: 1))
        XCTAssertTrue(binder.activate(owner: owner1, assistantID: assistantA, client: api))
        XCTAssertTrue(binder.isBound(owner: owner1, assistantID: assistantA, client: api))
        await binder.store.refreshPolicy()
        XCTAssertEqual(binder.store.policy?.revision, 1)

        XCTAssertFalse(binder.activate(owner: nil, assistantID: assistantA, client: api))
        XCTAssertNil(binder.store.owner)
        XCTAssertNil(binder.store.policy)
        XCTAssertFalse(binder.activate(owner: owner1, assistantID: nil, client: api))
        XCTAssertFalse(binder.activate(owner: "", assistantID: assistantA, client: api))
        XCTAssertFalse(binder.activate(owner: owner1, assistantID: assistantA, client: nil))
        XCTAssertNil(binder.store.owner)
    }

    func testSwitchingAssistantOrOwnerWipesSnapshots() async {
        let binder = AssistantReachabilityBinder()
        let api = BinderFakeAPI(policy: try! policy(revision: 4))
        binder.activate(owner: owner1, assistantID: assistantA, client: api)
        await binder.store.refreshPolicy()
        XCTAssertNotNil(binder.store.policy)

        binder.activate(owner: owner1, assistantID: assistantB, client: api)
        XCTAssertNil(binder.store.policy, "another assistant never sees the first one's policy")
        XCTAssertEqual(binder.store.assistantID, assistantB)

        await binder.store.refreshPolicy()
        binder.activate(owner: owner2, assistantID: assistantB, client: api)
        XCTAssertNil(binder.store.policy, "another account never sees the first one's policy")
        XCTAssertEqual(binder.store.owner, owner2)
    }

    func testRenewedClientKeepsSnapshotsAndUsesTheNewTransport() async {
        let binder = AssistantReachabilityBinder()
        let first = BinderFakeAPI(policy: try! policy(revision: 2))
        let second = BinderFakeAPI(policy: try! policy(revision: 3))
        binder.activate(owner: owner1, assistantID: assistantA, client: first)
        await binder.store.refreshPolicy()

        binder.accountChanged(owner: owner1, client: second)
        XCTAssertEqual(binder.store.policy?.revision, 2, "the same owner keeps what it already read")
        XCTAssertTrue(binder.isBound(owner: owner1, assistantID: assistantA, client: second))
        await binder.store.refreshPolicy()
        XCTAssertEqual(binder.store.policy?.revision, 3)
        XCTAssertEqual(first.policyReads, 1)
        XCTAssertEqual(second.policyReads, 1)

        // Activating again on the same client is a no-op (no extra transport swap).
        binder.activate(owner: owner1, assistantID: assistantA, client: second)
        XCTAssertEqual(binder.store.policy?.revision, 3)
    }

    func testAccountChangeToAnotherOwnerOrSignOutTearsDown() async {
        let binder = AssistantReachabilityBinder()
        let api = BinderFakeAPI(policy: try! policy(revision: 1))
        binder.activate(owner: owner1, assistantID: assistantA, client: api)
        await binder.store.refreshAll()
        XCTAssertNotNil(binder.store.policy)

        binder.accountChanged(owner: owner2, client: api)
        XCTAssertNil(binder.store.owner)
        XCTAssertNil(binder.store.policy)
        XCTAssertTrue(binder.store.contactBlocks.isEmpty)
        XCTAssertNil(binder.store.strangersSnapshot)

        binder.activate(owner: owner1, assistantID: assistantA, client: api)
        await binder.store.refreshPolicy()
        binder.accountChanged(owner: nil, client: nil)
        XCTAssertNil(binder.store.owner)
        XCTAssertNil(binder.store.policy)

        binder.activate(owner: owner1, assistantID: assistantA, client: api)
        await binder.store.refreshPolicy()
        binder.teardown()
        XCTAssertNil(binder.store.owner)
        XCTAssertNil(binder.store.policy)
        // A teardown with nothing bound stays quiet.
        binder.accountChanged(owner: owner1, client: api)
        XCTAssertNil(binder.store.owner)
    }

    func testLateAnswerFromTheOldAccountNeverLands() async {
        let binder = AssistantReachabilityBinder()
        let gate = BinderGate()
        let slow = BinderFakeAPI(policy: try! policy(revision: 9), gate: gate)
        binder.activate(owner: owner1, assistantID: assistantA, client: slow)
        let read = Task { await binder.store.refreshPolicy() }
        await gate.waitUntilArrived()
        binder.teardown()
        await gate.release()
        await read.value
        XCTAssertNil(binder.store.policy)
        XCTAssertNil(binder.store.owner)
    }

    // MARK: Store → entry visibility (fail closed)

    func testEntryHiddenWhenRouteIsOffAndShownOnServiceUnavailable() async {
        let binder = AssistantReachabilityBinder()
        let off = BinderFakeAPI(policy: nil, readError: AssistantReachabilityWireError.disabled)
        binder.activate(owner: owner1, assistantID: assistantA, client: off)
        await binder.store.refreshPolicy()
        XCTAssertFalse(entryVisible(binder.store))
        XCTAssertEqual(binder.store.presentationReachSection, .hidden)

        let down = BinderFakeAPI(policy: nil, readError: AssistantReachabilityWireError.unavailable)
        binder.activate(owner: owner1, assistantID: assistantB, client: down)
        await binder.store.refreshPolicy()
        XCTAssertTrue(entryVisible(binder.store))
        XCTAssertEqual(binder.store.presentationReachSection, .readError(banner: .reachReadErrorBanner))

        let on = BinderFakeAPI(policy: try! policy(revision: 1, reach: true))
        binder.activate(owner: owner2, assistantID: assistantA, client: on)
        XCTAssertFalse(entryVisible(binder.store), "nothing shows before the first answer")
        await binder.store.refreshPolicy()
        XCTAssertTrue(entryVisible(binder.store))
        guard case let .ready(model) = binder.store.presentationReachSection else {
            return XCTFail("expected a ready reach section")
        }
        XCTAssertTrue(model.isToggleOn)
        XCTAssertNil(model.staleBanner)
    }

    private func entryVisible(_ store: AssistantReachabilityStore) -> Bool {
        AssistantReachabilityPresentation.entryVisible(
            status: AssistantReachabilityPresentation.LoadStatus(store.policyState), hasPolicy: store.policy != nil)
    }

    private func policy(revision: Int64, reach: Bool = false) throws -> AssistantAccessPolicy {
        try AssistantAccessPolicy(audienceMode: .friends, publicDiscoverable: false, publicBio: nil,
                                  publicGreeting: nil, strangerMonthlyMicroUsd: 0, strangerDailyTurns: 5,
                                  strangerMaxMonthlyVisitors: 50, fundingReady: true, contactsReach: reach,
                                  revision: revision)
    }
}

private actor BinderGate {
    private var arrived = false
    private var released = false
    private var arrivalWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        arrived = true
        arrivalWaiters.forEach { $0.resume() }
        arrivalWaiters.removeAll()
        if released { return }
        await withCheckedContinuation { releaseWaiters.append($0) }
    }

    func waitUntilArrived() async {
        if arrived { return }
        await withCheckedContinuation { arrivalWaiters.append($0) }
    }

    func release() {
        released = true
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters.removeAll()
    }
}

@MainActor
private final class BinderFakeAPI: AssistantReachabilityAPI {
    let policy: AssistantAccessPolicy?
    let readError: (any Error)?
    let gate: BinderGate?
    private(set) var policyReads = 0

    init(policy: AssistantAccessPolicy?, readError: (any Error)? = nil, gate: BinderGate? = nil) {
        self.policy = policy
        self.readError = readError
        self.gate = gate
    }

    func readAssistantAccessPolicy(assistantID: NativeID) async throws -> AssistantAccessPolicy {
        policyReads += 1
        if let gate { await gate.wait() }
        if let readError { throw readError }
        guard let policy else { throw AssistantReachabilityWireError.unavailable }
        return policy
    }

    func updateAssistantAccessPolicy(assistantID: NativeID,
                                     _ request: AssistantAccessPolicyUpdateRequest,
                                     isCurrent: @escaping NativeDispatchGate) async throws -> AssistantAccessPolicy {
        throw AssistantReachabilityWireError.unavailable
    }

    func listAssistantContactBlocks(assistantID: NativeID) async throws -> AssistantContactBlocksResponse {
        AssistantContactBlocksResponse(blocks: [])
    }

    func blockAssistantContact(assistantID: NativeID,
                               _ request: AssistantContactBlockRequest,
                               isCurrent: @escaping NativeDispatchGate) async throws -> AssistantContactBlockResponse {
        throw AssistantReachabilityWireError.unavailable
    }

    func unblockAssistantContact(assistantID: NativeID,
                                 _ request: AssistantContactUnblockRequest,
                                 isCurrent: @escaping NativeDispatchGate) async throws -> AssistantContactUnblockResponse {
        throw AssistantReachabilityWireError.unavailable
    }

    func listAssistantStrangers(assistantID: NativeID) async throws -> AssistantStrangersListResponse {
        throw AssistantReachabilityWireError.disabled
    }

    func approveAssistantStranger(assistantID: NativeID, sessionID: NativeID,
                                  _ request: AssistantStrangerApproveRequest,
                                  isCurrent: @escaping NativeDispatchGate) async throws -> AssistantStrangerApproveResponse {
        throw AssistantReachabilityWireError.unavailable
    }

    func blockAssistantStranger(assistantID: NativeID, sessionID: NativeID,
                                _ request: AssistantStrangerBlockRequest,
                                isCurrent: @escaping NativeDispatchGate) async throws -> AssistantStrangerBlockResponse {
        throw AssistantReachabilityWireError.unavailable
    }

    func unblockAssistantStranger(assistantID: NativeID,
                                  sessionID: NativeID,
                                  isCurrent: @escaping NativeDispatchGate) async throws -> AssistantStrangerUnblockResponse {
        throw AssistantReachabilityWireError.unavailable
    }
}
