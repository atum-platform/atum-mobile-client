import AtumChat
import Foundation
import XCTest
@testable import AtumNativeAPI

/// REQ-AGENT-INCOGNITO-01 C2c: unit & state tests for shell wiring invariants:
/// - account scope switch/clear and bridge rebinding (zero cross-account bleed)
/// - personal-assistant-only eligibility (never human DMs, groups, company/Team Space)
/// - fail-closed UI hiding & zero extra network calls when capability is absent
/// - protected-send `.checkingStatus`, `.allow`, `.hold`, single retained `ChatMemoryHeldSend`,
///   callback key/draft matching, and explicit `.sendWithMemoryOn` routing.
@available(macOS 14.0, *)
@MainActor
final class ChatMemoryShellWiringTests: XCTestCase {
    private nonisolated static let accountA = "@alice:chat.atumplatform.com"
    private nonisolated static let accountB = "@bob:chat.atumplatform.com"
    private nonisolated static let roomA = "!personalA:chat.atumplatform.com"
    private nonisolated static let roomB = "!personalB:chat.atumplatform.com"

    private func makeRoom(roomID: String = roomA,
                          eligible: Bool = true,
                          reason: ChatMemoryIneligibleReason? = nil,
                          enforced: Bool = true,
                          state: ChatMemoryRoomState = .excluded,
                          generation: Int64 = 3,
                          enforcement: ChatMemoryEnforcementState = .confirmed,
                          resumedAtMs: Int64? = nil,
                          kb: ChatMemoryKnowledgeBaseState = .purged) throws -> ChatMemoryRoom {
        try ChatMemoryRoom(
            roomId: roomID,
            eligible: eligible,
            ineligibleReason: reason,
            capability: ChatMemoryCapability(enforced: enforced),
            state: state,
            generation: generation,
            enforcement: enforcement,
            resumedAtMs: resumedAtMs,
            knowledgeBase: kb
        )
    }

    // MARK: - 1. Personal-assistant-only eligibility

    func testPersonalAssistantOnlyEligibility() {
        XCTAssertTrue(ChatMemoryShellPolicy.isPersonalAssistantRoom(
            kind: .assistant, admitsWorkConsent: true,
            isCompanyRoom: false, isConversationRoom: false, isTeamSpaceChat: false, isThread: false,
            accountID: Self.accountA, roomID: Self.roomA
        ))

        // Human DMs, groups, and app bots are never eligible.
        for kind: RoomKind in [.person, .group, .appBot] {
            XCTAssertFalse(ChatMemoryShellPolicy.isPersonalAssistantRoom(
                kind: kind, admitsWorkConsent: true,
                isCompanyRoom: false, isConversationRoom: false, isTeamSpaceChat: false, isThread: false,
                accountID: Self.accountA, roomID: Self.roomA
            ), "RoomKind \(kind) must not expose chat memory controls")
        }

        // Company rooms, conversations, Team Space, Chief of Staff (`admitsWorkConsent == false`), and threads.
        XCTAssertFalse(ChatMemoryShellPolicy.isPersonalAssistantRoom(
            kind: .assistant, admitsWorkConsent: false,
            isCompanyRoom: false, isConversationRoom: false, isTeamSpaceChat: false, isThread: false,
            accountID: Self.accountA, roomID: Self.roomA
        ))
        XCTAssertFalse(ChatMemoryShellPolicy.isPersonalAssistantRoom(
            kind: .assistant, admitsWorkConsent: true,
            isCompanyRoom: true, isConversationRoom: false, isTeamSpaceChat: false, isThread: false,
            accountID: Self.accountA, roomID: Self.roomA
        ))
        XCTAssertFalse(ChatMemoryShellPolicy.isPersonalAssistantRoom(
            kind: .assistant, admitsWorkConsent: true,
            isCompanyRoom: false, isConversationRoom: true, isTeamSpaceChat: false, isThread: false,
            accountID: Self.accountA, roomID: Self.roomA
        ))
        XCTAssertFalse(ChatMemoryShellPolicy.isPersonalAssistantRoom(
            kind: .assistant, admitsWorkConsent: true,
            isCompanyRoom: false, isConversationRoom: false, isTeamSpaceChat: true, isThread: false,
            accountID: Self.accountA, roomID: Self.roomA
        ))
        XCTAssertFalse(ChatMemoryShellPolicy.isPersonalAssistantRoom(
            kind: .assistant, admitsWorkConsent: true,
            isCompanyRoom: false, isConversationRoom: false, isTeamSpaceChat: false, isThread: true,
            accountID: Self.accountA, roomID: Self.roomA
        ))

        // Empty account ID or non-canonical room alias are rejected.
        XCTAssertFalse(ChatMemoryShellPolicy.isPersonalAssistantRoom(
            kind: .assistant, admitsWorkConsent: true,
            isCompanyRoom: false, isConversationRoom: false, isTeamSpaceChat: false, isThread: false,
            accountID: "", roomID: Self.roomA
        ))
        XCTAssertFalse(ChatMemoryShellPolicy.isPersonalAssistantRoom(
            kind: .assistant, admitsWorkConsent: true,
            isCompanyRoom: false, isConversationRoom: false, isTeamSpaceChat: false, isThread: false,
            accountID: Self.accountA, roomID: "#alias:chat.atumplatform.com"
        ))
    }

    // MARK: - 2. Fail-closed when capability is absent + zero extra network calls

    func testFailClosedWhenCapabilityAbsentOrUnenforced() async throws {
        let client = ShellWiringMockClient()
        let store = ChatMemoryStore(client: client)
        let key = ChatMemoryRoomKey(accountID: Self.accountA, roomID: Self.roomA)
        let sendGuard = ChatMemoryComposerSendGuard()
        let draft = ChatMemoryDraftFingerprint(text: "Hello")

        // Before server advertises anything: UI hidden, ordinary sends untouched, zero GET calls.
        store.beginAccountScope(Self.accountA)
        XCTAssertFalse(ChatMemoryShellPolicy.presentsControls(store: store, key: key))
        XCTAssertFalse(store.presentsProtectedBadge(for: Self.roomA))
        XCTAssertFalse(sendGuard.shouldInterceptSend(store: store, key: key))
        let actionAbsent = await sendGuard.prepareProtectedSend(
            store: store, key: key, draft: draft,
            currentKey: { key }, currentDraft: { draft }
        )()
        XCTAssertEqual(actionAbsent, .none, "Ordinary sends bypass the asynchronous gate")
        XCTAssertEqual(client.fetchCount, 0)

        // Server returns included room with capability.enforced == false: still hidden & zero extra calls.
        client.fetchResult = .success(try makeRoom(enforced: false, state: .included, generation: 0, kb: .none))
        _ = await store.refreshRoom(roomID: Self.roomA)
        XCTAssertEqual(client.fetchCount, 1)
        XCTAssertFalse(ChatMemoryShellPolicy.presentsControls(store: store, key: key))
        XCTAssertFalse(store.presentsProtectedBadge(for: Self.roomA))
        XCTAssertFalse(sendGuard.shouldInterceptSend(store: store, key: key))
        let actionUnenforced = await sendGuard.prepareProtectedSend(
            store: store, key: key, draft: draft,
            currentKey: { key }, currentDraft: { draft }
        )()
        XCTAssertEqual(actionUnenforced, .none, "Ordinary sends bypass the asynchronous gate")
        XCTAssertEqual(client.fetchCount, 1, "Ordinary send in unenforced room must make zero extra network calls")

        // Server returns included room with eligible == true and capability.enforced == true:
        // controls appear, badge stays off, ordinary send still makes zero extra network calls.
        client.fetchResult = .success(try makeRoom(enforced: true, state: .included, generation: 0, kb: .none))
        _ = await store.refreshRoom(roomID: Self.roomA)
        XCTAssertEqual(client.fetchCount, 2)
        XCTAssertTrue(ChatMemoryShellPolicy.presentsControls(store: store, key: key))
        XCTAssertFalse(store.presentsProtectedBadge(for: Self.roomA))
        XCTAssertFalse(sendGuard.shouldInterceptSend(store: store, key: key))
        let actionEnforcedOff = await sendGuard.prepareProtectedSend(
            store: store, key: key, draft: draft,
            currentKey: { key }, currentDraft: { draft }
        )()
        XCTAssertEqual(actionEnforcedOff, .none, "Ordinary sends bypass the asynchronous gate")
        XCTAssertEqual(client.fetchCount, 2, "Ordinary send in unpaused room must make zero extra network calls")
    }

    func testCapabilityLostMidPauseKeepsStatusVisibleAndStillGatesSend() async throws {
        let client = ShellWiringMockClient()
        let store = ChatMemoryStore(client: client)
        let key = ChatMemoryRoomKey(accountID: Self.accountA, roomID: Self.roomA)
        let sendGuard = ChatMemoryComposerSendGuard()
        let draft = ChatMemoryDraftFingerprint(text: "Sensitive note")

        store.beginAccountScope(Self.accountA)
        client.fetchResult = .success(try makeRoom(enforced: false, state: .excluded, generation: 4))
        _ = await store.refreshRoom(roomID: Self.roomA)

        // Badge is dropped when enforcement is lost, but controls stay visible for refused status
        // and sends MUST still route through authorizeProtectedSend.
        XCTAssertFalse(store.presentsProtectedBadge(for: Self.roomA))
        XCTAssertTrue(ChatMemoryShellPolicy.presentsControls(store: store, key: key))
        XCTAssertTrue(sendGuard.shouldInterceptSend(store: store, key: key))

        let action = await sendGuard.prepareProtectedSend(
            store: store, key: key, draft: draft,
            currentKey: { key }, currentDraft: { draft }
        )()
        XCTAssertEqual(action, .none)
        let held = try XCTUnwrap(sendGuard.activeHeldSend(for: key, currentDraft: draft))
        guard case let .dialog(dialog) = held.presentation else {
            return XCTFail("Expected capabilityLost hold dialog")
        }
        XCTAssertEqual(dialog.title, .sendHeldCapabilityLostTitle)
        XCTAssertTrue(dialog.actions.contains(.sendWithMemoryOn))
    }

    // MARK: - 3. Account scope switch/clear & domain bridge

    func testAccountScopeSwitchAndClearWipesStateAndBlocksBleed() async throws {
        let bridge = ChatMemoryDomainBridge()
        XCTAssertFalse(bridge.isBound)
        let bridgeStore = ChatMemoryStore(client: bridge)
        bridgeStore.beginAccountScope(Self.accountA)
        let unboundResult = await bridgeStore.refreshAll()
        XCTAssertEqual(unboundResult, .failure(.cancelled))

        let client = ShellWiringMockClient()
        let store = ChatMemoryStore(client: client)
        let keyA = ChatMemoryRoomKey(accountID: Self.accountA, roomID: Self.roomA)
        let keyB = ChatMemoryRoomKey(accountID: Self.accountB, roomID: Self.roomA)
        let sendGuard = ChatMemoryComposerSendGuard()
        let draft = ChatMemoryDraftFingerprint(text: "Secret draft")

        store.beginAccountScope(Self.accountA)
        client.fetchResult = .success(try makeRoom(state: .excluded, generation: 2))
        _ = await store.refreshRoom(roomID: Self.roomA)
        XCTAssertTrue(store.presentsProtectedBadge(for: Self.roomA))
        XCTAssertTrue(ChatMemoryShellPolicy.presentsControls(store: store, key: keyA))

        // Hold a send under Account A.
        client.fetchResult = .failure(.unavailable)
        _ = await sendGuard.prepareProtectedSend(
            store: store, key: keyA, draft: draft,
            currentKey: { keyA }, currentDraft: { draft }
        )()
        XCTAssertNotNil(sendGuard.activeHeldSend(for: keyA, currentDraft: draft))

        // Switch to Account B: cached room, badge, controls, and held send are wiped.
        store.beginAccountScope(Self.accountB)
        sendGuard.sync(key: keyB, currentDraft: draft)
        XCTAssertNil(store.roomSnapshot(for: Self.roomA))
        XCTAssertFalse(store.presentsProtectedBadge(for: Self.roomA))
        XCTAssertFalse(ChatMemoryShellPolicy.presentsControls(store: store, key: keyA))
        XCTAssertFalse(ChatMemoryShellPolicy.presentsControls(store: store, key: keyB))
        XCTAssertNil(sendGuard.heldSend)

        // Sign out / clearAccountScope clears everything.
        store.clearAccountScope()
        sendGuard.sync(key: nil, currentDraft: draft)
        XCTAssertNil(store.activeAccountID)
        XCTAssertFalse(sendGuard.shouldInterceptSend(store: store, key: keyB))
    }

    // MARK: - 4. Protected-send allow, hold retention, draft/key match, and resolution routing

    func testProtectedSendAllowAndCheckingStatusBanner() async throws {
        let client = ShellWiringMockClient()
        let store = ChatMemoryStore(client: client)
        let key = ChatMemoryRoomKey(accountID: Self.accountA, roomID: Self.roomA)
        let sendGuard = ChatMemoryComposerSendGuard()
        let draft = ChatMemoryDraftFingerprint(text: "Protected message", attachmentIDs: ["att-1"])

        store.beginAccountScope(Self.accountA)
        let paused = try makeRoom(state: .excluded, generation: 5)
        client.fetchResult = .success(paused)
        _ = await store.refreshRoom(roomID: Self.roomA)
        XCTAssertTrue(store.presentsProtectedBadge(for: Self.roomA))
        XCTAssertTrue(sendGuard.shouldInterceptSend(store: store, key: key))

        // Suspend the fresh single-room GET so we can observe `.checkingStatus` in flight.
        client.suspendNextFetch = true
        let task = Task { @MainActor in
            await sendGuard.prepareProtectedSend(
                store: store, key: key, draft: draft,
                currentKey: { key }, currentDraft: { draft }
            )()
        }
        await Task.yield()
        XCTAssertTrue(sendGuard.isCheckingStatus)
        XCTAssertEqual(sendGuard.bannerNotice(for: store, key: key), .checkingStatus)

        // Duplicate tap while checking is ignored.
        let duplicate = await sendGuard.prepareProtectedSend(
            store: store, key: key, draft: draft,
            currentKey: { key }, currentDraft: { draft }
        )()
        XCTAssertEqual(duplicate, .none)

        // Complete the fresh GET with matching paused generation 5 -> `.dispatchProtectedSend`.
        client.resumeSuspendedFetch(with: .success(paused))
        let action = await task.value
        XCTAssertEqual(action, .dispatchProtectedSend)
        XCTAssertFalse(sendGuard.isCheckingStatus)
        XCTAssertNil(sendGuard.bannerNotice(for: store, key: key))
        XCTAssertNil(sendGuard.heldSend)
    }

    func testProtectedSendHoldRetainsOneHeldSendAndRoutesAllResolutions() async throws {
        let client = ShellWiringMockClient()
        let store = ChatMemoryStore(client: client)
        let key = ChatMemoryRoomKey(accountID: Self.accountA, roomID: Self.roomA)
        let otherKey = ChatMemoryRoomKey(accountID: Self.accountA, roomID: Self.roomB)
        let sendGuard = ChatMemoryComposerSendGuard()
        let draft = ChatMemoryDraftFingerprint(text: "Keep me safe")
        let editedDraft = ChatMemoryDraftFingerprint(text: "Keep me safe (edited)")

        store.beginAccountScope(Self.accountA)
        client.fetchResult = .success(try makeRoom(state: .excluded, generation: 2))
        _ = await store.refreshRoom(roomID: Self.roomA)

        // Fresh GET returns generation 4 (newer paused generation) -> held!
        let gen4 = try makeRoom(state: .excluded, generation: 4)
        client.fetchResult = .success(gen4)
        let firstAction = await sendGuard.prepareProtectedSend(
            store: store, key: key, draft: draft,
            currentKey: { key }, currentDraft: { draft }
        )()
        XCTAssertEqual(firstAction, .none)
        let held1 = try XCTUnwrap(sendGuard.activeHeldSend(for: key, currentDraft: draft))

        // Tapping Send again while held keeps the EXACT same retained ChatMemoryHeldSend instance.
        let repeatTap = await sendGuard.prepareProtectedSend(
            store: store, key: key, draft: draft,
            currentKey: { key }, currentDraft: { draft }
        )()
        XCTAssertEqual(repeatTap, .none)
        XCTAssertTrue(sendGuard.activeHeldSend(for: key, currentDraft: draft) === held1)

        // Mismatched callback key or edited draft NEVER dispatches even on `.checked(.allow)`.
        XCTAssertEqual(
            sendGuard.handleResolution(store: store, callbackKey: otherKey,
                                       resolution: .checked(.allow(room: gen4)),
                                       currentKey: key, currentDraft: draft),
            .none
        )
        // Re-establish hold for draft mismatch test.
        client.fetchResult = .success(try makeRoom(state: .excluded, generation: 2))
        _ = await store.refreshRoom(roomID: Self.roomA)
        client.fetchResult = .success(gen4)
        _ = await sendGuard.prepareProtectedSend(
            store: store, key: key, draft: draft,
            currentKey: { key }, currentDraft: { draft }
        )()
        XCTAssertEqual(
            sendGuard.handleResolution(store: store, callbackKey: key,
                                       resolution: .checked(.allow(room: gen4)),
                                       currentKey: key, currentDraft: editedDraft),
            .none
        )

        // Re-establish hold at gen 2 -> gen 4, resolve with `.confirmSendPaused(generation: 4)`
        // where server now times out -> `.checked(.hold(.unknown))` replaces heldSend with new instance.
        let store2 = ChatMemoryStore(client: client)
        store2.beginAccountScope(Self.accountA)
        client.fetchResult = .success(try makeRoom(state: .excluded, generation: 2))
        _ = await store2.refreshRoom(roomID: Self.roomA)
        client.fetchResult = .success(gen4)
        _ = await sendGuard.prepareProtectedSend(
            store: store2, key: key, draft: draft,
            currentKey: { key }, currentDraft: { draft }
        )()
        let heldGenChange = try XCTUnwrap(sendGuard.activeHeldSend(for: key, currentDraft: draft))
        client.fetchResult = .failure(.unavailable)
        let firstResolutionRaw = await heldGenChange.resolve(.confirmSendPaused(generation: 4))
        let firstResolution = try XCTUnwrap(firstResolutionRaw)
        XCTAssertEqual(
            sendGuard.handleResolution(store: store2, callbackKey: key,
                                       resolution: firstResolution,
                                       currentKey: key, currentDraft: draft),
            .none
        )
        let heldRetry = try XCTUnwrap(sendGuard.activeHeldSend(for: key, currentDraft: draft))
        XCTAssertFalse(heldRetry === heldGenChange, "New hold decision must replace consumed ChatMemoryHeldSend")

        // Now Retry check succeeds with gen 4 -> `.checked(.allow)` -> `.dispatchProtectedSend`!
        client.fetchResult = .success(gen4)
        let retryResolutionRaw = await heldRetry.resolve(.retryCheck)
        let retryResolution = try XCTUnwrap(retryResolutionRaw)
        XCTAssertEqual(retryResolution, .checked(.allow(room: gen4)))
        XCTAssertEqual(
            sendGuard.handleResolution(store: store2, callbackKey: key,
                                       resolution: retryResolution,
                                       currentKey: key, currentDraft: draft),
            .dispatchProtectedSend
        )
        XCTAssertNil(sendGuard.heldSend)

        // When server transitioned to `.included`, `.sendWithMemoryOn` -> `.dispatchOrdinarySend`
        // and `.pauseAgain` -> `.openPauseConfirmation(key)`.
        client.fetchResult = .success(try makeRoom(state: .included, generation: 5, kb: .none))
        _ = await sendGuard.prepareProtectedSend(
            store: store2, key: key, draft: draft,
            currentKey: { key }, currentDraft: { draft }
        )()
        let heldIncluded = try XCTUnwrap(sendGuard.activeHeldSend(for: key, currentDraft: draft))
        let sendOrdinaryResRaw = await heldIncluded.resolve(.sendWithMemoryOn)
        let sendOrdinaryRes = try XCTUnwrap(sendOrdinaryResRaw)
        XCTAssertEqual(sendOrdinaryRes, .sendWithMemoryOn)
        XCTAssertEqual(
            sendGuard.handleResolution(store: store2, callbackKey: key,
                                       resolution: sendOrdinaryRes,
                                       currentKey: key, currentDraft: draft),
            .dispatchOrdinarySend
        )

        // Pause again routing:
        client.fetchResult = .success(try makeRoom(state: .excluded, generation: 6))
        _ = await store2.refreshRoom(roomID: Self.roomA)
        client.fetchResult = .success(try makeRoom(state: .included, generation: 7, kb: .none))
        _ = await sendGuard.prepareProtectedSend(
            store: store2, key: key, draft: draft,
            currentKey: { key }, currentDraft: { draft }
        )()
        let heldForPauseAgain = try XCTUnwrap(sendGuard.activeHeldSend(for: key, currentDraft: draft))
        let pauseAgainResRaw = await heldForPauseAgain.resolve(.pauseAgain)
        let pauseAgainRes = try XCTUnwrap(pauseAgainResRaw)
        XCTAssertEqual(
            sendGuard.handleResolution(store: store2, callbackKey: key,
                                       resolution: pauseAgainRes,
                                       currentKey: key, currentDraft: draft),
            .openPauseConfirmation(key)
        )
    }

    func testDraftEditMidCheckCancelsProtectedDispatch() async throws {
        let client = ShellWiringMockClient()
        let store = ChatMemoryStore(client: client)
        let key = ChatMemoryRoomKey(accountID: Self.accountA, roomID: Self.roomA)
        let sendGuard = ChatMemoryComposerSendGuard()
        var currentDraft = ChatMemoryDraftFingerprint(text: "Original", attachmentIDs: ["photo-1"])

        store.beginAccountScope(Self.accountA)
        let paused = try makeRoom(state: .excluded, generation: 3)
        client.fetchResult = .success(paused)
        _ = await store.refreshRoom(roomID: Self.roomA)

        client.suspendNextFetch = true
        let task = Task { @MainActor in
            await sendGuard.prepareProtectedSend(
                store: store, key: key, draft: currentDraft,
                currentKey: { key }, currentDraft: { currentDraft }
            )()
        }
        await Task.yield()
        XCTAssertTrue(sendGuard.isCheckingStatus)

        // User removes the attachment while check is in flight.
        currentDraft = ChatMemoryDraftFingerprint(text: "Original", attachmentIDs: [])
        sendGuard.sync(key: key, currentDraft: currentDraft)
        XCTAssertFalse(sendGuard.isCheckingStatus)

        client.resumeSuspendedFetch(with: .success(paused))
        let action = await task.value
        XCTAssertEqual(action, .none, "Modified draft must never auto-dispatch after an in-flight check")
    }

    func testPausedTapCannotDowngradeBeforeItsTaskStarts() async throws {
        let client = ShellWiringMockClient()
        let store = ChatMemoryStore(client: client)
        let key = ChatMemoryRoomKey(accountID: Self.accountA, roomID: Self.roomA)
        let gate = ChatMemoryComposerSendGuard()
        let draft = ChatMemoryDraftFingerprint(text: "Caption", attachmentIDs: ["a", "b"])
        store.beginAccountScope(key.accountID)
        client.fetchResult = .success(try makeRoom())
        await store.refreshRoom(roomID: key.roomID)
        let check = gate.prepareProtectedSend(store: store, key: key, draft: draft,
                                               currentKey: { key }, currentDraft: { draft })
        XCTAssertTrue(gate.isCheckingStatus)
        client.fetchResult = .success(try makeRoom(state: .included, generation: 4, kb: .none))
        await store.refreshRoom(roomID: key.roomID)
        let result = await check()
        XCTAssertEqual(result, .none)
        XCTAssertEqual(client.fetchCount, 3)
        let held = try XCTUnwrap(gate.activeHeldSend(for: key, currentDraft: draft))
        let choice = await held.resolve(.sendWithMemoryOn)
        XCTAssertEqual(choice, .sendWithMemoryOn)
        store.invalidateTransport()
        XCTAssertEqual(gate.handleResolution(store: store, callbackKey: key, resolution: try XCTUnwrap(choice),
                                             currentKey: key, currentDraft: draft), .none)
    }

    func testRebindVetoesReleasedWorkAndRetiresHeldDecisionsEvenForSameAccount() async throws {
        let client = ShellWiringMockClient()
        let store = ChatMemoryStore(client: client)
        let key = ChatMemoryRoomKey(accountID: Self.accountA, roomID: Self.roomA)
        store.beginAccountScope(key.accountID)
        client.fetchResult = .success(try makeRoom())
        let decision = await store.authorizeProtectedSend(roomID: key.roomID, intendedGeneration: 3)
        guard case .allow = decision else { return XCTFail("Expected fresh authorization") }
        let release = store.releaseStillCurrent(for: key)
        let held = ChatMemoryHeldSend(store: store, key: key, intendedGeneration: 3, reason: .unknown)
        XCTAssertTrue(release())
        store.invalidateTransport()
        XCTAssertFalse(release())
        XCTAssertTrue(store.requiresProtectedSendAuthorization(roomID: key.roomID))
        XCTAssertFalse(store.showsProtectedBadge(for: key.roomID))
        await store.refreshRoom(roomID: key.roomID)
        XCTAssertFalse(release())
        let retry = await held.resolve(.retryCheck)
        XCTAssertEqual(retry, .checked(.hold(.accountChanged)))
        XCTAssertEqual(client.fetchCount, 2)
    }

    func testPendingOffSurvivesIncludedRefreshAndVetoesQueuedMediaAndVoice() async throws {
        let client = ShellWiringMockClient()
        let store = ChatMemoryStore(client: client)
        let key = ChatMemoryRoomKey(accountID: Self.accountA, roomID: Self.roomA)
        store.beginAccountScope(key.accountID)
        client.fetchResult = .success(try makeRoom())
        await store.refreshRoom(roomID: key.roomID)
        let release = store.releaseStillCurrent(for: key)
        client.setResult = .failure(.unknown)
        await store.setMemoryExcluded(roomID: key.roomID, excluded: false)
        XCTAssertFalse(release())
        client.fetchResult = .success(try makeRoom(state: .included, generation: 5, kb: .none))
        await store.refreshRoom(roomID: key.roomID)
        XCTAssertTrue(store.requiresProtectedSendAuthorization(roomID: key.roomID))
        let decision = await store.authorizeProtectedSend(roomID: key.roomID, intendedGeneration: 3)
        XCTAssertEqual(decision, .hold(.unknown))
        XCTAssertFalse(release())
        let gate = ChatMemoryComposerSendGuard()
        let draft = ChatMemoryDraftFingerprint(text: "Held")
        let result = await gate.prepareProtectedSend(store: store, key: key, draft: draft,
                                                       currentKey: { key }, currentDraft: { draft })()
        XCTAssertEqual(result, .none)
        XCTAssertNotNil(gate.heldSend)
        XCTAssertEqual(client.fetchCount, 2)
    }

    func testEmptyOrUnenforcedListDoesNotPoll() async throws {
        let client = ShellWiringMockClient()
        let store = ChatMemoryStore(client: client)
        store.beginAccountScope(Self.accountA)
        XCTAssertTrue(store.needsListRefresh)
        client.listResult = .success(try ChatMemoryListResponse(revision: 1, rooms: []))
        await store.refreshAll()
        XCTAssertFalse(store.needsListRefresh)
        let off = try makeRoom(enforced: false, state: .included, generation: 0, kb: .none)
        client.listResult = .success(try ChatMemoryListResponse(revision: 2, rooms: [off]))
        await store.refreshAll()
        XCTAssertFalse(store.needsListRefresh)
    }

    func testToggleInFlightAndPendingReplayHoldFailClosed() async throws {
        let client = ShellWiringMockClient()
        let store = ChatMemoryStore(client: client)
        let key = ChatMemoryRoomKey(accountID: Self.accountA, roomID: Self.roomA)
        let sendGuard = ChatMemoryComposerSendGuard()
        let draft = ChatMemoryDraftFingerprint(text: "Queued draft")

        store.beginAccountScope(Self.accountA)
        client.fetchResult = .success(try makeRoom(state: .included, generation: 0, kb: .none))
        _ = await store.refreshRoom(roomID: Self.roomA)

        // Suspend toggle ON PUT: banner shows `.holdTurningOn`, sends are intercepted & held.
        client.suspendNextSet = true
        let toggleTask = Task { @MainActor in
            await store.setMemoryExcluded(roomID: Self.roomA, excluded: true, expectedGeneration: 0)
        }
        await Task.yield()
        XCTAssertEqual(sendGuard.bannerNotice(for: store, key: key), .holdTurningOn)
        XCTAssertTrue(sendGuard.shouldInterceptSend(store: store, key: key))
        let fetchesBefore = client.fetchCount
        let duringToggle = await sendGuard.prepareProtectedSend(
            store: store, key: key, draft: draft,
            currentKey: { key }, currentDraft: { draft }
        )()
        XCTAssertEqual(duringToggle, .none)
        XCTAssertEqual(client.fetchCount, fetchesBefore, "In-flight toggle holds without dispatching extra GET")

        // Toggle ON times out -> pendingReplay exists -> send holds fail-closed with `.unknown`!
        client.resumeSuspendedSet(with: .failure(.unknown))
        _ = await toggleTask.value
        XCTAssertNotNil(store.pendingReplay(for: Self.roomA))
        XCTAssertTrue(ChatMemoryShellPolicy.presentsControls(store: store, key: key))
        let afterTimeout = await sendGuard.prepareProtectedSend(
            store: store, key: key, draft: draft,
            currentKey: { key }, currentDraft: { draft }
        )()
        XCTAssertEqual(afterTimeout, .none)
        let held = try XCTUnwrap(sendGuard.activeHeldSend(for: key, currentDraft: draft))
        guard case let .dialog(dialog) = held.presentation else {
            return XCTFail("Expected unknown hold dialog after timed-out ON toggle")
        }
        XCTAssertEqual(dialog.title, .sendHeldUnknownTitle)
        XCTAssertFalse(dialog.actions.contains(.sendWithMemoryOn))

        // A concurrent list cannot settle the writer of this generation.
        let paused = try makeRoom(generation: 1)
        client.fetchResult = .success(paused)
        await store.refreshRoom(roomID: key.roomID)
        XCTAssertFalse(store.presentsProtectedBadge(for: key.roomID))
        let pending = try XCTUnwrap(store.pendingReplay(for: key.roomID))
        client.setResult = .success(paused)
        let count = client.fetchCount
        let retry = await held.resolve(.retryCheck)
        XCTAssertEqual(client.lastSetRequest?.requestId, pending.requestId)
        XCTAssertEqual(client.fetchCount, count + 1, "Replayed PUT must still be followed by a fresh room GET")
        XCTAssertEqual(retry, .checked(.allow(room: paused)))
        XCTAssertEqual(sendGuard.handleResolution(store: store, callbackKey: key, resolution: try XCTUnwrap(retry),
                                                   currentKey: key, currentDraft: draft), .dispatchProtectedSend)
    }
}

@MainActor
private final class ShellWiringMockClient: ChatMemoryClientProtocol {
    var listResult: Result<ChatMemoryListResponse, ChatMemoryFailure> = .failure(.unavailable)
    var fetchResult: Result<ChatMemoryRoom, ChatMemoryFailure> = .failure(.unavailable)
    var setResult: Result<ChatMemoryRoom, ChatMemoryFailure> = .failure(.unavailable)

    private(set) var fetchCount = 0
    private(set) var lastSetRequest: ChatMemorySetRequest?
    var suspendNextFetch = false
    var suspendNextSet = false
    private var fetchContinuation: CheckedContinuation<ChatMemoryRoom, any Error>?
    private var setContinuation: CheckedContinuation<ChatMemoryRoom, any Error>?

    func listRooms(isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryListResponse {
        guard isCurrent() else { throw ChatMemoryFailure.cancelled }
        return try listResult.get()
    }

    func fetchRoom(roomID _: String, isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryRoom {
        guard isCurrent() else { throw ChatMemoryFailure.cancelled }
        fetchCount += 1
        if suspendNextFetch {
            suspendNextFetch = false
            return try await withCheckedThrowingContinuation { continuation in
                fetchContinuation = continuation
            }
        }
        return try fetchResult.get()
    }

    func setRoomMemory(_ request: ChatMemorySetRequest,
                       isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryRoom {
        guard isCurrent() else { throw ChatMemoryFailure.cancelled }
        lastSetRequest = request
        if suspendNextSet {
            suspendNextSet = false
            return try await withCheckedThrowingContinuation { continuation in
                setContinuation = continuation
            }
        }
        return try setResult.get()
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
