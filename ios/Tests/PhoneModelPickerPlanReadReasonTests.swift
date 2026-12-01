import AtumChat
import Foundation
import XCTest
@testable import AtumNativeAPI

/// Desktop `model-picker.tsx` `planReadReason` (:458, drawn on each relay pick
/// at :1278): the plans Work reports on a Mac say "Loading models…" while this
/// picker's Work read is pending and "Couldn't reach this assistant's
/// connections…" with no Work read at all. Once it settles (a value, or a
/// failure: desktop `agentPlans` `null`) `relayNote` speaks for a greyed plan
/// (`workRelayPickerView`), and the composer chip warns (`chipWarning`).
@available(macOS 14.0, *)
@MainActor final class PhoneModelPickerPlanReadReasonTests: XCTestCase {
    private struct Offline: Error {}
    private let agent = try! NativeID("7ad4a8b3-58fa-40b9-9f68-d595bbff618e")

    func testTheReasonFollowsTheWorkRead() {
        typealias Projection = PhoneModelPickerProjection
        XCTAssertEqual(Projection.workPlanReadReason(readsWork: false, eligibility: nil), .notReady)
        XCTAssertEqual(Projection.workPlanReadReason(readsWork: false, eligibility: .ready), .notReady)
        XCTAssertEqual(Projection.workPlanReadReason(readsWork: true, eligibility: nil), .loading)
        XCTAssertEqual(Projection.workPlanReadReason(readsWork: true, eligibility: .unavailable), .loading)
        XCTAssertEqual(Projection.workPlanReadReason(readsWork: true, eligibility: .loading), .loading)
        XCTAssertNil(Projection.workPlanReadReason(readsWork: true, eligibility: .failed),
                     "a failed read is settled: the greyed note speaks")
        XCTAssertNil(Projection.workPlanReadReason(readsWork: true, eligibility: .ready))
    }

    func testAnUnreachableEligibilityReadSettlesAsFailed() async {
        let picker = PhoneModelPickerWorkSelection(agentPrincipal: agent, calls: WorkSelectionCalls(
            read: { _, _ in try NativeAPI.decode(WorkModelSelectionSnapshot.self,
                                                 from: Data(#"{"revision":1,"selection":null}"#.utf8)) },
            readEligibility: { _, _ in throw Offline() },
            write: { _, _, _, _ in .conflict }), isCurrent: { true })
        XCTAssertEqual(picker.value?.eligibilityState, .unavailable, "nothing read yet")
        await picker.reload()
        XCTAssertEqual(picker.value?.eligibilityState, .failed)
        XCTAssertNil(PhoneModelPickerProjection.workPlanReadReason(
            readsWork: true, eligibility: picker.value?.eligibilityState))
        // Desktop `agentPlans` `null` → `published: false` → every plan `unavailable`.
        XCTAssertEqual(PhoneModelPickerProjection.workRelayGreyed(state: picker.value),
                       [.codex: .unavailable, .claude: .unavailable, .antigravity: .unavailable])
        XCTAssertTrue(picker.rows.isEmpty, "no stale Work rows stand in for the unreachable read")
    }

    func testAReadEligibilitySettlesAsReady() async {
        let picker = PhoneModelPickerWorkSelection(agentPrincipal: agent, calls: WorkSelectionCalls(
            read: { _, _ in try NativeAPI.decode(WorkModelSelectionSnapshot.self,
                                                 from: Data(#"{"revision":1,"selection":null}"#.utf8)) },
            readEligibility: { _, _ in try NativeAPI.decode(WorkPlanEligibilitySnapshot.self,
                                                            from: Data(#"{"plans":[]}"#.utf8)) },
            write: { _, _, _, _ in .conflict }), isCurrent: { true })
        await picker.reload()
        XCTAssertEqual(picker.value?.eligibilityState, .ready)
        XCTAssertNil(PhoneModelPickerProjection.workPlanReadReason(
            readsWork: true, eligibility: picker.value?.eligibilityState))
    }

    private func picker(eligibility json: String) async -> PhoneModelPickerWorkSelection {
        let picker = PhoneModelPickerWorkSelection(agentPrincipal: agent, calls: WorkSelectionCalls(
            read: { _, _ in try NativeAPI.decode(WorkModelSelectionSnapshot.self,
                                                 from: Data(#"{"revision":1,"selection":null}"#.utf8)) },
            readEligibility: { _, _ in try NativeAPI.decode(WorkPlanEligibilitySnapshot.self, from: Data(json.utf8)) },
            write: { _, _, _, _ in .conflict }), isCurrent: { true })
        await picker.reload()
        return picker
    }

    /// Desktop `workRelayPickerView`: `connect` for a plan the read says to
    /// connect or leaves out, `unavailable` for one it says is unavailable,
    /// nothing for a selectable plan; nothing at all before the read settles.
    func testASettledReadGreysThePlansItCannotOffer() async {
        let read = await picker(eligibility: #"""
            {"plans":[{"plan":"codex","status":"selectable","models":[{"id":"gpt-6.1","displayName":"GPT-6.1"}]},
                      {"plan":"claude","status":"connect","models":[]},
                      {"plan":"antigravity","status":"unavailable","models":[]}]}
            """#)
        XCTAssertEqual(PhoneModelPickerProjection.workRelayGreyed(state: read.value),
                       [.claude: .connect, .antigravity: .unavailable])
        let partial = await picker(eligibility: #"{"plans":[]}"#)
        XCTAssertEqual(PhoneModelPickerProjection.workRelayGreyed(.claude, state: partial.value), .connect)
        let unread = PhoneModelPickerWorkSelection(agentPrincipal: agent, calls: WorkSelectionCalls(
            read: { _, _ in throw Offline() }, readEligibility: { _, _ in throw Offline() },
            write: { _, _, _, _ in .conflict }), isCurrent: { true })
        XCTAssertEqual(PhoneModelPickerProjection.workRelayGreyed(state: unread.value), [:], "nothing settled yet")
        XCTAssertEqual(PhoneModelPickerProjection.workRelayGreyed(state: nil), [:])
    }

    // MARK: The composer chip's warning (desktop `chipWarning`, :2736)

    private func workShown(_ plan: AccountPlan) -> PhoneModelPickerProjection.ChipShown {
        .work(.init(selection: WorkModelSelection(plan: plan, model: "m")!, name: "M"))
    }

    private func fallback(_ plan: ChatSubscriptionFallback.Plan,
                          _ reason: ChatSubscriptionFallback.Reason = .offline) -> ChatSubscriptionFallback {
        ChatSubscriptionFallback(plan: plan, reason: reason, servedBy: "secret-served-alias")
    }

    func testAWorkPlanWarnsWhenTheLatestAnswerFellBackFromIt() {
        typealias Projection = PhoneModelPickerProjection
        let names = ManagedModelNames(cached: [ManagedModelLineup.defaultAlias: "GPT-6 Luna"])
        XCTAssertEqual(Projection.chipWarning(workShown(.codex), greyed: nil, lastFallback: fallback(.chatGPT),
                                              names: names),
                       .relayFallback(.macOff, plan: .codex, model: "GPT-6 Luna"))
        XCTAssertEqual(Projection.chipWarning(workShown(.claude), greyed: nil,
                                              lastFallback: fallback(.claude, .rateLimited), names: names),
                       .relayFallback(.limit, plan: .claude, model: "GPT-6 Luna"))
        // Another plan's fallback, or none (a later answer cleared it), says nothing.
        XCTAssertNil(Projection.chipWarning(workShown(.claude), greyed: nil, lastFallback: fallback(.chatGPT),
                                            names: names))
        XCTAssertNil(Projection.chipWarning(workShown(.codex), greyed: nil, lastFallback: nil, names: names))
        // A greyed plan says that first (desktop `workRelayChip` order).
        XCTAssertEqual(Projection.chipWarning(workShown(.codex), greyed: .connect, lastFallback: fallback(.chatGPT),
                                              names: names),
                       .relayGreyed(.connect, plan: .codex))
    }

    func testTheModelThatAnsweredIsNeverTheServedAliasOrTheRetiredMoniker() {
        typealias Projection = PhoneModelPickerProjection
        for names in [ManagedModelNames(), ManagedModelNames(cached: [ManagedModelLineup.defaultAlias: "Nguyệt Thực"])] {
            guard case let .relayFallback(_, _, model)? = Projection.chipWarning(
                workShown(.codex), greyed: nil, lastFallback: fallback(.chatGPT), names: names) else {
                return XCTFail("no warning")
            }
            XCTAssertEqual(model, "Atum")
            XCTAssertFalse(model.contains("secret-served-alias"))
        }
    }

    func testASavedCloudPlanWarnsAfterItsOwnFallback() {
        typealias Projection = PhoneModelPickerProjection
        let chatGPT = Projection.ChipShown.cloud(.init(name: "GPT-6.1", source: .chatGPTPlan, model: "gpt-6.1"))
        let go = Projection.ChipShown.cloud(.init(name: "GLM 5.2", source: .opencodeGo, model: "glm-5.2"))
        let atum = Projection.ChipShown.cloud(.init(name: "Atum", source: .atum, model: "nhat-thuc"))
        XCTAssertEqual(Projection.chipWarning(chatGPT, greyed: nil, lastFallback: fallback(.chatGPT, .timeout),
                                              names: .init()),
                       .fellBack(.slow, provider: "ChatGPT"))
        XCTAssertEqual(Projection.chipWarning(go, greyed: nil, lastFallback: fallback(.openCodeGo, .rateLimited),
                                              names: .init()),
                       .fellBack(.limit, provider: "OpenCode Go"))
        XCTAssertNil(Projection.chipWarning(go, greyed: nil, lastFallback: fallback(.chatGPT), names: .init()))
        XCTAssertNil(Projection.chipWarning(atum, greyed: nil, lastFallback: fallback(.chatGPT), names: .init()))
        XCTAssertNil(Projection.chipWarning(.remembered("GPT-6.1"), greyed: nil, lastFallback: fallback(.chatGPT),
                                            names: .init()))
        // A plan that cannot answer says that instead (desktop `!chipDown && …`).
        let down = Projection.ChipShown.cloud(.init(name: "GPT-6.1", source: .chatGPTPlan, model: "gpt-6.1",
                                                    planUnavailable: .noMac))
        XCTAssertEqual(Projection.chipWarning(down, greyed: nil, lastFallback: fallback(.chatGPT), names: .init()),
                       .planUnavailable(.noMac))
    }
}
