import XCTest
@testable import AtumChat

final class ChatItemValueTests: XCTestCase {
    /// Desktop's rule: the formatted body renders only for people and agents,
    /// and never instead of a Bot API envelope or the CoS greeting projection.
    func testBubbleHTMLIsTheFormattedBodyUnlessAnotherRendererOwnsTheMessage() {
        var item = ChatItem(id: "event", kind: .message, body: "**plain**")
        XCTAssertNil(item.bubbleHTML, "no formatted body: Markdown from body, as before")
        item.formattedHTML = "<b>rich</b>"
        XCTAssertEqual(item.bubbleHTML, "<b>rich</b>")
        var copy = item
        copy.formattedHTML = "<i>edited</i>"
        XCTAssertNotEqual(copy, item)
        XCTAssertEqual(item.formattedHTML, "<b>rich</b>")

        var bot = item
        bot.botAPI = BotAPIMessage(botID: "bot", publicMessageID: 1)
        XCTAssertNil(bot.bubbleHTML)
        var greeting = item
        greeting.privateCosGreeting = PrivateCosGreeting(
            agentPill: .init(userID: "cos", label: "agent", href: "agent"),
            boardLink: .init(title: "Board", href: "board", target: .init(companyID: "company", boardID: "board")))
        XCTAssertNil(greeting.bubbleHTML)
    }

    /// A person's (or my own) formatted message keeps its HTML in every room,
    /// app-bot rooms included; only the catalog bot's own messages and the
    /// app-bot room's rewritten bot notices keep `body`.
    func testFormattedHTMLIsKeptForPeopleInAppBotRoomsAndNotForTheBot() {
        XCTAssertTrue(ChatItem.admitsFormattedHTML(kind: .message, senderIsCatalogBot: false,
                                                   senderIsAppBotRoomAgent: false), "a person in an app-bot room")
        XCTAssertTrue(ChatItem.admitsFormattedHTML(kind: .notice, senderIsCatalogBot: false,
                                                   senderIsAppBotRoomAgent: false))
        XCTAssertFalse(ChatItem.admitsFormattedHTML(kind: .message, senderIsCatalogBot: true,
                                                    senderIsAppBotRoomAgent: false), "Bot API envelope only")
        XCTAssertFalse(ChatItem.admitsFormattedHTML(kind: .notice, senderIsCatalogBot: false,
                                                    senderIsAppBotRoomAgent: true), "rewritten notice body")
        XCTAssertFalse(ChatItem.admitsFormattedHTML(kind: .image(width: nil, height: nil), senderIsCatalogBot: false,
                                                    senderIsAppBotRoomAgent: false), "captions keep body")
    }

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
