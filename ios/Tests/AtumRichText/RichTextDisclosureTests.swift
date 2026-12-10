import Foundation
import XCTest
import AtumNativeAPI
@testable import AtumRichText

/// The reader's opened sections and revealed spoilers, shared by the drawn
/// text and VoiceOver's link actions.
final class RichTextDisclosureTests: XCTestCase {
    private func blocks(_ html: String) -> [MarkdownBlocks.Block] {
        MarkdownBlocks.blocks(MatrixHTML.parse(html)!)
    }

    private let html = "<p><a href=\"https://open.example\">open</a> " +
        "<span data-mx-spoiler><a href=\"https://spoiler.example\">secret</a></span></p>" +
        "<details><summary>More</summary><p><a href=\"https://inside.example\">inside</a></p></details>"

    func testLinksInClosedSectionsAndHiddenSpoilersAreNotReachable() {
        let blocks = blocks(html)
        let source = RichTextDisclosure.source(of: blocks)
        XCTAssertNotEqual(source, 0)
        var state = RichTextDisclosure()
        XCTAssertEqual(state.links(in: blocks, source: source).map(\.url.absoluteString), ["https://open.example"])
        XCTAssertEqual(state.visible(blocks, source: source).count, 2, "paragraph and summary")

        state.reveal(block: blocks[0].id, source: source)
        state.toggle(blocks[1].summaryID!, source: source)
        XCTAssertEqual(state.links(in: blocks, source: source).map(\.url.absoluteString),
                       ["https://open.example", "https://spoiler.example", "https://inside.example"])
        XCTAssertEqual(state.links(in: blocks, source: source).map(\.text), ["open", "secret", "inside"])

        state.toggle(blocks[1].summaryID!, source: source)
        XCTAssertEqual(state.visible(blocks, source: source).count, 2, "closes again")
    }

    func testAnEditStartsClosedAndHiddenEvenWithReusedIdentities() {
        let first = blocks(html)
        let firstSource = RichTextDisclosure.source(of: first)
        var state = RichTextDisclosure()
        state.reveal(block: first[0].id, source: firstSource)
        state.toggle(first[1].summaryID!, source: firstSource)

        let edited = blocks(html.replacingOccurrences(of: "inside.example", with: "new.example")
            .replacingOccurrences(of: "spoiler.example", with: "other.example"))
        XCTAssertEqual(edited.map(\.id), first.map(\.id), "the converter reuses block and section identities")
        let editedSource = RichTextDisclosure.source(of: edited)
        XCTAssertNotEqual(editedSource, firstSource)
        XCTAssertFalse(state.isRevealed(block: edited[0].id, source: editedSource))
        XCTAssertFalse(state.isOpen(edited[1].summaryID!, source: editedSource))
        XCTAssertEqual(state.links(in: edited, source: editedSource).map(\.url.absoluteString), ["https://open.example"])
    }

    func testMarkdownHasNoDisclosureState() {
        XCTAssertEqual(RichTextDisclosure.source(of: MarkdownBlocks.blocks(MessageMarkup.parse("# a\n\n- b [c](https://c.example)"))), 0)
    }
}

private extension MarkdownBlocks.Block {
    var summaryID: Int? {
        if case let .summary(id) = kind { return id }
        return nil
    }
}
