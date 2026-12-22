import CoreText
import XCTest
@testable import AtumChat

/// Long messages fold (owner, 2026-11-11; `MessageFold`).
final class MessageFoldTests: XCTestCase {
    private func message(_ id: String, own: Bool = false) -> ChatRow {
        ChatRow(item: ChatItem(id: id, kind: .message, sender: own ? "@me:atum" : "@atum:atum", isOwn: own,
                               eventOrTransactionId: .event(id), body: id))
    }

    private func progress(_ id: String, _ phase: ChatProgress.Phase) -> ChatRow {
        var item = ChatItem(id: id, kind: .notice, sender: "@atum:atum", eventOrTransactionId: .event(id), body: "…")
        item.progress = ChatProgress(phase: phase)
        return ChatRow(item: item)
    }

    private let typing = ChatRow(item: ChatItem(id: "atum.typing", kind: .typing(names: ["Atum"])))

    func testAMessageFoldsByHeightAtAboutTwoScreens() {
        // An iPhone 15's window and body text: 852 pt, 21 pt lines.
        let rule = MessageFold.rule(screenHeight: 852, lineHeight: 21)
        XCTAssertEqual(rule.foldedLines, 71, "folded, it shows about 1.75 screens (WhatsApp runs almost two)")
        XCTAssertEqual(rule.foldsAfterLines, 91, "it folds past about 2.25 screens")
        XCTAssertFalse(rule.isLong(lines: 91))
        XCTAssertTrue(rule.isLong(lines: 92))
        XCTAssertFalse(rule.isLong(lines: 20), "the old 20-line threshold no longer folds anything")
        XCTAssertGreaterThanOrEqual(rule.foldsAfterLines - rule.foldedLines, MessageFold.minimumHiddenLines,
                                    "a fold always hides several lines")
    }

    func testTheRuleFollowsTheWindowAndTheTextSize() {
        let phone = MessageFold.rule(screenHeight: 852, lineHeight: 21)
        let pad = MessageFold.rule(screenHeight: 1366, lineHeight: 21)
        XCTAssertGreaterThan(pad.foldedLines, phone.foldedLines, "a taller window shows more before the fold")
        let large = MessageFold.rule(screenHeight: 852, lineHeight: 42)
        XCTAssertEqual(Double(large.foldedLines) * 42, Double(phone.foldedLines) * 21, accuracy: 42,
                       "larger text: fewer lines, about the same height")
    }

    func testAShortWindowStillFoldsWithSlack() {
        let tiny = MessageFold.rule(screenHeight: 120, lineHeight: 60)
        XCTAssertEqual(tiny.foldedLines, MessageFold.minimumFoldedLines)
        XCTAssertEqual(tiny.foldsAfterLines, MessageFold.minimumFoldedLines + MessageFold.minimumHiddenLines)
        XCTAssertEqual(MessageFold.rule(screenHeight: 0, lineHeight: 0), tiny, "no window yet: the floor")
    }

    func testEstimatedLinesCountsNewlinesAndWrappingWithoutTextKit() {
        XCTAssertEqual(MessageFold.estimatedLines(in: "", width: 300, fontSize: 17), 0)
        XCTAssertEqual(MessageFold.estimatedLines(in: "Hello", width: 300, fontSize: 17), 1)
        XCTAssertEqual(MessageFold.estimatedLines(in: "a\nb\nc", width: 300, fontSize: 17), 3)
        let long = String(repeating: "word ", count: 200)
        XCTAssertGreaterThan(MessageFold.estimatedLines(in: long, width: 280, fontSize: 17), 20)
    }

    /// Show more must not reflow what was read (owner, 2026-12-11). The fold
    /// lays the full text out once at the bubble's one width and clips it:
    /// with CoreText standing in for the text system, the lines a clip shows
    /// are the open layout's first lines, break for break. Laid out a space
    /// narrower (the trimmed width a folded bubble used to get), the breaks
    /// move: the reflow the reader saw.
    func testTheFoldedLinesAreThePrefixOfTheOpenLayout() {
        let font = CTFontCreateWithName("Helvetica" as CFString, 17, nil)
        let lineHeight = (CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)).rounded(.up)
        let text = (1...60).map { index in
            "Dòng \(index): " + Array(repeating: "một hai ba bốn năm", count: index % 5 + 2).joined(separator: " ")
        }.joined(separator: "\n")
        let rule = MessageFold.rule(screenHeight: 400, lineHeight: Double(lineHeight))
        let foldHeight = CGFloat(rule.foldedLines) * lineHeight
        var reflowsWhenTrimmed = false
        for width in stride(from: 240.0, through: 340.0, by: 7.0) {
            let open = Self.lineRanges(text, font: font, width: width, height: 100_000)
            let folded = Self.lineRanges(text, font: font, width: width, height: foldHeight)
            XCTAssertGreaterThan(open.count, folded.count, "the fold hides lines at \(width)")
            XCTAssertFalse(folded.isEmpty)
            XCTAssertEqual(folded, Array(open.prefix(folded.count)), "same breaks above the fold at \(width)")
            let trimmed = Self.lineRanges(text, font: font, width: width - 6, height: foldHeight)
            if trimmed != folded { reflowsWhenTrimmed = true }
        }
        XCTAssertTrue(reflowsWhenTrimmed, "a space's trim moves line breaks somewhere in the range")
    }

    /// Each laid-out line's character range, for `text` in a `width` by
    /// `height` box.
    private static func lineRanges(_ text: String, font: CTFont, width: CGFloat, height: CGFloat) -> [Range<Int>] {
        let attributed = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        let setter = CTFramesetterCreateWithAttributedString(attributed)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: height), transform: nil)
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), path, nil)
        let lines = CTFrameGetLines(frame) as? [CTLine] ?? []
        return lines.map { line in
            let range = CTLineGetStringRange(line)
            return range.location..<(range.location + range.length)
        }
    }

    func testLinesAreCountedFromTheRenderedHeight() {
        XCTAssertEqual(MessageFold.lines(height: 22 * 20, lineHeight: 22), 20)
        XCTAssertEqual(MessageFold.lines(height: 22 * 21 + 8, lineHeight: 22), 21, "block spacing rounds away")
        XCTAssertEqual(MessageFold.lines(height: 100, lineHeight: 0), 0)
    }

    func testAFinalLongMessageStartsFolded() {
        let book = MessageFoldBook()
        XCTAssertTrue(book.isFolded("$a", isLong: true, isGrowing: false))
        XCTAssertFalse(book.isFolded("$a", isLong: false, isGrowing: false), "short messages never fold")
        XCTAssertTrue(MessageFoldBook.showsToggle(isLong: true, isGrowing: false))
        XCTAssertFalse(MessageFoldBook.showsToggle(isLong: false, isGrowing: false))
    }

    func testAGrowingMessageNeverFoldsAndFoldsOnceFinal() {
        var book = MessageFoldBook()
        XCTAssertFalse(book.isFolded("$a", isLong: true, isGrowing: true))
        XCTAssertFalse(MessageFoldBook.showsToggle(isLong: true, isGrowing: true), "no toggle while streaming")
        book.readerSees([], among: ["$a"])
        XCTAssertFalse(book.isFolded("$a", isLong: true, isGrowing: true), "still growing: still open")
        XCTAssertTrue(book.isFolded("$a", isLong: true, isGrowing: false),
                      "seen growing (owner, 2026-11-12): it folds once final")
        XCTAssertTrue(MessageFoldBook.showsToggle(isLong: true, isGrowing: false), "Show more is offered")
        book.toggle("$a", wasFolded: true)
        XCTAssertFalse(book.isFolded("$a", isLong: true, isGrowing: false), "the reader can open it")
    }

    func testOpeningOneMessageLeavesTheNextLiveAnswerFolded() {
        var book = MessageFoldBook()
        book.toggle("$a", wasFolded: true)
        book.readerSees([], among: ["$b"])
        XCTAssertFalse(book.isFolded("$b", isLong: true, isGrowing: true))
        XCTAssertTrue(book.isFolded("$b", isLong: true, isGrowing: false), "the next long answer folds")
        XCTAssertFalse(book.isFolded("$a", isLong: true, isGrowing: false), "the opened one stays open")
    }

    func testAMessageBeingReadBelowItsFoldStaysOpenOnceFinal() {
        var book = MessageFoldBook()
        book.readerSees(["$a"], among: ["$a", "$b"])
        XCTAssertFalse(book.isFolded("$a", isLong: true, isGrowing: false),
                       "the reader was reading below its fold line when it became final")
        XCTAssertTrue(book.isFolded("$b", isLong: true, isGrowing: false))
        // Once final, it is no longer growing and later passes leave it alone.
        book.readerSees([], among: ["$c"])
        XCTAssertFalse(book.isFolded("$a", isLong: true, isGrowing: false))
        XCTAssertTrue(MessageFoldBook.showsToggle(isLong: true, isGrowing: false), "Show less is offered")
        book.toggle("$a", wasFolded: false)
        XCTAssertTrue(book.isFolded("$a", isLong: true, isGrowing: false), "the reader can still fold it")
    }

    func testOnlyTheLastPassBeforeFinalCounts() {
        var book = MessageFoldBook()
        book.readerSees(["$a"], among: ["$a"])
        book.readerSees([], among: ["$a"])
        XCTAssertTrue(book.isFolded("$a", isLong: true, isGrowing: false), "the reader scrolled away before it ended")
    }

    func testTheReadersChoiceIsKeptPerEvent() {
        var book = MessageFoldBook()
        book.toggle("$a", wasFolded: true)
        XCTAssertFalse(book.isFolded("$a", isLong: true, isGrowing: false))
        XCTAssertTrue(book.isFolded("$b", isLong: true, isGrowing: false), "other messages keep their own state")
        book.readerSees(["$a"], among: ["$a"])
        book.toggle("$a", wasFolded: false)
        book.readerSees(["$a"], among: ["$a"])
        XCTAssertTrue(book.isFolded("$a", isLong: true, isGrowing: false), "a later growing pass does not undo a choice")
        book.toggle("$a", wasFolded: true)
        book.readerSees([], among: ["$a"])
        XCTAssertFalse(book.isFolded("$a", isLong: true, isGrowing: false), "nor does a pass that saw nothing")
    }

    func testMessagesAfterMyNewestWhileTheAgentWorksAreGrowing() {
        let rows = [message("$old"), message("$q", own: true), message("$interim"), message("$answer"), typing]
        XCTAssertEqual(MessageFold.growingIDs(in: rows), ["$interim", "$answer"])
    }

    func testALiveWorkingLineCountsAsWorkingButASettledOneDoesNot() {
        XCTAssertEqual(MessageFold.growingIDs(in: [message("$q", own: true), message("$a"), progress("$p", .working)]),
                       ["$a"])
        XCTAssertEqual(MessageFold.growingIDs(in: [message("$q", own: true), message("$a"), progress("$p", .settled)]),
                       [])
    }

    func testNothingGrowsWhenTheAgentIsIdle() {
        XCTAssertEqual(MessageFold.growingIDs(in: [message("$q", own: true), message("$a")]), [])
        XCTAssertEqual(MessageFold.growingIDs(in: [message("$a"), typing, message("$q", own: true)]), [],
                       "typing before my newest message is someone else's turn")
    }

    func testTheToggleWordsCoverEveryLocale() {
        XCTAssertEqual(Set(MessageFoldPendingCopy.locales), ["en", "ja", "vi", "zh", "zh-Hant"])
        for locale in MessageFoldPendingCopy.locales {
            for key in MessageFoldPendingCopy.Key.allCases {
                let word = MessageFoldPendingCopy.text(key, locale: locale)
                XCTAssertFalse(word.isEmpty)
                XCTAssertNotEqual(word, key.rawValue, "\(locale) \(key)")
            }
            XCTAssertNotEqual(MessageFoldPendingCopy.text(.showMore, locale: locale),
                              MessageFoldPendingCopy.text(.showLess, locale: locale))
        }
        XCTAssertEqual(MessageFoldPendingCopy.text(.showMore, locale: "en"), "Show more")
        XCTAssertEqual(MessageFoldPendingCopy.text(.showLess, locale: "vi"), "Thu gọn")
        XCTAssertEqual(MessageFoldPendingCopy.text(.showMore, locale: "fr"), "Show more", "English otherwise")
        XCTAssertEqual(MessageFoldPendingCopy.Key.showMore.exportKey, "src.matrix.mobile-copy.mobileChatCopy.showMore")
    }
}
