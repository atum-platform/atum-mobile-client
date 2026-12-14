import Foundation
import XCTest
@testable import AtumChat

final class WorkPendingCopyTests: XCTestCase {
    private static let forbiddenWireTerms = [
        "jwt", "uuid", "endpoint", "403", "409", "410", "413", "426", "429", "503",
        "pruned", "receipt", "daemon", "socket", "relay", "sidecar", "assertion",
        "cursor", "envelope", "spki", "hmac", "acp", "codex", "api", "cache",
        "fallback", "token", "oauth", "payload",
    ]

    func testExactKeyCountAndFiveLocalesComplete() {
        XCTAssertEqual(WorkPendingCopy.Key.allCases.count, 174)
        XCTAssertEqual(WorkPendingCopy.locales, ["en", "vi", "ja", "zh", "zh-Hant"])

        var totalStrings = 0
        var parameterizedKeys = 0
        for key in WorkPendingCopy.Key.allCases {
            XCTAssertTrue(key.exportKey.hasPrefix("src.matrix.mobile-work.copy.copies."), key.rawValue)
            if !key.placeholders.isEmpty { parameterizedKeys += 1 }
        }
        XCTAssertEqual(parameterizedKeys, 20)

        for locale in WorkPendingCopy.locales {
            let table = WorkPendingCopy.tables[locale] ?? [:]
            XCTAssertEqual(table.count, 174, "Locale \(locale) must define all 174 keys")
            for key in WorkPendingCopy.Key.allCases {
                let value = table[key] ?? ""
                XCTAssertFalse(value.isEmpty, "\(locale).\(key.rawValue) is empty")
                // Exact NFC normalization
                XCTAssertEqual(value, value.precomposedStringWithCanonicalMapping,
                               "\(locale).\(key.rawValue) must be NFC-normalized")
                // Zero exclamation marks across all locales
                XCTAssertFalse(value.contains("!") || value.contains("！"),
                               "\(locale).\(key.rawValue) must not contain exclamation marks")
                // Zero "please" in English
                if locale == "en" {
                    XCTAssertFalse(value.lowercased().contains("please"),
                                   "en.\(key.rawValue) must not contain 'please'")
                }
                // No unreplaced curly placeholders
                XCTAssertFalse(value.contains("{") || value.contains("}"),
                               "\(locale).\(key.rawValue) contains unreplaced brace placeholder")
                // Exact placeholder parity
                let foundPlaceholders = extractPositionalPlaceholders(from: value)
                XCTAssertEqual(Set(foundPlaceholders), Set(key.placeholders),
                               "\(locale).\(key.rawValue) placeholder mismatch")
                XCTAssertEqual(foundPlaceholders.count, key.placeholders.count,
                               "\(locale).\(key.rawValue) duplicate placeholder")
                // Zero wire/implementation jargon (word-boundary check in en)
                if locale == "en" {
                    let lower = value.lowercased()
                    for term in Self.forbiddenWireTerms {
                        let pattern = "\\b" + NSRegularExpression.escapedPattern(for: term) + "\\b"
                        XCTAssertNil(lower.range(of: pattern, options: .regularExpression),
                                     "en.\(key.rawValue) contains forbidden wire term '\(term)'")
                    }
                }
                totalStrings += 1
            }
        }
        XCTAssertEqual(totalStrings, 870)
    }

    func testAllTwentyParameterizedAccessorsAndLocaleResolution() {
        XCTAssertEqual(WorkPendingCopy.headerSubtitleHost(host: "Studio Mac", locale: "en"), "On Studio Mac")
        XCTAssertEqual(WorkPendingCopy.hostLastSeen(time: "5m ago", locale: "vi"), "Hoạt động lần cuối 5m ago")
        XCTAssertEqual(WorkPendingCopy.tabBadgeApprovalsCount(count: 3, locale: "ja"), "承認待ち 3 件")
        XCTAssertEqual(WorkPendingCopy.pendingCountMany(count: 4, locale: "zh"), "4 项待你处理")
        XCTAssertEqual(WorkPendingCopy.updatedRelative(time: "2m ago", locale: "zh-Hant"), "更新於 2m ago")
        XCTAssertEqual(WorkPendingCopy.stepsCount(count: 12, locale: "en"), "12 steps")
        XCTAssertEqual(WorkPendingCopy.diffFilesCount(count: 3, locale: "en"), "3 files")
        XCTAssertEqual(WorkPendingCopy.diffSummary(files: "3 files", additions: 40, deletions: 9, locale: "en"),
                       "3 files · +40 −9")
        XCTAssertEqual(WorkPendingCopy.executionBadgeOnMac(host: "MacBook Pro", locale: "en"), "Mac · MacBook Pro")
        XCTAssertEqual(WorkPendingCopy.emptyMacOfflineTitle(host: "Studio Mac", locale: "en"), "Studio Mac is offline")
        XCTAssertEqual(WorkPendingCopy.emptyMacAsleepTitle(host: "Studio Mac", locale: "en"), "Studio Mac is asleep")
        XCTAssertEqual(WorkPendingCopy.detailLastUpdated(time: "10:15", locale: "en"), "Last updated 10:15")
        XCTAssertEqual(WorkPendingCopy.detailMacDisconnectedNotice(host: "Studio Mac", locale: "en"),
                       "Lost connection to Studio Mac. Thread content was cleared for privacy.")
        XCTAssertEqual(WorkPendingCopy.approvalTimeoutValue(seconds: 120, locale: "en"), "120 s")
        XCTAssertEqual(WorkPendingCopy.pairingSheetTitle(host: "Studio Mac", locale: "en"), "Connect to Studio Mac")
        XCTAssertEqual(WorkPendingCopy.pairingCodeAccessibilityLabel(code: "0 4 2 8 1 9", locale: "en"),
                       "Pairing code 0 4 2 8 1 9")
        XCTAssertEqual(WorkPendingCopy.hostWorkNotEnabledTitle(host: "Studio Mac", locale: "en"),
                       "Work isn’t turned on on Studio Mac")
        XCTAssertEqual(WorkPendingCopy.hostUpdateRequiredTitle(host: "Studio Mac", locale: "en"),
                       "Update Atum on Studio Mac")
        XCTAssertEqual(WorkPendingCopy.hostRestrictedTitle(host: "Corp Mac", locale: "en"),
                       "Unavailable on Corp Mac")
        XCTAssertEqual(WorkPendingCopy.errorMacUnreachableTitle(host: "Studio Mac", locale: "en"),
                       "Couldn’t reach Studio Mac")

        // Locale normalization & English fallback
        XCTAssertEqual(WorkPendingCopy.text(.groupNeedsYou, locale: "zh_TW"), "需要你處理")
        XCTAssertEqual(WorkPendingCopy.text(.groupNeedsYou, locale: "zh-HK"), "需要你處理")
        XCTAssertEqual(WorkPendingCopy.text(.groupNeedsYou, locale: "zh-Hans"), "需要你处理")
        XCTAssertEqual(WorkPendingCopy.text(.groupNeedsYou, locale: "fr"), "Needs you")
    }

    private func extractPositionalPlaceholders(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "%[0-9]+\\$(?:@|lld)") else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }
}
