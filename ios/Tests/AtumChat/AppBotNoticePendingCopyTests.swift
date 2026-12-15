@testable import AtumChat
import XCTest

/// Plug-and-Play A5 `I-a7`/`I-c1`: the notice lines Gemini 4 Neon locked in
/// five locales (`plug-and-play-copy-lock.md` §2.1, §2.3–§2.7), with the
/// app's display name as the only parameter.
final class AppBotNoticePendingCopyTests: XCTestCase {
    private typealias Key = AppBotNoticePendingCopy.Key

    /// The lock, verbatim; `{app}` is the app's display name.
    private let locked: [String: [Key: String]] = [
        "vi": [
            .nowGroup: "Đây giờ là nhóm. {app} chỉ trả lời khi được nhắc hoặc khi bạn trả lời tin của {app}, và không dùng thông tin cá nhân hay ký ức của ai ở đây.",
            .needsIntake: "{app} cần thêm vài thông tin của bạn trước khi trả lời.",
            .groupsUnavailable: "{app} chỉ trò chuyện riêng. Hãy mở chat riêng với {app}.",
            .directOnlyLeaving: "{app} chỉ trò chuyện riêng nên sẽ rời cuộc trò chuyện này. Bạn có thể nhắn riêng cho {app} bất cứ lúc nào.",
            .andyGroupDeclined: "{app} chỉ trò chuyện riêng nên chưa thể vào nhóm. Bạn cứ nhắn cho {app} ở đây nhé.",
            .andyLeaving: "{app} chỉ trò chuyện riêng nên sẽ rời cuộc trò chuyện này. Bạn có thể nhắn riêng cho {app} bất cứ lúc nào.",
        ],
        "en": [
            .nowGroup: "This is now a group. {app} answers only when mentioned or replied to, and uses no one’s personal details or memory here.",
            .needsIntake: "{app} needs a few details from you before answering.",
            .groupsUnavailable: "{app} only chats one-on-one. Open a private chat with {app}.",
            .directOnlyLeaving: "{app} only chats one-on-one, so {app} is leaving this chat. You can message {app} privately anytime.",
            .andyGroupDeclined: "{app} only chats one-on-one for now. You can message {app} here.",
            .andyLeaving: "{app} only chats one-on-one, so {app} is leaving this chat. You can message {app} privately anytime.",
        ],
        "ja": [
            .nowGroup: "このチャットはグループになりました。{app} はメンションまたは {app} への返信にだけ答え、ここでは誰の個人情報や記憶も使いません。",
            .needsIntake: "{app} が回答するには、いくつか情報の入力が必要です。",
            .groupsUnavailable: "{app} は1対1のチャットのみ対応しています。プライベートチャットを開いてください。",
            .directOnlyLeaving: "{app} は1対1のチャットのみ対応しているため、このチャットを退出します。いつでも {app} に個別でメッセージできます。",
            .andyGroupDeclined: "{app} は1対1のチャットのみ対応しています。ここで {app} にメッセージできます。",
            .andyLeaving: "{app} は1対1のチャットのみ対応しているため、このチャットを退出します。いつでも {app} に個別でメッセージできます。",
        ],
        "zh": [
            .nowGroup: "这里现在是群组。{app} 只会在被提及或收到回复时回答，并且不会使用任何人的个人资料或记忆。",
            .needsIntake: "{app} 需要你先提供一些信息才能回答。",
            .groupsUnavailable: "{app} 仅支持一对一聊天。请打开私聊。",
            .directOnlyLeaving: "{app} 仅支持一对一聊天，因此将离开这个聊天。你可以随时私信 {app}。",
            .andyGroupDeclined: "{app} 目前仅支持一对一聊天。你可以在这里私信 {app}。",
            .andyLeaving: "{app} 仅支持一对一聊天，因此将离开这个聊天。你可以随时私信 {app}。",
        ],
        "zh-Hant": [
            .nowGroup: "這裡現在是群組。{app} 只會在被提及或收到回覆時回答，並且不會使用任何人的個人資料或記憶。",
            .needsIntake: "{app} 需要你先提供一些資料才能回答。",
            .groupsUnavailable: "{app} 只支援一對一聊天。請開啟私人聊天。",
            .directOnlyLeaving: "{app} 只支援一對一聊天，因此將離開這個聊天。你可以隨時私訊 {app}。",
            .andyGroupDeclined: "{app} 目前只支援一對一聊天。你可以在這裡私訊 {app}。",
            .andyLeaving: "{app} 只支援一對一聊天，因此將離開這個聊天。你可以隨時私訊 {app}。",
        ],
    ]

    func testEveryKeyRendersTheLockedStringInAllFiveLocales() {
        XCTAssertEqual(AppBotNoticePendingCopy.locales, ["en", "vi", "ja", "zh", "zh-Hant"])
        for locale in AppBotNoticePendingCopy.locales {
            for key in Key.allCases {
                let expected = locked[locale]![key]!.replacingOccurrences(of: "{app}", with: "Lan")
                XCTAssertEqual(Array(AppBotNoticePendingCopy.text(key, locale: locale, app: "Lan").utf8),
                               Array(expected.utf8),
                               "\(locale) \(key.rawValue)")
                XCTAssertTrue(AppBotNoticePendingCopy.template(key, locale: locale).contains("%1$@"),
                              "\(locale) \(key.rawValue) takes the app name")
            }
        }
    }

    func testNoAppNameOrBirthWordingIsWrittenIn() {
        let forbidden = ["Moon", "Andy", "Skinexa", "Troly", "birth", "chart", "lá số", "nơi sinh",
                         "生年月日", "出生", "チャート", "星盘", "星盤"]
        for locale in AppBotNoticePendingCopy.locales {
            for key in Key.allCases {
                let template = AppBotNoticePendingCopy.template(key, locale: locale)
                for word in forbidden {
                    XCTAssertFalse(template.contains(word), "\(locale) \(key.rawValue) names \(word)")
                }
            }
        }
    }

    func testInterpolationIsSinglePassAndNFC() {
        XCTAssertEqual(AppBotNoticePendingCopy.text(.groupsUnavailable, locale: "en", app: "%1$@ 50%"),
                       "%1$@ 50% only chats one-on-one. Open a private chat with %1$@ 50%.")
        let decomposed = "Mo\u{0302}n"   // "Môn" with a combining circumflex
        let rendered = AppBotNoticePendingCopy.text(.needsIntake, locale: "vi", app: decomposed)
        XCTAssertEqual(Array(rendered.utf8), Array(rendered.precomposedStringWithCanonicalMapping.utf8))
        XCTAssertTrue(rendered.hasPrefix("Môn cần"))
    }

    func testBlankAndPaddedNamesAndLiteralPlaceholders() {
        let fallback = ["en": "This app", "vi": "Ứng dụng này", "ja": "このアプリ",
                        "zh": "此应用", "zh-Hant": "此應用程式"]
        for (locale, name) in fallback {
            for key in Key.allCases {
                for blank in ["", " \t\n", "\u{3000}"] {
                    XCTAssertEqual(AppBotNoticePendingCopy.text(key, locale: locale, app: blank),
                                   locked[locale]![key]!.replacingOccurrences(of: "{app}", with: name))
                }
                let literal = "{app_name} {app} %1$@"
                XCTAssertEqual(AppBotNoticePendingCopy.text(key, locale: locale, app: " \(literal) "),
                               locked[locale]![key]!.replacingOccurrences(of: "{app}", with: literal))
            }
        }
    }

    func testLocaleSpellingsAndFallback() {
        XCTAssertEqual(AppBotNoticePendingCopy.text(.needsIntake, locale: "zh_TW", app: "A"),
                       "A 需要你先提供一些資料才能回答。")
        XCTAssertEqual(AppBotNoticePendingCopy.text(.needsIntake, locale: "zh-Hans", app: "A"),
                       "A 需要你先提供一些信息才能回答。")
        XCTAssertEqual(AppBotNoticePendingCopy.text(.needsIntake, locale: "ko", app: nil),
                       "This app needs a few details from you before answering.")
        XCTAssertEqual(AppBotNoticePendingCopy.text(.needsIntake, locale: "fr", app: "A"),
                       "A needs a few details from you before answering.")
    }

    func testCodesMapOntoTheLockedKeys() {
        XCTAssertEqual(Key(.nowGroup), .nowGroup)
        XCTAssertEqual(Key(.needsIntake), .needsIntake)
        XCTAssertEqual(Key(.groupsUnavailable), .groupsUnavailable)
        XCTAssertEqual(Key(.directOnlyLeaving), .directOnlyLeaving)
        XCTAssertEqual(Key(.andyGroupDeclined), .andyGroupDeclined)
        XCTAssertEqual(Key(.andyLeaving), .andyLeaving)
        XCTAssertNil(Key(.busy))
        XCTAssertNil(Key(.rateLimited))
    }

    func testExportIsReadOnlyOnceItCarriesTheLock() {
        let key = Key.nowGroup
        XCTAssertFalse(AppBotNoticePendingCopy.exportIsCurrent(key, contains: { _ in true },
            parameterKinds: { $0 == key.exportKey ? ["string"] : [] }), "malformed lock marker")
        XCTAssertFalse(AppBotNoticePendingCopy.exportIsCurrent(key, contains: { $0 == key.exportKey },
                                                               parameterKinds: { _ in [] }),
                       "pre-lock export: no direct_only_leaving, zero-argument now_group")
        XCTAssertFalse(AppBotNoticePendingCopy.exportIsCurrent(key, contains: { _ in true },
                                                               parameterKinds: { _ in [] }))
        XCTAssertTrue(AppBotNoticePendingCopy.exportIsCurrent(key, contains: { _ in true },
                                                              parameterKinds: { _ in ["string"] }))
    }
}
