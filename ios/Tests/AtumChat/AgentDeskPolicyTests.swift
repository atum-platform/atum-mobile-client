import XCTest
@testable import AtumChat

/// The agent's desk Now and Files (desktop #51 `agent-desk-model.ts`), the
/// panel's opening page, and Home's bell items (desktop #48).
final class AgentDeskPolicyTests: XCTestCase {
    private let agent = "@luna:atum.test"
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(_ id: String, _ kind: ChatItem.Kind = .message, sender: String, own: Bool = false,
                     at minutes: Double = 0, body: String = "", media: Bool = false) -> ChatRow {
        ChatRow(item: ChatItem(id: id, kind: kind, sender: sender, isOwn: own,
                               timestamp: base.addingTimeInterval(minutes * 60), body: body,
                               media: media ? ChatMedia(sourceHandle: "mxc://" + id, filename: id + ".pdf") : nil))
    }

    /// Desktop `agent-desk.tsx`: a truncated routine list ends with
    /// "+N more", or "More routines available" when the host gives no count.
    func testMoreRoutinesFollowsTheHostsTruncationAndCount() {
        XCTAssertNil(AgentDeskPolicy.moreRoutines(truncated: false, remaining: 3))
        let counted = AgentDeskPolicy.moreRoutines(truncated: true, remaining: 3)
        XCTAssertEqual(counted?.key, AgentDeskPolicy.moreRoutinesKey)
        XCTAssertEqual(counted?.count, 3)
        let uncounted = AgentDeskPolicy.moreRoutines(truncated: true, remaining: nil)
        XCTAssertEqual(uncounted?.key, AgentDeskPolicy.moreRoutinesKey + ".n=null")
        XCTAssertEqual(AgentDeskPolicy.moreRoutines(truncated: true, remaining: 0)?.count, 0)
    }

    func testNowIsFreeWithoutTheWorkingFooter() {
        XCTAssertEqual(AgentDeskPolicy.now(rows: [row("a", sender: "@me:atum.test", own: true)]), .free)
    }

    func testNowReadsTheFootersLineAndStepsSinceTheQuestion() {
        let rows = [row("q", sender: "@me:atum.test", own: true, at: 1, body: "Viết giúp mình"),
                    row("typing", .typing(names: []), sender: "", body: "Đang soạn…\n✓ Đọc tệp\n• Viết tóm tắt")]
        guard case let .working(since, line, steps) = AgentDeskPolicy.now(rows: rows) else {
            return XCTFail("not working")
        }
        XCTAssertEqual(since, base.addingTimeInterval(60))
        XCTAssertEqual(line, "Đang soạn…")
        XCTAssertEqual(steps, [.init(text: "Đọc tệp", done: true), .init(text: "Viết tóm tắt", done: false)])
    }

    func testNowReadsTheTranscriptsStatusAndSaysWaitingDuringAKnownWait() {
        let question = row("q", sender: "@me:atum.test", own: true, at: 1, body: "Gửi giúp mình")
        var footer = row("typing", .typing(names: []), sender: "", body: "")
        footer.item.progress = ChatProgress(phase: .waiting, kind: "approval_wait",
                                            presentation: .approvalWait)
        let exported: (String, Int?) -> String? = { key, _ in "exported:" + key }
        // An approval wait is never Working: it is the wait, in the chat's own words.
        guard case let .waiting(since, line) = AgentDeskPolicy.now(rows: [question, footer], exported: exported) else {
            return XCTFail("a wait read as working")
        }
        XCTAssertEqual(since, base.addingTimeInterval(60))
        XCTAssertEqual(line, TurnStatusPendingCopy.text(.approvalWait, exported: exported))
        XCTAssertNotNil(line)
        // A coded working status reads through the same lookup the transcript uses.
        footer.item.progress = ChatProgress(phase: .working, kind: "activity", presentation: .toolActivity(.web))
        footer.item.body = "raw-code\n✓ Đọc tệp"
        guard case let .working(_, working, steps) = AgentDeskPolicy.now(rows: [question, footer], exported: exported) else {
            return XCTFail("not working")
        }
        XCTAssertEqual(working, "exported:" + ChatProgressPresentation.toolActivity(.web).exportKey)
        XCTAssertEqual(steps, [.init(text: "Đọc tệp", done: true)])
    }

    func testAnAllMarkedChecklistKeepsEveryStep() {
        let footer = row("typing", .typing(names: []), sender: "", body: "✓ Đọc tệp\n✓ Viết nháp\n• Gửi")
        guard case let .working(_, line, steps) = AgentDeskPolicy.now(rows: [footer]) else {
            return XCTFail("not working")
        }
        XCTAssertNil(line)
        XCTAssertEqual(steps, [.init(text: "Đọc tệp", done: true), .init(text: "Viết nháp", done: true),
                               .init(text: "Gửi", done: false)])
    }

    func testMinutesStartAtOneWholeMinute() {
        XCTAssertNil(AgentDeskPolicy.minutes(since: nil, now: base))
        XCTAssertNil(AgentDeskPolicy.minutes(since: base, now: base.addingTimeInterval(59)))
        XCTAssertEqual(AgentDeskPolicy.minutes(since: base, now: base.addingTimeInterval(4 * 60 + 30)), 4)
    }

    func testSentFilesAreTheAgentsOwnNewestFour() {
        var rows = (0..<6).map { row("f\($0)", .file(name: "f\($0).pdf"), sender: agent, at: Double($0), media: true) }
        rows.append(row("mine", .file(name: "mine.pdf"), sender: "@me:atum.test", own: true, at: 9, media: true))
        rows.append(row("other", .file(name: "o.pdf"), sender: "@eve:atum.test", at: 9, media: true))
        rows.append(row("text", sender: agent, at: 9, body: "hi"))
        XCTAssertEqual(AgentDeskPolicy.sentFiles(rows: rows, agentUserID: agent).map(\.id), ["f5", "f4", "f3", "f2"])
        XCTAssertEqual(AgentDeskPolicy.sentFiles(rows: rows, agentUserID: nil), [])
    }

    func testAnAssistantChatWithADeskOpensOnIt() {
        XCTAssertEqual(ChatPanelPolicy.openingPage(for: .assistant, hasAgentDesk: true), .agentDesk)
        XCTAssertNil(ChatPanelPolicy.openingPage(for: .assistant, hasAgentDesk: false))
        XCTAssertNil(ChatPanelPolicy.openingPage(for: .person, hasAgentDesk: true))
        XCTAssertEqual(ChatPanelPolicy.openingHeight(for: .assistant, page: .agentDesk), .medium)
        XCTAssertEqual(ChatPanelPolicy.openingHeight(for: .assistant), .large)
    }

    func testTheBellListsOnlyWhatThePhoneKnowsInDesktopsOrder() {
        XCTAssertEqual(AttentionBellPolicy.items(.init()), [])
        XCTAssertEqual(AttentionBellPolicy.items(.init(freshSpendable: 5)), [])
        XCTAssertEqual(AttentionBellPolicy.items(.init(signInRequired: true, freshSpendable: 0)), [.signIn, .protons])
        XCTAssertEqual(AttentionBellPolicy.tone([]), nil)
        XCTAssertEqual(AttentionBellPolicy.tone([.protons]), .warn)
        XCTAssertEqual(AttentionBellPolicy.labelKey(.signIn), "src.matrix.attention-copy.copies.items.sign_in")
    }
}
