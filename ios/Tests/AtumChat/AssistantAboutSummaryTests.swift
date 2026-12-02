import XCTest
@testable import AtumChat

/// The card's About text, ported from desktop
/// `shared/matrix-assistant-about.test.ts` at `1675822c` (W4-UI-B).
final class AssistantAboutSummaryTests: XCTestCase {
    private func template(_ what: String) -> String {
        AssistantAboutSummary.text(kind: .template, what: what, instructions: "")
    }

    private func custom(_ instructions: String) -> String {
        AssistantAboutSummary.text(kind: .custom, what: "", instructions: instructions)
    }

    func testKeepsTheTemplateFieldAsWrittenProse() {
        let text = "Keeps my calendar tidy, drafts replies to work email and reminds me before meetings."
        XCTAssertEqual(template(text), text)
    }

    func testTakesOnlyTheFirstProseParagraphOfAHandWrittenPersona() {
        XCTAssertEqual(custom("## Role\n\nYou are Lan, Minh's research partner.\n\n## Rules\n\nKeep citations exact."),
                       "You are Lan, Minh's research partner.")
    }

    func testStripsMarkdownMarks() {
        XCTAssertEqual(template("> Handles **work email** and `calendar` for _Minh_, see [the docs](https://example.test)."),
                       "Handles work email and calendar for Minh, see the docs.")
    }

    func testKeepsSnakeCaseAndMathLikeWords() {
        XCTAssertEqual(template("Watches the shopee_orders sheet, 2 * 3 times a day."),
                       "Watches the shopee_orders sheet, 2 * 3 times a day.")
    }

    func testReadsAListAsOneLineOfItems() {
        XCTAssertEqual(template("- Keeps my calendar\n- Drafts replies\n- Reminds me before meetings"),
                       "Keeps my calendar · Drafts replies · Reminds me before meetings")
    }

    func testDropsCodeBlocksCommandsAndPathOnlyLines() {
        let source = "```bash\nnpm run build\n```\n\n~/Projects/atum/notes.md\n$ ls -la\n    indented code\n"
            + "Looks after the supplier orders.\n`/var/log/app.log`"
        XCTAssertEqual(custom(source), "Looks after the supplier orders.")
    }

    func testIsEmptyWhenThereIsNothingToRead() {
        XCTAssertEqual(template(""), "")
        XCTAssertEqual(custom("# Heading only\n\n```\ncode\n```\n"), "")
    }

    func testJoinsChineseAndJapaneseLinesWithoutSpaces() {
        XCTAssertEqual(template("帮我整理日程，\n回复工作邮件。"), "帮我整理日程，回复工作邮件。")
        XCTAssertEqual(template("毎朝の予定を\nまとめます。"), "毎朝の予定をまとめます。")
    }

    func testKeepsVietnameseDiacriticsAndCollapsesWhitespace() {
        XCTAssertEqual(template("  Lo   lịch họp\nvà email   công việc.  "), "Lo lịch họp và email công việc.")
    }

    func testCutsAVeryLongTextAtAWordWithAnEllipsis() {
        let summary = template(String(repeating: "word ", count: 200) + "end")
        XCTAssertLessThanOrEqual(summary.count, AssistantAboutSummary.maxCharacters + 1)
        XCTAssertTrue(summary.hasSuffix("word…"), summary)
    }

    func testReadsAParsedPersonaOfEachKind() {
        let lan = AssistantPersonaPolicy.parse("# Lan\n\n## Who you are\n\nĐiềm tĩnh.\n\n## What you do\n\nLo lịch họp.")
        XCTAssertEqual(AssistantAboutSummary.text(lan), "Lo lịch họp.")
        let mai = AssistantPersonaPolicy.parse(
            "# Mai\n\nYou are Mai, a hand-written research partner.\n\n## Rules\n\nKeep citations exact.")
        XCTAssertEqual(AssistantAboutSummary.text(mai), "You are Mai, a hand-written research partner.")
        XCTAssertEqual(AssistantAboutSummary.text(kind: .primary, what: "You can do real work.\n\nBe warm and brief.",
                                                  instructions: ""),
                       "You can do real work.")
    }
}
