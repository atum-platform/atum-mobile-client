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
    /// desktop's unreachable words once it failed (or with no Work read).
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
        XCTAssertEqual(reason(true, .failed), copy.text(.modelsUnavailable))
        XCTAssertEqual(reason(false, nil), copy.text(.modelsUnavailable))
        XCTAssertNil(reason(true, .ready))
    }
}
