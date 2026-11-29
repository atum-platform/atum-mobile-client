import AtumChat
import AtumDesign
import XCTest

/// W4-AG2: every word the Screen reads resolves from the pinned export (desktop
/// wave 4m, pinned at desktop `a0e27fd7`), and the two phone-only words resolve
/// from the export once pinned, from their pending tables until then.
final class AgentScreenCopyTests: XCTestCase {
    private let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    func testEveryScreenKeyResolvesInEveryPinnedLocaleWithItsArgument() throws {
        let copy = try AtumCopy()
        for locale in locales {
            for key in AgentScreenCopyKey.allCases {
                let arguments: [AtumCopy.Argument] = key.takesName ? [.text("Mây")] : []
                let value = try copy.text(key.exportKey, locale: locale, arguments: arguments)
                XCTAssertFalse(value.isEmpty, "\(locale) \(key)")
                if key.takesName { XCTAssertTrue(value.contains("Mây"), "\(locale) \(key) drops the name: \(value)") }
            }
            for key in [AgentScreenCopyKey.watch, AgentScreenCopyKey.backToChat, AgentScreenCopyKey.backToChatLabel] {
                XCTAssertFalse(try copy.text(key, locale: locale).isEmpty, "\(locale) \(key)")
            }
        }
    }

    func testTheExportSaysWhatDesktopSays() throws {
        let copy = try AtumCopy()
        let english: [(AgentScreenCopyKey, String)] = [
            (.tab, "Screen"),
            (.agentUsing, "Mây is using the screen"),
            (.youControl, "You're in control"),
            (.handingBack, "Handing back…"),
            (.elsewhere, "In control in another window"),
            (.takeOver, "Take over"),
            (.handBack, "Hand back"),
            (.handBackContinue, "Hand back and continue"),
            (.handBackForce, "Hand back (force)"),
            (.handBackForceHint, "Ends control that was left open"),
            (.reconnect, "Reconnect"),
            (.watchLine, "Mây's browser in the cloud. Take over to sign in or type a code."),
            (.controlLine, "Mây waits while you're in control."),
            (.connecting, "Connecting to the screen…"),
            (.idle, "Mây's screen opens here when it starts using the browser."),
            (.streamLost, "The screen stopped updating."),
            (.controlMoved, "Control moved to another window."),
            (.unavailable, "The screen isn't available right now."),
            (.ownerOnly, "Only the owner can see this screen."),
            (.continueMessage, "Done, carry on."),
        ]
        XCTAssertEqual(english.count, AgentScreenCopyKey.allCases.count)
        for (key, value) in english {
            let arguments: [AtumCopy.Argument] = key.takesName ? [.text("Mây")] : []
            XCTAssertEqual(try copy.text(key.exportKey, locale: "en", arguments: arguments), value, "\(key)")
        }
        XCTAssertEqual(try copy.text(AgentScreenCopyKey.takeOver.exportKey, locale: "vi"), "Điều khiển")
        XCTAssertEqual(try copy.text(AgentScreenCopyKey.tab.exportKey, locale: "zh-Hant"), "螢幕")
        XCTAssertEqual(try copy.text(AgentScreenCopyKey.watch, locale: "en"), "Watch")
        XCTAssertEqual(try copy.text(AgentScreenCopyKey.backToChat, locale: "en"), "Chat")
        XCTAssertEqual(try copy.text(AgentScreenCopyKey.backToChatLabel, locale: "en"), "Back to the chat")
    }

    /// The continuation the engine sends reads the pinned key; its built-in
    /// table is the same five values (`AgentScreenPendingCopy`).
    func testContinuationMessageIsTheExportedValueInEveryLocale() throws {
        let copy = try AtumCopy()
        XCTAssertEqual(AgentScreenPendingCopy.exportKey, "shared.matrix-agent-screen-copy.copy.continueMessage")
        for locale in locales {
            let exported = try copy.text(AgentScreenPendingCopy.exportKey, locale: locale)
            XCTAssertEqual(AgentScreenPendingCopy.continueMessage(locale: locale), exported, locale)
        }
    }

    func testPhoneOnlyWordsResolveFromTheExportOrArePendingInEveryLocale() throws {
        let copy = try AtumCopy()
        for locale in locales {
            for key in AgentScreenPhonePendingCopy.Key.allCases {
                if copy.contains(key.exportKey) {
                    let arguments: [AtumCopy.Argument] = key.takesName ? [.text("Mây")] : []
                    XCTAssertNoThrow(try copy.text(key.exportKey, locale: locale, arguments: arguments),
                                     "\(locale) \(key)")
                } else {
                    let value = AgentScreenPhonePendingCopy.text(key, locale: locale, name: key.takesName ? "Mây" : nil)
                    XCTAssertNotEqual(value, key.rawValue, "\(locale) \(key)")
                    if key.takesName { XCTAssertTrue(value.contains("Mây"), "\(locale) \(key)") }
                }
            }
        }
    }
}
