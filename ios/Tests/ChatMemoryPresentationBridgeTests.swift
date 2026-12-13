import AtumChat
import Foundation
import XCTest
@testable import AtumNativeAPI

/// REQ-AGENT-INCOGNITO-01 C2b: the C2a store's types map one-to-one onto the
/// pure presentation mirror, and the live store's badge agrees with it.
@available(macOS 14.0, *)
@MainActor
final class ChatMemoryPresentationBridgeTests: XCTestCase {
    private typealias P = ChatMemoryPresentation
    private nonisolated static let roomID = "!personal1:chat.atumplatform.com"

    private func room(eligible: Bool = true, reason: ChatMemoryIneligibleReason? = nil, enforced: Bool = true,
                      state: ChatMemoryRoomState = .excluded, generation: Int64 = 3,
                      enforcement: ChatMemoryEnforcementState = .confirmed, resumedAtMs: Int64? = nil,
                      kb: ChatMemoryKnowledgeBaseState = .purged) throws -> ChatMemoryRoom {
        try ChatMemoryRoom(roomId: Self.roomID, eligible: eligible, ineligibleReason: reason,
                           capability: ChatMemoryCapability(enforced: enforced), state: state,
                           generation: generation, enforcement: enforcement, resumedAtMs: resumedAtMs,
                           knowledgeBase: kb)
    }

    func testEnumsMirrorTheWireTokensOneToOne() {
        for state in ChatMemoryRoomState.allCases {
            XCTAssertEqual(P.RoomState(state).rawValue, state.rawValue)
        }
        for state in ChatMemoryKnowledgeBaseState.allCases {
            XCTAssertEqual(P.KnowledgeBase(state).rawValue, state.rawValue)
        }
        XCTAssertEqual(ChatMemoryIneligibleReason.allCases.count, P.IneligibleReason.allCases.count)
        for reason in ChatMemoryIneligibleReason.allCases {
            XCTAssertEqual(P.IneligibleReason(reason).rawValue, reason.rawValue)
        }
        for code in ChatMemoryErrorCode.allCases {
            XCTAssertNotNil(P.ErrorCode(rawValue: code.rawValue), code.rawValue)
        }
        let states: [ChatMemoryDisplayState] = [.unknown, .off, .turningOn, .on, .turningOff,
                                                .refused(.enforcementUnavailable), .ineligible(.notJoined)]
        for state in states {
            XCTAssertEqual(P.DisplayState(state).wireToken, state.wireToken)
        }
        XCTAssertEqual(P.DisplayState(.ineligible(.companyRoom)), .ineligible(.companyRoom))
    }

    func testSnapshotAndBadgeRuleFollowTheRoom() throws {
        let protected = try room()
        let shot = P.Snapshot(protected)
        XCTAssertEqual(shot.roomID, Self.roomID)
        XCTAssertEqual(shot.generation, 3)
        XCTAssertEqual(shot.knowledgeBase, .purged)
        XCTAssertEqual(shot.meetsProtectedBadgeRule, protected.showsProtectedBadge)
        for candidate in [try room(enforced: false), try room(enforcement: .applying), try room(state: .resuming),
                          try room(state: .included), try room(eligible: false, reason: .companyRoom)] {
            XCTAssertEqual(P.Snapshot(candidate).meetsProtectedBadgeRule, candidate.showsProtectedBadge)
            XCTAssertFalse(P.Snapshot(candidate).meetsProtectedBadgeRule)
        }
    }

    func testFailuresAndOutcomesMap() throws {
        XCTAssertEqual(P.ErrorCode(ChatMemoryFailure.unknown), .networkUnknown)
        XCTAssertEqual(P.ErrorCode(ChatMemoryFailure.unavailable), .unavailable)
        XCTAssertEqual(P.ErrorCode(ChatMemoryFailure.invalidRequest), .invalid)
        XCTAssertNil(P.ErrorCode(ChatMemoryFailure.cancelled))

        let protected = try room()
        XCTAssertEqual(P.ToggleResult(.applied(room: protected), displayState: .on), .applied(.on))
        XCTAssertEqual(P.ToggleResult(.conflict(authoritativeRoom: protected), displayState: .on), .conflict)
        XCTAssertEqual(P.ToggleResult(.refused(.enforcementUnavailable), displayState: .off),
                       .error(.enforcementUnavailable))
        XCTAssertEqual(P.ToggleResult(.refused(.notOwnerRoom), displayState: .off), .error(.notOwnerRoom))
        XCTAssertEqual(P.ToggleResult(.ineligible(reason: .notJoined, room: nil), displayState: .unknown),
                       .ineligible(.notJoined))
        let pending = ChatMemoryPendingToggle(roomID: Self.roomID, excluded: true, expectedGeneration: 3,
                                              requestId: "00000000-0000-4000-8000-000000000001")
        XCTAssertEqual(P.ToggleResult(.unknown(pendingReplay: pending), displayState: .unknown),
                       .error(.networkUnknown))
        XCTAssertEqual(P.ToggleResult(.failed(.cancelled), displayState: .unknown), .cancelled)
        XCTAssertEqual(P.ToggleResult(.failed(.unauthorized), displayState: .unknown), .error(.unauthorized))
        XCTAssertEqual(P.ToggleResult(.failed(.generationConflict(room: protected)), displayState: .on), .conflict)
    }

    func testHoldReasonsMap() {
        let pairs: [(ChatMemorySendHoldReason, P.HoldReason)] = [
            (.accountChanged, .accountChanged),
            (.invalidRoomID, .invalidRoomID),
            (.invalidIntendedGeneration, .invalidIntendedGeneration),
            (.ineligible(.controlsRoom), .ineligible(.controlsRoom)),
            (.resuming, .resuming),
            (.included, .included),
            (.applying, .applying),
            (.capabilityLost, .capabilityLost),
            (.generationChanged(expected: 3, actual: 5), .generationChanged(current: 5)),
            (.unauthorized, .unauthorized),
            (.notOwnerRoom, .notOwnerRoom),
            (.unavailable, .unavailable),
            (.unknown, .unknown),
        ]
        for (core, mirrored) in pairs {
            XCTAssertEqual(P.HoldReason(core, turningOn: nil), mirrored)
        }
        XCTAssertEqual(P.HoldReason(.toggleInFlight, turningOn: false), .toggleInFlight(turningOn: false))
        XCTAssertEqual(P.HoldReason(.toggleInFlight, turningOn: true), .toggleInFlight(turningOn: true))
    }

    func testLiveStoreBadgeAgreesAndDropsAtPhaseOneOfTurningOff() async throws {
        let client = BridgeMockClient()
        let store = ChatMemoryStore(client: client)
        store.beginAccountScope("acct-owner-a")
        XCTAssertEqual(store.presentationInput(for: Self.roomID).displayState, .unknown)
        XCTAssertFalse(store.presentsProtectedBadge(for: Self.roomID))

        client.fetch = try room()
        _ = await store.refreshRoom(roomID: Self.roomID)
        XCTAssertTrue(store.showsProtectedBadge(for: Self.roomID))
        XCTAssertTrue(store.presentsProtectedBadge(for: Self.roomID))
        XCTAssertEqual(store.presentationStatus(for: Self.roomID).chip, .badgeActive)
        XCTAssertEqual(store.presentationStatus(for: Self.roomID).knowledgeBase?.line, .kbStatusPurged)

        // Phase 1 of OFF: the PUT is in flight; the badge goes at once and the composer is held.
        let gate = AsyncGate()
        client.set = { _ in
            await gate.wait()
            return try self.room(state: .resuming, generation: 4)
        }
        let toggle = Task { await store.setMemoryExcluded(roomID: Self.roomID, excluded: false) }
        await Task.yield()
        while store.inFlightToggle(for: Self.roomID) == nil { await Task.yield() }
        XCTAssertFalse(store.presentsProtectedBadge(for: Self.roomID))
        let held = store.presentationInput(for: Self.roomID)
        XCTAssertEqual(held.displayState, .turningOff)
        XCTAssertEqual(held.inFlightTurningOn, false)
        XCTAssertEqual(ChatMemoryPresentation.composerNotice(held), .holdTurningOff)
        XCTAssertFalse(store.presentationStatus(for: Self.roomID).toggle.isEnabled)
        await gate.open()
        let outcome = await toggle.value
        XCTAssertEqual(P.ToggleResult(outcome, displayState: store.displayState(for: Self.roomID)),
                       .applied(.turningOff))
        XCTAssertFalse(store.presentsProtectedBadge(for: Self.roomID))
        XCTAssertEqual(store.presentationStatus(for: Self.roomID).title, .stateTurningOffTitle)
    }
}

private actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}

@MainActor
private final class BridgeMockClient: ChatMemoryClientProtocol {
    var fetch: ChatMemoryRoom?
    var set: (@MainActor (ChatMemorySetRequest) async throws -> ChatMemoryRoom)?

    func listRooms(isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryListResponse {
        throw ChatMemoryFailure.unknown
    }

    func fetchRoom(roomID: String, isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryRoom {
        guard isCurrent(), let fetch else { throw ChatMemoryFailure.unknown }
        return fetch
    }

    func setRoomMemory(_ request: ChatMemorySetRequest,
                       isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryRoom {
        guard isCurrent(), let set else { throw ChatMemoryFailure.unknown }
        return try await set(request)
    }
}
