import Foundation
import XCTest
import AtumNativeAPI
@testable import AtumRichText

/// The Matrix-HTML converter (`org.matrix.custom.html`) for every sender:
/// each element of the spec subset, its degradation, and its bounds.
final class MatrixHTMLTests: XCTestCase {
    private func value(_ html: String, limits: MatrixHTML.Limits = .people) -> AttributedString {
        guard let value = MatrixHTML.parse(html, limits: limits) else {
            XCTFail("no render for \(html)")
            return AttributedString()
        }
        return value
    }

    private func blocks(_ html: String) -> [MarkdownBlocks.Block] {
        MarkdownBlocks.blocks(value(html))
    }

    private func plain(_ text: AttributedString) -> String { String(text.characters) }

    /// The text of the runs that carry `key`.
    private func runs<K: AttributedStringKey>(_ value: AttributedString, _ key: K.Type) -> [(String, K.Value)] {
        value.runs.compactMap { run in run[key].map { (String(value[run.range].characters), $0) } }
    }

    private func intents(_ value: AttributedString, _ intent: InlinePresentationIntent) -> [String] {
        value.runs.filter { $0.inlinePresentationIntent?.contains(intent) == true }
            .map { String(value[$0.range].characters) }
    }

    // MARK: Inline

    func testInlineFormattingTags() {
        let text = value("<b>b</b> <strong>st</strong> <i>i</i> <em>em</em> <s>s</s> <del>d</del> " +
                         "<strike>k</strike> <code>c</code> <u>u</u> x<sup>2</sup> H<sub>2</sub>O")
        XCTAssertEqual(plain(text), "b st i em s d k c u x2 H2O")
        XCTAssertEqual(intents(text, .stronglyEmphasized), ["b", "st"])
        XCTAssertEqual(intents(text, .emphasized), ["i", "em"])
        XCTAssertEqual(intents(text, .strikethrough), ["s", "d", "k"])
        XCTAssertEqual(intents(text, .code), ["c"])
        XCTAssertEqual(runs(text, MatrixRichAttributes.Underline.self).map(\.0), ["u"])
        let scripts = runs(text, MatrixRichAttributes.Script.self)
        XCTAssertEqual(scripts.map(\.0), ["2", "2"])
        XCTAssertEqual(scripts.map(\.1), [.superscript, .subscript])
    }

    func testNestedInlineStylesCombine() {
        let text = value("<b>bold <i>both <u>all</u></i></b>")
        let all = text.runs.first { String(text[$0.range].characters) == "all" }
        XCTAssertEqual(all?.inlinePresentationIntent, [.stronglyEmphasized, .emphasized])
        XCTAssertEqual(all?[MatrixRichAttributes.Underline.self], true)
    }

    func testLineBreaksAndWhitespace() {
        XCTAssertEqual(plain(value("a<br>b<br />\nc")), "a\nb\nc")
        XCTAssertEqual(plain(value("  many   spaces\there  ")), "many spaces here")
        // Both mention HTML and formatted app messages carry literal line breaks.
        XCTAssertEqual(plain(value("one\ntwo <a href=\"https://matrix.to/#/@a:b.c\">A</a>")), "one\ntwo A")
        XCTAssertEqual(plain(value("one\ntwo", limits: .botAPI)), "one\ntwo")
        XCTAssertEqual(plain(value("non&nbsp;&nbsp;breaking")), "non\u{00A0}\u{00A0}breaking")
    }

    // MARK: Blocks

    func testParagraphsHeadingsAndRule() {
        let result = blocks("<h1>Một</h1><h2>Hai</h2><h6>Sáu</h6><p>đoạn <b>văn</b></p><hr><p>hết</p>")
        XCTAssertEqual(result.map(\.kind), [.heading(1), .heading(2), .heading(6), .paragraph, .rule, .paragraph])
        XCTAssertEqual(result.map { plain($0.text) }, ["Một", "Hai", "Sáu", "đoạn văn", "", "hết"])
        XCTAssertEqual(result.map(\.id), Array(result.indices))
    }

    func testTextAroundBlocksBecomesParagraphs() {
        let result = blocks("before<ul><li>item</li></ul>after")
        XCTAssertEqual(result.map(\.kind), [.paragraph, .listItem(marker: "•"), .paragraph])
        XCTAssertEqual(result.map { plain($0.text) }, ["before", "item", "after"])
    }

    func testBlockquoteAndElementStyleReplyQuote() {
        let result = blocks("<blockquote><p>quoted</p><p>twice</p></blockquote><p>answer</p>")
        XCTAssertEqual(result.map(\.kind), [.quote, .quote, .paragraph])
    }

    func testCodeBlockKeepsWhitespaceAndLabelsItsLanguage() {
        let result = blocks("<pre><code class=\"language-swift\">let a = 1\n\n    let b = &lt;2&gt;\n</code></pre>")
        XCTAssertEqual(result.map(\.kind), [.code])
        XCTAssertEqual(plain(result[0].text), "let a = 1\n\n    let b = <2>")
        XCTAssertEqual(result[0].language, "swift")
        XCTAssertFalse(result[0].text.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true },
                       "a code block is not also inline code")
        XCTAssertNil(blocks("<pre>plain</pre>")[0].language)
        XCTAssertNil(blocks("<pre><code class=\"language-<x>\">a</code></pre>")[0].language)
        XCTAssertNil(blocks("<pre><code class=\"language-\(String(repeating: "a", count: 40))\">a</code></pre>")[0]
            .language)
        // Markdown fences stay unlabelled, as before.
        XCTAssertNil(MarkdownBlocks.blocks(MessageMarkup.parse("```swift\nlet a = 1\n```"))[0].language)
    }

    func testListsNestOrderedStartAndContinuations() {
        let result = blocks("""
        <ul>
        <li>một
        <ul><li>hai<ol start="7"><li>bảy</li><li>tám</li></ol></li></ul>
        </li>
        <li><p>bốn</p><p>thêm về bốn</p></li>
        </ul>
        <ol><li>đầu</li><li>sau</li></ol>
        """)
        XCTAssertEqual(result.map(\.kind), [.listItem(marker: "•"), .listItem(marker: "•"),
                                            .listItem(marker: "7."), .listItem(marker: "8."),
                                            .listItem(marker: "•"), .continuation,
                                            .listItem(marker: "1."), .listItem(marker: "2.")])
        XCTAssertEqual(result.map(\.depth), [0, 1, 2, 2, 0, 0, 0, 0])
        XCTAssertEqual(result.map { plain($0.text) }, ["một", "hai", "bảy", "tám", "bốn", "thêm về bốn", "đầu", "sau"])
    }

    func testDeepListsCapTheirIndent() {
        var html = ""
        for level in 0..<8 { html += "<ul><li>level \(level)" }
        html += String(repeating: "</li></ul>", count: 8)
        let result = blocks(html)
        XCTAssertEqual(result.count, 8)
        XCTAssertEqual(result.map(\.depth).max(), MatrixHTML.maxListDepth - 1)
        XCTAssertEqual(plain(result[7].text), "level 7")
    }

    func testOrderedStartIsBounded() {
        XCTAssertEqual(blocks("<ol start=\"-4\"><li>a</li></ol>")[0].kind, .listItem(marker: "0."))
        XCTAssertEqual(blocks("<ol start=\"99999999\"><li>a</li></ol>")[0].kind, .listItem(marker: "999999."))
        XCTAssertEqual(blocks("<ol start=\"x\"><li>a</li></ol>")[0].kind, .listItem(marker: "1."))
    }

    func testTableWithCaptionHeaderAndColumns() {
        let result = blocks("""
        <table><caption>Bảng <b>giá</b></caption>
        <thead><tr><th>Gói</th><th>Giá</th><th>Ghi chú</th></tr></thead>
        <tbody><tr><td>A</td><td>1</td><td></td></tr><tr><td></td><td>2</td><td><i>rẻ</i></td></tr></tbody>
        </table>
        """)
        XCTAssertEqual(result.count, 4)
        XCTAssertEqual(result[0].kind, .caption)
        XCTAssertEqual(plain(result[0].text), "Bảng giá")
        guard case let .tableRow(header, isHeader) = result[1].kind,
              case let .tableRow(first, firstIsHeader) = result[2].kind,
              case let .tableRow(second, _) = result[3].kind else { return XCTFail("rows: \(result.map(\.kind))") }
        XCTAssertTrue(isHeader)
        XCTAssertFalse(firstIsHeader)
        XCTAssertEqual(header.map(plain), ["Gói", "Giá", "Ghi chú"])
        XCTAssertEqual(first.map(plain), ["A", "1", ""])
        XCTAssertEqual(second.map(plain), ["", "2", "rẻ"])
    }

    func testTableWithoutTheadTakesAThRowAsHeaderAndFlattensCellBlocks() {
        let result = blocks("<table><tr><th>K</th><th>V</th></tr><tr><td><p>a</p><p>b</p></td>" +
                            "<td><ul><li>x</li><li>y</li></ul></td></tr></table>")
        guard case let .tableRow(header, isHeader) = result[0].kind,
              case let .tableRow(cells, _) = result[1].kind else { return XCTFail("\(result.map(\.kind))") }
        XCTAssertTrue(isHeader)
        XCTAssertEqual(header.map(plain), ["K", "V"])
        XCTAssertEqual(cells.map(plain), ["a b", "x y"])
    }

    func testWideTablesJoinExtraCellsIntoTheLastColumn() {
        let cells = (1...14).map { "<td>\($0)</td>" }.joined()
        let result = blocks("<table><tr>\(cells)</tr></table>")
        guard case let .tableRow(row, _) = result[0].kind else { return XCTFail() }
        XCTAssertEqual(row.count, MatrixHTML.maxTableColumns)
        XCTAssertEqual(plain(row.last!), "12 13 14")
    }

    func testDetailsStartCollapsedBehindTheirSummary() {
        let result = blocks("<p>trước</p><details><summary>Xem <b>thêm</b></summary><p>ẩn</p>" +
                            "<details><summary>sâu</summary><p>sâu hơn</p></details></details><p>sau</p>")
        XCTAssertEqual(result.map { plain($0.text) }, ["trước", "Xem thêm", "ẩn", "sâu", "sâu hơn", "sau"])
        guard case let .summary(outer) = result[1].kind, case let .summary(inner) = result[3].kind else {
            return XCTFail("\(result.map(\.kind))")
        }
        XCTAssertNotEqual(outer, inner)
        XCTAssertEqual(result.map(\.collapsedBy), [[], [], [outer], [outer], [outer, inner], []])
        XCTAssertEqual(result[2].kind, .paragraph)
        XCTAssertTrue(result[1].text.runs.allSatisfy { $0[MatrixRichAttributes.BlockRole.self] == nil },
                      "block facts stay out of the drawn text")
    }

    func testDetailsWithoutASummaryShowOpen() {
        let result = blocks("<details><p>open</p></details>")
        XCTAssertEqual(result.map(\.kind), [.paragraph])
        XCTAssertEqual(result[0].collapsedBy, [])
    }

    // MARK: Attributes

    func testColoursAcceptOnlyRRGGBB() {
        let text = value("<font data-mx-color=\"#ff0000\">red</font> <span data-mx-bg-color=\"#00FF00\">bg</span> " +
                         "<span data-mx-color=\"red\">name</span> <span data-mx-color=\"#f00\">short</span> " +
                         "<span data-mx-color=\"#ff000080\">alpha</span> <span style=\"color:red\">css</span>")
        XCTAssertEqual(runs(text, MatrixRichAttributes.TextColor.self).map { "\($0.0)=\($0.1)" }, ["red=#FF0000"])
        XCTAssertEqual(runs(text, MatrixRichAttributes.BackgroundColor.self).map { "\($0.0)=\($0.1)" }, ["bg=#00FF00"])
        XCTAssertEqual(MatrixRichColor.validated("#12ab9F"), "#12AB9F")
        XCTAssertNil(MatrixRichColor.validated("#12ab9G"))
    }

    func testColourContrastRule() {
        let white = LookColorComponents(hex: "#FFFFFF")!
        let black = LookColorComponents(hex: "#000000")!
        XCTAssertTrue(MatrixRichColor.reads(LookColorComponents(hex: "#D00000")!, on: white))
        XCTAssertFalse(MatrixRichColor.reads(LookColorComponents(hex: "#FFFF00")!, on: white), "yellow on white")
        XCTAssertFalse(MatrixRichColor.reads(LookColorComponents(hex: "#000080")!, on: black), "navy on dark")
        XCTAssertTrue(MatrixRichColor.reads(LookColorComponents(hex: "#FFFF00")!, on: black))
    }

    func testSpoilerMarksItsRun() {
        let text = value("Kết thúc: <span data-mx-spoiler=\"lý do\">nhân vật chính thắng</span>.")
        XCTAssertEqual(plain(text), "Kết thúc: nhân vật chính thắng.")
        XCTAssertEqual(runs(text, MatrixRichAttributes.Spoiler.self).map(\.0), ["nhân vật chính thắng"])
    }

    // MARK: Degradation and safety

    func testReplyFallbackIsDropped() {
        let html = "<mx-reply><blockquote><a href=\"https://matrix.to/#/!r:s/$e\">In reply to</a> " +
            "<a href=\"https://matrix.to/#/@a:s\">@a:s</a><br>original</blockquote></mx-reply>the answer"
        XCTAssertEqual(blocks(html).map { plain($0.text) }, ["the answer"])
    }

    func testImagesNeverLoadAndLeaveOnlyTheirAltText() {
        let text = value("before <img src=\"https://tracker.example/p.png\" alt=\":party:\"> " +
                         "<img src=\"mxc://s/abc\"> after")
        XCTAssertEqual(plain(text), "before :party: after")
        XCTAssertTrue(text.runs.allSatisfy { $0.imageURL == nil && $0.link == nil })
        XCTAssertNil(MatrixHTML.parse("<img src=\"https://tracker.example/p.png\">"), "nothing visible: body")
    }

    func testUnknownElementsKeepTheirText() {
        let result = blocks("<marquee>moving <blink>text</blink></marquee><div>one</div><div>two</div>" +
                            "<ins>inserted</ins>")
        XCTAssertEqual(result.map { plain($0.text) }, ["moving text", "one", "two", "inserted"])
    }

    func testScriptsAndStylesGoWithTheirContent() {
        let text = value("safe<script>alert('x')</script><style>p{color:red}</style> text")
        XCTAssertEqual(plain(text), "safe text")
    }

    func testOnlyWebLinksSurvive() {
        let text = value("<a href=\"javascript:alert(1)\">js</a> <a href=\"data:text/html,x\">data</a> " +
                         "<a href=\"mxc://s/m\">mxc</a> <a href=\"https://user:pw@x.example\">creds</a> " +
                         "<a href=\" https://ok.example/a \">ok</a> <a href=\"http://plain.example\">http</a> " +
                         "<a>none</a>")
        XCTAssertEqual(plain(text), "js data mxc creds ok http none")
        XCTAssertEqual(text.runs.compactMap(\.link).map(\.absoluteString),
                       ["https://ok.example/a", "http://plain.example"])
    }

    func testBareWebAddressesAreLinkedButNotInCode() {
        let text = value("<p>xem https://atumplatform.com/moon</p><pre>https://in.code.test</pre>" +
                         "<p><code>https://inline.code.test</code></p>")
        XCTAssertEqual(text.runs.compactMap(\.link).map(\.absoluteString), ["https://atumplatform.com/moon"])
    }

    func testBoundsFallBackToTheBody() {
        let big = String(repeating: "a", count: 65_537)
        XCTAssertNil(MatrixHTML.parse(big))
        XCTAssertNotNil(MatrixHTML.parse(String(repeating: "a", count: 65_536)))
        XCTAssertNil(MatrixHTML.parse(String(repeating: "ă", count: 16_385), limits: .botAPI))
        XCTAssertEqual(String(MatrixHTML.parseBotAPI(String(repeating: "x", count: 16_385), fallback: "plain body")
            .characters), "plain body")
        let deep = String(repeating: "<b>", count: 200) + "deep" + String(repeating: "</b>", count: 200)
        XCTAssertNil(MatrixHTML.parse(deep), "nesting past the bound")
        let many = String(repeating: "<i>x</i>", count: 5_000)
        XCTAssertNil(MatrixHTML.parse(many), "too many elements")
        let deepDivs = String(repeating: "<div>", count: 60) + "x"
        XCTAssertNil(MatrixHTML.parse(deepDivs), "unclosed nesting counts too")
        XCTAssertNil(MatrixHTML.parse(""))
        XCTAssertNil(MatrixHTML.parse("<p>   </p>"))
    }

    func testMarkupInsideCommentsDoesNotCountTowardTheNestingBound() {
        let html = "<!--" + String(repeating: "<b>", count: 200) + "-->visible <b>bold</b>"
        XCTAssertEqual(plain(value(html)), "visible bold")
        XCTAssertNil(MatrixHTML.parse("<!-- open" + String(repeating: "<b>", count: 200)), "nothing visible")
    }

    func testListItemsWithoutClosingTagsDoNotTripTheNestingBound() {
        let html = "<ul>" + String(repeating: "<li>item", count: 100) + "</ul>"
        XCTAssertEqual(blocks(html).count, 100)
    }

    // MARK: Bot API

    func testBotAPIBulletsAndParagraphsKeepLineBreaksThroughBubbleProjection() {
        let html = "Daily update.\n\n• <b>Plans:</b> One.\n• <b>Energy:</b> Two.\n\nSummary."
        let text = MatrixHTML.parseBotAPI(html, fallback: "fallback")
        let blocks = MarkdownBlocks.blocks(text)
        XCTAssertEqual(blocks.map { plain($0.text) }, ["Daily update.\n\n• Plans: One.\n• Energy: Two.\n\nSummary."])
        XCTAssertEqual(intents(text, .stronglyEmphasized), ["Plans:", "Energy:"])
    }

    func testBotAPILineEndingsAcrossTagsAndExplicitBreaks() {
        let html = "<b>Heading</b>\r\n  First   line\rSecond<br>\nThird\n<i>Last</i>"
        let text = MatrixHTML.parseBotAPI(html, fallback: "fallback")
        XCTAssertEqual(plain(text), "Heading\nFirst line\nSecond\nThird\nLast")
        XCTAssertEqual(intents(text, .emphasized), ["Last"])
    }

    func testBotAPIHTMLRendersThroughTheConverter() {
        let value = MatrixHTML.parseBotAPI(
            "Choose <strong>one</strong>, <em>carefully</em>, then " +
                "<a href=\"https://moon.example/r#today\">open</a>.",
            fallback: "fallback"
        )
        XCTAssertEqual(String(value.characters), "Choose one, carefully, then open.")
        XCTAssertEqual(value.runs.compactMap(\.link).map(\.absoluteString), ["https://moon.example/r#today"])
        // An unsupported tag degrades on its own; the message is not replaced.
        let degraded = MatrixHTML.parseBotAPI("<b>keep</b> <marquee>this</marquee>", fallback: "fallback")
        XCTAssertEqual(String(degraded.characters), "keep this")
    }
}
