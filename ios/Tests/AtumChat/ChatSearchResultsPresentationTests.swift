import XCTest
@testable import AtumChat

final class ChatSearchResultsPresentationTests: XCTestCase {
    private func hit(_ room: String, _ event: String, _ at: Int64, body: String = "invoice",
                     thread: String? = nil) -> GlobalChatSearchHit {
        GlobalChatSearchHit(target: ChatSearchEventTarget(roomID: room, eventID: event, threadRootID: thread),
                            roomName: room, senderID: "@a:x", snippet: body, timestamp: at)
    }

    func testGroupsByRoomNewestFirstAndKeepsDuplicateBodiesAsDistinctEvents() {
        let groups = ChatSearchResultGrouping.groups([
            hit("!design", "$old", 10), hit("!linh", "$a", 50), hit("!design", "$new", 40),
            hit("!design", "$dup", 40, body: "invoice"), hit("!hoa", "$h", 5),
            // The same event delivered twice by a source appears once.
            hit("!linh", "$a", 50),
        ])
        XCTAssertEqual(groups.map(\.roomID), ["!linh", "!design", "!hoa"])
        XCTAssertEqual(groups[1].hits.map(\.id.eventID), ["$new", "$dup", "$old"])
        XCTAssertEqual(groups[0].hits.count, 1)
    }

    func testThreadReplyKeepsReplyIDAndRootSeparately() {
        let group = ChatSearchResultGrouping.groups([hit("!g", "$reply", 1, thread: "$root")])
        XCTAssertEqual(group[0].hits[0].id.eventID, "$reply")
        XCTAssertEqual(group[0].hits[0].id.threadRootID, "$root")
    }

    func testSnippetMarksFoldCaseAndMarksWithoutChangingTheText() {
        let snippet = "September Invoices and the đà lạt invoice"
        let marks = ChatSearchSnippetMarks.ranges(in: snippet, query: "invoice")
        XCTAssertEqual(marks.map { String(snippet[$0]) }, ["Invoice", "invoice"])
        let vietnamese = ChatSearchSnippetMarks.ranges(in: snippet, query: "da lat")
        XCTAssertEqual(vietnamese.map { String(snippet[$0]) }, ["đà lạt"])
        XCTAssertTrue(ChatSearchSnippetMarks.ranges(in: snippet, query: " ").isEmpty)
        XCTAssertTrue(ChatSearchSnippetMarks.ranges(in: snippet, query: "absent").isEmpty)
    }

    func testPlainCoverageCountsMeasuredRoomsAndSkippedPrivateChats() {
        let line = ChatSearchCoverageLine.plain(personalSearched: 40, personalEncrypted: 3, personalTruncated: true,
                                                companyRooms: 2, failed: false)
        XCTAssertEqual(line, .plain(searched: 42, privateSkipped: 3, partial: true))
        let failed = ChatSearchCoverageLine.plain(personalSearched: nil, personalEncrypted: 0,
                                                  personalTruncated: false, companyRooms: 4, failed: true)
        XCTAssertEqual(failed, .plainFailed(searched: 4))
    }

    func testUnavailableDeviceCoverageDiffersFromAnEmptySearch() {
        XCTAssertNotEqual(ChatSearchCoverageLine.deviceUnavailable,
                          .device(privateChats: 0, earliestMatch: nil, partial: false))
    }
}
