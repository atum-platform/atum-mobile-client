import CryptoKit
import Foundation
import XCTest
@testable import AtumChat

/// Wave `W4` (`REQ-CONTACTS-AUTO-SIGNUP-01`, `REQ-AGENT-DEFAULT-REACHABILITY-01`, &
/// `REQ-BOT-COMMS-SETTINGS-AND-CONTACTS-DEFAULT-01`):
/// Verifies all 197 keys × 5 locales (985 strings) of the locked copy table
/// (`copy-contacts-discovery-reach-v1-20261213.md` updated by
/// `locked-copy-contacts-default-and-s2-notices-20261215.md` Part 1A/1B) and the pure
/// `AssistantReachabilityPresentation` helpers.
final class ContactsDiscoveryReachCopyTests: XCTestCase {
    typealias Copy = ContactsDiscoveryReachPendingCopy
    typealias P = AssistantReachabilityPresentation

    /// Canonical SHA-256 over all 197 × 5 = 985 `(key\tlocale\tvalue\n)` records
    /// derived from the 2026-12-15 locked Contacts-only Default-ON table.
    private static let expectedCanonicalSHA256 =
        "e0e1df18ececaf4e5447ba8d49ab8132b123561cfd4dcc704738cea30aefc1f1"

    // MARK: - 1. Locked 5-Locale Copy Table Integrity (197 × 5 = 985)

    func testAll197KeysHaveAllFiveLocalesAsNonEmptyNFCStrings() {
        XCTAssertEqual(Copy.locales, ["en", "vi", "ja", "zh", "zh-Hant"])
        XCTAssertEqual(Copy.Key.allCases.count, 197)
        XCTAssertEqual(Set(Copy.tables.keys), Set(Copy.locales))

        var totalStrings = 0
        for locale in Copy.locales {
            let table = Copy.tables[locale] ?? [:]
            XCTAssertEqual(table.count, 197, "Locale \(locale) must carry all 197 keys")
            for key in Copy.Key.allCases {
                let value = table[key] ?? ""
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(locale) \(key)")
                XCTAssertEqual(value, value.trimmingCharacters(in: .whitespacesAndNewlines), "\(locale) \(key)")
                XCTAssertEqual(
                    Array(value.unicodeScalars),
                    Array(value.precomposedStringWithCanonicalMapping.unicodeScalars),
                    "\(locale) \(key) must be strictly Unicode NFC"
                )
                totalStrings += 1
            }
        }
        XCTAssertEqual(totalStrings, 985)
    }

    func testCanonicalDigestMatchesLockedMarkdownSpecVerbatim() {
        XCTAssertEqual(Copy.canonicalTableSHA256, Self.expectedCanonicalSHA256)

        var hasher = SHA256()
        for key in Copy.Key.allCases {
            for locale in Copy.locales {
                let value = Copy.tables[locale]?[key] ?? ""
                let record = "\(key.rawValue)\t\(locale)\t\(value)\n"
                hasher.update(data: Data(record.utf8))
            }
        }
        let computed = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(computed, Self.expectedCanonicalSHA256, "Copy table drifted from locked 5-locale spec")
    }

    func testExportKeysUseSharedNamespaceAndAreUnique() {
        XCTAssertEqual(Copy.Key.namespace, "src.matrix.contacts-discovery-reach-copy.copies.")
        XCTAssertEqual(Copy.Key.inviteAcceptTitle.exportKey,
                       "src.matrix.contacts-discovery-reach-copy.copies.inviteAcceptTitle")
        XCTAssertEqual(Copy.Key.reachToggleSubtitleOn.exportKey,
                       "src.matrix.contacts-discovery-reach-copy.copies.reachToggleSubtitleOn")
        XCTAssertEqual(Copy.Key.reachBlocklistSummary.exportKey,
                       "src.matrix.contacts-discovery-reach-copy.copies.reachBlocklistSummary")
        XCTAssertEqual(Copy.Key.visitorTemporarilyUnavailableNotice.exportKey,
                       "src.matrix.contacts-discovery-reach-copy.copies.visitorTemporarilyUnavailableNotice")

        let allExportKeys = Copy.Key.allCases.map(\.exportKey)
        XCTAssertEqual(Set(allExportKeys).count, 197)
        for key in Copy.Key.allCases {
            XCTAssertTrue(key.exportKey.hasPrefix(Copy.Key.namespace), "\(key)")
        }
    }

    // MARK: - 2. Positional Placeholders (41 Parameterized Keys) & Zero Raw ICU Braces

    func testPositionalPlaceholderParityAndZeroRawICUBracesAcrossAll985Strings() {
        let parameterized = Copy.Key.allCases.filter { !$0.argumentKinds.isEmpty }
        XCTAssertEqual(parameterized.count, 41, "Locked spec has exactly 41 parameterized keys")

        for key in Copy.Key.allCases {
            let expectedKinds = key.argumentKinds
            for locale in Copy.locales {
                let value = Copy.template(key, locale: locale)
                XCTAssertFalse(value.contains("{") || value.contains("}"),
                               "\(locale) \(key) must never contain raw ICU braces")
                XCTAssertFalse(value.contains("%@") || value.contains("%d") || value.contains("%lld"),
                               "\(locale) \(key) must use positional tokens (%N$@ / %N$lld)")

                let extracted = extractPositionalTokens(from: value)
                XCTAssertEqual(extracted, expectedKinds,
                               "\(locale) \(key) placeholder mismatch: expected \(expectedKinds), got \(extracted)")
            }
        }
    }

    func testEveryParameterizedKeyFormatsCleanlyInEveryLocale() {
        for key in Copy.Key.allCases where !key.argumentKinds.isEmpty {
            let args: [Copy.Argument] = key.argumentKinds.enumerated().map { idx, kind in
                switch kind {
                case .text: return .text("Sample\(idx + 1)")
                case .number: return .number(Int64(idx + 3))
                }
            }
            for locale in Copy.locales {
                let resolved = Copy.text(key, locale: locale, arguments: args)
                XCTAssertFalse(resolved.contains("%"), "\(locale) \(key) left unformatted token: \(resolved)")
                XCTAssertTrue(resolved.contains("Sample1") || resolved.contains("3"), "\(locale) \(key)")
            }
        }
    }

    func testSinglePassFormatterAndPinnedExportPrecedence() {
        XCTAssertEqual(
            Copy.format("%2$@ / %1$@", arguments: [.text("first"), .text("second")]),
            "second / first"
        )
        XCTAssertEqual(
            Copy.format("Saving %1$lld of %2$lld…", arguments: [.number(2), .number(5)]),
            "Saving 2 of 5…"
        )
        XCTAssertEqual(
            Copy.format("Hi %1$@", arguments: [.text("%1$@ %2$lld")]),
            "Hi %1$@ %2$lld",
            "Filled values must never be re-scanned"
        )
        XCTAssertEqual(Copy.format("100%% ready", arguments: []), "100% ready")
        XCTAssertEqual(Copy.format("%1$@ left", arguments: []), "%1$@ left")
        XCTAssertEqual(Copy.format("%1$lld left", arguments: [.text("oops")]), "%1$lld left")

        // Locale normalization
        XCTAssertEqual(Copy.text(.keepAction, locale: "en-US"), "Keep")
        XCTAssertEqual(Copy.text(.keepAction, locale: "vi_VN"), "Giữ lại")
        XCTAssertEqual(Copy.text(.keepAction, locale: "ja-JP"), "残す")
        XCTAssertEqual(Copy.text(.keepAction, locale: "zh-Hans-CN"), "保留")
        XCTAssertEqual(Copy.text(.keepAction, locale: "zh_TW"), "保留")
        XCTAssertEqual(Copy.text(.policyModeOnlyMeLabel, locale: "zh-Hant-HK"), "僅限自己")
        XCTAssertEqual(Copy.text(.policyModeOnlyMeLabel, locale: "fr-FR"), "Only me")

        // Pinned export wins when non-empty; empty/nil falls back to pending table
        let exportOverride = Copy.text(.keepAction, locale: "en") { exportKey, _ in
            exportKey == Copy.Key.keepAction.exportKey ? "Pinned Keep" : nil
        }
        XCTAssertEqual(exportOverride, "Pinned Keep")

        let fallback = Copy.text(.keepAction, locale: "vi") { _, _ in "" }
        XCTAssertEqual(fallback, "Giữ lại")
    }

    // MARK: - 3. Voice, Jargon & Terminology Compliance Rules

    func testVoiceTypographyJargonAndVietnameseGlossaryRules() {
        let forbiddenJargonWords = [
            "matrix", "synapse", "mas", "hermes", "sql", "api", "http", "mxid", "uuid", "rpc",
            "only_me", "friends_only", "outbox", "broker", "token", "400", "401", "403", "404", "409", "429", "503",
            "0534", "0558", "0601", "0610", "0612", "0635", "0637", "0643",
        ]
        let forbiddenViSubstrings = [
            "nhân viên", "tín dụng", "Protons", "trả lại", "đào tạo", "name_bot", "~/Atum",
        ]

        for locale in Copy.locales {
            for key in Copy.Key.allCases {
                let value = Copy.template(key, locale: locale)
                XCTAssertFalse(value.contains("!") || value.contains("！"), "\(locale) \(key) must not contain exclamation")
                let words = value.lowercased()
                    .components(separatedBy: CharacterSet.letters.union(.decimalDigits).union(CharacterSet(charactersIn: "_")).inverted)
                for term in forbiddenJargonWords {
                    XCTAssertFalse(words.contains(term), "\(locale) \(key) contains forbidden jargon '\(term)'")
                }
                if locale == "en" {
                    XCTAssertFalse(words.contains("please"), "en \(key) must not contain 'please'")
                    XCTAssertFalse(value.contains("'"), "en \(key) must use curly apostrophes only")
                    XCTAssertFalse(value.contains("..."), "en \(key) must use horizontal ellipsis only")
                }
                if locale == "vi" {
                    for forbidden in forbiddenViSubstrings {
                        XCTAssertFalse(value.contains(forbidden), "vi \(key) violates glossary: '\(forbidden)'")
                    }
                }
            }
        }
    }

    // MARK: - 4. Pure Presentation Layer Tests

    func testOD6MicroUSDFormattingAndDefaults() {
        XCTAssertEqual(P.formatMicroUSD(P.defaultContactCapMicroUsd), "US$0.50")
        XCTAssertEqual(P.formatMicroUSD(P.defaultMonthlyBudgetMicroUsd), "US$10")
        XCTAssertEqual(P.formatMicroUSD(0), "US$0")
        XCTAssertEqual(P.formatMicroUSD(1_000_000), "US$1")
        XCTAssertEqual(P.formatMicroUSD(1_250_000), "US$1.25")
        XCTAssertEqual(P.formatMicroUSD(50_000), "US$0.05")
        XCTAssertEqual(P.formatMicroUSD(5_000), "US$0.005")
        XCTAssertEqual(P.formatMicroUSD(-100), "US$0")

        let confirm = P.reachEnableConfirmation()
        XCTAssertEqual(confirm.title, .reachConfirmTitle)
        XCTAssertEqual(confirm.billingLine, .reachConfirmBillingLine)
        XCTAssertEqual(confirm.friendsLine, .reachConfirmFriendsLine)
        XCTAssertEqual(confirm.inviteKeepLine, .reachConfirmInviteKeepLine)
        XCTAssertEqual(confirm.visibilityLine, .reachConfirmVisibilityLine)
        XCTAssertTrue(confirm.budgetLine.resolve(locale: "en").contains("US$0.50"))
        XCTAssertTrue(confirm.budgetLine.resolve(locale: "en").contains("US$10"))
    }

    func testReachSectionFailClosedStatesNeverRenderReadFailureAsOff() {
        XCTAssertEqual(P.reachSection(status: .disabled, policy: nil), .hidden)
        XCTAssertEqual(P.reachSection(status: .loading, policy: nil), .loading)
        XCTAssertEqual(P.reachSection(status: .unavailable, policy: nil), .readError(banner: .reachReadErrorBanner))
        XCTAssertEqual(P.reachSection(status: .failed, policy: nil), .readError(banner: .reachReadErrorBanner))

        // Legacy server policy without reach support must stay hidden (fail-closed)
        let legacyPolicy = P.PolicySnapshot(
            audienceMode: .friends,
            publicDiscoverable: false,
            fundingReady: true,
            contactsReachSupported: false,
            contactsReach: true,
            contactMonthlyMicroUsd: 500_000,
            contactsMonthlyBudgetMicroUsd: 10_000_000,
            contactsAllocatedMicroUsd: 0,
            contactsSpendMicroUsd: 0,
            strangerMonthlyMicroUsd: 0,
            strangerDailyTurns: 5,
            strangerMaxMonthlyVisitors: 50
        )
        XCTAssertEqual(P.reachSection(status: .loaded, policy: legacyPolicy), .hidden)

        // Effective reach active
        let activePolicy = P.PolicySnapshot(
            audienceMode: .friends,
            publicDiscoverable: false,
            fundingReady: true,
            contactsReachSupported: true,
            contactsReach: true,
            contactMonthlyMicroUsd: 500_000,
            contactsMonthlyBudgetMicroUsd: 10_000_000,
            contactsAllocatedMicroUsd: 2_500_000,
            contactsSpendMicroUsd: 750_000,
            strangerMonthlyMicroUsd: 0,
            strangerDailyTurns: 5,
            strangerMaxMonthlyVisitors: 50
        )
        guard case let .ready(model) = P.reachSection(status: .loaded, policy: activePolicy, isStale: false) else {
            return XCTFail("Expected ready model")
        }
        XCTAssertTrue(model.isToggleOn)
        XCTAssertNil(model.staleBanner)
        XCTAssertEqual(model.defaultsNote, .reachDefaultsNote)
        XCTAssertEqual(model.blocklistSummary, .reachBlocklistSummary)
        XCTAssertEqual(
            model.toggleSubtitle.resolve(locale: "en"),
            "Saved contacts can message your assistant by default, capped at US$0.50 per contact and US$10 total per month."
        )
        XCTAssertEqual(
            Copy.text(model.blocklistSummary, locale: "en"),
            "Block any contact anytime from their profile, or turn this off with one tap."
        )
        XCTAssertTrue(model.usageSummary.resolve(locale: "en").contains("US$2.50"))
        XCTAssertTrue(model.spendDetail.resolve(locale: "en").contains("US$0.75"))

        // Effective reach explicitly off on server
        let offPolicy = P.PolicySnapshot(
            audienceMode: .onlyMe,
            publicDiscoverable: false,
            fundingReady: true,
            contactsReachSupported: true,
            contactsReach: false,
            contactMonthlyMicroUsd: 500_000,
            contactsMonthlyBudgetMicroUsd: 10_000_000,
            contactsAllocatedMicroUsd: 0,
            contactsSpendMicroUsd: 0,
            strangerMonthlyMicroUsd: 0,
            strangerDailyTurns: 5,
            strangerMaxMonthlyVisitors: 50
        )
        guard case let .ready(offModel) = P.reachSection(status: .loaded, policy: offPolicy, isStale: false) else {
            return XCTFail("Expected ready model for off policy")
        }
        XCTAssertFalse(offModel.isToggleOn)
        XCTAssertEqual(offModel.toggleSubtitle.resolve(locale: "en"), "Off — only you can message your assistant.")
        XCTAssertEqual(offModel.blocklistSummary, .reachBlocklistSummary)
    }

    func testContactsDefaultOnLockedEnAndViCopyParity() {
        let expectedEn: [Copy.Key: String] = [
            .reachToggleSubtitleOn: "Saved contacts can message your assistant by default, capped at %1$@ per contact and %2$@ total per month.",
            .reachToggleSubtitleOff: "Off — only you can message your assistant.",
            .reachDefaultsNote: "On for saved contacts by default — capped at US$0.50 per contact and US$10 total per month.",
            .reachBlocklistSummary: "Block any contact anytime from their profile, or turn this off with one tap.",
            .reachOnboardingTitle: "Saved contacts can message your assistant",
            .reachOnboardingBody: "People you save in Personal Contacts can chat with your assistant by default, capped at %1$@ per contact and %2$@ total per month from your prepaid Protons. Turn it off or block anyone anytime.",
            .reachTurnOffConfirmBody: "Saved contacts won’t be able to message your assistant anymore. Friends you added individually aren’t affected.",
            .policyModeOnlyMeHelp: "Off — only you can message this assistant.",
            .policyModeSavedContactsLabel: "Saved contacts (Default)",
            .policyModeSavedContactsHelp: "Saved contacts and friends you’ve allowed can message this assistant within your monthly limits.",
        ]
        let expectedVi: [Copy.Key: String] = [
            .reachToggleSubtitleOn: "Liên hệ đã lưu có thể nhắn tin cho trợ lý theo mặc định, giới hạn %1$@ mỗi liên hệ và tổng %2$@ mỗi tháng.",
            .reachToggleSubtitleOff: "Đang tắt — chỉ mình bạn có thể nhắn tin cho trợ lý.",
            .reachDefaultsNote: "Bật mặc định cho liên hệ đã lưu — giới hạn US$0.50 mỗi liên hệ và tổng US$10 mỗi tháng.",
            .reachBlocklistSummary: "Chặn bất kỳ liên hệ nào từ trang cá nhân của họ, hoặc tắt ngay chỉ với một chạm.",
            .reachOnboardingTitle: "Liên hệ đã lưu có thể nhắn tin cho trợ lý",
            .reachOnboardingBody: "Những người bạn lưu trong Danh bạ cá nhân có thể trò chuyện với trợ lý theo mặc định, giới hạn %1$@ mỗi liên hệ và tổng %2$@ mỗi tháng từ Proton trả trước của bạn. Bạn có thể tắt hoặc chặn bất cứ lúc nào.",
            .reachTurnOffConfirmBody: "Liên hệ đã lưu sẽ không thể nhắn tin cho trợ lý nữa. Bạn bè bạn thêm riêng lẻ không bị ảnh hưởng.",
            .policyModeOnlyMeHelp: "Đang tắt — chỉ mình bạn có thể nhắn tin cho trợ lý này.",
            .policyModeSavedContactsLabel: "Liên hệ đã lưu (Mặc định)",
            .policyModeSavedContactsHelp: "Liên hệ đã lưu và bạn bè bạn cho phép có thể nhắn tin cho trợ lý này trong hạn mức hằng tháng của bạn.",
        ]

        for (key, value) in expectedEn {
            let actual = Copy.template(key, locale: "en")
            XCTAssertEqual(actual, value, "en \(key)")
            XCTAssertEqual(Array(actual.unicodeScalars), Array(actual.precomposedStringWithCanonicalMapping.unicodeScalars))
        }
        for (key, value) in expectedVi {
            let actual = Copy.template(key, locale: "vi")
            XCTAssertEqual(actual, value, "vi \(key)")
            XCTAssertEqual(Array(actual.unicodeScalars), Array(actual.precomposedStringWithCanonicalMapping.unicodeScalars))
        }

        // Verify all 5 locales render reachBlocklistSummary cleanly and policy mode labels reflect default-ON.
        for locale in Copy.locales {
            XCTAssertFalse(Copy.text(.reachBlocklistSummary, locale: locale).isEmpty, "\(locale) reachBlocklistSummary")
            XCTAssertEqual(P.policyModeOption(.friends).label, .policyModeSavedContactsLabel)
            XCTAssertEqual(P.policyModeOption(.friends).help, .policyModeSavedContactsHelp)
            XCTAssertEqual(P.policyModeOption(.onlyMe).help, .policyModeOnlyMeHelp)
        }
    }

    func testVisitorRefusalsPreventEnumerationLeaksAcrossAllCauses() {
        // Blocked / only_me / friends_only / disabled MUST produce identical neutral copy.
        let unavailableReasons: [P.RefusalReason] = [
            .visitorPublicAgentUnavailable,
            .visitorFriendsOnly,
            .disabled,
            .denied,
        ]
        let unavailableRendered = Set(unavailableReasons.map { P.visitorRefusal($0).resolve(locale: "en") })
        XCTAssertEqual(unavailableRendered.count, 1)
        XCTAssertEqual(unavailableRendered.first, Copy.text(.visitorRefusalUnavailable, locale: "en"))

        // Budget exhausted / visitor cap / temporary unavailability MUST produce identical neutral copy.
        let tryLaterReasons: [P.RefusalReason] = [
            .visitorContactsBudgetExhausted,
            .visitorCapExhausted,
            .visitorUnavailable,
            .unavailable,
            .transportUnavailable,
        ]
        let tryLaterRendered = Set(tryLaterReasons.map { P.visitorRefusal($0).resolve(locale: "en") })
        XCTAssertEqual(tryLaterRendered.count, 1)
        XCTAssertEqual(tryLaterRendered.first, Copy.text(.visitorRefusalTryLater, locale: "en"))

        XCTAssertEqual(P.visitorRefusal(.visitorRateLimited).key, .visitorRateLimited)
        XCTAssertEqual(P.visitorRefusal(.visitorPaused).key, .visitorPausedNotice)
    }

    func testPersonCardBadgesStrangersGroupingAndSafetySheet() {
        XCTAssertEqual(P.personCardReachBadge(isBlocked: true, isInviteOrigin: false, effectiveReachOn: true).copyKey,
                       .personCardReachBlockedBadge)
        XCTAssertEqual(P.personCardReachBadge(isBlocked: false, isInviteOrigin: true, effectiveReachOn: true).copyKey,
                       .personCardReachNeedsKeepBadge)
        XCTAssertEqual(P.personCardReachBadge(isBlocked: false, isInviteOrigin: false, effectiveReachOn: true).copyKey,
                       .personCardReachAllowedBadge)
        XCTAssertEqual(P.personCardReachBadge(isBlocked: false, isInviteOrigin: false, effectiveReachOn: false).copyKey,
                       .personCardReachDisabledBadge)

        let sessions = [
            P.StrangerItem(id: "1", visitorMxid: "@a:chat.example", visitorDisplayName: "A", roomID: "!1:chat.example", state: .pendingApproval),
            P.StrangerItem(id: "2", visitorMxid: "@b:chat.example", visitorDisplayName: "B", roomID: "!2:chat.example", state: .active),
            P.StrangerItem(id: "3", visitorMxid: "@c:chat.example", visitorDisplayName: "C", roomID: "!3:chat.example", state: .paused),
            P.StrangerItem(id: "4", visitorMxid: "@d:chat.example", visitorDisplayName: "D", roomID: "!4:chat.example", state: .blocked),
            P.StrangerItem(id: "5", visitorMxid: "@e:chat.example", visitorDisplayName: "E", roomID: "!5:chat.example", state: .promotedGuest),
        ]
        let grouped = P.groupStrangers(sessions)
        XCTAssertEqual(grouped.pending.map(\.id), ["1"])
        XCTAssertEqual(grouped.active.map(\.id), ["2", "3"])
        XCTAssertEqual(grouped.blocked.map(\.id), ["4"])

        let sheet = P.safetySheetModel()
        XCTAssertEqual(sheet.reasons.count, 4)
        XCTAssertEqual(sheet.reportBlockAndLeaveAction, .strangerReportAndBlockAction)
        XCTAssertEqual(sheet.privacyNote, .strangerReportPrivacyNote)

        let emergency = P.ownerEmergencyStopBanner()
        XCTAssertEqual(emergency.title, .ownerEmergencyStopBannerTitle)
        XCTAssertEqual(emergency.body, .ownerEmergencyStopBannerBody)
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
            if let existing = found[pos] {
                XCTAssertEqual(existing, kind, "Conflicting placeholder kind at position \(pos) in \(text)")
            }
            found[pos] = kind
        }
        guard let maxPos = found.keys.max() else { return [] }
        return (1...maxPos).compactMap { found[$0] }
    }
}
