import XCTest
@testable import AtumChat

final class ChatItemValueTests: XCTestCase {
    func testIndependentPayloadsHaveValueEqualityAndSurviveEditsToACopy() {
        func item() -> ChatItem {
            var item = ChatItem(id: "event", kind: .message,
                                media: ChatMedia(sourceHandle: "media", filename: "old.png"),
                                botAPI: BotAPIMessage(botID: "bot", publicMessageID: 1),
                                progress: ChatProgress(phase: .working))
            item.threadSummary = ChatThreadSummary(replyCount: 2, latest: nil)
            item.companyTurn = CompanyTurnMarker(
                identity: .init(companyID: "company", agentPrincipal: "principal", audience: .channel(id: "channel"),
                                roomID: "room", threadRoot: "root", taskID: "task", invocationID: "invocation"),
                trigger: "event", revision: 1, revisedAt: nil)
            item.privateCosGreeting = PrivateCosGreeting(
                agentPill: .init(userID: "cos", label: "agent", href: "agent"),
                boardLink: .init(title: "Board", href: "board", target: .init(companyID: "company", boardID: "board")))
            return item
        }

        let source = item()
        let equivalent = item()
        XCTAssertEqual(source, equivalent)
        XCTAssertEqual(Set([source, equivalent]).count, 1)

        var edited = source
        edited.media?.filename = "new.png"
        edited.botAPI?.publicMessageID = 2
        edited.progress?.phase = .settled
        edited.threadSummary = nil
        edited.companyTurn = nil
        edited.privateCosGreeting = nil
        XCTAssertNotEqual(edited, source)
        XCTAssertEqual(source, equivalent)
        XCTAssertEqual(source.media?.filename, "old.png")
        XCTAssertEqual(edited.media?.filename, "new.png")
        XCTAssertEqual(edited.botAPI?.publicMessageID, 2)
        XCTAssertEqual(edited.progress?.phase, .settled)

        edited.media = nil
        edited.botAPI = nil
        edited.progress = nil
        XCTAssertEqual(edited, ChatItem(id: "event", kind: .message))
    }
}
