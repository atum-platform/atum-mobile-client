import XCTest
@testable import AtumChat

/// R19 fix rounds (REL-B2, guideline 5.1.2(i)): unknown membership is never
/// "people only", an assistant handoff needs Allow read from the account's
/// server copy right then, and an undecided room holds instead of bouncing.
final class AIProviderConsentDispatchTests: XCTestCase {
    private let me = "@lan:atum.example"
    private let myAgent = "@agent-1:atum.example"
    private let friend = "@minh:atum.example"
    private let companyAgent = "@cos-7:atum.example"

    private var group: RoomContext {
        var context = RoomContext(kind: .group, ownUserID: me)
        context.knownAgentUserIDs = [myAgent]
        return context
    }

    // MARK: Unknown membership

    func testUnknownMembersFailClosedForPeopleAndGroups() {
        XCTAssertTrue(AIProviderConsentPolicy.roomReachesAssistant(group, membership: .unknown))
        XCTAssertTrue(AIProviderConsentPolicy.roomReachesAssistant(RoomContext(kind: .person, ownUserID: me),
                                                                   membership: .unknown))
        XCTAssertTrue(AIProviderConsentPolicy.gatesRoom(group, membership: .unknown, choice: .declined))
        XCTAssertTrue(AIProviderConsentPolicy.gatesRoom(group, membership: .unknown, choice: nil))
        // Allow opens every room, known or not.
        XCTAssertFalse(AIProviderConsentPolicy.gatesRoom(group, membership: .unknown, choice: .allowed))
    }

    func testAnEmptyKnownListIsNotUnknown() {
        // The old classifier read an incomplete member read as `[]`; only a
        // complete read may say "people only".
        XCTAssertFalse(AIProviderConsentPolicy.gatesRoom(group, membership: .known([me, friend]),
                                                         choice: .declined))
        XCTAssertTrue(AIProviderConsentPolicy.gatesRoom(group, membership: .known([me, friend, myAgent]),
                                                        choice: .declined))
    }

    func testAppBotsStayOutsideTheRuleEitherWay() {
        let app = RoomContext(kind: .appBot, ownUserID: me, agentUserIDs: ["@moon:atum.example"])
        XCTAssertFalse(AIProviderConsentPolicy.roomReachesAssistant(app, membership: .unknown))
        XCTAssertFalse(AIProviderConsentPolicy.gatesRoom(app, membership: .unknown, choice: .declined))
    }

    func testKnownMembershipMatchesTheMemberListRule() {
        var channel = RoomContext(kind: .group, ownUserID: me)
        channel.companyTurnScope = .channel(threadRoot: nil, binding: nil)
        for members: Set<String> in [[me, friend], [me, friend, companyAgent]] {
            XCTAssertEqual(
                AIProviderConsentPolicy.roomReachesAssistant(channel, membership: .known(members),
                                                             companyAgentUserIDs: [companyAgent]),
                AIProviderConsentPolicy.roomReachesAssistant(channel, memberUserIDs: members,
                                                             companyAgentUserIDs: [companyAgent]))
        }
    }

    // MARK: Dispatch fence (R19 consent round 2)

    private var person: RoomContext {
        var context = RoomContext(kind: .person, ownUserID: me)
        context.knownAgentUserIDs = [myAgent]
        return context
    }

    func testAProvenPeopleRoomAlwaysDispatchesWithoutAConsentRead() {
        let reach = AIProviderConsentPolicy.reach([person], membership: .known([me, friend]), agentRosterKnown: true)
        XCTAssertEqual(reach, .none)
        for answer: AIProviderConsentFreshAnswer in [.allowed, .notAllowed, .unreadable, .notAsked] {
            XCTAssertEqual(AIProviderConsentPolicy.dispatch(reach: reach, freshAnswer: answer), .admit)
        }
    }

    func testAnAssistantRoomNeedsTheServerAnswerReadNow() {
        let assistant = RoomContext(kind: .assistant, ownUserID: me, agentUserIDs: [myAgent])
        let reach = AIProviderConsentPolicy.reach([assistant], membership: .unknown, agentRosterKnown: false)
        XCTAssertEqual(reach, .assistant, "positive identification needs no member read")
        XCTAssertEqual(AIProviderConsentPolicy.dispatch(reach: reach, freshAnswer: .allowed), .admit)
        // Off on another device, offline, or never allowed: back to the
        // composer whole, where the card shows.
        for answer: AIProviderConsentFreshAnswer in [.notAllowed, .unreadable, .notAsked] {
            XCTAssertEqual(AIProviderConsentPolicy.dispatch(reach: reach, freshAnswer: answer), .restore)
        }
    }

    func testTheRosterStillLoadingIsUnknownNotAbsent() {
        // F4: /agents not loaded yet, so the context knows no agents.
        let loading = RoomContext(kind: .group, ownUserID: me)
        XCTAssertEqual(AIProviderConsentPolicy.reach([loading], membership: .known([me, friend, myAgent]),
                                                     agentRosterKnown: false), .unknown)
        XCTAssertEqual(AIProviderConsentPolicy.reach([loading], membership: .known([me, friend, myAgent]),
                                                     agentRosterKnown: true), .none)
    }

    func testUnknownMembersHoldInsteadOfBouncing() {
        let reach = AIProviderConsentPolicy.reach([person], membership: .unknown, agentRosterKnown: true)
        XCTAssertEqual(reach, .unknown)
        XCTAssertEqual(AIProviderConsentPolicy.dispatch(reach: reach, freshAnswer: .notAsked), .hold)
        XCTAssertEqual(AIProviderConsentPolicy.dispatch(reach: reach, freshAnswer: .unreadable), .hold)
        XCTAssertEqual(AIProviderConsentPolicy.dispatch(reach: reach, freshAnswer: .allowed), .admit)
        // A known member that is an assistant identifies the room positively.
        XCTAssertEqual(AIProviderConsentPolicy.reach([person], membership: .unknown, presentUserIDs: [myAgent],
                                                     agentRosterKnown: true), .assistant)
        XCTAssertEqual(AIProviderConsentPolicy.reach([], membership: .known([me]), agentRosterKnown: true),
                       .unknown, "no room row yet")
    }

    func testAppBotsNeverWait() {
        let app = RoomContext(kind: .appBot, ownUserID: me, agentUserIDs: ["@moon:atum.example"])
        XCTAssertEqual(AIProviderConsentPolicy.reach([app], membership: .unknown, agentRosterKnown: false), .none)
    }

    func testQueueWakesOnlyAdmittedRooms() {
        XCTAssertTrue(AIProviderConsentPolicy.wakesSendQueue(reach: .none, freshAnswer: .notAsked))
        XCTAssertFalse(AIProviderConsentPolicy.wakesSendQueue(reach: .assistant, freshAnswer: .notAllowed))
        XCTAssertFalse(AIProviderConsentPolicy.wakesSendQueue(reach: .unknown, freshAnswer: .unreadable))
        XCTAssertTrue(AIProviderConsentPolicy.wakesSendQueue(reach: .assistant, freshAnswer: .allowed))
    }

    func testHeldSendsRetryOnABoundedBackoff() {
        XCTAssertEqual((0..<7).map(AIProviderConsentPolicy.heldRetryDelay(attempt:)), [2, 4, 8, 15, 30, 30, 30])
        XCTAssertEqual(AIProviderConsentPolicy.heldRetryDelay(attempt: -1), 2)
    }

    func testABoundThreadReachesItsAgentWithoutAMemberRead() {
        // The focused Team Space thread's own context carries the binding.
        var thread = RoomContext(kind: .group, ownUserID: me)
        thread.companyTurnScope = .channel(threadRoot: "$root", binding: nil)
        XCTAssertFalse(AIProviderConsentPolicy.roomReachesAssistant(thread, membership: .known([])))
        thread.companyTurnScope = .channel(threadRoot: "$root", binding: CompanyTurnBinding(
            companyID: "c1", agentPrincipal: "agent:cos-7", agentUserID: companyAgent, roomID: "!channel:atum.example",
            audience: .channel(id: "ch1")))
        XCTAssertTrue(AIProviderConsentPolicy.roomReachesAssistant(thread, membership: .known([])))
    }
}
