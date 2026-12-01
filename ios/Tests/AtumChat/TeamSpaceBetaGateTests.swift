import AtumChat
import XCTest

/// REL-B1: without beta features Team Space is hidden (no tab, no page), and
/// no route opens a company room. Beta accounts are unchanged.
final class TeamSpaceBetaGateTests: XCTestCase {
    func testFlagChoosesTheGate() {
        XCTAssertEqual(TeamSpaceBetaGate(betaFeatures: true), .open)
        XCTAssertEqual(TeamSpaceBetaGate(betaFeatures: false), .hidden)
        XCTAssertFalse(TeamSpaceBetaGate.open.isHidden)
        XCTAssertTrue(TeamSpaceBetaGate.hidden.isHidden)
    }

    func testHiddenTabCarriesNoMark() {
        XCTAssertEqual(TeamSpaceBetaGate.hidden.tabBadge(.mention(3)), .none)
        XCTAssertEqual(TeamSpaceBetaGate.hidden.tabBadge(.dot), .none)
    }

    func testBetaAccountTabIsUnchanged() {
        XCTAssertEqual(TeamSpaceBetaGate.open.tabBadge(.mention(3)), .mention(3))
        XCTAssertEqual(TeamSpaceBetaGate.open.tabBadge(.none), .none)
    }

    func testTeamSpaceRoutesOpenNothingOnlyWhenHidden() {
        // Notifications, room links and selected company rooms: never the room.
        XCTAssertEqual(TeamSpaceBetaGate.hidden.landing(routesToTeamSpace: true), .hidden)
        // Personal chats (and the assistants Settings opens) still open.
        XCTAssertEqual(TeamSpaceBetaGate.hidden.landing(routesToTeamSpace: false), .room)
        XCTAssertEqual(TeamSpaceBetaGate.open.landing(routesToTeamSpace: true), .room)
        XCTAssertEqual(TeamSpaceBetaGate.open.landing(routesToTeamSpace: false), .room)
    }

    func testClosingTheGateClosesAnOpenTeamSpaceRoom() {
        XCTAssertTrue(TeamSpaceBetaGate.hidden.closesOpenRoom(teamSpaceRoomID: "!launch:atum.test"))
        XCTAssertFalse(TeamSpaceBetaGate.hidden.closesOpenRoom(teamSpaceRoomID: nil))
        XCTAssertFalse(TeamSpaceBetaGate.open.closesOpenRoom(teamSpaceRoomID: "!launch:atum.test"))
    }
}
