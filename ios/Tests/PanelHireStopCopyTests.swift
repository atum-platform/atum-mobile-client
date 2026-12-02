import AtumChat
import AtumDesign
import XCTest

/// W4-UI-B: the wave 4 catch-up words the panel, hire sheet, persona About
/// and Stop now read resolve from the pin in every locale, with their
/// arguments, and pick desktop's branches.
final class PanelHireStopCopyTests: XCTestCase {
    private let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    func testDeskMoreRoutinesPicksDesktopsBranches() throws {
        let copy = try AtumCopy()
        func line(_ remaining: Int64?, _ locale: String) throws -> String {
            let more = try XCTUnwrap(AgentDeskPolicy.moreRoutines(truncated: true, remaining: remaining))
            return try copy.text(more.key, locale: locale, arguments: [.number(more.count)])
        }
        XCTAssertEqual(try line(3, "en"), "+3 more")
        XCTAssertEqual(try line(1, "en"), "+1 more")
        XCTAssertEqual(try line(0, "en"), "More routines available")
        XCTAssertEqual(try line(nil, "en"), "More routines available")
        XCTAssertEqual(try line(3, "vi"), "+thêm 3 việc")
        XCTAssertEqual(try line(nil, "vi"), "Còn việc định kỳ khác")
        for locale in locales {
            XCTAssertTrue(try line(7, locale).contains("7"), locale)
            XCTAssertFalse(try line(nil, locale).isEmpty, locale)
        }
    }

    func testPersonaAboutHireAndStopWordsResolve() throws {
        let copy = try AtumCopy()
        let card = "src.matrix.assistant-card.copy.assistantCardCopies."
        for locale in locales {
            for key in [card + "sectionAbout", card + "aboutEdit", card + "aboutEmpty",
                        "src.matrix.roster-create-copy.copies.makeYourOwn",
                        ChatCopyKey.stopTargetUnavailable.rawValue] {
                XCTAssertFalse(try copy.text(key, locale: locale).isEmpty, "\(locale) \(key)")
            }
            for key in [card + "editorTitle", card + "editorWhat"] {
                XCTAssertTrue(try copy.text(key, locale: locale, arguments: [.text("Lan")]).contains("Lan"),
                              "\(locale) \(key)")
            }
        }
        XCTAssertEqual(try copy.text(card + "editorTitle", locale: "en", arguments: [.text("Lan")]), "About Lan")
        XCTAssertEqual(try copy.text("src.matrix.roster-create-copy.copies.makeYourOwn", locale: "vi"), "Tự tạo trợ lý")
        XCTAssertEqual(try copy.text(ChatCopyKey.stopTargetUnavailable.rawValue, locale: "en"),
                       "Stop target unavailable")
    }

    /// Every coded notice's fallback sentence resolves, and a body-less
    /// `turn_limit` reads desktop's exact words.
    func testEveryStatusCodesSentenceResolvesInEveryLocale() throws {
        let copy = try AtumCopy()
        for locale in locales {
            for status in ChatTurnStatus.allCases {
                let line = ChatTurnStatus.noticeLine(status: status, body: "") { key, argument in
                    try? copy.text(key, locale: locale, arguments: argument.map { [.text($0)] } ?? [])
                }
                XCTAssertFalse(line?.isEmpty ?? true, "\(locale) \(status)")
            }
        }
        XCTAssertEqual(ChatTurnStatus.noticeLine(status: .turnLimit, body: "") { key, _ in
            try? copy.text(key, locale: "en")
        }, "I used the full limit for one answer. Send “continue” and I’ll pick up where I stopped.")
    }
}
