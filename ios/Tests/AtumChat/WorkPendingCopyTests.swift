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
        XCTAssertEqual(WorkPendingCopy.Key.allCases.count, 39)
        XCTAssertEqual(WorkPendingCopy.locales, ["en", "vi", "ja", "zh", "zh-Hant"])

        var totalStrings = 0
        var parameterizedKeys = 0
        for key in WorkPendingCopy.Key.allCases {
            XCTAssertTrue(key.exportKey.hasPrefix("src.matrix.mobile-work.copy.copies."), key.rawValue)
            if !key.placeholders.isEmpty { parameterizedKeys += 1 }
        }
        XCTAssertEqual(parameterizedKeys, 8)

        for locale in WorkPendingCopy.locales {
            let table = WorkPendingCopy.tables[locale] ?? [:]
            XCTAssertEqual(table.count, 39, "Locale \(locale) must define all 39 keys")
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
        XCTAssertEqual(totalStrings, 195)
    }

    func testAllEightParameterizedAccessorsAndLocaleResolution() {
        XCTAssertEqual(WorkPendingCopy.hostLastSeen(time: "5m ago", locale: "vi"), "Hoạt động lần cuối 5m ago")
        XCTAssertEqual(WorkPendingCopy.emptyMacOfflineTitle(host: "Studio Mac", locale: "en"), "Studio Mac is offline")
        XCTAssertEqual(WorkPendingCopy.emptyMacAsleepTitle(host: "Studio Mac", locale: "en"), "Studio Mac is asleep")
        XCTAssertEqual(WorkPendingCopy.hostRestrictedTitle(host: "Corp Mac", locale: "en"),
                       "Unavailable on Corp Mac")
        XCTAssertEqual(WorkPendingCopy.errorMacUnreachableTitle(host: "Studio Mac", locale: "en"),
                       "Couldn’t reach Studio Mac")
        XCTAssertEqual(WorkPendingCopy.graftSignedOutTitle(host: "Studio Mac", locale: "en"),
                       "Studio Mac signed this phone out of Work")
        XCTAssertEqual(WorkPendingCopy.graftVerifyFailedTitle(host: "Studio Mac", locale: "en"),
                       "Couldn’t verify this iPhone with Studio Mac")
        XCTAssertEqual(WorkPendingCopy.graftDiagnosticCode(code: "key_mismatch", locale: "en"), "Code: key_mismatch")

        // Every parameterized key substitutes cleanly in every locale.
        let parameterized = WorkPendingCopy.Key.allCases.filter { !$0.placeholders.isEmpty }
        XCTAssertEqual(parameterized.count, 8)
        for key in parameterized {
            for locale in WorkPendingCopy.locales {
                let filled = WorkPendingCopy.text(key, locale: locale, string: "Studio")
                XCTAssertTrue(filled.contains("Studio"), "\(locale).\(key.rawValue)")
                XCTAssertFalse(filled.contains("%"), "\(locale).\(key.rawValue)")
            }
        }

        // Locale normalization & English fallback
        XCTAssertEqual(WorkPendingCopy.text(.groupNeedsYou, locale: "zh_TW"), "需要你處理")
        XCTAssertEqual(WorkPendingCopy.text(.groupNeedsYou, locale: "zh-HK"), "需要你處理")
        XCTAssertEqual(WorkPendingCopy.text(.groupNeedsYou, locale: "zh-Hans"), "需要你处理")
        XCTAssertEqual(WorkPendingCopy.text(.groupNeedsYou, locale: "fr"), "Needs you")
        XCTAssertEqual(WorkPendingCopy.text(.executionBadgeMac, locale: "en"), "Mac")
    }

    /// REQ-T3-MOBILE-LITERAL-GRAFT-01 P1-E: the 15 locked graft keys, verbatim in all five locales.
    func testLockedGraftCopyIsVerbatimAndHygienic() {
        let graft = WorkPendingCopy.Key.allCases.filter { $0.rawValue.hasPrefix("graft") }
        XCTAssertEqual(graft.count, 15)
        XCTAssertEqual(graft.filter { !$0.placeholders.isEmpty },
                       [.graftSignedOutTitle, .graftVerifyFailedTitle, .graftDiagnosticCode])
        XCTAssertEqual(WorkPendingCopy.graftSignedOutTitle(host: "Studio Mac", locale: "en"),
                       "Studio Mac signed this phone out of Work")
        XCTAssertEqual(WorkPendingCopy.graftSignedOutTitle(host: "Studio Mac", locale: "zh-Hant"),
                       "Studio Mac 已將這支 iPhone 登出 Work")
        XCTAssertEqual(WorkPendingCopy.graftVerifyFailedTitle(host: "Studio Mac", locale: "en"),
                       "Couldn’t verify this iPhone with Studio Mac")
        XCTAssertEqual(WorkPendingCopy.graftVerifyFailedTitle(host: "Studio Mac", locale: "ja"),
                       "Studio Mac でこの iPhone を確認できませんでした")
        XCTAssertEqual(WorkPendingCopy.graftDiagnosticCode(code: "key_mismatch", locale: "en"), "Code: key_mismatch")
        XCTAssertEqual(WorkPendingCopy.graftDiagnosticCode(code: "key_mismatch", locale: "zh"), "代码：key_mismatch")
        XCTAssertEqual(WorkPendingCopy.text(.graftClockSkewTitle, locale: "en"), "Check this iPhone’s date and time")
        XCTAssertEqual(WorkPendingCopy.text(.graftSignOutFinishingTitle, locale: "en"), "Finishing sign-out…")
        XCTAssertEqual(WorkPendingCopy.text(.graftSignOutFinishingTitle, locale: "vi"), "Đang hoàn tất đăng xuất…")
        XCTAssertEqual(WorkPendingCopy.text(.graftRelaunchRequiredTitle, locale: "en"), "Reopen Atum to use Work")
        XCTAssertEqual(WorkPendingCopy.text(.graftPreviewOnMacTitle, locale: "en"), "Previews open on your Mac")
        XCTAssertEqual(WorkPendingCopy.text(.graftOpenOnMac, locale: "zh-Hant"), "在 Mac 上開啟")
        let banned = ["gift", "quà tặng", "ギフト", "礼物", "禮物", "payout", "checkout", "wallet", "reward",
                      "withdraw", "seller", "coin", "recipient", "dpop", "assertion", "tunnel", "websocket",
                      "keychain", "hermes", "react native", "expo", "metro", "socks", "loopback", "localhost",
                      "t3 code", "t3 connect", "clerk", "bearer", "oauth", "jwt"]
        for locale in WorkPendingCopy.locales {
            for key in graft {
                let value = WorkPendingCopy.template(key, locale: locale)
                XCTAssertNotEqual(value, key.rawValue, "\(locale).\(key.rawValue) missing")
                XCTAssertFalse(value.hasSuffix(" ") || value.hasPrefix(" "), "\(locale).\(key.rawValue)")
                if locale == "en" {
                    XCTAssertFalse(value.contains("'"), "en.\(key.rawValue) uses a straight apostrophe")
                    XCTAssertFalse(value.contains("..."), "en.\(key.rawValue) uses three dots")
                }
                for term in banned {
                    XCTAssertFalse(value.lowercased().contains(term), "\(locale).\(key.rawValue) contains \(term)")
                }
            }
        }
    }

    private func extractPositionalPlaceholders(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "%[0-9]+\\$(?:@|lld)") else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }
}
