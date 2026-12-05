@testable import AtumChat
import XCTest

/// Wave 2 HC-3, HC-4 and HC-5 pure rules.
final class HomeChatsWave2Tests: XCTestCase {
    func testRosterTypingNamesAreVisibleOnlyForGroupRows() {
        let typers = ["Lan", "Minh", "An"].map { TypingParticipant(id: $0, name: $0) }
        for kind in RoomKind.allCases {
            let state = RosterTypingState(kind: kind, participants: typers)
            XCTAssertEqual(state?.names, ["Lan", "Minh", "An"])
            XCTAssertEqual(state?.compactNames, kind == .group ? "Lan +2" : nil)
        }
        XCTAssertNotNil(RosterTypingState(kind: .group, participants: [.init(id: "unknown", name: nil)]))
        XCTAssertNil(RosterTypingState(kind: .assistant, participants: []))
    }

    func testRosterTypingWatchesAllJoinedAssistantsAndOnlyTheMostRecentOtherRooms() {
        let chats: [RosterTyping.Room] = (0..<40).map { index in
            let kinds: [RoomKind] = [.person, .group, .appBot]
            return .init(id: "chat-\(index)", kind: kinds[index % kinds.count],
                         latestEventAt: Date(timeIntervalSince1970: Double(index)), isJoined: true)
        }
        let extra: [RosterTyping.Room] = [
            .init(id: "agent", kind: .assistant, latestEventAt: nil, isJoined: true),
            .init(id: "another-agent", kind: .assistant, latestEventAt: nil, isJoined: true),
            .init(id: "invited-agent", kind: .assistant, latestEventAt: nil, isJoined: false),
            .init(id: "no-messages", kind: .person, latestEventAt: nil, isJoined: true),
            .init(id: "invited-group", kind: .group, latestEventAt: .distantFuture, isJoined: false),
        ]
        let watched = RosterTyping.watchedRooms(chats + extra)
        XCTAssertEqual(Set(watched.keys), Set(chats.dropFirst(8).map(\.id) + ["agent", "another-agent"]))
        XCTAssertEqual(Set(watched.values), Set(RoomKind.allCases))
        let promoted = RosterTyping.Room(id: "chat-0", kind: .person,
                                         latestEventAt: .distantFuture, isJoined: true)
        let rebalanced = RosterTyping.watchedRooms(Array(chats.dropFirst()) + extra + [promoted])
        XCTAssertEqual(rebalanced.count, watched.count)
        XCTAssertEqual(rebalanced["chat-0"], .person)
        XCTAssertNil(rebalanced["chat-8"])
    }

    func testRosterTimeRequiresAMessageAndRejectsStandIns() {
        let date = Date(timeIntervalSince1970: 10)
        XCTAssertTrue(RowTime.showsRosterTime(latestEventAt: date, preview: .text("Hello")))
        XCTAssertTrue(RowTime.showsRosterTime(latestEventAt: date, preview: .photo))
        XCTAssertFalse(RowTime.showsRosterTime(latestEventAt: nil, preview: .text("Hello")))
        XCTAssertFalse(RowTime.showsRosterTime(latestEventAt: date, preview: .empty))
        XCTAssertFalse(RowTime.showsRosterTime(latestEventAt: date, preview: .invitation))
        XCTAssertTrue(RowTime.showsRosterTime(latestEventAt: date, preview: .appNotice("A bot's message")))
        XCTAssertFalse(RowTime.showsRosterTime(latestEventAt: date, preview: .text("Hello"), showsHandle: true))
        XCTAssertFalse(RowTime.showsRosterTime(latestEventAt: date, preview: .text("Hello"), isWaitingForRoom: true))
        XCTAssertFalse(RowTime.showsRosterTime(latestEventAt: date, preview: .text("Hello"), awaitsStart: true))
    }

    // MARK: HC-4 EmptyChatPolicy

    func testAssistantChatsGreetAndOtherChatsSayNoMessages() {
        XCTAssertEqual(EmptyChatPolicy.content(for: .assistant), .assistantGreeting)
        XCTAssertEqual(EmptyChatPolicy.content(for: .person), .noMessages)
        XCTAssertEqual(EmptyChatPolicy.content(for: .group), .noMessages)
        XCTAssertEqual(EmptyChatPolicy.content(for: .appBot), .noMessages)
    }

    func testTimeOfDayFollowsDesktopGreetingFor() {
        XCTAssertEqual(EmptyChatPolicy.period(hour: 4), .evening)
        XCTAssertEqual(EmptyChatPolicy.period(hour: 5), .morning)
        XCTAssertEqual(EmptyChatPolicy.period(hour: 11), .morning)
        XCTAssertEqual(EmptyChatPolicy.period(hour: 12), .afternoon)
        XCTAssertEqual(EmptyChatPolicy.period(hour: 17), .afternoon)
        XCTAssertEqual(EmptyChatPolicy.period(hour: 18), .evening)
        XCTAssertEqual(EmptyChatPolicy.period(hour: 0), .evening)
        XCTAssertEqual(EmptyChatPolicy.greetingKey(.morning), .greetingMorning)
    }

    func testThreeStartersInDesktopOrder() {
        XCTAssertEqual(EmptyChatPolicy.starters.map(\.label), [.starter0Label, .starter1Label, .starter2Label])
        XCTAssertEqual(EmptyChatPolicy.starters.map(\.text), [.starter0Text, .starter1Text, .starter2Text])
    }

    // MARK: HC-5 StartChatQuery

    func testQueriesParseAsDesktopParsePersonQuery() {
        XCTAssertEqual(StartChatQuery.parse("   "), .empty)
        XCTAssertEqual(StartChatQuery.parse("@Lan_99"), .handle("lan_99"))
        XCTAssertEqual(StartChatQuery.parse("lan"), .handle("lan"))
        XCTAssertEqual(StartChatQuery.parse("@lan:atum.chat"), .matrixID("@lan:atum.chat"))
        XCTAssertEqual(StartChatQuery.parse("Lan Nguyen"), .text("Lan Nguyen"))
        XCTAssertEqual(StartChatQuery.parse("la"), .text("la"))
        XCTAssertEqual(StartChatQuery.parse("9lan"), .text("9lan"))
        XCTAssertEqual(StartChatQuery.parse("Đào"), .text("Đào"))
        XCTAssertEqual(StartChatQuery.parse(String(repeating: "a", count: 33)), .text(String(repeating: "a", count: 33)))
        XCTAssertEqual(StartChatQuery.parse("@:x"), .text("@:x"))
        XCTAssertEqual(StartChatQuery.parse("@lan:"), .text("@lan:"))
    }

    func testOnlyHandlesAndAddressesOfferFindOnAtum() {
        XCTAssertEqual(StartChatQuery.parse("@lan").findable, "lan")
        XCTAssertEqual(StartChatQuery.parse("@lan:atum.chat").findable, "lan:atum.chat")
        XCTAssertNil(StartChatQuery.parse("Lan Nguyen").findable)
        XCTAssertNil(StartChatQuery.parse("").findable)
    }
}
