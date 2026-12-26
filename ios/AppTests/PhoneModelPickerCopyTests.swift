import AtumDesign
import AtumNativeAPI
import XCTest
@testable import AtumMobile

/// The model picker's words. `LiveDesign.text` stops the app on a key the pin
/// does not carry, so the picker asks the pin first and falls back to the table
/// of keys the desktop lane `desktop-model-picker-t3-layout` has added and the
/// pin does not carry yet. These tests hold the two together.
final class PhoneModelPickerCopyTests: XCTestCase {
    /// The arguments the view passes with each key.
    private func arguments(for key: PhonePickerCopyKey) -> [AtumCopy.Argument] {
        switch key {
        case .planAccount, .filterWith, .modelCountOne, .modelCountOther, .machineOn, .machineOff: [.text("X")]
        case .planUnavailableNoMac: [.text("ChatGPT")]
        case .planUnavailableReconnect: [.text("OpenCode Go")]
        case .relayChipGreyedConnect, .relayChipGreyedUnavailable, .fallbackWhyOffline, .fallbackWhyLimit,
             .fallbackWhySlow, .fallbackWhyOther: [.text("ChatGPT")]
        default: []
        }
    }

    func testEveryKeyThePickerAsksForIsInThePinOrThePendingTable() throws {
        let pin = try AtumCopy()
        let pending = Set(PhoneModelPickerPendingCopy.keys)
        for key in PhonePickerCopyKey.allCases {
            XCTAssertTrue(pin.contains(key.rawValue) || pending.contains(key),
                          "\(key) is in neither the pin nor the pending table")
        }
        for key in PhoneModelPickerStateCopyKey.allCases {
            XCTAssertTrue(pin.contains(key.rawValue), "\(key) must come from the pin")
        }
    }

    /// Cloud-only: a cloud assistant's last line comes from the pin in every
    /// locale and no longer says the cloud can use Atum's models only.
    func testTheCloudAssistantLineNamesTheAssistantWithoutAnAtumOnlyLimit() throws {
        let pin = try AtumCopy()
        let key = PhoneModelPickerList.contextKey(.cloudAssistant)
        let conversation = PhoneModelPickerList.contextKey(.conversation)
        XCTAssertTrue(pin.contains(key.rawValue))
        for locale in pin.locales {
            let line = try pin.text(key.rawValue, locale: locale)
            XCTAssertFalse(line.isEmpty, locale)
            XCTAssertNotEqual(line, try pin.text(conversation.rawValue, locale: locale), locale)
        }
        XCTAssertFalse(try pin.text(key.rawValue, locale: "en").contains("only"))
    }

    /// T3 Code displays the provider's English labels in every locale.
    /// Wave 4q uses several of the same words in the desktop export.
    @MainActor
    func testEveryReasoningLevelReadsT3sExactWord() throws {
        let expected: [ManagedModelEffort: String] = [
            .none: "None", .minimal: "Minimal", .low: "Low", .medium: "Medium",
            .high: "High", .xhigh: "Extra High", .max: "Max",
        ]
        let copy = PhoneModelPickerCopy(design: try LiveDesign())
        for level in ManagedModelEffort.allCases {
            XCTAssertEqual(copy.effortName(level), expected[level], "\(level)")
        }
    }

    func testPendingCopyIsWrittenInEveryLocaleThePinSupports() throws {
        let locales = try AtumCopy().locales
        XCTAssertEqual(Set(PhoneModelPickerPendingCopy.locales), locales)
        for locale in locales {
            for key in PhoneModelPickerPendingCopy.keys {
                let value = PhoneModelPickerPendingCopy.text(key, arguments: arguments(for: key), locale: locale)
                XCTAssertFalse(value.isEmpty, "\(locale) \(key)")
                XCTAssertNotEqual(value, key.rawValue, "\(locale) \(key) fell through to its key")
                XCTAssertFalse(value.contains("%1$@"), "\(locale) \(key) kept its placeholder")
            }
        }
    }

    func testTheFilterButtonNamesWhatItIsFilteringBy() throws {
        let pin = try AtumCopy()
        XCTAssertEqual(try pin.text(PhonePickerCopyKey.filterWith.rawValue, locale: "vi",
                                    arguments: [.text("Yêu thích, Atum")]),
                       "Lọc: Yêu thích, Atum")
        XCTAssertEqual(try pin.text(PhonePickerCopyKey.filterWith.rawValue, locale: "en",
                                    arguments: [.text("Atum")]),
                       "Filter: Atum")
        XCTAssertEqual(try pin.text(PhonePickerCopyKey.filter.rawValue, locale: "vi"), "Lọc")
    }

    /// T3's picker chrome is phone-first: every shipped locale carries its
    /// words until the desktop export does (next wave).
    func testT3sPickerChromeIsLocalizedInEveryShippedLocale() {
        let expected: [String: [String]] = [
            "en": ["Options", "Provider", "All providers", "Unavailable", "Loading model…"],
            "vi": ["Tùy chọn", "Nhà cung cấp", "Mọi nhà cung cấp", "Không khả dụng",
                   "Đang tải mô hình…"],
            "ja": ["オプション", "プロバイダー", "すべてのプロバイダー", "利用不可",
                   "モデルを読み込んでいます…"],
            "zh": ["选项", "提供方", "所有提供方", "不可用", "正在加载模型…"],
            "zh-Hant": ["選項", "提供者", "所有提供者", "無法使用", "正在載入模型…"],
        ]
        let keys: [PhonePickerCopyKey] = [.options, .provider, .allProviders, .unavailable, .modelLoading]
        XCTAssertEqual(Set(PhoneModelPickerPendingCopy.locales), Set(expected.keys))
        for (locale, words) in expected {
            XCTAssertEqual(keys.map { PhoneModelPickerPendingCopy.text($0, locale: locale) }, words, locale)
        }
    }

    func testTheLineUpTaglinesAreTheDesktopWords() throws {
        let pin = try AtumCopy()
        XCTAssertEqual(PhoneModelPickerPendingCopy.text(.taglineEveryday, locale: "vi"),
                       "Phù hợp tác vụ hàng ngày")
        XCTAssertEqual(PhoneModelPickerPendingCopy.text(.taglineHard, locale: "vi"),
                       "Phù hợp với tác vụ khó khăn")
        XCTAssertEqual(try pin.text(PhonePickerCopyKey.subscriptions.rawValue, locale: "vi"),
                       "Gói đăng ký")
        XCTAssertEqual(PhoneModelPickerPendingCopy.text(.taglineEveryday, locale: "en"),
                       "Good for everyday tasks")
        // No model row ever carries the old relative-cost line.
        for key in PhoneModelPickerPendingCopy.keys {
            XCTAssertFalse(PhoneModelPickerPendingCopy.text(key, locale: "vi").contains("20×"))
        }
    }

    func testAProviderHeaderCountsItsModelsWithThePluralForm() {
        XCTAssertEqual(PhoneModelPickerPendingCopy.text(.modelCountOne, arguments: [.text("1")], locale: "en"),
                       "1 model")
        XCTAssertEqual(PhoneModelPickerPendingCopy.text(.modelCountOther, arguments: [.text("3")], locale: "en"),
                       "3 models")
        XCTAssertEqual(PhoneModelPickerPendingCopy.text(.modelCountOther, arguments: [.text("3")], locale: "vi"),
                       "3 mô hình")
    }

    func testALocaleWithoutATableReadsEnglishNeverTheKey() {
        XCTAssertEqual(PhoneModelPickerPendingCopy.text(.allProviders, locale: "fr"), "All providers")
    }

    func testAPendingKeyThePinLaterCarriesSaysTheSameThing() throws {
        // True of nothing until the next `export:mobile` pin; from then on it
        // is the proof that replacing the table changed no wording.
        let pin = try AtumCopy()
        for key in PhoneModelPickerPendingCopy.keys where pin.contains(key.rawValue) {
            for locale in pin.locales {
                XCTAssertEqual(
                    PhoneModelPickerPendingCopy.text(key, arguments: arguments(for: key), locale: locale),
                    try pin.text(key.rawValue, locale: locale, arguments: arguments(for: key)),
                    "\(locale) \(key)")
            }
        }
    }

    /// A subscription row that cannot be chosen says why in the pin's words.
    @MainActor
    func testAnUnavailableSubscriptionSaysWhyFromThePin() throws {
        let design = try LiveDesign()
        let copy = PhoneModelPickerCopy(design: design)
        let notReadyKey = PhonePickerCopyKey.modelsUnavailable.rawValue
        let loadingKey = PhonePickerCopyKey.modelsLoading.rawValue
        let failedKey = PhonePickerCopyKey.modelsFailed.rawValue
        let signedOutKey = PhonePickerCopyKey.modelsSignedOut.rawValue
        XCTAssertEqual(copy.unavailable(.notReady), try design.copy.text(notReadyKey, locale: design.locale))
        XCTAssertEqual(copy.unavailable(.loading), try design.copy.text(loadingKey, locale: design.locale))
        XCTAssertEqual(copy.unavailable(.failed), try design.copy.text(failedKey, locale: design.locale))
        XCTAssertEqual(copy.unavailable(.signedOut), try design.copy.text(signedOutKey, locale: design.locale))
    }

    /// The plan cues come from the pin, in the desktop's words, in every
    /// locale (wave 4 catch-up: `model-picker-copy.ts`).
    func testThePlanCuesAreTheDesktopsPinnedWords() throws {
        let pin = try AtumCopy()
        let cues: [PhonePickerCopyKey] = [.chatgptSignedOut, .signInAgain, .modelSources, .macsOff,
                                          .machineOn, .machineOff, .aMac]
        XCTAssertTrue(Set(PhoneModelPickerPendingCopy.keys).isDisjoint(with: cues), "a cue is never a stand-in")
        for locale in pin.locales {
            for key in cues {
                let value = try pin.text(key.rawValue, locale: locale, arguments: arguments(for: key))
                XCTAssertFalse(value.isEmpty, "\(locale) \(key)")
                XCTAssertFalse(value.contains("%"), "\(locale) \(key): \(value)")
            }
        }
        XCTAssertEqual(try pin.text(PhonePickerCopyKey.chatgptSignedOut.rawValue, locale: "en"),
                       "ChatGPT needs you to sign in again.")
        XCTAssertEqual(try pin.text(PhonePickerCopyKey.macsOff.rawValue, locale: "vi"), "Các máy Mac của bạn đang tắt")
        XCTAssertEqual(try pin.text(PhonePickerCopyKey.machineOn.rawValue, locale: "en",
                                    arguments: [.text("MacBook Air")]), "MacBook Air is on")
        XCTAssertEqual(try pin.text(PhonePickerCopyKey.machineOff.rawValue, locale: "vi",
                                    arguments: [.text("Mac mini")]), "Mac mini đang tắt")
        XCTAssertEqual(try pin.text(PhonePickerCopyKey.modelSources.rawValue, locale: "en"), "Model families")
    }

    @MainActor
    func testTheLiveCopyResolvesEveryKeyWithoutStoppingTheApp() throws {
        let design = try LiveDesign()
        let copy = PhoneModelPickerCopy(design: design)
        for key in PhonePickerCopyKey.allCases {
            XCTAssertFalse(copy.text(key, arguments(for: key)).isEmpty, "\(key)")
        }
        for key in PhoneModelPickerStateCopyKey.allCases {
            XCTAssertFalse(copy.state(key).isEmpty, "\(key)")
        }
        // Every reasoning level has T3's word.
        for level in ManagedModelEffort.allCases {
            XCTAssertFalse(copy.effortName(level).isEmpty, "\(level)")
        }
        // A folded provider's header names its model count.
        XCTAssertFalse(copy.modelCount(3).isEmpty)
        // The bar check's Save and Done are the pin's common words.
        XCTAssertEqual(copy.save, try design.copy.text("desktop.common.save", locale: design.locale))
        XCTAssertEqual(copy.done, try design.copy.text("desktop.common.done", locale: design.locale))
    }
}
