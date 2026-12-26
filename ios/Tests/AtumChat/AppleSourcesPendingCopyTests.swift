import XCTest
@testable import AtumChat

/// PENDING-COPY for Apple on this iPhone (REQ-APPLE-INTEGRATIONS-01 Wave 3,
/// Neon C0 2026-12-13): every key in all five locales, the one argument kept
/// only where it belongs, the C0 voice rules, and the export winning once it
/// carries a key.
final class AppleSourcesPendingCopyTests: XCTestCase {
    func testEveryKeyHasAllFiveLocalesAndOnlyCardDeniedTakesTheSource() {
        XCTAssertEqual(AppleSourcesPendingCopy.locales, ["en", "vi", "ja", "zh", "zh-Hant"])
        XCTAssertEqual(AppleSourcesPendingCopy.Key.allCases.count, 71, "C0 sections B–H (active keys)")
        XCTAssertEqual(Set(AppleSourcesPendingCopy.tables.keys), Set(AppleSourcesPendingCopy.locales))
        for locale in AppleSourcesPendingCopy.locales {
            let table = AppleSourcesPendingCopy.tables[locale] ?? [:]
            XCTAssertEqual(table.count, AppleSourcesPendingCopy.Key.allCases.count, locale)
            for key in AppleSourcesPendingCopy.Key.allCases {
                let value = table[key] ?? ""
                XCTAssertFalse(value.trimmingCharacters(in: .whitespaces).isEmpty, "\(locale) \(key)")
                XCTAssertEqual(value.components(separatedBy: "%1$@").count - 1, key == .cardDenied ? 1 : 0,
                               "\(locale) \(key)")
                XCTAssertFalse(value.contains("%@") || value.contains("%2$"), "\(locale) \(key)")
                XCTAssertFalse(value.contains("!") || value.contains("！"), "\(locale) \(key)")
                XCTAssertFalse(value.lowercased().contains("please"), "\(locale) \(key)")
                XCTAssertFalse(value.lowercased().contains("withdraw"), "\(locale) \(key): App Review watch word")
                XCTAssertFalse(value.lowercased().contains("recipient"), "\(locale) \(key): App Review watch word")
                if locale == "en" { XCTAssertFalse(value.contains("'"), "\(key): curly apostrophes only") }
            }
        }
    }

    func testPlaceholderParityAndNoSpacesInjectedAroundTheSource() {
        let titles = AppleSourcesPendingCopy.locales.map {
            ($0, AppleSourcesPendingCopy.text(.rowCalendarTitle, locale: $0))
        }
        let filled = titles.map { locale, title in
            AppleSourcesPendingCopy.fill(AppleSourcesPendingCopy.text(.cardDenied, locale: locale), source: title)
        }
        XCTAssertEqual(filled, [
            "Calendar is turned off for Atum in iOS Settings.",
            "Lịch đang tắt với Atum trong Cài đặt iOS.",
            "iOS の設定で Atum のカレンダーがオフになっています。",
            "日历已在 iOS 设置中对 Atum 关闭。",
            "行事曆已在 iOS 設定中對 Atum 關閉。",
        ])
        XCTAssertEqual(AppleSourcesPendingCopy.fill("x", source: nil), "x")
    }

    func testLocalesResolveThroughTheSharedNormalizer() {
        XCTAssertEqual(AppleSourcesPendingCopy.text(.rowContactsTitle, locale: "zh_TW"), "聯絡人")
        XCTAssertEqual(AppleSourcesPendingCopy.text(.rowContactsTitle, locale: "zh-Hans"), "通讯录")
        XCTAssertEqual(AppleSourcesPendingCopy.text(.rowContactsTitle, locale: "vi-VN"), "Danh bạ")
        XCTAssertEqual(AppleSourcesPendingCopy.text(.rowContactsTitle, locale: "ko"), "Contacts")
        XCTAssertEqual(AppleSourcesPendingCopy.Key.consentWithdraw.exportKey,
                       "shared.matrix-phone-apple-sources-copy.copy.consent.withdraw")
        XCTAssertEqual(AppleSourcesPendingCopy.Key.sectionTitle.exportKey,
                       "shared.matrix-phone-apple-sources-copy.copy.sectionTitle")
    }

    func testTheExportTakesPrecedenceWhenItCarriesTheKey() {
        let exported = [AppleSourcesPendingCopy.Key.sectionTitle.exportKey: "Exported title",
                        AppleSourcesPendingCopy.Key.stateOn.exportKey: ""]
        XCTAssertEqual(AppleSourcesPendingCopy.text(.sectionTitle, locale: "en", exported: { exported[$0] }),
                       "Exported title")
        // An empty or missing export value falls back to the pending table.
        XCTAssertEqual(AppleSourcesPendingCopy.text(.stateOn, locale: "vi", exported: { exported[$0] }), "Đang bật")
        XCTAssertEqual(AppleSourcesPendingCopy.text(.stateOff, locale: "ja", exported: { exported[$0] }), "オフ")
    }

    func testPerSourceAndStateMappingsCoverEveryCase() {
        for source in AppleSource.allCases {
            let keys = [AppleSourcesPendingCopy.rowTitle(source), AppleSourcesPendingCopy.rowLine(source),
                        AppleSourcesPendingCopy.consentTitle(source), AppleSourcesPendingCopy.consentBody(source),
                        AppleSourcesPendingCopy.cardTitle(source), AppleSourcesPendingCopy.cardBody(source),
                        AppleSourcesPendingCopy.osDenied(source)]
            for key in keys { XCTAssertTrue(key.rawValue.contains(source.rawValue), "\(source) \(key)") }
        }
        XCTAssertEqual(Set(AppleSourceUIState.allStates.map(AppleSourcesPendingCopy.state)).count, 5)
        XCTAssertEqual(AppleSourcesPendingCopy.reason(.externalContentRead), .reasonExternalContent)
        XCTAssertEqual(AppleSourcesPendingCopy.reason(.destinationUnverifiedOrShared), .reasonDestinationUnverified)
        XCTAssertNil(AppleSourcesPendingCopy.reason(.notLiveOwnerTurn))
        XCTAssertEqual(AppleSourcesPendingCopy.repeatRule(.weekly), .repeatWeekly)
    }

    func testCardDeniedLooksUpItsExportWithTheSourceTitleAsItsArgument() {
        var lookups: [(String, [String])] = []
        // Once the Desktop export pins `card.denied` with `{source}`, it is
        // rendered with the title as its one argument, never without it.
        let exported = AppleSourcesPendingCopy.denied(source: "Calendar", locale: "en") { key, words in
            lookups.append((key, words))
            return "Calendar is off for Atum in iOS Settings."
        }
        XCTAssertEqual(exported, "Calendar is off for Atum in iOS Settings.")
        XCTAssertEqual(lookups.map(\.0), ["shared.matrix-phone-apple-sources-copy.copy.card.denied"])
        XCTAssertEqual(lookups.map(\.1), [["Calendar"]])

        // Not exported yet: the pending template's `%1$@` is filled.
        let pending = AppleSourcesPendingCopy.denied(source: "Lịch", locale: "vi") { _, _ in nil }
        XCTAssertEqual(pending, "Lịch đang tắt với Atum trong Cài đặt iOS.")
        XCTAssertFalse(pending.contains(AppleSourcesPendingCopy.sourceToken))
        let ja = AppleSourcesPendingCopy.denied(source: "カレンダー", locale: "ja") { _, _ in "" }
        XCTAssertEqual(ja, "iOS の設定で Atum のカレンダーがオフになっています。")
    }

    func testPurposeStringsCoverTheThreeKeysInEveryLocale() throws {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: "AppleSourcesPurposeStrings", withExtension: "json",
                              subdirectory: "Fixtures")
        )
        let purposeStrings = try JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: url))
        XCTAssertEqual(Set(purposeStrings.keys),
                       ["NSCalendarsFullAccessUsageDescription", "NSRemindersFullAccessUsageDescription",
                        "NSContactsUsageDescription"])
        for (key, values) in purposeStrings {
            XCTAssertEqual(Set(values.keys), Set(AppleSourcesPendingCopy.locales), key)
            for (locale, value) in values {
                XCTAssertTrue(value.contains("Atum"), "\(key) \(locale)")
                XCTAssertTrue(value.contains("iPhone"), "\(key) \(locale)")
            }
        }
    }
}

private extension AppleSourceUIState {
    static let allStates: [AppleSourceUIState] = [.off, .on, .needsPermission, .limited, .restricted]
}
