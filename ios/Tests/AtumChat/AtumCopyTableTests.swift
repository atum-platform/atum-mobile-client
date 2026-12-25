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

        let stringByLocale: [String: [String: String]] = table.byLocale()
        XCTAssertEqual(stringByLocale["en"]?["greeting"], "Hello %1$@")
        XCTAssertEqual(stringByLocale["en"]?["farewell"], "Goodbye")
        XCTAssertEqual(stringByLocale["en"]?["unknown_extra_key"], "Ignored by typed enum")
        XCTAssertEqual(stringByLocale["zh-Hant"]?["greeting"], "哈囉 %1$@")
        XCTAssertNil(stringByLocale["ja"])
    }

    func testWave2AppCopyJSONTablesLoadCompleteAndValidFromAtumChatBundle() {
        let fullFiveLocales = Set(["en", "vi", "ja", "zh", "zh-Hant"])
        let expectedCounts: [(name: String, keys: Int, strings: Int, allFiveLocales: Bool)] = [
            ("CapturePendingCopy", 83, 415, true),
            ("CaptureOverlayExtraCopy", 81, 405, true),
            ("TeamSpaceWave3PendingCopy", 76, 380, true),
            ("TeamSpaceWave1PendingCopy", 61, 305, true),
            ("TeamSpacePendingCopy", 54, 231, false),
            ("ConversationPendingCopy", 30, 150, true),
            ("TeamSpaceThreadsPendingCopy", 25, 125, true),
            ("CompanyPendingCopy", 20, 100, true),
            ("TeamSpaceWave1Round2Copy", 14, 70, true),
        ]

        var totalKeys = 0
        var totalStrings = 0
        for spec in expectedCounts {
            let table = AtumCopyTable.load(named: spec.name, bundle: AtumCopyTable.resourceBundle)
            XCTAssertEqual(table.entries.count, spec.keys, "\(spec.name) key count")
            let stringCount = table.entries.values.reduce(0) { $0 + $1.count }
            XCTAssertEqual(stringCount, spec.strings, "\(spec.name) localized string count")
            totalKeys += table.entries.count
            totalStrings += stringCount

            for (key, row) in table.entries {
                XCTAssertNotNil(row["en"], "\(spec.name).\(key) missing en")
                if spec.allFiveLocales {
                    XCTAssertEqual(Set(row.keys), fullFiveLocales, "\(spec.name).\(key) locales")
                }
                for (locale, value) in row {
                    XCTAssertFalse(value.isEmpty, "\(spec.name).\(key).\(locale) empty")
                }
            }
        }
        XCTAssertEqual(totalKeys, 444)
        XCTAssertEqual(totalStrings, 2181)

        // Locale-first tables used by ConversationPendingCopy and CompanyPendingCopy.
        for (name, expectedKeys) in [("ConversationPendingCopy", 30), ("CompanyPendingCopy", 20)] {
            let byLocale: [String: [String: String]] = AtumCopyTable.load(
                named: name, bundle: AtumCopyTable.resourceBundle
            ).byLocale()
            XCTAssertEqual(Set(byLocale.keys), fullFiveLocales, name)
            for locale in fullFiveLocales {
                XCTAssertEqual(byLocale[locale]?.count, expectedKeys, "\(name).\(locale)")
            }
        }

        // Spot-check key prefixes & placeholders preserved verbatim.
        let r2 = AtumCopyTable.load(named: "TeamSpaceWave1Round2Copy", bundle: AtumCopyTable.resourceBundle)
        XCTAssertTrue(r2.entries.keys.allSatisfy { $0.hasPrefix("ios.team-space-w1r2.copy.") })
        XCTAssertEqual(r2.text("ios.team-space-w1r2.copy.settingUp", locale: "vi"), "Đang thiết lập…")
        let capture = AtumCopyTable.load(named: "CapturePendingCopy", bundle: AtumCopyTable.resourceBundle)
        XCTAssertEqual(capture.text("overlay.limit", locale: "en"), "Recording · max 30:00")
        let extra = AtumCopyTable.load(named: "CaptureOverlayExtraCopy", bundle: AtumCopyTable.resourceBundle)
        XCTAssertEqual(extra.text("overlay.sendingTo", locale: "vi"), "Đang gửi tới {agent}…")
    }

    func testWave3CopyJSONTablesLoadCompleteAndValidFromAtumChatBundle() {
        let fullFiveLocales = Set(["en", "vi", "ja", "zh", "zh-Hant"])
        let expectedCounts: [(name: String, keys: Int, strings: Int, locales: Set<String>)] = [
            ("AppManagePendingCopy", 58, 116, Set(["en", "vi"])),
            ("PhoneModelPickerPendingCopy", 17, 85, fullFiveLocales),
            ("ChatNotificationPendingCopy", 10, 50, fullFiveLocales),
            ("CompanyOwnerDmOnboardingCopy", 9, 45, fullFiveLocales),
            ("CompanyPendingCopyExtras", 9, 45, fullFiveLocales),
            ("ConversationPendingCopyExtras", 3, 15, fullFiveLocales),
            ("AppleSourcesPurposeStrings", 3, 15, fullFiveLocales),
            ("MediaDropPendingCopy", 2, 10, fullFiveLocales),
            ("AppChatMediaPendingCopy", 2, 10, fullFiveLocales),
            ("AgentScreenPhonePendingCopy", 2, 10, fullFiveLocales),
            ("MessageFoldPendingCopy", 2, 10, fullFiveLocales),
            ("GroupThreadsPendingCopy", 1, 5, fullFiveLocales),
            ("DrivePendingCopy", 1, 5, fullFiveLocales),
            ("VoiceTranscriptPendingCopy", 1, 5, fullFiveLocales),
        ]
        for spec in expectedCounts {
            let table = AtumCopyTable.load(named: spec.name, bundle: AtumCopyTable.resourceBundle)
            XCTAssertEqual(table.entries.count, spec.keys, "\(spec.name) key count")
            let stringCount = table.entries.values.reduce(0) { $0 + $1.count }
            XCTAssertEqual(stringCount, spec.strings, "\(spec.name) localized string count")
            for (key, row) in table.entries {
                XCTAssertEqual(Set(row.keys), spec.locales, "\(spec.name).\(key) locales")
                for (locale, value) in row {
                    XCTAssertFalse(value.isEmpty, "\(spec.name).\(key).\(locale) empty")
                }
            }
        }
        // Verify AppManagePendingCopy combines 58 JSON keys + 10 Swift-kept reviewed rows = all 68 keys.
        for locale in AppManagePendingCopy.locales {
            XCTAssertEqual(AppManagePendingCopy.tables[locale]?.count, AppManagePendingCopy.Key.allCases.count, locale)
        }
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
