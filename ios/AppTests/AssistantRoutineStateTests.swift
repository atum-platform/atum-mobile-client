import AtumChat
import AtumDesign
@testable import AtumMobile
import AtumNativeAPI
import XCTest

final class AssistantRoutineStateTests: XCTestCase {
    func testRequestLedgerReusesOnlyTheSameOpaqueDraftAndClearsAfterConfirmation() throws {
        let suite = "AssistantRoutineStateTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ledger = RoutineRequestLedger(defaults: defaults)
        let key = ledger.key(scope: "00000000-0000-4000-8000-32cfb078b995",
                             operation: "create", fingerprint: "private title\u{0}private instruction")
        XCTAssertFalse(key.contains("private"))
        let first = ledger.requestID(for: key)
        XCTAssertEqual(ledger.requestID(for: key), first)
        let other = ledger.requestID(for: ledger.key(scope: "00000000-0000-4000-8000-32cfb078b995",
                                                     operation: "create", fingerprint: "different"))
        XCTAssertNotEqual(other, first)
        ledger.clear(key)
        XCTAssertNotEqual(ledger.requestID(for: key), first)
    }

    func testChangingTimezonePreservesRecurringWallClock() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let saigon = RoutineWallClock.date(hour: 8, minute: 30,
                                           timezone: "Asia/Ho_Chi_Minh", now: now)
        XCTAssertEqual(RoutineWallClock.parts(saigon, timezone: "Asia/Ho_Chi_Minh").hour, 8)
        let newYork = RoutineWallClock.date(hour: 8, minute: 30,
                                            timezone: "America/New_York", now: now)
        let parts = RoutineWallClock.parts(newYork, timezone: "America/New_York")
        XCTAssertEqual(parts.hour, 8)
        XCTAssertEqual(parts.minute, 30)
        XCTAssertNotEqual(saigon, newYork)
    }
}

/// AS-2: the card rows and the routines and "where it lives" words. Every
/// export key the phone asks for is in the pin (`LiveDesign.text` stops the
/// app otherwise); every other word comes from desktop's own five-locale
/// pending tables, so no locale reads another language (lane 3 D-5, D-8).
@MainActor
final class AssistantCardCopyTests: XCTestCase {
    func testEveryHomeWordIsInThePinOrThePendingTable() throws {
        let pin = try AtumCopy()
        for key in AgentHomeCopy.Key.allCases {
            switch AgentHomeCopy.source(key) {
            case let .export(name):
                XCTAssertTrue(pin.contains(name), "\(key): \(name) is not in the pin")
            case let .pending(pending):
                if let export = AgentHomePendingCopy.exportKey(pending), pin.contains(export) {
                    XCTAssertTrue(pin.contains(export), "\(key): \(export)")
                } else {
                    for locale in pin.locales {
                        let value = AgentHomePendingCopy.text(pending, locale: locale)
                        XCTAssertNotEqual(value, pending.rawValue, "\(locale) \(key) fell through")
                    }
                }
            }
        }
    }

    func testTheHomeSheetReadsExportedArgumentWords() throws {
        let pin = try AtumCopy()
        for key in ["summary", "waitingForMac", "noModels", "anotherMac", "ready", "moveSection"] {
            XCTAssertTrue(pin.contains("src.matrix.agent-home-copy.words." + key), key)
        }
        for loss in AgentHomeFeatureLoss.allCases {
            XCTAssertTrue(pin.contains("src.matrix.agent-home-copy.words.losses." + loss.rawValue), "\(loss)")
        }
    }

    func testTheCardRowWordsAreInThePin() throws {
        let pin = try AtumCopy()
        for key: AssistantCardCopyKey in [.skills, .skillsLabel, .findSkills, .offline,
                                          .routines, .setupRow, .footnote, .saveFailed,
                                          .longPersona, .personaConflict] {
            XCTAssertTrue(pin.contains(key.rawValue), "\(key)")
        }
    }

    /// Desktop PR #95's two persona lines, read from the pin exactly as the
    /// desktop `copy.ts` writes them (no phone fallback exists for either).
    func testThePersonaLengthAndConflictLinesAreDesktopsWords() throws {
        let pin = try AtumCopy()
        let expected: [AssistantCardCopyKey: [String: String]] = [
            .longPersona: [
                "en": "Your agent may only load part of these instructions.",
                "vi": "Trợ lý có thể chỉ đọc một phần hướng dẫn này.",
                "ja": "エージェントが読み込むのは、この指示の一部だけになることがあります。",
                "zh": "助手可能只会加载部分指令。",
                "zh-Hant": "助理可能只會載入部分指令。",
            ],
            .personaConflict: [
                "en": "This field changed while you were editing. Showing the latest version.",
                "vi": "Mục này đã thay đổi trong lúc bạn chỉnh sửa. Đang hiển thị bản mới nhất.",
                "ja": "編集中にこの項目が変更されました。最新の内容を表示しています。",
                "zh": "此项在编辑时发生了更改。已显示最新版本。",
                "zh-Hant": "此欄在編輯時發生變更。已顯示最新版本。",
            ],
        ]
        for (key, locales) in expected {
            XCTAssertEqual(pin.parameterKinds(key.rawValue) ?? [], [], "\(key)")
            for (locale, value) in locales {
                XCTAssertEqual(try pin.text(key.rawValue, locale: locale), value, "\(key) \(locale)")
            }
        }
    }

    func testRoutineWordsFollowTheAppLanguage() throws {
        let design = try LiveDesign()
        let copy = AssistantCardCopy(design: design)
        let pin = try AtumCopy()
        for key in AssistantRoutinePendingCopy.Key.allCases {
            XCTAssertTrue(pin.contains(key.exportKey), key.exportKey)
            let kinds = pin.parameterKinds(key.exportKey) ?? []
            XCTAssertFalse(copy.routine(key, name: kinds.isEmpty ? nil : "Mai").isEmpty, key.rawValue)
        }
        XCTAssertTrue(pin.contains(AssistantCardCopyKey.routineCount.rawValue))
        XCTAssertFalse(copy.routineCount(3).isEmpty)
    }

    /// The wave 3 pin declares `count`/`day` as numbers where the pending tables
    /// took words; asking with words must still draw the pinned phrase, not trap.
    func testPinnedRoutineWordsTakeTheirNumbersAsWords() throws {
        let design = try LiveDesign()
        let copy = AssistantCardCopy(design: design)
        let pin = try AtumCopy()
        for key in AssistantRoutinePolishCopy.Key.allCases {
            guard let kinds = pin.parameterKinds(key.exportKey) else { continue }
            XCTAssertFalse(copy.polish(key, kinds.map { _ in "3" }).isEmpty, key.rawValue)
        }
        for key in AssistantRoutinePendingCopy.Key.allCases {
            guard let kinds = pin.parameterKinds(key.exportKey), kinds.count <= 1 else { continue }
            XCTAssertFalse(copy.routine(key, name: kinds.isEmpty ? nil : "Mai").isEmpty, key.rawValue)
        }
        let quota = AssistantRoutinePolishCopy.Key.routineQuotaReached
        if pin.parameterKinds(quota.exportKey) == ["number"] {
            XCTAssertEqual(copy.polish(quota, ["64"]),
                           design.text(quota.exportKey, arguments: [.number(64)]))
        }
        let monthly = AssistantRoutinePolishCopy.Key.routineMonthlyWords
        if pin.parameterKinds(monthly.exportKey) == ["number", "string"] {
            let words = AssistantRoutineWords.schedule(.monthly(day: 5, hour: 8, minute: 30),
                                                       timezone: "Asia/Ho_Chi_Minh", locale: design.locale,
                                                       resolve: { copy.polish($0, $1) })
            XCTAssertEqual(words, design.text(monthly.exportKey, arguments: [.number(5), .text("8:30")]))
        }
    }
}
