import XCTest
@testable import AtumChat

/// What a message's fold measures and files its answer under.
final class MessageFoldSourceTests: XCTestCase {
    func testMarkdownAndPlainMessagesKeepTodaysMeasure() {
        let theirs = MessageFoldSource.of(ChatItem(id: "a", kind: .message, body: "**hi**"), hasParse: true)
        XCTAssertTrue(theirs.measuresBlocks)
        XCTAssertEqual(theirs.text, "**hi**")
        XCTAssertEqual(theirs.key, "**hi**".hashValue)
        XCTAssertTrue(theirs.allowsTextShortcut)
        XCTAssertTrue(theirs.cacheable)
        let mine = MessageFoldSource.of(ChatItem(id: "b", kind: .message, isOwn: true, body: "typed"), hasParse: false)
        XCTAssertFalse(mine.measuresBlocks, "my plain text is measured as text")
        XCTAssertEqual(mine.key, "typed".hashValue)
    }

    func testMyOwnMatrixHTMLIsMeasuredFromItsBlocksOnceParsed() {
        var item = ChatItem(id: "c", kind: .message, isOwn: true, body: "short")
        item.formattedHTML = "<ul><li>short</li></ul>"
        XCTAssertFalse(MessageFoldSource.of(item, hasParse: false).measuresBlocks, "drawn plain until parsed")
        let parsed = MessageFoldSource.of(item, hasParse: true)
        XCTAssertTrue(parsed.measuresBlocks)
        XCTAssertFalse(parsed.allowsTextShortcut, "a short body does not decide an HTML message")
    }

    func testAFormattingOnlyEditIsMeasuredAgain() {
        var item = ChatItem(id: "d", kind: .message, body: "same words")
        item.formattedHTML = "<p>same words</p>"
        let before = MessageFoldSource.of(item, hasParse: true)
        item.formattedHTML = "<details><summary>same</summary><p>words</p></details>"
        let after = MessageFoldSource.of(item, hasParse: true)
        XCTAssertEqual(before.text, after.text)
        XCTAssertNotEqual(before.key, after.key)
    }
}
