import Foundation
import XCTest
import AtumNativeAPI
@testable import AtumRichText

/// Golden output of the Bot API HTML path for the tag set the platform sends
/// today (`b strong i em u s del code pre blockquote p br`, spoiler span,
/// safe `a href`), recorded from the `NSAttributedString` HTML reader before
/// the path moved to the shared Matrix-HTML converter. The converter must
/// keep every word, its inline style and its link; block structure may only
/// get richer (a quote bar, a code box), never lose a line.
final class BotAPIHTMLGoldenTests: XCTestCase {
    private func render(_ html: String, fallback: String) -> AttributedString {
        MatrixHTML.parseBotAPI(html, fallback: fallback)
    }

    /// Non-blank text per line, block by block.
    private func lines(_ value: AttributedString) -> [String] {
        MarkdownBlocks.blocks(value).flatMap { block in
            String(block.text.characters).split(separator: "\n").map {
                $0.trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty }
        }
    }

    /// Maximal stretches of visible characters with one inline style and
    /// one link. A code block counts as inline code.
    private func styled(_ value: AttributedString) -> [String] {
        var groups: [(text: String, key: String)] = []
        for block in MarkdownBlocks.blocks(value) {
            let isCode = block.kind == .code
            for run in block.text.runs {
                var intent = run.inlinePresentationIntent?.rawValue ?? 0
                if isCode { intent |= InlinePresentationIntent.code.rawValue }
                let key = "\(intent)|\(run.link?.absoluteString ?? "-")"
                let visible = String(block.text[run.range].characters).filter { !$0.isWhitespace }
                guard !visible.isEmpty else { continue }
                if groups.last?.key == key {
                    groups[groups.count - 1].text += visible
                } else {
                    groups.append((visible, key))
                }
            }
        }
        return groups.map { "\($0.text)|\($0.key)" }
    }

    private struct Golden {
        let html: String
        let lines: [String]
        let styled: [String]
        /// Inline-only input: the whole text is unchanged too.
        let exactText: String?
    }

    private let goldens: [Golden] = [
        Golden(html: "Choose <strong>one</strong>, <em>carefully</em>, then " +
                     "<a href=\"https://moon.example/r#today\">open</a>.",
               lines: ["Choose one, carefully, then open."],
               styled: ["Choose|0|-", "one|2|-", ",|0|-", "carefully|1|-", ",then|0|-",
                        "open|0|https://moon.example/r#today", ".|0|-"],
               exactText: "Choose one, carefully, then open."),
        Golden(html: "<b>bold</b> <i>it</i> <u>under</u> <s>s</s> <del>d</del> <code>c</code>",
               lines: ["bold it under s d c"],
               styled: ["bold|2|-", "it|1|-", "under|0|-", "sd|32|-", "c|4|-"],
               exactText: "bold it under s d c"),
        Golden(html: "<p>first</p><p>second</p>",
               lines: ["first", "second"], styled: ["firstsecond|0|-"], exactText: nil),
        Golden(html: "line<br>two<br/>three<br />four",
               lines: ["line", "two", "three", "four"], styled: ["linetwothreefour|0|-"],
               exactText: "line\ntwo\nthree\nfour"),
        Golden(html: "<blockquote>quoted <b>bit</b></blockquote>after",
               lines: ["quoted bit", "after"], styled: ["quoted|0|-", "bit|2|-", "after|0|-"], exactText: nil),
        Golden(html: "<pre>let a = 1\n  let b = 2</pre>",
               lines: ["let a = 1", "let b = 2"], styled: ["leta=1letb=2|4|-"], exactText: nil),
        Golden(html: "<pre><code>x &lt; y &amp;&amp; z</code></pre>",
               lines: ["x < y && z"], styled: ["x<y&&z|4|-"], exactText: nil),
        Golden(html: "Hidden <span data-mx-spoiler>secret</span> end",
               lines: ["Hidden secret end"], styled: ["Hiddensecretend|0|-"],
               exactText: "Hidden secret end"),
        Golden(html: "See https://atumplatform.com/moon now",
               lines: ["See https://atumplatform.com/moon now"],
               styled: ["See|0|-", "https://atumplatform.com/moon|0|https://atumplatform.com/moon", "now|0|-"],
               exactText: "See https://atumplatform.com/moon now"),
        Golden(html: "<a href=\"https://a.example/x?y=1&amp;z=2\">q</a>",
               lines: ["q"], styled: ["q|0|https://a.example/x?y=1&z=2"], exactText: "q"),
        // App formatters use literal newlines between lines of inline HTML.
        Golden(html: "  spaced   text \n with newline  ",
               lines: ["spaced text", "with newline"], styled: ["spacedtextwithnewline|0|-"],
               exactText: "spaced text\nwith newline"),
        Golden(html: "<strong>Đặt <em>lịch</em></strong> 🌗",
               lines: ["Đặt lịch 🌗"], styled: ["Đặt|2|-", "lịch|3|-", "🌗|0|-"], exactText: "Đặt lịch 🌗"),
        Golden(html: "<p>a</p>\n<p>b</p>", lines: ["a", "b"], styled: ["ab|0|-"], exactText: nil),
    ]

    func testTodaysTagSetKeepsEveryWordStyleAndLink() {
        for golden in goldens {
            let value = render(golden.html, fallback: "FALLBACK")
            XCTAssertEqual(lines(value), golden.lines, golden.html)
            XCTAssertEqual(styled(value), golden.styled, golden.html)
            if let exact = golden.exactText {
                XCTAssertEqual(String(value.characters), exact, golden.html)
            }
            XCTAssertTrue(value.runs.allSatisfy { $0.imageURL == nil }, golden.html)
        }
    }

    func testAnImageOnlyMessageFallsBackToItsBody() {
        let value = render("<img src=\"https://tracker.example/private.png\">", fallback: "Safe fallback")
        XCTAssertEqual(String(value.characters), "Safe fallback")
        XCTAssertTrue(value.runs.allSatisfy { $0.imageURL == nil })
    }
}
