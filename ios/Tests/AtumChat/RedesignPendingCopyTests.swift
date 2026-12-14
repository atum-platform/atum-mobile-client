import XCTest
@testable import AtumChat

/// PENDING-COPY for redesign train T2: the 40 net-new keys locked on
/// 13 Dec 2026 (`copy-ios-redesign-t2-20261213.md`) plus the space switcher
/// entity picker's 3 (REQ-SPACE-SWITCHER-ENTITY-UX-01, 14 Dec 2026), in all five locales,
/// NFC-normalized, with their named placeholders kept and the table byte for
/// byte the lock.
final class RedesignPendingCopyTests: XCTestCase {
    func testEveryKeyHasAllFiveLocalesNonEmptyAndNFC() {
        XCTAssertEqual(RedesignPendingCopy.Key.allCases.count, 43)
        XCTAssertEqual(RedesignPendingCopy.locales, ["en", "vi", "ja", "zh", "zh-Hant"])
        var count = 0
        for locale in RedesignPendingCopy.locales {
            let table = RedesignPendingCopy.tables[locale] ?? [:]
            XCTAssertEqual(table.count, 43, locale)
            for key in RedesignPendingCopy.Key.allCases {
                let value = table[key] ?? ""
                XCTAssertFalse(value.isEmpty, "\(locale) \(key)")
                XCTAssertEqual(value, value.precomposedStringWithCanonicalMapping, "\(locale) \(key) is not NFC")
                for name in key.placeholders {
                    XCTAssertTrue(value.contains("{" + name + "}"), "\(locale) \(key) lost {\(name)}")
                }
                if key.placeholders.isEmpty {
                    XCTAssertFalse(value.contains("{"), "\(locale) \(key)")
                }
                count += 1
            }
        }
        XCTAssertEqual(count, 215)
    }

    func testTableMatchesTheLockByteForByte() {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for key in RedesignPendingCopy.Key.allCases {
            for locale in RedesignPendingCopy.locales {
                let value = RedesignPendingCopy.tables[locale]?[key] ?? ""
                for byte in Array((key.rawValue + "\u{1F}" + locale + "\u{1F}" + value + "\u{1E}").utf8) {
                    hash ^= UInt64(byte)
                    hash = hash &* 0x0000_0100_0000_01B3
                }
            }
        }
        XCTAssertEqual(hash, RedesignPendingCopy.lockDigest)
    }

    func testSpotChecksFromTheLock() {
        XCTAssertEqual(RedesignPendingCopy.text(.screenPreferences, locale: "vi"), "Tùy chọn")
        XCTAssertEqual(RedesignPendingCopy.text(.spaceSwitcherTitle, locale: "zh_TW"), "切換空間")
        XCTAssertEqual(RedesignPendingCopy.text(.spaceSwitcherTitle, locale: "zh-Hans"), "切换空间")
        XCTAssertEqual(RedesignPendingCopy.text(.spacePersonalSubtitle, locale: "en"),
                       "Your chats, assistants, and Drive")
        XCTAssertEqual(RedesignPendingCopy.text(.voiceMarkHintSingle, locale: "ko"), "Starts a recording.")
        XCTAssertEqual(RedesignPendingCopy.text(.captureAccessoryByteProgress, locale: "en",
                                                values: ["sent": "1.2 MB", "total": "4 MB"]),
                       "1.2 MB of 4 MB")
        XCTAssertEqual(RedesignPendingCopy.text(.spaceAvatarSwitchLabel, locale: "ja", values: ["name": "Minh"]),
                       "Minh、スペースを切り替え")
        XCTAssertEqual(RedesignPendingCopy.Key.spaceSwitcherTitle.exportKey,
                       "src.matrix.mobile-redesign.copy.copies.spaceSwitcherTitle")
    }

    func testSpaceSwitcherEntityPickerKeysMatchTheLock() {
        let expected: [String: [RedesignPendingCopy.Key: String]] = [
            "en": [.spaceCreateNewTeam: "Create new team", .spaceRowOpenSettingsLabel: "Account settings",
                   .spaceCompanyOpenSettingsLabel: "{company} settings"],
            "vi": [.spaceCreateNewTeam: "Tạo nhóm mới", .spaceRowOpenSettingsLabel: "Cài đặt tài khoản",
                   .spaceCompanyOpenSettingsLabel: "Cài đặt {company}"],
            "ja": [.spaceCreateNewTeam: "新しいチームを作成", .spaceRowOpenSettingsLabel: "アカウント設定",
                   .spaceCompanyOpenSettingsLabel: "{company}の設定"],
            "zh": [.spaceCreateNewTeam: "创建新团队", .spaceRowOpenSettingsLabel: "账号设置",
                   .spaceCompanyOpenSettingsLabel: "{company} 设置"],
            "zh-Hant": [.spaceCreateNewTeam: "建立新團隊", .spaceRowOpenSettingsLabel: "帳號設定",
                        .spaceCompanyOpenSettingsLabel: "{company} 設定"],
        ]
        for (locale, values) in expected {
            for (key, value) in values {
                XCTAssertEqual(RedesignPendingCopy.text(key, locale: locale), value, "\(locale) \(key)")
            }
        }
        XCTAssertEqual(RedesignPendingCopy.Key.spaceCompanyOpenSettingsLabel.placeholders, ["company"])
        XCTAssertEqual(RedesignPendingCopy.text(.spaceCompanyOpenSettingsLabel, locale: "ja",
                                                values: ["company": "SKINEXA"]),
                       "SKINEXAの設定")
        XCTAssertEqual(RedesignPendingCopy.text(.spaceCompanyOpenSettingsLabel, locale: "vi",
                                                values: ["company": "SKINEXA"]),
                       "Cài đặt SKINEXA")
    }

    func testWorkIsNeverClaimedOutsideTheWithWorkKey() {
        for locale in RedesignPendingCopy.locales {
            for key in RedesignPendingCopy.Key.allCases where key != .spacePersonalSubtitleWithWork {
                XCTAssertFalse(RedesignPendingCopy.tables[locale]?[key]?.contains("Work") ?? true, "\(locale) \(key)")
            }
        }
    }

    func testInterpolationIsSinglePass() {
        XCTAssertEqual(RedesignPendingCopy.interpolate("{company} · {count}",
                                                       values: ["company": "{count}", "count": "3"]),
                       "{count} · 3")
        XCTAssertEqual(RedesignPendingCopy.interpolate("{unknown} {", values: ["count": "3"]), "{unknown} {")
        XCTAssertEqual(RedesignPendingCopy.interpolate("Sent to {destination}", values: [:]), "Sent to {destination}")
    }
}
