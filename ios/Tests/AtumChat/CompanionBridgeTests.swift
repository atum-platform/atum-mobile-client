import Foundation
import XCTest
@testable import AtumChat

/// REQ-NF4B-COMPANION-BRIDGES-01: the bridge words (Neon's locked copy in five
/// locales), the Mac-action notice (Surface 3: who may surface it, never a
/// row or roster line), the post-first-win eligibility (Surface 4) and the
/// per-account latch. Synthetic values only.
final class CompanionBridgeTests: XCTestCase {
    private typealias Copy = CompanionBridgePendingCopy

    // MARK: Words

    func testEveryKeyHasAllFiveLocalesAndFollowsTheVoiceRules() {
        let retired = ["GPT", "Luna", "Opus", "Sonnet", "Haiku", "Gemini", "DeepSeek", "Neon", "Sol", "Astra"]
        let jargon = ["relay", "sidecar", "ssh", "remote login", "codex", "device_services", "oauth", "daemon",
                      "token", "0604", "0605"]
        XCTAssertEqual(Copy.locales, ["en", "vi", "ja", "zh", "zh-Hant"])
        for locale in Copy.locales {
            let table = Copy.tables[locale] ?? [:]
            XCTAssertEqual(Set(table.keys), Set(Copy.Key.allCases), locale)
            for key in Copy.Key.allCases {
                let value = table[key] ?? ""
                XCTAssertFalse(value.isEmpty, "\(locale) \(key)")
                XCTAssertEqual(value.contains("%1$@"), key.takesPlan, "\(locale) \(key)")
                XCTAssertFalse(value.contains("!") || value.contains("！"), "\(locale) \(key)")
                XCTAssertFalse(value.lowercased().contains("please"), "\(locale) \(key)")
                for name in retired {
                    XCTAssertNil(value.range(of: "\\b\(name)\\b", options: [.regularExpression, .caseInsensitive]),
                                 "\(locale) \(key)")
                }
                for word in jargon {
                    XCTAssertFalse(value.lowercased().contains(word), "\(locale) \(key) \(word)")
                }
            }
        }
        XCTAssertTrue(Copy.text(.modelPickerBody, locale: "en").contains("ChatGPT"), "ChatGPT is a product name")
        XCTAssertEqual(Copy.Key.allCases.filter(\.takesPlan), [.modelPickerPlanBody])
    }

    func testEnglishAndVietnameseAreNeonsLockedCopyVerbatim() {
        let en: [Copy.Key: String] = [
            .sendMacLink: "Send Mac link",
            .copyLink: "Copy link",
            .copiedToast: "Mac link copied",
            .shareSubject: "Get Atum for Mac",
            .shareMessage: "Install Atum on your Mac and sign in with the same account to link it with your iPhone.",
            .a11ySendMacLinkLabel: "Send Atum for Mac link",
            .a11ySendMacLinkHint: "Opens the share sheet to send the download link to your Mac.",
            .a11yCopyLinkLabel: "Copy Atum for Mac link",
            .modelPickerTitle: "Use your own AI plans with a Mac",
            .modelPickerBody: "Atum works on your iPhone right away. Install Atum on your Mac to connect Claude, "
                + "ChatGPT, Antigravity, or OpenCode with your own subscriptions.",
            .modelPickerPlanBody: "Connect %1$@ in Atum on your Mac, signed in to the same account. Once linked, "
                + "its models appear here automatically.",
            .routinesTitle: "Link a Mac to run routines on a schedule",
            .routinesBody: "Scheduled routines run using a personal AI plan linked through your Mac. Send yourself "
                + "the Mac app link to connect a plan and turn routines on.",
            .workActionTitle: "This needs Atum on your Mac",
            .workActionBody: "Atom can work with files and apps on your Mac once it’s linked. Install Atum on your "
                + "Mac and sign in to this account to continue.",
            .firstWinTitle: "Use Atum on your Mac too",
            .firstWinBody: "Link your Mac to use your own AI plans, run scheduled routines, and let Atom help with "
                + "files and apps on your computer.",
        ]
        let vi: [Copy.Key: String] = [
            .sendMacLink: "Gửi liên kết tải Mac",
            .copyLink: "Sao chép liên kết",
            .copiedToast: "Đã sao chép liên kết tải Mac",
            .shareSubject: "Tải Atum cho máy Mac",
            .shareMessage: "Cài Atum trên máy Mac rồi đăng nhập cùng tài khoản để kết nối với iPhone của bạn.",
            .a11ySendMacLinkLabel: "Gửi liên kết tải Atum cho máy Mac",
            .a11ySendMacLinkHint: "Mở bảng chia sẻ để gửi liên kết tải sang máy Mac của bạn.",
            .a11yCopyLinkLabel: "Sao chép liên kết tải Atum cho máy Mac",
            .modelPickerTitle: "Dùng gói AI của bạn qua máy Mac",
            .modelPickerBody: "Bạn có thể dùng Atum ngay trên iPhone. Cài Atum trên máy Mac để kết nối các gói "
                + "Claude, ChatGPT, Antigravity hoặc OpenCode của riêng bạn.",
            .modelPickerPlanBody: "Kết nối %1$@ trong Atum trên máy Mac bằng cùng tài khoản. Khi đã liên kết, "
                + "các mô hình sẽ tự động hiện ngay tại đây.",
            .routinesTitle: "Liên kết máy Mac để chạy việc định kỳ theo lịch",
            .routinesBody: "Việc định kỳ chạy theo lịch cần một gói AI cá nhân đã kết nối qua máy Mac. Gửi liên "
                + "kết tải cho Mac để kết nối gói của bạn và bật lịch chạy tự động.",
            .workActionTitle: "Việc này cần Atum trên máy Mac",
            .workActionBody: "Atom có thể làm việc với tệp và ứng dụng trên máy Mac sau khi kết nối. Cài Atum "
                + "trên máy Mac rồi đăng nhập tài khoản này để tiếp tục.",
            .firstWinTitle: "Dùng thêm Atum trên máy Mac",
            .firstWinBody: "Kết nối máy Mac để dùng gói AI của riêng bạn, chạy việc định kỳ và để Atom hỗ trợ "
                + "với tệp và ứng dụng trên máy tính.",
        ]
        XCTAssertEqual(Copy.tables["en"], en)
        XCTAssertEqual(Copy.tables["vi"], vi)
    }

    func testLocalesResolveAsTheAppNamesThemAndThePlanFillsIn() {
        XCTAssertEqual(Copy.text(.modelPickerPlanBody, locale: "en", plan: "Claude"),
                       "Connect Claude in Atum on your Mac, signed in to the same account. Once linked, its models "
                       + "appear here automatically.")
        XCTAssertEqual(Copy.text(.copyLink, locale: "vi-VN"), "Sao chép liên kết")
        XCTAssertEqual(Copy.text(.copyLink, locale: "ja-JP"), "リンクをコピー")
        XCTAssertEqual(Copy.text(.copyLink, locale: "zh-Hans"), "复制链接")
        XCTAssertEqual(Copy.text(.copyLink, locale: "zh_CN"), "复制链接")
        XCTAssertEqual(Copy.text(.copyLink, locale: "zh_TW"), "複製連結")
        XCTAssertEqual(Copy.text(.copyLink, locale: "zh-Hant-HK"), "複製連結")
        XCTAssertEqual(Copy.text(.copyLink, locale: "fr"), "Copy link")
        XCTAssertEqual(Copy.fill("Use %1$@", plan: "ChatGPT"), "Use ChatGPT")
        XCTAssertEqual(Copy.fill("Use %1$@", plan: nil), "Use %1$@")
        XCTAssertEqual(Copy.Key.copyLink.exportKey, "src.matrix.mobile-copy.mobilePhoneCopy.companionBridge.copyLink")
        XCTAssertTrue(Copy.Key.namespace.hasSuffix("."), "a run-time prefix, so the pin test skips it")
        XCTAssertEqual(Copy.downloadURL.absoluteString, "https://atumplatform.com/download")
    }

    // MARK: Surface 3: the Mac-action notice

    private let noticeJSON = """
    {"msgtype":"m.notice","body":"","io.atum.presentation":{"version":1,"code":"mac_companion_required","args":{}}}
    """

    private func macNotice(_ id: String, from sender: String = F.agent) -> ChatItem {
        var item = F.notice(id, from: sender, "")
        item.macCompanionPrompt = MacCompanionBridgePrompt()
        return item
    }

    func testParsesTheNoticeStrictly() throws {
        XCTAssertEqual(MacCompanionBridgePrompt.parse(json: noticeJSON), MacCompanionBridgePrompt())
        let event = #"{"sender":"@agent:example.test","content":\#(noticeJSON)}"#
        XCTAssertEqual(MacCompanionBridgePrompt.parse(json: event), MacCompanionBridgePrompt())
        let reply = noticeJSON.replacingOccurrences(
            of: #""body":"""#, with: #""body":"","m.relates_to":{"m.in_reply_to":{"event_id":"$turn"}}"#)
        XCTAssertEqual(try XCTUnwrap(MacCompanionBridgePrompt.parse(json: reply)).replyToEventID, "$turn")

        for (old, new) in [
            (#""body":"""#, #""body":"notice""#),
            (#""m.notice""#, #""m.text""#),
            (#""body":"""#, #""body":"","extra":true"#),
            (#""version":1"#, #""version":2"#),
            (#""version":1"#, #""version":1.0"#),
            (#""args":{}"#, #""args":{"plan":"claude"}"#),
            ("mac_companion_required", "work_consent_required"),
            (#""body":"""#, #""body":"","m.relates_to":{"m.in_reply_to":{"event_id":"bad"}}"#),
        ] {
            XCTAssertNil(MacCompanionBridgePrompt.parse(json: noticeJSON.replacingOccurrences(of: old, with: new)), new)
        }
        XCTAssertNil(WorkConsentPrompt.parse(json: noticeJSON), "never read as a consent notice")
    }

    func testOnlyTheOwnersPrivateAssistantChatAdmitsItAndNothingElseDrawsABubble() {
        let room = F.assistantRoom()
        let prompt = MacCompanionBridgePrompt()
        XCTAssertEqual(room.macCompanionMapping(prompt, sender: F.agent, isOwn: false).prompt, prompt)
        XCTAssertFalse(room.macCompanionMapping(prompt, sender: F.agent, isOwn: false).hidden)
        XCTAssertTrue(room.macCompanionMapping(prompt, sender: F.me, isOwn: true).hidden, "my own echo")
        XCTAssertTrue(room.macCompanionMapping(prompt, sender: F.other, isOwn: false).hidden, "a foreign sender")
        XCTAssertTrue(F.botRoom().macCompanionMapping(prompt, sender: F.bot, isOwn: false).hidden, "an app chat")
        var cos = F.assistantRoom()
        cos.isCompanyPrivateCos = true
        XCTAssertTrue(cos.macCompanionMapping(prompt, sender: F.agent, isOwn: false).hidden, "Chief of Staff")
        var channel = F.assistantRoom()
        channel.companyTurnScope = .channel(threadRoot: nil, binding: nil)
        XCTAssertTrue(channel.macCompanionMapping(prompt, sender: F.agent, isOwn: false).hidden, "a channel")
        let plain = room.macCompanionMapping(nil, sender: F.me, isOwn: true)
        XCTAssertNil(plain.prompt)
        XCTAssertFalse(plain.hidden, "an empty notice without the descriptor is left alone")
    }

    func testTheCardIsForTheLatestAdmittedNotice() {
        var own = macNotice("own", from: F.me)
        own.isOwn = true
        let items = [F.mine("q"), macNotice("old"), F.text("a", from: F.agent), macNotice("new"), own,
                     macNotice("foreign", from: F.other)]
        XCTAssertEqual(MacCompanionBridgeNotice.latest(items, context: F.assistantRoom()),
                       MacCompanionBridgeNotice(eventID: "$new", prompt: MacCompanionBridgePrompt()))
        XCTAssertNil(MacCompanionBridgeNotice.latest(items, context: F.botRoom()))
        XCTAssertNil(MacCompanionBridgeNotice.latest([own], context: F.assistantRoom()))
    }

    func testTheNoticeIsFoldedNeverARowNorTheLatestAnswerNorTheRosterLine() {
        let question = F.mine("q")
        let answer = F.text("a", from: F.agent, replyTo: "$q")
        let folded = ChatSubscriptionFallback.fold([question, answer, macNotice("n")])
        XCTAssertEqual(folded.map(\.id), ["q", "a"])
        XCTAssertEqual(folded[1].foldedNoticeEventID, "$n", "it stays the read receipt target")
        let rows = Projection.rows([question, answer, macNotice("n")], context: F.assistantRoom(), options: .s1)
        XCTAssertFalse(rows.contains { $0.item.id == "n" })

        var fallback = F.notice("f", from: F.agent, "", replyTo: "$a")
        fallback.subscriptionFallback = ChatSubscriptionFallback(plan: .claude, reason: .consentOff, servedBy: "m")
        XCTAssertEqual(ChatSubscriptionFallback.latestAnswer([question, answer, fallback, macNotice("n")],
                                                             agent: F.agent)?.why, .consentOff)

        let notice = RowPreview.LatestEvent(text: "", content: .text(""), senderID: F.agent, isNotice: true,
                                            timestamp: 2)
        let candidate = RowPreview.LatestEvent.Candidate(preview: notice, originalJSON: noticeJSON, backingEventIDs: [])
        XCTAssertTrue(candidate.hiddenFromTranscript)
        XCTAssertFalse(candidate.isDisplayable)
    }

    // MARK: Surface 4: after the first win

    func testTheFirstWinNeedsMyQuestionAndAFinishedAnswer() {
        typealias Policy = FirstWinCompanionBridgePolicy
        let question = F.mine("q")
        let answer = F.text("a", from: F.agent, replyTo: "$q")
        XCTAssertFalse(Policy.hasCompletedFirstReply([ChatItem](), agent: F.agent), "an empty chat")
        XCTAssertFalse(Policy.hasCompletedFirstReply([answer], agent: F.agent), "a greeting, no question")
        XCTAssertFalse(Policy.hasCompletedFirstReply([question], agent: F.agent), "no answer yet")
        let greeting = F.text("g", from: F.agent)
        XCTAssertFalse(Policy.hasCompletedFirstReply([greeting, question], agent: F.agent),
                       "greeting before unanswered user message is not a completed reply")
        var sendingQuestion = F.mine("sq")
        sendingQuestion.delivery = .sending()
        XCTAssertFalse(Policy.hasCompletedFirstReply([sendingQuestion, F.text("a2", from: F.agent)], agent: F.agent),
                       "unsettled sending message does not satisfy first win")
        var failedQuestion = F.mine("fq")
        failedQuestion.delivery = .failed(isRecoverable: true)
        XCTAssertFalse(Policy.hasCompletedFirstReply([failedQuestion, F.text("a3", from: F.agent)], agent: F.agent),
                       "failed user message does not satisfy first win")
        let replyToGreeting = F.text("ag", from: F.agent, replyTo: "$g")
        XCTAssertFalse(Policy.hasCompletedFirstReply([greeting, question, replyToGreeting], agent: F.agent),
                       "reply linked to greeting instead of own message does not count")
        XCTAssertTrue(Policy.hasCompletedFirstReply([question, answer], agent: F.agent))
        XCTAssertTrue(Policy.hasCompletedFirstReply([greeting, question, F.text("a4", from: F.agent)], agent: F.agent),
                      "plain chronological reply after settled user message counts")
        XCTAssertFalse(Policy.hasCompletedFirstReply([question, answer], agent: nil))
        XCTAssertFalse(Policy.hasCompletedFirstReply([question, F.text("a", from: F.other)], agent: F.agent),
                       "another sender")

        let typing = ChatItem(id: "typing", kind: .typing(names: []))
        XCTAssertFalse(Policy.hasCompletedFirstReply([question, answer, typing], agent: F.agent), "still working")
        var working = F.notice("w", from: F.agent, "Working")
        working.progress = ChatProgress(phase: .working)
        XCTAssertFalse(Policy.hasCompletedFirstReply([question, working], agent: F.agent), "a working line")
        var interim = F.text("i", from: F.agent)
        interim.interim = true
        XCTAssertFalse(Policy.hasCompletedFirstReply([question, interim], agent: F.agent), "interim text")
        var failed = F.text("f", from: F.agent)
        failed.turnStatus = .failed
        XCTAssertFalse(Policy.hasCompletedFirstReply([question, failed], agent: F.agent), "a failed turn")
        let deleted = ChatItem(id: "d", kind: .placeholder(.redacted), sender: F.agent,
                               eventOrTransactionId: .event("$d"))
        XCTAssertFalse(Policy.hasCompletedFirstReply([question, deleted], agent: F.agent), "a deleted answer")
        XCTAssertFalse(Policy.hasCompletedFirstReply([question, macNotice("n")], agent: F.agent), "a folded notice")

        XCTAssertTrue(Policy.shows(allowed: true, completedFirstReply: true, retired: false))
        XCTAssertFalse(Policy.shows(allowed: false, completedFirstReply: true, retired: false),
                       "presence unknown or paired")
        XCTAssertFalse(Policy.shows(allowed: true, completedFirstReply: false, retired: false))
        XCTAssertFalse(Policy.shows(allowed: true, completedFirstReply: true, retired: true))
    }

    func testTheLatchIsPerAccountHashedAndDurable() throws {
        let suite = "companion-bridge-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let latch = MacCompanionBridgeLatch(defaults: defaults)
        let first = MacCompanionBridgeLatch.firstWinKey(accountID: "@one:example.test")
        let second = MacCompanionBridgeLatch.firstWinKey(accountID: "@two:example.test")
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(first.contains("one"), "never the raw Matrix user ID")
        XCTAssertTrue(first.hasPrefix("atum.companion-bridge."))
        XCTAssertFalse(latch.isRetired(first))
        latch.retire(first)
        XCTAssertTrue(latch.isRetired(first))
        XCTAssertTrue(MacCompanionBridgeLatch(defaults: defaults).isRetired(first), "survives a new instance")
        XCTAssertFalse(latch.isRetired(second), "a second account on the same device stays independent")

        let workA = MacCompanionBridgeLatch.workActionKey(accountID: "@one:example.test", eventID: "$a")
        let workB = MacCompanionBridgeLatch.workActionKey(accountID: "@one:example.test", eventID: "$b")
        latch.retire(workA)
        XCTAssertTrue(latch.isRetired(workA))
        XCTAssertFalse(latch.isRetired(workB), "a newer notice shows again")
        XCTAssertNotEqual(workA, MacCompanionBridgeLatch.workActionKey(accountID: "@two:example.test", eventID: "$a"))
    }
}
