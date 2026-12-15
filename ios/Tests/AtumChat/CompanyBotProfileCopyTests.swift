import Foundation
import XCTest
@testable import AtumChat

final class CompanyBotProfileCopyTests: XCTestCase {
    // MARK: - 1. Five-Locale Copy Table Integrity & Hard Bans

    func testAllKeysExistInAllFiveLocalesAreNonEmptyNFCAndFreeOfBannedTerms() {
        XCTAssertEqual(CompanyBotProfilePendingCopy.locales, ["en", "vi", "ja", "zh", "zh-Hant"])

        for locale in CompanyBotProfilePendingCopy.locales {
            for key in CompanyBotProfilePendingCopy.Key.allCases {
                let raw = CompanyBotProfilePendingCopy.raw(key, locale: locale)
                XCTAssertFalse(raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               "Empty copy for \(locale).\(key.rawValue)")

                // Strict Unicode NFC check (scalar-level comparison so NFD is caught).
                let nfc = raw.precomposedStringWithCanonicalMapping
                XCTAssertTrue(raw.unicodeScalars.elementsEqual(nfc.unicodeScalars),
                              "Non-NFC copy for \(locale).\(key.rawValue)")

                // Hard ban: zero legacy role labels in any upgraded Team Space copy.
                let banned = CompanyBotProfilePendingCopy.forbiddenTerms(in: raw, locale: locale)
                XCTAssertTrue(banned.isEmpty,
                              "Banned terms \(banned) found in \(locale).\(key.rawValue): \(raw)")

                // Positional placeholder verification.
                let expectedArgs = key.argumentKinds
                for (offset, kind) in expectedArgs.enumerated() {
                    let token = kind == .text ? "%\(offset + 1)$@" : "%\(offset + 1)$lld"
                    XCTAssertTrue(raw.contains(token),
                                  "Missing placeholder \(token) in \(locale).\(key.rawValue): \(raw)")
                }
            }
        }
    }

    func testLockedEnglishAndVietnameseCopyMatchesSpecVerbatim() {
        XCTAssertEqual(
            CompanyBotProfilePendingCopy.text(.defaultBotName, locale: "en", arguments: [.text("Skinexa")]),
            "Skinexa Assistant"
        )
        XCTAssertEqual(
            CompanyBotProfilePendingCopy.text(.defaultBotName, locale: "vi", arguments: [.text("Skinexa")]),
            "Trợ lý Skinexa"
        )
        XCTAssertEqual(
            CompanyBotProfilePendingCopy.text(.createStepTitle, locale: "en"),
            "Name your company bot"
        )
        XCTAssertEqual(
            CompanyBotProfilePendingCopy.text(.createStepTitle, locale: "vi"),
            "Đặt tên cho bot công ty"
        )
        XCTAssertEqual(
            CompanyBotProfilePendingCopy.text(.composerPlaceholder, locale: "en", arguments: [.text("Evelyn")]),
            "Message Evelyn"
        )
        XCTAssertEqual(
            CompanyBotProfilePendingCopy.text(.composerPlaceholder, locale: "vi", arguments: [.text("Evelyn")]),
            "Nhắn cho Evelyn"
        )
        XCTAssertEqual(
            CompanyBotProfilePendingCopy.text(.introVisibilityLine, locale: "en", arguments: [.text("Evelyn")]),
            "Only you can see this chat. Your workspace owner sets Evelyn's name and instructions."
        )
        XCTAssertEqual(
            CompanyBotProfilePendingCopy.text(.introVisibilityLine, locale: "vi", arguments: [.text("Evelyn")]),
            "Chỉ mình bạn thấy cuộc trò chuyện này. Chủ không gian làm việc quản lý tên và hướng dẫn của Evelyn."
        )
        XCTAssertEqual(
            CompanyBotProfilePendingCopy.text(.leaveCompanyNotice, locale: "en", arguments: [.text("Skinexa"), .text("Evelyn")]),
            "You'll lose access to Skinexa's channels, board, and chats with Evelyn."
        )
        XCTAssertEqual(
            CompanyBotProfilePendingCopy.text(.leaveCompanyNotice, locale: "vi", arguments: [.text("Skinexa"), .text("Evelyn")]),
            "Bạn sẽ mất quyền truy cập các kênh, bảng công ty và đoạn chat với Evelyn của Skinexa."
        )
        XCTAssertEqual(
            CompanyBotProfilePendingCopy.text(.legacyWelcomePushFallback, locale: "en", arguments: [.text("Evelyn")]),
            "Evelyn sent you a message"
        )
        XCTAssertEqual(
            CompanyBotProfilePendingCopy.text(.legacyWelcomePushFallback, locale: "vi", arguments: [.text("Evelyn")]),
            "Evelyn đã gửi cho bạn một tin nhắn"
        )
    }

    func testGeneralWelcomeBodyStaysWithin240CharBoundInAllFiveLocales() {
        let maxBotName = String(repeating: "E", count: 40)
        let maxCompanyName = String(repeating: "C", count: 120)
        for locale in CompanyBotProfilePendingCopy.locales {
            let formatted = CompanyBotProfilePendingCopy.text(
                .generalWelcomeBody,
                locale: locale,
                arguments: [.text(maxBotName), .text(maxCompanyName)]
            )
            XCTAssertLessThanOrEqual(formatted.count, 240,
                                     "C-13 generalWelcomeBody exceeded 240 chars in \(locale): \(formatted.count)")
        }
    }

    func testPinnedExportWinsOverPendingCopyAndFormatterDoesNotRescanArguments() {
        // Exported value wins when non-empty.
        let exported = CompanyBotProfilePendingCopy.text(
            .composerPlaceholder,
            locale: "en",
            arguments: [.text("Evelyn")],
            exported: { key, args in
                XCTAssertEqual(key, "src.matrix.company-bot-profile-copy.copies.composerPlaceholder")
                XCTAssertEqual(args, [.text("Evelyn")])
                return "Pinned: Evelyn"
            }
        )
        XCTAssertEqual(exported, "Pinned: Evelyn")

        // Nil or empty falls back cleanly to the pending table.
        let fallbackNil = CompanyBotProfilePendingCopy.text(
            .composerPlaceholder,
            locale: "vi-VN",
            arguments: [.text("Evelyn")],
            exported: { _, _ in nil }
        )
        XCTAssertEqual(fallbackNil, "Nhắn cho Evelyn")

        let fallbackEmpty = CompanyBotProfilePendingCopy.text(
            .composerPlaceholder,
            locale: "zh_TW",
            arguments: [.text("Evelyn")],
            exported: { _, _ in "" }
        )
        XCTAssertEqual(fallbackEmpty, "傳訊息給 Evelyn")

        // Single-pass formatter never re-scans substituted tokens.
        let injectionSafe = CompanyBotProfilePendingCopy.text(
            .leaveCompanyNotice,
            locale: "en",
            arguments: [.text("%2$@ Corp"), .text("Evelyn")]
        )
        XCTAssertEqual(injectionSafe, "You'll lose access to %2$@ Corp's channels, board, and chats with Evelyn.")

        // Locale normalization.
        XCTAssertEqual(CompanyBotProfilePendingCopy.normalized("zh-Hant-HK"), "zh-Hant")
        XCTAssertEqual(CompanyBotProfilePendingCopy.normalized("zh_TW"), "zh-Hant")
        XCTAssertEqual(CompanyBotProfilePendingCopy.normalized("zh-Hans-CN"), "zh")
        XCTAssertEqual(CompanyBotProfilePendingCopy.normalized("vi_VN"), "vi")
        XCTAssertEqual(CompanyBotProfilePendingCopy.normalized("ja-JP"), "ja")
    }

    // MARK: - 2. Presentation Helpers

    func testEffectiveNameHandleAndMentionTokenResolution() {
        // Named profile takes precedence.
        XCTAssertEqual(
            CompanyBotProfilePresentation.effectiveName(profileDisplayName: "Evelyn", companyName: "Skinexa", locale: "en"),
            "Evelyn"
        )

        // Unnamed computes C-01 when within 40 chars and valid.
        XCTAssertEqual(
            CompanyBotProfilePresentation.effectiveName(profileDisplayName: nil, companyName: "Skinexa", locale: "en"),
            "Skinexa Assistant"
        )
        XCTAssertEqual(
            CompanyBotProfilePresentation.effectiveName(profileDisplayName: nil, companyName: "Skinexa", locale: "vi"),
            "Trợ lý Skinexa"
        )

        // Long company name falls back to C-01b ("Assistant" / "Trợ lý").
        let longCompany = String(repeating: "A", count: 50)
        XCTAssertEqual(
            CompanyBotProfilePresentation.effectiveName(profileDisplayName: nil, companyName: longCompany, locale: "en"),
            "Assistant"
        )
        XCTAssertEqual(
            CompanyBotProfilePresentation.effectiveName(profileDisplayName: nil, companyName: longCompany, locale: "vi"),
            "Trợ lý"
        )

        // Explicit legacy protocol fallback returns "Chief of Staff" ONLY when opted in and unavailable.
        XCTAssertEqual(
            CompanyBotProfilePresentation.effectiveName(
                profileDisplayName: nil,
                companyName: "Skinexa",
                locale: "en",
                fallbackToChiefOfStaffWhenUnavailable: true
            ),
            "Chief of Staff"
        )
        XCTAssertEqual(
            CompanyBotProfilePresentation.effectiveName(
                profileDisplayName: "Evelyn",
                companyName: "Skinexa",
                locale: "en",
                fallbackToChiefOfStaffWhenUnavailable: true
            ),
            "Evelyn"
        )

        // Effective handle & mention token.
        XCTAssertEqual(CompanyBotProfilePresentation.effectiveHandle("evelyn_bot"), "@evelyn_bot")
        XCTAssertEqual(CompanyBotProfilePresentation.effectiveHandle("@Evelyn_BOT"), "@evelyn_bot")
        XCTAssertNil(CompanyBotProfilePresentation.effectiveHandle("evelyn"))
        XCTAssertEqual(
            CompanyBotProfilePresentation.mentionToken(handle: "evelyn_bot", effectiveName: "Evelyn"),
            "@evelyn_bot"
        )
        XCTAssertEqual(
            CompanyBotProfilePresentation.mentionToken(handle: nil, effectiveName: "Evelyn"),
            "@Evelyn"
        )
    }

    func testOwnerEditorDisplayNameAndHandleValidationAndCooldownFormatting() {
        // Display name validation.
        XCTAssertEqual(
            CompanyBotProfilePresentation.validateDisplayName("  Evelyn  "),
            .valid(normalized: "Evelyn")
        )
        XCTAssertEqual(CompanyBotProfilePresentation.validateDisplayName("   "), .invalid(.empty))
        XCTAssertEqual(
            CompanyBotProfilePresentation.validateDisplayName(String(repeating: "A", count: 41)),
            .invalid(.tooLong)
        )
        XCTAssertEqual(CompanyBotProfilePresentation.validateDisplayName("Atum Bot"), .invalid(.reserved))
        XCTAssertEqual(CompanyBotProfilePresentation.validateDisplayName("Evelyn \u{2705}"), .invalid(.checkMark))
        XCTAssertEqual(CompanyBotProfilePresentation.validateDisplayName("Eve\nlyn"), .invalid(.controlCharacters))
        XCTAssertTrue(CompanyBotProfilePresentation.shouldOmitUnchangedLegacyName(
            currentDisplayName: String(repeating: "L", count: 60),
            draftDisplayName: String(repeating: "L", count: 60)
        ))

        // Handle validation.
        XCTAssertEqual(
            CompanyBotProfilePresentation.validateHandleInput("@Evelyn_BOT"),
            .valid(normalizedHandle: "evelyn_bot", displayHandle: "@evelyn_bot")
        )
        XCTAssertEqual(
            CompanyBotProfilePresentation.validateHandleInput("a_bot"),
            .valid(normalizedHandle: "a_bot", displayHandle: "@a_bot")
        )
        XCTAssertEqual(CompanyBotProfilePresentation.validateHandleInput(""), .invalid(.empty))
        XCTAssertEqual(CompanyBotProfilePresentation.validateHandleInput("evelyn"), .invalid(.missingBotSuffix))
        XCTAssertEqual(CompanyBotProfilePresentation.validateHandleInput("@@evelyn_bot"), .invalid(.invalidCharacters))
        XCTAssertEqual(CompanyBotProfilePresentation.validateHandleInput("1evelyn_bot"), .invalid(.invalidCharacters))
        XCTAssertEqual(
            CompanyBotProfilePresentation.validateHandleInput(String(repeating: "a", count: 29) + "_bot"),
            .invalid(.tooLong)
        )

        // 30-day cooldown formatting.
        XCTAssertEqual(CompanyBotProfilePresentation.cooldownDays(fromRetryAfterSeconds: 1), 1)
        XCTAssertEqual(CompanyBotProfilePresentation.cooldownDays(fromRetryAfterSeconds: 86_400), 1)
        XCTAssertEqual(CompanyBotProfilePresentation.cooldownDays(fromRetryAfterSeconds: 86_401), 2)
        XCTAssertEqual(CompanyBotProfilePresentation.cooldownDays(fromRetryAfterSeconds: 2_592_000), 30)

        XCTAssertEqual(
            CompanyBotProfilePresentation.formatRenameCooldown(botName: "Evelyn", retryAfterSeconds: 3_600, locale: "en"),
            "You can change Evelyn's handle again in 1 day."
        )
        XCTAssertEqual(
            CompanyBotProfilePresentation.formatRenameCooldown(botName: "Evelyn", retryAfterSeconds: 2_592_000, locale: "en"),
            "You can change Evelyn's handle again in 30 days."
        )
        XCTAssertEqual(
            CompanyBotProfilePresentation.formatRenameCooldown(botName: "Evelyn", retryAfterSeconds: 2_592_000, locale: "vi"),
            "Bạn có thể đổi handle của Evelyn sau 30 ngày nữa."
        )
        XCTAssertEqual(
            CompanyBotProfilePresentation.formatRenameCooldown(botName: "Evelyn", retryAfterSeconds: 2_592_000, locale: "ja"),
            "Evelyn のハンドルはあと 30 日で再び変更できます。"
        )
    }

    func testDeterministicPresetPortraitGoldenVectors() {
        XCTAssertEqual(CompanyBotProfilePresentation.presetPackVersion, 1)
        XCTAssertEqual(CompanyBotProfilePresentation.presetPortraits.count, 8)

        // Golden vectors: `parseInt(companyId[0..8], 16) mod 8`.
        // Skinexa: 0xd6e07954 = 3605035348; 3605035348 % 8 == 4.
        XCTAssertEqual(
            CompanyBotProfilePresentation.defaultPresetIndex(forCompanyID: "d6e07954-be2e-42d0-bcda-7b9efe7e02ce"),
            4
        )
        XCTAssertEqual(
            CompanyBotProfilePresentation.defaultPreset(forCompanyID: "d6e07954-be2e-42d0-bcda-7b9efe7e02ce").id,
            "preset-05"
        )
        XCTAssertEqual(
            CompanyBotProfilePresentation.defaultPresetIndex(forCompanyID: "00000000-0000-4000-8000-000000000000"),
            0
        )
        XCTAssertEqual(
            CompanyBotProfilePresentation.defaultPresetIndex(forCompanyID: "00000007-0000-4000-8000-000000000000"),
            7
        )
        XCTAssertEqual(
            CompanyBotProfilePresentation.defaultPresetIndex(forCompanyID: "ffffffff-ffff-4fff-8fff-ffffffffffff"),
            7
        )
        XCTAssertEqual(
            CompanyBotProfilePresentation.defaultPresetIndex(forCompanyID: "not-hex"),
            0
        )
    }
}
