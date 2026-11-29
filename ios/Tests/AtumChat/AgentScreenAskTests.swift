import AtumChat
import XCTest

final class AgentScreenAskTests: XCTestCase {
    func testUsesUnderlyingWaitingEventNotSyntheticFooterOrDisplayAlias() {
        let owner = item(id: "$owner", own: true)
        var waiting = item(id: "$waiting", kind: .notice)
        waiting.id = "display-alias"
        waiting.progress = ChatProgress(phase: .waiting)
        var working = item(id: "$working", kind: .notice)
        working.progress = ChatProgress(phase: .working)
        let footer = item(id: "$fabricated", kind: .typing(names: ["Agent"]))
        XCTAssertEqual(AgentScreenAsk.eventID(in: [owner, waiting, working, footer], agentUserID: "@agent:test"),
                       "$waiting")
    }

    func testNewExchangeAndUnsafeRowsDoNotReusePreviousAsk() {
        let oldAsk = item(id: "$older")
        let owner = item(id: "$owner", own: true)
        let redacted = item(id: "$redacted", kind: .placeholder(.redacted))
        var local = item(id: "$local")
        local.isLocalEcho = true
        local.delivery = .sending()
        var threaded = item(id: "$thread")
        threaded.threadRoot = "$parent"
        let wrongAgent = item(id: "$foreign", sender: "@foreign:test")
        XCTAssertNil(AgentScreenAsk.eventID(in: [oldAsk, owner, redacted, local, threaded, wrongAgent],
                                            agentUserID: "@agent:test"))
        XCTAssertEqual(AgentScreenAsk.eventID(in: [owner, oldAsk], agentUserID: "@agent:test"), "$older")
        XCTAssertNil(AgentScreenAsk.eventID(in: [item(id: "$bad event")], agentUserID: "@agent:test"))
    }

    func testLocalizedPlaceholderPrefersWaveExport() {
        XCTAssertEqual(AgentScreenPendingCopy.continueMessage(locale: "zh-Hant-TW"), "好了，請繼續。")
        XCTAssertEqual(AgentScreenPendingCopy.continueMessage(locale: "zh-CN"), "好了，请继续。")
        XCTAssertEqual(AgentScreenPendingCopy.continueMessage(locale: "ja-JP", exported: "export fixture"), "export fixture")
    }

    private func item(id: String, kind: ChatItem.Kind = .message, own: Bool = false,
                      sender: String = "@agent:test") -> ChatItem {
        ChatItem(id: id, kind: kind, sender: own ? "@owner:test" : sender, isOwn: own,
                 timestamp: Date(), eventOrTransactionId: .event(id), body: "fixture")
    }
}
