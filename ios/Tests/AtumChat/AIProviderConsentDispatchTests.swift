import XCTest
@testable import AtumChat

/// R19 fix round (REL-B2, guideline 5.1.2(i)): unknown membership fails
/// closed, and assistant dispatch needs Allow backed by a fresh read of the
/// account's copy.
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

    // MARK: Dispatch fence

    func testPeopleRoomsAlwaysDispatch() {
        for choice: AIProviderConsentChoice? in [nil, .declined, .allowed] {
            for proven in [false, true] {
                XCTAssertTrue(AIProviderConsentPolicy.admitsDispatch(reachesAssistant: false, choice: choice,
                                                                     accountProven: proven))
            }
        }
    }

    func testAssistantRoomsNeedAllowBackedByAFreshAccountRead() {
        XCTAssertTrue(AIProviderConsentPolicy.admitsDispatch(reachesAssistant: true, choice: .allowed,
                                                             accountProven: true))
        // A cached Allow alone (another device may have switched it off).
        XCTAssertFalse(AIProviderConsentPolicy.admitsDispatch(reachesAssistant: true, choice: .allowed,
                                                              accountProven: false))
        XCTAssertFalse(AIProviderConsentPolicy.admitsDispatch(reachesAssistant: true, choice: .declined,
                                                              accountProven: true))
        XCTAssertFalse(AIProviderConsentPolicy.admitsDispatch(reachesAssistant: true, choice: nil,
                                                              accountProven: true))
    }

    func testAccountProofExpires() {
        let now = Date(timeIntervalSince1970: 1_764_567_890)
        let lifetime = AIProviderConsentPolicy.accountProofLifetime
        XCTAssertFalse(AIProviderConsentPolicy.accountProofIsFresh(provenAt: nil, now: now))
        XCTAssertTrue(AIProviderConsentPolicy.accountProofIsFresh(provenAt: now, now: now))
        XCTAssertTrue(AIProviderConsentPolicy.accountProofIsFresh(provenAt: now.addingTimeInterval(-lifetime + 1),
                                                                  now: now))
        XCTAssertFalse(AIProviderConsentPolicy.accountProofIsFresh(provenAt: now.addingTimeInterval(-lifetime),
                                                                   now: now))
        // A proof from the future (clock moved back) proves nothing.
        XCTAssertFalse(AIProviderConsentPolicy.accountProofIsFresh(provenAt: now.addingTimeInterval(5), now: now))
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
