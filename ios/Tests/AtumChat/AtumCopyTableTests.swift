import Foundation
import XCTest
@testable import AtumChat

final class AtumCopyTableTests: XCTestCase {
    private enum SampleKey: String, Hashable {
        case greeting
        case farewell
    }

    func testLocaleNormalizationMatchesAllSupportedSpellings() {
        XCTAssertEqual(AtumCopyTable.normalizeLocale("en"), "en")
        XCTAssertEqual(AtumCopyTable.normalizeLocale("en_US"), "en")
        XCTAssertEqual(AtumCopyTable.normalizeLocale("vi-VN"), "vi")
        XCTAssertEqual(AtumCopyTable.normalizeLocale("ja_JP"), "ja")
        XCTAssertEqual(AtumCopyTable.normalizeLocale("ko-KR"), "ko")
        XCTAssertEqual(AtumCopyTable.normalizeLocale("zh"), "zh")
        XCTAssertEqual(AtumCopyTable.normalizeLocale("zh-Hans"), "zh")
        XCTAssertEqual(AtumCopyTable.normalizeLocale("zh-Hans-CN"), "zh")
        XCTAssertEqual(AtumCopyTable.normalizeLocale("zh_CN"), "zh")
        XCTAssertEqual(AtumCopyTable.normalizeLocale("zh-Hans", simplifiedChinese: "zh-Hans"), "zh-Hans")
        XCTAssertEqual(AtumCopyTable.normalizeLocale("zh-CN", simplifiedChinese: "zh-Hans"), "zh-Hans")
        XCTAssertEqual(AtumCopyTable.normalizeLocale("zh-Hant"), "zh-Hant")
        XCTAssertEqual(AtumCopyTable.normalizeLocale("zh-Hant-HK"), "zh-Hant")
        XCTAssertEqual(AtumCopyTable.normalizeLocale("zh_TW"), "zh-Hant")
        XCTAssertEqual(AtumCopyTable.normalizeLocale("zh-HK"), "zh-Hant")
        XCTAssertEqual(AtumCopyTable.normalizeLocale("zh-MO"), "zh-Hant")
        XCTAssertEqual(AtumCopyTable.normalizeLocale("  ZH_tw  "), "zh-Hant")
        XCTAssertEqual(AtumCopyTable.normalizeLocale("fr-FR"), "fr")
    }

    func testLookupFallbackChainAndProjections() throws {
        let json = """
        {
          "greeting": {
            "en": "Hello %1$@",
            "vi": "Xin chào %1$@",
            "zh": "你好 %1$@",
            "zh-Hant": "哈囉 %1$@"
          },
          "farewell": {
            "en": "Goodbye"
          },
          "unknown_extra_key": {
            "en": "Ignored by typed enum"
          }
        }
        """
        let table = AtumCopyTable(jsonData: Data(json.utf8))

        XCTAssertEqual(table.text("greeting", locale: "vi"), "Xin chào %1$@")
        XCTAssertEqual(table.text("greeting", locale: "vi_VN"), "Xin chào %1$@")
        XCTAssertEqual(table.text("greeting", locale: "zh-Hans-CN"), "你好 %1$@")
        XCTAssertEqual(table.text("greeting", locale: "zh_TW"), "哈囉 %1$@")
        // Unsupported locale falls back to English.
        XCTAssertEqual(table.text("greeting", locale: "fr-FR"), "Hello %1$@")
        // Missing locale for an existing key falls back to English.
        XCTAssertEqual(table.text("farewell", locale: "ja"), "Goodbye")
        // Missing key falls back to the key string itself.
        XCTAssertEqual(table.text("nonexistent.key", locale: "en"), "nonexistent.key")

        let byLocale: [String: [SampleKey: String]] = table.byLocale()
        XCTAssertEqual(byLocale["en"]?[.greeting], "Hello %1$@")
        XCTAssertEqual(byLocale["en"]?[.farewell], "Goodbye")
        XCTAssertEqual(byLocale["en"]?.count, 2)
        XCTAssertEqual(byLocale["vi"]?[.greeting], "Xin chào %1$@")
        XCTAssertNil(byLocale["vi"]?[.farewell])

        let byKey: [SampleKey: [String: String]] = table.byKey()
        XCTAssertEqual(byKey.count, 2)
        XCTAssertEqual(byKey[.greeting]?["zh-Hant"], "哈囉 %1$@")
        XCTAssertEqual(byKey[.farewell]?["en"], "Goodbye")
    }

    func testMissingOrMalformedResourceDegradesGracefully() {
        let absent = AtumCopyTable.findBundle("DoesNotExistAtAll")
        XCTAssertNil(absent)
        XCTAssertTrue(AtumCopyTable.load(named: "WorkPendingCopy", bundle: absent).entries.isEmpty)

        let missing = AtumCopyTable.load(named: "DoesNotExistAtAll", bundle: AtumCopyTable.resourceBundle)
        XCTAssertTrue(missing.entries.isEmpty)
        XCTAssertEqual(missing.text("any.key", locale: "en"), "any.key")

        let malformed = AtumCopyTable(jsonData: Data("not-json".utf8))
        XCTAssertTrue(malformed.entries.isEmpty)
        XCTAssertEqual(malformed.text("any.key", locale: "vi"), "any.key")
    }

    func testBundledAtumChatTablesAreSendableAndThreadSafeUnderConcurrentReads() async {
        let table = AtumCopyTable.load(named: "WorkPendingCopy", bundle: AtumCopyTable.resourceBundle)
        XCTAssertNotNil(table.entries[WorkPendingCopy.Key.groupNeedsYou.rawValue])
        for locale in WorkPendingCopy.locales {
            XCTAssertEqual(WorkPendingCopy.tables[locale]?.count, WorkPendingCopy.Key.allCases.count)
        }

        let results = await withTaskGroup(of: String.self, returning: [String].self) { group in
            for locale in ["en", "vi", "ja", "zh-Hans", "zh_TW", "fr"] {
                group.addTask {
                    table.text(WorkPendingCopy.Key.groupNeedsYou.rawValue, locale: locale)
                }
            }
            var collected: [String] = []
            for await value in group {
                collected.append(value)
            }
            return collected
        }
        XCTAssertEqual(results.count, 6)
        XCTAssertTrue(results.allSatisfy { !$0.isEmpty })
    }
}
