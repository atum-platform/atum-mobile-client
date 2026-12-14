import XCTest
@testable import AtumChat

/// PENDING-COPY for Team Space › Work on iPhone (Mobile `M1b`): the 148-key Mobile subset of
/// the 14 Dec 2026 lock (`copy-space-work-split-phase2-v1-20261214.md`) in all five locales,
/// NFC-normalized, positional `%N$@` / `%N$lld` only, and byte for byte the lock.
final class CompanyWorkPendingCopyTests: XCTestCase {
    private let keyCount = 148

    func testEveryKeyHasAllFiveLocalesNonEmptyAndNFC() {
        XCTAssertEqual(CompanyWorkPendingCopy.Key.allCases.count, keyCount)
        XCTAssertEqual(CompanyWorkPendingCopy.locales, ["en", "vi", "ja", "zh", "zh-Hant"])
        var count = 0
        for locale in CompanyWorkPendingCopy.locales {
            let table = CompanyWorkPendingCopy.tables[locale] ?? [:]
            XCTAssertEqual(table.count, keyCount, locale)
            for key in CompanyWorkPendingCopy.Key.allCases {
                let value = table[key] ?? ""
                XCTAssertFalse(value.isEmpty, "\(locale) \(key)")
                XCTAssertEqual(value, value.precomposedStringWithCanonicalMapping, "\(locale) \(key) is not NFC")
                count += 1
            }
        }
        XCTAssertEqual(count, keyCount * 5)
    }

    func testPlaceholdersArePositionalAndMatchTheManifest() {
        let token = try! NSRegularExpression(pattern: #"%(\d+)\$(@|lld)"#)
        var parameterized = 0
        for key in CompanyWorkPendingCopy.Key.allCases {
            if !key.arguments.isEmpty { parameterized += 1 }
            let expected = Set(key.arguments.enumerated().map { index, kind in
                "%\(index + 1)$" + (kind == .text ? "@" : "lld")
            })
            for locale in CompanyWorkPendingCopy.locales {
                let value = CompanyWorkPendingCopy.tables[locale]?[key] ?? ""
                XCTAssertFalse(value.contains("{") || value.contains("}"), "\(locale) \(key) has a raw brace")
                let range = NSRange(value.startIndex..., in: value)
                let found = Set(token.matches(in: value, range: range).compactMap {
                    Range($0.range, in: value).map { String(value[$0]) }
                })
                XCTAssertEqual(found, expected, "\(locale) \(key)")
                XCTAssertEqual(value.filter { $0 == "%" }.count, found.count, "\(locale) \(key) stray %")
            }
        }
        XCTAssertEqual(parameterized, 12)
    }

    func testTableMatchesTheLockByteForByte() {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for key in CompanyWorkPendingCopy.Key.allCases {
            for locale in CompanyWorkPendingCopy.locales {
                let value = CompanyWorkPendingCopy.tables[locale]?[key] ?? ""
                for byte in Array((key.rawValue + "\u{1F}" + locale + "\u{1F}" + value + "\u{1E}").utf8) {
                    hash ^= UInt64(byte)
                    hash = hash &* 0x0000_0100_0000_01B3
                }
            }
        }
        XCTAssertEqual(hash, CompanyWorkPendingCopy.lockDigest)
    }

    func testSpotChecksFromTheLock() {
        XCTAssertEqual(CompanyWorkPendingCopy.Key.actorFormerMember.exportKey,
                       "src.matrix.company-work-copy.copies.actorFormerMember")
        XCTAssertEqual(CompanyWorkPendingCopy.text(.actorFormerMember, locale: "en"), "Former member")
        XCTAssertEqual(CompanyWorkPendingCopy.text(.actorUnknownMember, locale: "vi"), "Thành viên chưa rõ")
        XCTAssertEqual(CompanyWorkPendingCopy.text(.requestReviewOnHostBadge, locale: "zh_TW"), "請在主機上檢視")
        XCTAssertEqual(CompanyWorkPendingCopy.text(.requestReviewOnHostBadge, locale: "zh-Hans"), "请在主机上审核")
        XCTAssertEqual(CompanyWorkPendingCopy.text(.requestDenyAction, locale: "ja"), "拒否")
        XCTAssertEqual(CompanyWorkPendingCopy.text(.composerSendAction, locale: "ko"), "Send")
        XCTAssertEqual(CompanyWorkPendingCopy.text(.threadListCountMany, locale: "en", arguments: [.number(4)]),
                       "4 threads")
        XCTAssertEqual(CompanyWorkPendingCopy.text(.replyStatusQueuedPosition, locale: "zh", arguments: [.number(2)]),
                       "已排队 · 第 2 位")
        XCTAssertEqual(CompanyWorkPendingCopy.text(.projectBadge, locale: "ja", arguments: [.text("Atlas")]),
                       "プロジェクト：Atlas")
        XCTAssertEqual(CompanyWorkPendingCopy.text(.actorSentBy, locale: "zh-Hant", arguments: [.text("Minh")]),
                       "由 Minh 傳送")
        XCTAssertEqual(CompanyWorkPendingCopy.text(.hostCardOfflineLastSeen, locale: "en",
                                                   arguments: [.text("5 min ago")]),
                       "Offline · last seen 5 min ago")
    }

    func testFiveAccessAnswersStayDistinct() {
        // AGENTS §3.4: empty, none for you, unavailable, offline and denied never share words.
        let keys: [CompanyWorkPendingCopy.Key] = [
            .threadListEmptyTitle, .projectNotMemberTitle, .threadListUnavailableTitle,
            .threadListOfflineTitle, .threadListDeniedTitle,
        ]
        for locale in CompanyWorkPendingCopy.locales {
            let values = keys.map { CompanyWorkPendingCopy.text($0, locale: locale) }
            XCTAssertEqual(Set(values).count, keys.count, locale)
        }
        // A failed roster read is never a departure.
        for locale in CompanyWorkPendingCopy.locales {
            XCTAssertNotEqual(CompanyWorkPendingCopy.text(.actorFormerMember, locale: locale),
                              CompanyWorkPendingCopy.text(.actorUnknownMember, locale: locale), locale)
        }
    }

    func testMobileSubsetCarriesNoStopOrHostManagementWords() {
        let excluded = ["stopRun", "designate", "resume", "release", "erase", "declareLost", "cleanup",
                        "hostMode", "spend", "workSwitch", "memberAuthority", "diffView", "diffHide",
                        "entrySetupMac", "entryTurnOnWork"]
        for key in CompanyWorkPendingCopy.Key.allCases {
            for prefix in excluded {
                XCTAssertFalse(key.rawValue.hasPrefix(prefix), "\(key) is outside Mobile M1")
            }
        }
    }

    func testFormattingIsSinglePassAndPositional() {
        typealias Copy = CompanyWorkPendingCopy
        XCTAssertEqual(Copy.format("%2$@ · %1$@", arguments: [.text("%2$@"), .text("b")]), "b · %2$@")
        XCTAssertEqual(Copy.format("%1$lld of %2$@", arguments: [.number(3), .text("x")]), "3 of x")
        XCTAssertEqual(Copy.format("100% · %3$@ · %1$", arguments: [.text("a")]), "100% · %3$@ · %1$")
        XCTAssertEqual(Copy.format("Sent by %1$@", arguments: []), "Sent by %1$@")
        XCTAssertEqual(Copy.format("%1$@%1$@", arguments: [.text("ab")]), "abab")
        XCTAssertEqual(Copy.Argument.number(-7).word, "-7")
    }
}
