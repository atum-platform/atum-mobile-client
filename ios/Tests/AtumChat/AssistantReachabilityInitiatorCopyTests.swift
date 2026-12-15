import Foundation
import XCTest
@testable import AtumChat

/// `REQ-A-TALKS-TO-B-BOT-INITIATOR-01`: Verifies the locked 5-locale copy table
/// for starting a direct chat with a contact’s assistant (`ContactAssistantInitiatorCopy`).
final class AssistantReachabilityInitiatorCopyTests: XCTestCase {
    typealias Copy = ContactAssistantInitiatorCopy

    func testAllKeysHaveAllFiveLocalesAsNonEmptyTrimmedNFCStrings() {
        XCTAssertEqual(Copy.locales, ["en", "vi", "ja", "zh", "zh-Hant"])
        XCTAssertEqual(Set(Copy.tables.keys), Set(Copy.locales))
        XCTAssertEqual(Copy.Key.allCases.count, 10)

        for locale in Copy.locales {
            let table = Copy.tables[locale] ?? [:]
            XCTAssertEqual(table.count, Copy.Key.allCases.count, "Locale \(locale) missing keys")
            for key in Copy.Key.allCases {
                let value = table[key] ?? ""
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                XCTAssertFalse(trimmed.isEmpty, "\(locale) \(key) must be non-empty")
                XCTAssertEqual(value, trimmed, "\(locale) \(key) must have no leading/trailing whitespace")
                XCTAssertEqual(
                    Array(value.unicodeScalars),
                    Array(value.precomposedStringWithCanonicalMapping.unicodeScalars),
                    "\(locale) \(key) must be strictly Unicode NFC"
                )
            }
        }
    }

    func testExportKeysUseSharedNamespaceAndAreUnique() {
        XCTAssertEqual(Copy.Key.namespace, "src.matrix.contact-assistant-initiator-copy.copies.")
        let exportKeys = Copy.Key.allCases.map(\.exportKey)
        XCTAssertEqual(Set(exportKeys).count, Copy.Key.allCases.count)
        for key in Copy.Key.allCases {
            XCTAssertTrue(key.exportKey.hasPrefix(Copy.Key.namespace), "\(key)")
        }
    }

    func testPositionalPlaceholderParityAndFormattingAcrossAllLocales() {
        for key in Copy.Key.allCases {
            let expected = key.argumentKinds
            for locale in Copy.locales {
                let value = Copy.template(key, locale: locale)
                XCTAssertFalse(value.contains("{") || value.contains("}"),
                               "\(locale) \(key) must not contain raw ICU braces")
                XCTAssertFalse(value.contains("%@") || value.contains("%d") || value.contains("%lld"),
                               "\(locale) \(key) must use positional tokens (%N$@ / %N$lld)")
                XCTAssertEqual(extractPositionalTokens(from: value), expected,
                               "\(locale) \(key) placeholder mismatch")
            }
        }

        // Parameterized keys format cleanly across all 5 locales and never re-scan filled text.
        for key in [Copy.Key.messageContactAssistantAccessibility, .messageContactAssistantSubtitle] {
            for locale in Copy.locales {
                let rendered = Copy.text(key, locale: locale, arguments: [.text("Minh")])
                XCTAssertFalse(rendered.contains("%"), "\(locale) \(key) left unformatted token: \(rendered)")
                XCTAssertTrue(rendered.contains("Minh"), "\(locale) \(key) missing name: \(rendered)")

                let literalToken = Copy.text(key, locale: locale, arguments: [.text("%1$@")])
                XCTAssertTrue(literalToken.contains("%1$@"), "Single-pass formatter must not re-scan argument text")
            }
        }

        // Locale normalization & pinned-export precedence.
        XCTAssertEqual(Copy.text(.messageAssistantAction, locale: "en-US"), "Message assistant")
        XCTAssertEqual(Copy.text(.messageAssistantAction, locale: "vi_VN"), "Nhắn tin cho trợ lý")
        XCTAssertEqual(Copy.text(.messageAssistantAction, locale: "ja-JP"), "アシスタントにメッセージ")
        XCTAssertEqual(Copy.text(.messageAssistantAction, locale: "zh-Hans-CN"), "给助手发消息")
        XCTAssertEqual(Copy.text(.messageAssistantAction, locale: "zh_TW"), "傳訊息給助理")
        XCTAssertEqual(Copy.text(.messageAssistantAction, locale: "zh-Hant-HK"), "傳訊息給助理")
        XCTAssertEqual(Copy.text(.messageAssistantAction, locale: "fr-FR"), "Message assistant")

        let override = Copy.text(.messageAssistantAction, locale: "en") { exportKey, _ in
            exportKey == Copy.Key.messageAssistantAction.exportKey ? "Pinned Label" : nil
        }
        XCTAssertEqual(override, "Pinned Label")

        let fallback = Copy.text(.messageAssistantAction, locale: "vi") { _, _ in "" }
        XCTAssertEqual(fallback, "Nhắn tin cho trợ lý")
    }

    func testVoiceTypographyZeroJargonAndZeroBannedAppReviewTerms() {
        let forbiddenJargonWords = [
            "matrix", "synapse", "mas", "hermes", "sql", "api", "http", "mxid", "uuid", "rpc",
            "stranger", "strangers", "only_me", "friends_only", "invite_denied", "not_found",
            "rate_limited", "outbox", "broker", "token", "400", "401", "403", "404", "409", "429", "503",
        ]
        let bannedAppReviewSubstrings = [
            "gift", "quà tặng", "ギフト", "礼物", "禮物", "payout", "bank transfer", "payment qr",
            "vietqr", "payos", "stripe", "paypal", "element x", "earn protons",
        ]
        let forbiddenViSubstrings = [
            "nhân viên", "tín dụng", "protons", "trả lại", "đào tạo", "name_bot", "~/atum",
        ]

        for locale in Copy.locales {
            for key in Copy.Key.allCases {
                let value = Copy.template(key, locale: locale)
                let lowered = value.lowercased()
                XCTAssertFalse(value.contains("!") || value.contains("！"),
                               "\(locale) \(key) must not contain exclamation marks")

                let words = lowered.components(
                    separatedBy: CharacterSet.letters.union(.decimalDigits).union(CharacterSet(charactersIn: "_")).inverted
                )
                for term in forbiddenJargonWords {
                    XCTAssertFalse(words.contains(term), "\(locale) \(key) contains forbidden jargon '\(term)'")
                }
                for banned in bannedAppReviewSubstrings {
                    XCTAssertFalse(lowered.contains(banned), "\(locale) \(key) contains banned App Review term '\(banned)'")
                }
                if locale == "en" {
                    XCTAssertFalse(words.contains("please"), "en \(key) must not contain 'please'")
                    XCTAssertFalse(value.contains("'"), "en \(key) must use curly apostrophes only")
                    XCTAssertFalse(value.contains("..."), "en \(key) must use horizontal ellipsis only")
                }
                if locale == "vi" {
                    for forbidden in forbiddenViSubstrings {
                        XCTAssertFalse(lowered.contains(forbidden), "vi \(key) violates glossary: '\(forbidden)'")
                    }
                }
            }
        }
    }

    // MARK: - Helper

    private func extractPositionalTokens(from text: String) -> [Copy.ArgumentKind] {
        guard let regex = try? NSRegularExpression(pattern: "%(\\d+)\\$(@|lld)") else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        var found: [Int: Copy.ArgumentKind] = [:]
        for match in regex.matches(in: text, range: range) {
            guard let posRange = Range(match.range(at: 1), in: text),
                  let kindRange = Range(match.range(at: 2), in: text),
                  let pos = Int(text[posRange]) else { continue }
            let kind: Copy.ArgumentKind = text[kindRange] == "@" ? .text : .number
            found[pos] = kind
        }
        guard let maxPos = found.keys.max() else { return [] }
        return (1...maxPos).compactMap { found[$0] }
    }
}
