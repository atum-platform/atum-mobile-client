import XCTest
@testable import AtumChat

final class MobileWorkPresentationTests: XCTestCase {
    typealias P = MobileWorkPresentation

    // MARK: - Copy tokens

    func testPendingStringsResolveEveryKeyInEveryLocale() {
        for key in WorkPendingCopy.Key.allCases {
            let argument: P.Argument? = key.placeholders.isEmpty ? nil : .text("Studio")
            for locale in WorkPendingCopy.locales {
                let text = P.Text.pending(key, argument).pendingString(locale: locale)
                XCTAssertNotNil(text, "\(locale).\(key.rawValue)")
                XCTAssertFalse(text?.isEmpty ?? true, "\(locale).\(key.rawValue)")
                XCTAssertFalse(text?.contains("%") ?? true, "\(locale).\(key.rawValue) unreplaced placeholder")
                if argument != nil {
                    XCTAssertTrue(text?.contains("Studio") ?? false, "\(locale).\(key.rawValue) missing argument")
                } else {
                    XCTAssertEqual(text, WorkPendingCopy.text(key, locale: locale), "\(locale).\(key.rawValue)")
                }
            }
        }
        XCTAssertEqual(P.fill("Plain", nil), "Plain")
        XCTAssertEqual(P.fill("On %1$@", .text("Studio")), "On Studio")
        for key in P.PinnedKey.allCases {
            XCTAssertNil(P.Text.pinned(key).pendingString(locale: "en"), key.rawValue)
        }
    }

    func testPinnedKeysAreTheTwelveLiveExportKeys() {
        let expected: Set<P.PinnedKey> = [
            .work, .offline, .search, .refresh, .loading, .cancel, .dismiss, .tryAgain,
            .rateLimited, .reconnect, .signOutPendingTitle, .linkHeld,
        ]
        XCTAssertEqual(P.PinnedKey.allCases.count, 12)
        XCTAssertEqual(Set(P.PinnedKey.allCases), expected)
        XCTAssertEqual(Set(P.PinnedKey.allCases.map(\.rawValue)).count, 12)
        for key in P.PinnedKey.allCases {
            XCTAssertTrue(["desktop.", "src.", "shared."].contains { key.rawValue.hasPrefix($0) }, key.rawValue)
        }
        XCTAssertEqual(P.PinnedKey.work.rawValue, "src.matrix.settings-index-copy.copies.sections.work")
        XCTAssertEqual(P.PinnedKey.reconnect.rawValue, "src.matrix.launch-copy.copies.reconnect")
        XCTAssertEqual(P.PinnedKey.signOutPendingTitle.rawValue, "src.matrix.sign-in-copy.copies.signOutPendingTitle")
        XCTAssertEqual(P.PinnedKey.linkHeld.rawValue, "src.matrix.mobile-copy.mobileChatCopy.linkHeld")
    }

    func testToneCasesRemainDistinct() {
        let tones: [P.Tone] = [.neutral, .attention, .active, .success, .danger]
        for (index, tone) in tones.enumerated() {
            for (otherIndex, other) in tones.enumerated() {
                XCTAssertEqual(tone == other, index == otherIndex)
            }
        }
    }

    // MARK: - Time & locale

    func testTimestampsParseWithAndWithoutFractions() {
        XCTAssertNotNil(P.parseTimestamp("2026-12-13T08:00:00Z"))
        XCTAssertNotNil(P.parseTimestamp("2026-12-13T08:00:00.123Z"))
        XCTAssertNotNil(P.parseTimestamp("2026-12-13T15:00:00+07:00"))
        XCTAssertNil(P.parseTimestamp("yesterday"))
        XCTAssertNil(P.parseTimestamp(""))
        XCTAssertNil(P.parseTimestamp(nil))
    }

    func testRelativePhraseIsLocalizedAndNeverFuture() throws {
        let date = try XCTUnwrap(P.parseTimestamp("2026-12-13T08:00:00Z"))
        let en = P.relativePhrase(for: date, now: date.addingTimeInterval(7200), language: "en")
        let ja = P.relativePhrase(for: date, now: date.addingTimeInterval(7200), language: "ja")
        XCTAssertNotEqual(en, ja)
        XCTAssertTrue(ja.contains("2"), ja)
        let future = P.relativePhrase(for: date.addingTimeInterval(3600), now: date, language: "en")
        XCTAssertFalse(future.lowercased().hasPrefix("in "), future)
    }

    func testLastSeenFormatsHostLastSeenAcrossLocales() throws {
        let date = try XCTUnwrap(P.parseTimestamp("2026-12-13T08:00:00Z"))
        for locale in WorkPendingCopy.locales {
            guard case let .pending(.hostLastSeen, .text(phrase))? = P.lastSeen(
                "2026-12-13T08:00:00Z", now: date.addingTimeInterval(3600), language: locale
            ) else {
                return XCTFail("expected Last seen for \(locale)")
            }
            XCTAssertFalse(phrase.isEmpty, locale)
            let rendered = P.Text.pending(.hostLastSeen, .text(phrase)).pendingString(locale: locale) ?? ""
            XCTAssertTrue(rendered.contains(phrase), locale)
            XCTAssertFalse(rendered.contains("%"), locale)
        }
        XCTAssertNil(P.lastSeen(nil, now: date, language: "en"))
        XCTAssertNil(P.lastSeen("not-a-date", now: date, language: "en"))
    }

    func testLocaleIdentifiers() {
        XCTAssertEqual(P.localeIdentifier("zh"), "zh-Hans")
        XCTAssertEqual(P.localeIdentifier("zh-Hant"), "zh-Hant")
        XCTAssertEqual(P.localeIdentifier("zh_TW"), "zh-Hant")
        XCTAssertEqual(P.localeIdentifier("vi-VN"), "vi")
        XCTAssertEqual(P.localeIdentifier("ja"), "ja")
        XCTAssertEqual(P.localeIdentifier("en"), "en")
    }
}
