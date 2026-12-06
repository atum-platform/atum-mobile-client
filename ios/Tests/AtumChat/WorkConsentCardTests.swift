import Foundation
import XCTest
@testable import AtumChat

/// REQ-WORK-CONSENT-UX-01 Slice 3B: who may surface the card, which notice it
/// is for, that the notice is never a transcript row or a roster line, the
/// words in five locales and the one-tap write's progress. Synthetic values only.
final class WorkConsentCardTests: XCTestCase {
    private let prompt = WorkConsentPrompt(plan: .claude, scope: .all, trigger: .chat)

    private func consentNotice(_ id: String, from sender: String = F.agent,
                               prompt: WorkConsentPrompt? = nil) -> ChatItem {
        var item = F.notice(id, from: sender, "")
        item.workConsentPrompt = prompt ?? self.prompt
        return item
    }

    private let noticeJSON = """
    {"msgtype":"m.notice","body":"","io.atum.presentation":{"version":1,"code":"work_consent_required",
     "args":{"plan":"claude","scope":"plan_paused","trigger":"routine"}}}
    """

    // MARK: Construction (Slice 3A follow-up)

    func testThePromptIsConstructibleAndNamesTheResumePlanOnlyWhenPaused() {
        let paused = WorkConsentPrompt(plan: .openCodeGo, scope: .planPaused, trigger: .routine, replyToEventID: "$t")
        XCTAssertEqual(paused.resumePlan, .openCodeGo)
        XCTAssertEqual(paused.replyToEventID, "$t")
        XCTAssertNil(WorkConsentPrompt(plan: .claude, scope: .all, trigger: .chat).resumePlan)
        XCTAssertNil(WorkConsentPrompt(plan: .claude, scope: .scheduled, trigger: .routine).resumePlan)
        XCTAssertEqual(WorkConsentPrompt.parse(json: noticeJSON),
                       WorkConsentPrompt(plan: .claude, scope: .planPaused, trigger: .routine))
    }

    // MARK: Admission

    func testOnlyTheOwnersPrivateAssistantChatAdmitsItsOwnAssistant() {
        let room = F.assistantRoom()
        XCTAssertTrue(room.admitsWorkConsentPrompt(from: F.agent))
        XCTAssertFalse(room.admitsWorkConsentPrompt(from: F.other), "a foreign sender")
        XCTAssertFalse(room.admitsWorkConsentPrompt(from: F.me), "my own account")
        XCTAssertFalse(F.botRoom().admitsWorkConsentPrompt(from: F.bot), "an app chat")
        XCTAssertFalse(F.groupWithApp().admitsWorkConsentPrompt(from: F.bot), "a group")
        XCTAssertFalse(F.personRoom().admitsWorkConsentPrompt(from: F.friend), "a people chat")

        var cos = F.assistantRoom()
        cos.isCompanyPrivateCos = true
        XCTAssertFalse(cos.admitsWorkConsentPrompt(from: F.agent), "the Chief of Staff room")
        var channel = F.assistantRoom()
        channel.companyTurnScope = .channel(threadRoot: nil, binding: nil)
        XCTAssertFalse(channel.admitsWorkConsentPrompt(from: F.agent), "a company channel")

        // Review r1 P1: the chat carries consent actions (the card and the
        // fallback line's Allow) only where it admits the notice.
        XCTAssertTrue(room.admitsWorkConsent)
        XCTAssertFalse(cos.admitsWorkConsent, "the Chief of Staff room carries no consent actions")
        XCTAssertFalse(channel.admitsWorkConsent, "a company channel")
        XCTAssertFalse(F.botRoom().admitsWorkConsent, "an app chat")
        XCTAssertFalse(F.personRoom().admitsWorkConsent, "a people chat")

        // Two assistants and no selected working-line sender: nobody is the chat's own.
        let shared = RoomContext(kind: .assistant, ownUserID: F.me, agentUserIDs: [F.agent, F.other])
        XCTAssertFalse(shared.admitsWorkConsentPrompt(from: F.agent))
        let selected = RoomContext(kind: .assistant, ownUserID: F.me, agentUserIDs: [F.agent, F.other],
                                   workingLineSenderID: F.other)
        XCTAssertTrue(selected.admitsWorkConsentPrompt(from: F.other))
        XCTAssertFalse(selected.admitsWorkConsentPrompt(from: F.agent))
    }

    /// Review r1 P1: a consent notice nobody admits, my own echo included,
    /// maps to hidden room state, never an empty bubble; an admitted one
    /// carries its prompt and stays a (folded) notice.
    func testANonAdmittedConsentNoticeMapsToHiddenRoomState() {
        let room = F.assistantRoom()
        let admitted = room.workConsentMapping(prompt, sender: F.agent, isOwn: false)
        XCTAssertEqual(admitted.prompt, prompt)
        XCTAssertFalse(admitted.hidden)

        let selfSent = room.workConsentMapping(prompt, sender: F.me, isOwn: true)
        XCTAssertNil(selfSent.prompt)
        XCTAssertTrue(selfSent.hidden, "my own consent notice drew an empty bubble")
        let ownEchoFromAgentID = room.workConsentMapping(prompt, sender: F.agent, isOwn: true)
        XCTAssertNil(ownEchoFromAgentID.prompt)
        XCTAssertTrue(ownEchoFromAgentID.hidden)
        XCTAssertTrue(room.workConsentMapping(prompt, sender: F.other, isOwn: false).hidden, "a foreign sender")
        var cos = F.assistantRoom()
        cos.isCompanyPrivateCos = true
        XCTAssertTrue(cos.workConsentMapping(prompt, sender: F.agent, isOwn: false).hidden, "the Chief of Staff room")

        let plain = room.workConsentMapping(nil, sender: F.me, isOwn: true)
        XCTAssertNil(plain.prompt)
        XCTAssertFalse(plain.hidden, "an empty notice without the descriptor is left alone")
    }

    func testTheCardIsForTheLatestAdmittedNotice() {
        let older = consentNotice("old", prompt: WorkConsentPrompt(plan: .chatGPT, scope: .all, trigger: .routine))
        let newer = consentNotice("new")
        var own = consentNotice("own", from: F.me)
        own.isOwn = true
        let foreign = consentNotice("foreign", from: F.other)
        var echo = consentNotice("echo")
        echo.eventOrTransactionId = .transaction("txn")
        let items = [F.mine("q"), older, F.text("a", from: F.agent), newer, own, foreign, echo]

        XCTAssertEqual(WorkConsentNotice.latest(items, context: F.assistantRoom()),
                       WorkConsentNotice(eventID: "$new", prompt: prompt))
        XCTAssertEqual(WorkConsentNotice.latest([older, F.text("a", from: F.agent)], context: F.assistantRoom())?
            .eventID, "$old", "a later answer does not retire the notice; the account record does")
        XCTAssertNil(WorkConsentNotice.latest(items, context: F.botRoom()))
        XCTAssertNil(WorkConsentNotice.latest([own, foreign, echo], context: F.assistantRoom()))
        XCTAssertNil(WorkConsentNotice.latest([F.text("a", from: F.agent)], context: F.assistantRoom()))
    }

    // MARK: Never a row, never the roster line

    func testTheNoticeIsNeverARowAndStaysTheReadReceiptTarget() {
        let question = F.mine("q")
        let answer = F.text("a", from: F.agent, replyTo: "$q")
        let notice = consentNotice("n")
        let folded = ChatSubscriptionFallback.fold([question, answer, notice])
        XCTAssertEqual(folded.map(\.id), ["q", "a"])
        XCTAssertNil(folded[1].answeredByFallback, "a consent notice marks no answer")
        XCTAssertEqual(folded[1].foldedNoticeEventID, "$n")
        XCTAssertEqual(ReadPolicy.latestSettledEventID(in: folded), "$n")

        let rows = Projection.rows([question, answer, notice], context: F.assistantRoom(), options: .s1)
        XCTAssertFalse(rows.contains { $0.item.id == "n" }, "the empty notice drew a row")
        XCTAssertFalse(rows.contains { $0.item.kind == .notice && $0.item.body.isEmpty })
    }

    func testTheNoticeIsNotTheLatestAnswerForTheComposerChip() {
        var fallback = F.notice("f", from: F.agent, "", replyTo: "$a")
        fallback.subscriptionFallback = ChatSubscriptionFallback(plan: .claude, reason: .consentOff, servedBy: "m")
        let items = [F.mine("q"), F.text("a", from: F.agent, replyTo: "$q"), fallback, consentNotice("n")]
        XCTAssertEqual(ChatSubscriptionFallback.latestAnswer(items, agent: F.agent)?.why, .consentOff)
    }

    func testTheRosterStepsBackPastAConsentNotice() {
        let answer = RowPreview.LatestEvent(text: "Done", content: .text("Done"), senderID: F.agent, timestamp: 1)
        let notice = RowPreview.LatestEvent(text: "", content: .text(""), senderID: F.agent, isNotice: true,
                                            timestamp: 2)
        let previous = RowPreview.LatestEvent.Candidate(preview: answer, redactedJSON: nil)
        let consent = RowPreview.LatestEvent.Candidate(preview: notice, originalJSON: noticeJSON, backingEventIDs: [])
        XCTAssertTrue(consent.hiddenFromTranscript)
        XCTAssertFalse(consent.isDisplayable)
        XCTAssertEqual(notice.replacingClearedWorkingLine(in: [previous, consent]).content, answer.content)

        let plain = RowPreview.LatestEvent.Candidate(preview: notice, originalJSON: #"{"msgtype":"m.notice","body":""}"#,
                                                     backingEventIDs: [])
        XCTAssertFalse(plain.hiddenFromTranscript, "an empty notice without the descriptor is left alone")
    }

    // MARK: Words

    func testEveryKeyHasAllFiveLocalesWithThePlanWhereItBelongs() {
        let retired = ["GPT", "Luna", "Opus", "Sonnet", "Haiku", "Gemini", "DeepSeek", "Neon", "Sol", "Astra"]
        for locale in WorkConsentPendingCopy.locales {
            let table = WorkConsentPendingCopy.tables[locale] ?? [:]
            for key in WorkConsentPendingCopy.Key.allCases {
                let value = table[key] ?? ""
                XCTAssertFalse(value.isEmpty, "\(locale) \(key)")
                XCTAssertEqual(value.contains("%1$@"), key.takesPlan, "\(locale) \(key)")
                XCTAssertFalse(value.contains("!") || value.contains("！"), "\(locale) \(key)")
                XCTAssertFalse(value.lowercased().contains("please"), "\(locale) \(key)")
                for name in retired {
                    XCTAssertNil(value.range(of: "\\b\(name)\\b", options: .regularExpression), "\(locale) \(key)")
                }
            }
        }
    }

    func testTheCardSaysWhatTheBlueprintSays() {
        let all = WorkConsentPrompt(plan: .chatGPT, scope: .all, trigger: .routine)
        let scheduled = WorkConsentPrompt(plan: .claude, scope: .scheduled, trigger: .routine)
        let paused = WorkConsentPrompt(plan: .antigravity, scope: .planPaused, trigger: .chat)
        func title(_ prompt: WorkConsentPrompt, _ locale: String = "en") -> String {
            WorkConsentPendingCopy.text(WorkConsentPendingCopy.titleKey(prompt), locale: locale,
                                        plan: prompt.plan.productName)
        }
        func body(_ prompt: WorkConsentPrompt) -> String {
            WorkConsentPendingCopy.text(WorkConsentPendingCopy.bodyKey(prompt), locale: "en",
                                        plan: prompt.plan.productName)
        }
        XCTAssertEqual(title(all), "Allow your AI plans?")
        XCTAssertEqual(title(scheduled), "Allow scheduled routines to use your AI plans?")
        XCTAssertEqual(title(paused), "Use Antigravity with your assistants again?")
        XCTAssertEqual(body(all), "A scheduled routine tried to use ChatGPT on your Mac. Allow once so your "
                       + "assistants and routines work automatically across all your Macs.")
        XCTAssertEqual(body(paused), "Your assistant fell back from Antigravity because Mac plan access isn’t "
                       + "enabled yet. Allow once and it will work automatically.")
        XCTAssertEqual(WorkConsentPendingCopy.text(.allowAndContinue, locale: "en"), "Allow & Continue")
        XCTAssertEqual(WorkConsentPendingCopy.text(.allowed, locale: "en"),
                       "Allowed — your assistants can use your AI plans now")
        XCTAssertEqual(WorkConsentPendingCopy.text(.allowFailed, locale: "en"), "Couldn’t reach Atum — try again")
        XCTAssertEqual(WorkConsentPendingCopy.text(.settingsTitle, locale: "en"),
                       "Let assistants use your connected AI plans")
        XCTAssertEqual(WorkConsentPendingCopy.text(.settingsSubtitle, locale: "en"),
                       "Works across all your Macs and scheduled routines.")
        XCTAssertEqual(WorkConsentPendingCopy.text(.settingsReadFailed, locale: "en"),
                       "Couldn’t check AI plan settings")
        // Locales resolve as the app names them; an unknown one reads English.
        XCTAssertEqual(title(paused, "vi"), "Dùng lại Antigravity cho các trợ lý của bạn?")
        XCTAssertEqual(title(all, "zh-Hans"), "允许使用你的 AI 套餐？")
        XCTAssertEqual(title(all, "zh_TW"), "允許使用你的 AI 方案？")
        XCTAssertEqual(title(all, "ja-JP"), WorkConsentPendingCopy.tables["ja"]?[.titleAll])
        XCTAssertEqual(title(all, "fr"), "Allow your AI plans?")
        // A pinned export value is filled the same way.
        XCTAssertEqual(WorkConsentPendingCopy.fill("Use %1$@?", plan: "Claude"), "Use Claude?")
        XCTAssertEqual(WorkConsentPendingCopy.Key.titleAll.exportKey, "src.matrix.work-consent-copy.COPY.titleAll")
    }

    // MARK: The one-tap write

    func testATapWritesOnceAndAFailureStaysActionable() {
        var phase = WorkConsentAllowPhase.idle
        XCTAssertTrue(phase.begin())
        XCTAssertEqual(phase, .saving)
        XCTAssertFalse(phase.begin(), "a double tap sends no second write")
        phase.finish(allowed: false)
        XCTAssertEqual(phase, .failed, "a failure is never shown as success")
        XCTAssertTrue(phase.acceptsTap)
        XCTAssertTrue(phase.begin(), "Try again")
        phase.finish(allowed: true)
        XCTAssertEqual(phase, .allowed)
        XCTAssertFalse(phase.begin(), "the confirmation takes no tap")
        phase.finish(allowed: false)
        XCTAssertEqual(phase, .allowed, "no write is in flight to answer")
        XCTAssertEqual(WorkConsentAllowPhase.confirmationBeat, .milliseconds(1_600))
    }
}
