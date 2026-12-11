import Foundation
import XCTest

/// widgets.md §2.9: every `WidgetCopy` key exists in the generated catalog for every locale,
/// and `unreadCount` renders at 0, 1 and 2. The hostless test bundle resolves `.main` to the
/// test runner, so these tests read the catalog itself rather than the runtime lookup.
///
/// Until the coordinator imports the K0 export (assembly), the catalog holds the pending
/// en + vi copy, marked "Temporary pre-import copy". After the import, all five locales are required.
final class WidgetCopyCoverageTests: XCTestCase {
    private static let pendingMarker = "Temporary pre-import copy"
    private static let allLocales = ["en", "vi", "ja", "zh-Hans", "zh-Hant"]
    private static let pendingLocales = ["en", "vi"]

    private let widgetKeys: [String] = [
        WidgetCopy.chats, WidgetCopy.unread, WidgetCopy.signIn, WidgetCopy.signedOut, WidgetCopy.atum,
        WidgetCopy.noMessages, WidgetCopy.chatsDescription, WidgetCopy.chat, WidgetCopy.chatDescription,
        WidgetCopy.chooseChat, WidgetCopy.allCaughtUp, WidgetCopy.askAtum, WidgetCopy.a11yChatUnread,
    ].map(\.key) + [
        "shared.matrix-phone-widget-copy.copy.unreadCount",
        "shared.matrix-phone-widget-copy.copy.a11yChatsUnread",
        "shared.matrix-phone-widget-copy.copy.updatedAt",
        "shared.matrix-phone-widget-copy.copy.a11yNamedUnread",
    ]

    private let captureKeys: [String] = [
        CaptureIntentCopy.controlName, CaptureIntentCopy.recording, CaptureIntentCopy.tapToSend,
        CaptureIntentCopy.tapToSendUnlock, CaptureIntentCopy.stopSend, CaptureIntentCopy.saving,
        CaptureIntentCopy.sent, CaptureIntentCopy.sentDetail, CaptureIntentCopy.savedOnPhone,
        CaptureIntentCopy.savedOnPhoneDetail, CaptureIntentCopy.sending, CaptureIntentCopy.sendingDetail,
        CaptureIntentCopy.needsAction, CaptureIntentCopy.needsActionDetail, CaptureIntentCopy.tooShort, CaptureIntentCopy.micBusy,
        CaptureIntentCopy.failed,
    ].map(\.key)

    private func catalog(_ path: String) throws -> [String: [String: Any]] {
        try XCTUnwrap(WidgetTestPaths.json(path)["strings"] as? [String: [String: Any]])
    }

    /// The format a locale renders with: a plain string unit, or the `other` plural variant.
    /// The K0 export writes plurals as Xcode `substitutions` (`"%#@name@"` selecting one numeric
    /// substitution, `generate-widget-localization.py` `validate_translation`), whose top-level
    /// unit is only the selector and must never be used as a format.
    static func value(_ entry: [String: Any], _ locale: String) -> String? {
        let localization = (entry["localizations"] as? [String: Any])?[locale] as? [String: Any]
        func unitValue(_ container: [String: Any]?) -> String? {
            (container?["stringUnit"] as? [String: Any])?["value"] as? String
        }
        func pluralOther(_ container: [String: Any]?) -> String? {
            let plural = (container?["variations"] as? [String: Any])?["plural"] as? [String: Any]
            return unitValue(plural?["other"] as? [String: Any])
        }
        if let substitutions = localization?["substitutions"] as? [String: Any] {
            guard let selector = unitValue(localization), selector.hasPrefix("%#@"), selector.hasSuffix("@"),
                  selector.count > 4, substitutions.count == 1 else { return nil }
            let name = String(selector.dropFirst(3).dropLast())
            return pluralOther(substitutions[name] as? [String: Any])
        }
        return unitValue(localization) ?? pluralOther(localization)
    }

    private func value(_ entry: [String: Any], _ locale: String) -> String? { Self.value(entry, locale) }

    /// Every plural variant of a `substitutions` entry (empty for a plain unit), so each category
    /// is checked, not only `other`. The selector must name the one numeric substitution.
    static func pluralVariants(_ entry: [String: Any], _ locale: String) -> [String: String] {
        let localization = (entry["localizations"] as? [String: Any])?[locale] as? [String: Any]
        guard let substitutions = localization?["substitutions"] as? [String: Any],
              let substitution = substitutions.values.first as? [String: Any],
              substitution["formatSpecifier"] as? String == "lld",
              let plural = (substitution["variations"] as? [String: Any])?["plural"] as? [String: Any] else { return [:] }
        return plural.compactMapValues { (($0 as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String }
    }

    func testSubstitutionPluralsResolveToTheOtherVariant() throws {
        func unit(_ value: String) -> [String: Any] { ["stringUnit": ["state": "translated", "value": value]] }
        let plural: [String: Any] = ["one": unit("One unread"), "other": unit("%1$lld unread")]
        let substitution: [String: Any] = ["argNum": 1, "formatSpecifier": "lld", "variations": ["plural": plural]]
        var english = unit("%#@count@")
        english["substitutions"] = ["count": substitution]
        var japanese = unit("%#@missing@")
        japanese["substitutions"] = ["count": substitution]
        let localizations: [String: Any] = ["en": english, "vi": unit("%1$lld chưa đọc"), "ja": japanese]
        let entry: [String: Any] = ["localizations": localizations]
        let other = try XCTUnwrap(Self.value(entry, "en"))
        XCTAssertEqual(other, "%1$lld unread")
        XCTAssertEqual(String(format: other, locale: Locale(identifier: "en"), 2), "2 unread")
        XCTAssertEqual(Self.value(entry, "vi"), "%1$lld chưa đọc")
        XCTAssertNil(Self.value(entry, "ja"), "a selector with no matching substitution is not a format")
        XCTAssertEqual(Self.pluralVariants(entry, "en"), ["one": "One unread", "other": "%1$lld unread"])
        XCTAssertEqual(Self.pluralVariants(entry, "vi"), [:])
    }

    private func requiredLocales(_ strings: [String: [String: Any]]) -> [String] {
        let pending = strings.values.contains { ($0["comment"] as? String)?.contains(Self.pendingMarker) == true }
        return pending ? Self.pendingLocales : Self.allLocales
    }

    func testEveryWidgetCopyKeyIsLocalized() throws {
        let strings = try catalog("Widgets/WidgetLocalizable.xcstrings")
        let locales = requiredLocales(strings)
        for key in widgetKeys {
            let entry = try XCTUnwrap(strings[key], "missing \(key)")
            for locale in locales {
                let text = value(entry, locale)
                XCTAssertFalse(text?.isEmpty ?? true, "\(key) [\(locale)]")
            }
        }
    }

    func testEveryLiveActivityCopyKeyIsLocalized() throws {
        let strings = try catalog("Shared/AtumIntents/CaptureLocalizable.xcstrings")
        let locales = requiredLocales(strings)
        for key in captureKeys {
            let entry = try XCTUnwrap(strings[key], "missing \(key)")
            for locale in locales {
                XCTAssertFalse(value(entry, locale)?.isEmpty ?? true, "\(key) [\(locale)]")
            }
        }
    }

    func testUnreadCountRendersAtZeroOneAndTwoInEveryLocale() throws {
        let strings = try catalog("Widgets/WidgetLocalizable.xcstrings")
        let entry = try XCTUnwrap(strings["shared.matrix-phone-widget-copy.copy.unreadCount"])
        for locale in requiredLocales(strings) {
            let format = try XCTUnwrap(value(entry, locale), locale)
            for count in [0, 1, 2] {
                let rendered = String(format: format, locale: Locale(identifier: locale), count)
                XCTAssertTrue(rendered.contains(String(count)), "\(locale) \(count): \(rendered)")
                XCTAssertFalse(rendered.contains("%"), "\(locale) \(count): \(rendered)")
            }
            // Imported plurals: every category renders without a leftover specifier.
            for (category, variant) in Self.pluralVariants(entry, locale) {
                let rendered = String(format: variant, locale: Locale(identifier: locale), 1)
                XCTAssertFalse(rendered.isEmpty || rendered.contains("%"), "\(locale) \(category): \(rendered)")
            }
        }
        // The runtime helper always yields a string containing the number, even without the table.
        for count in [0, 1, 2] { XCTAssertTrue(WidgetCopy.unreadCount(count).contains(String(count))) }
    }

    func testNamedUnreadCarriesNameThenCount() throws {
        let strings = try catalog("Widgets/WidgetLocalizable.xcstrings")
        let entry = try XCTUnwrap(strings["shared.matrix-phone-widget-copy.copy.a11yNamedUnread"])
        for locale in requiredLocales(strings) {
            let format = try XCTUnwrap(value(entry, locale), locale)
            let rendered = String(format: format, locale: Locale(identifier: locale), "Lan", 2)
            XCTAssertTrue(rendered.contains("Lan") && rendered.contains("2"), "\(locale): \(rendered)")
        }
        XCTAssertEqual(WidgetAccessibility.namedUnread("Lan", 2, locale: Locale(identifier: "en")), "Lan, 2 unread",
                       "the hostless default")
    }

    func testUpdatedAtCarriesTheTime() throws {
        let strings = try catalog("Widgets/WidgetLocalizable.xcstrings")
        let entry = try XCTUnwrap(strings["shared.matrix-phone-widget-copy.copy.updatedAt"])
        for locale in requiredLocales(strings) {
            let format = try XCTUnwrap(value(entry, locale), locale)
            let rendered = String(format: format, locale: Locale(identifier: locale), "09:41")
            XCTAssertTrue(rendered.contains("09:41"), "\(locale): \(rendered)")
        }
    }
}
