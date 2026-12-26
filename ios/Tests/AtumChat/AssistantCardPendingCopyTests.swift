import XCTest
@testable import AtumChat

/// Assistant card skill labels, layout rules, and remaining unpinned
/// "where it lives" copy (`AgentHomePendingCopy.Key.unnamedMac`).
final class AssistantCardPendingCopyTests: XCTestCase {
    func testRoutinePendingKeysExposePinnedExportPaths() {
        for key in AssistantRoutinePendingCopy.Key.allCases {
            XCTAssertTrue(key.exportKey.hasPrefix("src.matrix.assistant-card.copy.assistantCardCopies."), key.rawValue)
        }
    }

    func testSkillNamesReadLikeDesktop() {
        XCTAssertEqual(AssistantSkillLabel.label("google-calendar"), "Google calendar")
        XCTAssertEqual(AssistantSkillLabel.label("web_search"), "Web search")
        XCTAssertEqual(AssistantSkillLabel.label("  deep--research__notes "), "Deep research notes")
        XCTAssertEqual(AssistantSkillLabel.label("Already Nice"), "Already Nice")
        XCTAssertEqual(AssistantSkillLabel.label("---"), "---")
    }

    func testCardRowsShowSkillsOnlyWhenThereAreAny() {
        XCTAssertFalse(AssistantCardLayout.showsSkills(count: 0))
        XCTAssertTrue(AssistantCardLayout.showsSkills(count: 3))
    }
}

/// D-8: `unnamedMac` ("Another Mac", `place("")`) stays pending because desktop
/// expresses it as a function; the other 22 keys are pinned in `AtumDesign`.
final class AgentHomePendingCopyTests: XCTestCase {
    private let vietnamese = CharacterSet(charactersIn: "ăâđêôơưạảấầẩẫậắằẳẵặẹẻẽếềểễệỉịọỏốồổỗộớờởỡợụủứừửữựỳỵỷỹ")

    func testUnnamedMacIsWrittenInEveryLocale() {
        for locale in AgentHomePendingCopy.locales {
            let value = AgentHomePendingCopy.text(.unnamedMac, locale: locale)
            XCTAssertFalse(value.isEmpty, locale)
            XCTAssertNotEqual(value, AgentHomePendingCopy.Key.unnamedMac.rawValue, "\(locale) fell through")
            if locale != "vi" {
                XCTAssertNil(value.lowercased().rangeOfCharacter(from: vietnamese), "\(locale): \(value)")
            }
            if ["ja", "zh", "zh-Hant"].contains(locale) {
                XCTAssertNotEqual(value, AgentHomePendingCopy.text(.unnamedMac, locale: "en"),
                                  "\(locale) is English")
            }
        }
    }

    func testExportKeyMappingsMatchDesktop() {
        XCTAssertEqual(AgentHomePendingCopy.text(.unnamedMac, locale: "zh-Hant"), "另一部 Mac")
        XCTAssertNil(AgentHomePendingCopy.exportKey(.unnamedMac))
        XCTAssertEqual(AgentHomePendingCopy.exportKey(.refusalCatalogStale),
                       "src.matrix.agent-home-copy.words.refusals.catalog_stale")
    }
}
