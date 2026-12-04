import AtumChat
import AtumDesign
import AtumNativeAPI
import XCTest
@testable import AtumMobile

/// The relay's honest words on the phone, from the pinned catalog and equal to
/// the desktop's (`apps/desktop/src/matrix/model-picker-copy.ts`):
/// - the faint line under an answer a fallback gave, and the plan it names;
/// - the read-only Mac plans' reason in the picker (`planReadReason`).
final class RelayHonestCopyTests: XCTestCase {
    /// Desktop `fallbackAnswer`, `fallbackWhy.offline("ChatGPT")`,
    /// `modelsLoading` and `modelsUnavailable`, verbatim.
    private static let desktop: [String: (line: String, offline: String, loading: String, unavailable: String)] = [
        "en": ("Answered with a fallback", "ChatGPT was offline", "Loading models…",
               "Couldn’t reach this assistant’s connections. Check Connections and try again."),
        "vi": ("Đã trả lời bằng mô hình dự phòng", "Lúc đó ChatGPT không kết nối được",
               "Đang tải danh sách mô hình…",
               "Chưa kết nối được tới các kết nối của trợ lý. Bạn kiểm tra Kết nối rồi thử lại nhé."),
        "ja": ("代替モデルで回答しました", "ChatGPT がオフラインでした", "モデルを読み込んでいます…",
               "このアシスタントの接続に届きませんでした。接続を確認してもう一度お試しください。"),
        "zh": ("由备用模型回答", "ChatGPT 当时离线", "正在加载模型…", "无法连接到此助理的连接。请检查“连接”后重试。"),
    ]

    private func resolve(_ phrase: RelayTurnLine.Phrase, _ copy: AtumCopy, _ locale: String) throws -> String {
        try copy.text(phrase.key, locale: locale, arguments: phrase.arguments.map { argument -> AtumCopy.Argument in
            switch argument {
            case let .text(value): .text(value)
            case let .number(value): .number(value)
            case .phrase: .text("")
            }
        })
    }

    func testTheFallbackLineAndItsReasonAreTheDesktopsWords() throws {
        let copy = try AtumCopy()
        let fallback = ChatSubscriptionFallback(plan: .chatGPT, reason: .offline, servedBy: "atum-everyday")
        let words = RelayTurnLine.answeredByFallback(fallback)
        for (locale, expected) in Self.desktop where copy.locales.contains(locale) {
            XCTAssertEqual(try resolve(words.line, copy, locale), expected.line, locale)
            XCTAssertEqual(try resolve(words.why, copy, locale), expected.offline, locale)
        }
        // Every reason and plan resolves in every shipped locale, and never names the model.
        for locale in copy.locales {
            for plan in ChatSubscriptionFallback.Plan.allCases {
                for reason in ChatSubscriptionFallback.Reason.allCases {
                    let why = try resolve(RelayTurnLine.answeredByFallback(
                        .init(plan: plan, reason: reason, servedBy: "secret-alias")).why, copy, locale)
                    XCTAssertTrue(why.contains(plan.productName), "\(locale) \(plan) \(reason): \(why)")
                    XCTAssertFalse(why.contains("secret-alias"))
                }
            }
        }
    }

    @MainActor
    func testTheLiveLineResolvesWithoutStoppingTheApp() throws {
        let design = try LiveDesign()
        let words = SubscriptionFallbackLine.words(
            .init(plan: .openCodeGo, reason: .rateLimited, servedBy: "secret-alias"), design: design)
        XCTAssertFalse(words.line.isEmpty)
        XCTAssertTrue(words.why.contains("OpenCode Go"), words.why)
        XCTAssertFalse(words.line.contains("secret-alias") || words.why.contains("secret-alias"))
    }

    /// The Mac plans' rows say loading while the Work read is pending and the
    /// desktop's unreachable words with no Work read.
    func testThePlanReadReasonIsTheDesktopsWords() throws {
        let copy = try AtumCopy()
        for (locale, expected) in Self.desktop where copy.locales.contains(locale) {
            XCTAssertEqual(try copy.text(PhonePickerCopyKey.modelsLoading.rawValue, locale: locale),
                           expected.loading, locale)
            XCTAssertEqual(try copy.text(PhonePickerCopyKey.modelsUnavailable.rawValue, locale: locale),
                           expected.unavailable, locale)
        }
    }

    @MainActor
    func testThePickerMapsEachReadStateToItsWords() throws {
        let design = try LiveDesign()
        let copy = PhoneModelPickerCopy(design: design)
        let reason = { (reads: Bool, state: PhoneModelPickerReadState?) in
            PhoneModelPickerProjection.workPlanReadReason(readsWork: reads, eligibility: state).map { copy.unavailable($0) }
        }
        XCTAssertEqual(reason(true, .loading), copy.text(.modelsLoading))
        XCTAssertNil(reason(true, .failed), "a failed read is settled: the greyed note speaks")
        XCTAssertEqual(reason(false, nil), copy.text(.modelsUnavailable))
        XCTAssertNil(reason(true, .ready))
    }

    // MARK: Round 2: `relayNote` and the composer chip's warning

    /// Desktop `relay-copy.ts` `workRelayCopy` (English and Vietnamese; the
    /// other locales read English, as desktop shows them), verbatim.
    private static let relay: [String: (connect: String, unavailable: String, chipConnect: String,
                                        chipUnavailable: String, fallback: String)] = [
        "en": ("Not connected on any of your Macs", "Plan unavailable. Connect this Mac to Atum Work.",
               "Claude isn’t connected on any of your Macs", "Claude unavailable",
               "GPT-6 Luna answered · your Mac was off"),
        "vi": ("Chưa kết nối trên máy Mac nào", "Gói chưa khả dụng. Hãy kết nối máy Mac này với Atum Work.",
               "Claude chưa kết nối trên máy Mac nào", "Claude chưa khả dụng",
               "GPT-6 Luna trả lời · máy Mac của bạn đang tắt"),
    ]

    func testTheRelayNoteAndChipWordsAreTheDesktops() throws {
        let pin = try AtumCopy()
        for (locale, expected) in Self.relay where pin.locales.contains(locale) {
            XCTAssertEqual(try pin.text(PhonePickerCopyKey.relayGreyedConnect.rawValue, locale: locale),
                           expected.connect, locale)
            XCTAssertEqual(PhoneModelPickerPendingCopy.text(.relayGreyedUnavailable, locale: locale),
                           expected.unavailable, locale)
            XCTAssertEqual(try pin.text(PhonePickerCopyKey.relayChipGreyedConnect.rawValue, locale: locale,
                                        arguments: [.text("Claude")]), expected.chipConnect, locale)
            XCTAssertEqual(PhoneModelPickerPendingCopy.text(.relayChipGreyedUnavailable, arguments: [.text("Claude")],
                                                            locale: locale), expected.chipUnavailable, locale)
        }
        // APPSTORE-2 / OPT-3: ja, zh and zh-Hant carry localized pending relay copy
        // rather than English fallback strings.
        let localizedPendingRelay: [String: (unavailable: String, chipUnavailable: String)] = [
            "ja": ("プランを利用できません。この Mac を Atum Work に接続してください。", "Claude は利用不可"),
            "zh": ("方案不可用。请将此 Mac 连接到 Atum Work。", "Claude 不可用"),
            "zh-Hant": ("方案無法使用。請將此 Mac 連接到 Atum Work。", "Claude 無法使用"),
        ]
        for (locale, expected) in localizedPendingRelay where pin.locales.contains(locale) {
            XCTAssertEqual(PhoneModelPickerPendingCopy.text(.relayGreyedUnavailable, locale: locale),
                           expected.unavailable, locale)
            XCTAssertEqual(PhoneModelPickerPendingCopy.text(.relayChipGreyedUnavailable, arguments: [.text("Claude")],
                                                            locale: locale), expected.chipUnavailable, locale)
        }
    }

    @MainActor
    func testTheChipWarningResolvesToTheDesktopsWords() throws {
        let design = try LiveDesign()
        let copy = PhoneModelPickerCopy(design: design)
        let english = design.locale == "en" ? Self.relay["en"] : design.locale == "vi" ? Self.relay["vi"] : nil
        let fallback = copy.chipWarning(.relayFallback(.macOff, plan: .codex, model: "GPT-6 Luna"))
        let connect = copy.chipWarning(.relayGreyed(.connect, plan: .claude))
        let unavailable = copy.chipWarning(.relayGreyed(.unavailable, plan: .claude))
        if let english {
            XCTAssertEqual(fallback, english.fallback)
            XCTAssertEqual(connect, english.chipConnect)
            XCTAssertEqual(unavailable, english.chipUnavailable)
        }
        for warning: PhoneModelPickerProjection.ChipWarning in [
            .relayFallback(.other, plan: .claude, model: "Atum"), .relayFallback(.limit, plan: .antigravity, model: "Atum"),
            .fellBack(.offline, provider: "ChatGPT"), .fellBack(.slow, provider: "OpenCode Go"),
            .planUnavailable(.noMac),
        ] {
            let words = copy.chipWarning(warning)
            XCTAssertFalse(words.isEmpty, "\(warning)")
            XCTAssertFalse(words.contains("%"), "\(warning): \(words)")
        }
        XCTAssertEqual(copy.chipWarning(.fellBack(.offline, provider: "ChatGPT")),
                       design.text(PhonePickerCopyKey.fallbackWhyOffline.rawValue, arguments: [.text("ChatGPT")]))
        XCTAssertEqual(copy.relayNote(.connect), copy.text(.relayGreyedConnect))
        XCTAssertEqual(copy.relayNote(.unavailable), copy.text(.relayGreyedUnavailable))
    }

    // MARK: Desktop #223: a slow Mac is not an off Mac

    /// Pending `relay.fallbackWhy.mac_slow` across all 5 shipped locales
    /// (localized for ja, zh and zh-Hant under APPSTORE-2 / OPT-3).
    private static let macSlow: [String: String] = [
        "en": "your Mac didn’t answer in time",
        "vi": "máy Mac của bạn chưa trả lời kịp",
        "ja": "お使いの Mac の応答が間に合いませんでした",
        "zh": "你的 Mac 未能及时回答",
        "zh-Hant": "你的 Mac 未能及時回答",
    ]

    func testASlowMacHasTheDesktopsWordsInEveryLocale() throws {
        let pin = try AtumCopy()
        let key = PhonePickerCopyKey.relayFallbackWhyMacSlow.rawValue
        for locale in pin.locales {
            let expected = try XCTUnwrap(Self.macSlow[locale], locale)
            let words = pin.contains(key) ? try pin.text(key, locale: locale)
                : PhoneModelPickerPendingCopy.text(.relayFallbackWhyMacSlow, locale: locale)
            XCTAssertEqual(words, expected, locale)
        }
    }

    @MainActor
    func testATimedOutWorkCallSaysTheMacDidNotAnswerInTimeNotThatItWasOff() throws {
        let design = try LiveDesign()
        let copy = PhoneModelPickerCopy(design: design)
        let fallback = ChatSubscriptionFallback(plan: .chatGPT, reason: .timeout, servedBy: "secret-alias")
        XCTAssertEqual(fallback.relayReason, .macSlow)
        let slow = copy.chipWarning(.relayFallback(fallback.relayReason, plan: .codex, model: "GPT-6 Luna"))
        let off = copy.chipWarning(.relayFallback(.macOff, plan: .codex, model: "GPT-6 Luna"))
        XCTAssertNotEqual(slow, off)
        XCTAssertFalse(slow.contains("%") || slow.contains("secret-alias"), slow)
        if let why = Self.macSlow[design.locale] {
            XCTAssertTrue(slow.hasSuffix(why), slow)
        }
    }
}
