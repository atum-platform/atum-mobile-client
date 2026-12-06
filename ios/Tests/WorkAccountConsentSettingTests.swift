import AtumChat
import Foundation
import XCTest
@testable import AtumNativeAPI

/// REQ-WORK-CONSENT-UX-01 Slice 3B: when a consent card is already answered by
/// the account record, and the Settings master switch's state matrix (§4.1):
/// no false Off while loading, a failure never collapses into Off, only a
/// receipt moves the switch, and no switch with no plan and consent off.
final class WorkAccountConsentSettingTests: XCTestCase {
    private typealias Record = WorkAccountConsentRecord

    private let on = Record(state: .on, alsoWhenScheduled: true, revision: 3, grantedAt: 1_800_000_000)
    private let off = Record(state: .off, alsoWhenScheduled: false, revision: 4, revokedAt: 1_800_000_100)
    private let never = Record(state: .off, alsoWhenScheduled: false, revision: 0)

    // MARK: The record and the card

    func testTheRecordIsConstructibleInTheApp() {
        let paused = Record(state: .on, alsoWhenScheduled: false, revision: 2, grantedAt: 1, pausedPlans: [.claude])
        XCTAssertEqual(paused.pausedPlans, [.claude])
        XCTAssertNil(paused.revokedAt)
        XCTAssertTrue(paused.allows(.chatGPT))
        XCTAssertFalse(paused.allows(.claude), "a paused plan")
        XCTAssertFalse(off.allows(.chatGPT))
    }

    func testAPromptIsSatisfiedOnlyWhenWhatItAskedForHolds() {
        let interactiveOnly = Record(state: .on, alsoWhenScheduled: false, revision: 2, grantedAt: 1)
        let pausedClaude = Record(state: .on, alsoWhenScheduled: true, revision: 2, grantedAt: 1,
                                  pausedPlans: [.claude])
        let chatAll = WorkConsentPrompt(plan: .claude, scope: .all, trigger: .chat)
        let routineAll = WorkConsentPrompt(plan: .claude, scope: .all, trigger: .routine)
        let scheduled = WorkConsentPrompt(plan: .claude, scope: .scheduled, trigger: .chat)
        let paused = WorkConsentPrompt(plan: .claude, scope: .planPaused, trigger: .chat)

        for prompt in [chatAll, routineAll, scheduled, paused] {
            XCTAssertTrue(on.satisfies(prompt), "\(prompt)")
            XCTAssertFalse(off.satisfies(prompt), "\(prompt)")
            XCTAssertFalse(pausedClaude.satisfies(prompt), "the plan is still paused: \(prompt)")
        }
        XCTAssertTrue(interactiveOnly.satisfies(chatAll))
        XCTAssertFalse(interactiveOnly.satisfies(routineAll), "a routine needs scheduled use")
        XCTAssertFalse(interactiveOnly.satisfies(scheduled))
        XCTAssertTrue(interactiveOnly.satisfies(paused))
        XCTAssertTrue(pausedClaude.satisfies(WorkConsentPrompt(plan: .chatGPT, scope: .all, trigger: .routine)))
    }

    /// Review r1 P1: a record cached earlier (consent on, then revoked on
    /// another device) never hides a brand-new notice; the server is asked.
    @MainActor
    func testTheCardAlwaysAsksTheServerEvenWhenTheCachedRecordWasSatisfied() async {
        let prompt = WorkConsentPrompt(plan: .claude, scope: .all, trigger: .chat)
        let cached = on
        XCTAssertTrue(cached.satisfies(prompt), "the stale cache would have hidden the card")
        var reads = 0
        let fresh = await WorkConsentCardCheck.run(eventID: "$new", prompt: prompt, isResolved: { _ in false },
                                                   read: { reads += 1; return self.off })
        XCTAssertEqual(fresh, .show)
        XCTAssertEqual(reads, 1, "the server was asked once")

        let failed = await WorkConsentCardCheck.run(eventID: "$new", prompt: prompt, isResolved: { _ in false },
                                                    read: { reads += 1; return nil })
        XCTAssertEqual(failed, .show, "a failed read still shows the card")
        let satisfied = await WorkConsentCardCheck.run(eventID: "$new", prompt: prompt, isResolved: { _ in false },
                                                       read: { reads += 1; return self.on })
        XCTAssertEqual(satisfied, .satisfied)
        XCTAssertEqual(reads, 3)

        let handled = await WorkConsentCardCheck.run(eventID: "$done", prompt: prompt,
                                                     isResolved: { $0 == "$done" },
                                                     read: { reads += 1; return self.off })
        XCTAssertEqual(handled, .handled)
        XCTAssertEqual(reads, 3, "a notice handled this session asks nothing")
    }

    func testRegistryPlansMapToConsentPlans() {
        XCTAssertEqual(AccountPlan.codex.consentPlan, .chatGPT)
        XCTAssertEqual(AccountPlan.claude.consentPlan, .claude)
        XCTAssertEqual(AccountPlan.antigravity.consentPlan, .antigravity)
    }

    // MARK: The master switch

    func testLoadingShowsNoValueAndAFailedFirstReadIsNotOff() {
        var setting = WorkAccountConsentSetting()
        XCTAssertNil(setting.isOn, "no false Off before the first answer")
        XCTAssertFalse(setting.acceptsToggle)
        setting.beginRead(order: 1)
        XCTAssertNil(setting.isOn)
        setting.finishRead(nil, order: 1)
        XCTAssertNil(setting.isOn, "an error never collapses into Off")
        XCTAssertEqual(setting.failure, .read)
        XCTAssertFalse(setting.acceptsToggle)
        XCTAssertFalse(setting.beginWrite(on: true, order: 2), "nothing to change from yet")

        setting.beginRead(order: 3)
        setting.finishRead(on, order: 3)
        XCTAssertEqual(setting.isOn, true)
        XCTAssertNil(setting.failure)
        XCTAssertTrue(setting.acceptsToggle)
    }

    func testAFailedReadKeepsTheLastRecord() {
        var setting = WorkAccountConsentSetting(record: on)
        setting.beginRead(order: 1)
        XCTAssertEqual(setting.isOn, true, "the last record stays while reading")
        XCTAssertFalse(setting.acceptsToggle)
        setting.finishRead(nil, order: 1)
        XCTAssertEqual(setting.isOn, true)
        XCTAssertEqual(setting.failure, .read)
        XCTAssertTrue(setting.acceptsToggle)
    }

    func testOnlyAReceiptMovesTheSwitchAndAFailedWriteKeepsTheRecord() {
        var setting = WorkAccountConsentSetting(record: on)
        XCTAssertTrue(setting.beginWrite(on: false, order: 1))
        XCTAssertEqual(setting.isOn, false, "the tapped position shows while saving")
        XCTAssertFalse(setting.acceptsToggle)
        XCTAssertFalse(setting.beginWrite(on: true, order: 2), "one write at a time")
        setting.finishWrite(nil, order: 1)
        XCTAssertEqual(setting.isOn, true, "a failed revoke leaves consent on")
        XCTAssertEqual(setting.failure, .write)
        XCTAssertEqual(setting.record, on)

        XCTAssertTrue(setting.beginWrite(on: false, order: 3))
        XCTAssertNil(setting.failure)
        setting.finishWrite(off, order: 3)
        XCTAssertEqual(setting.isOn, false)
        XCTAssertEqual(setting.record, off)

        XCTAssertTrue(setting.beginWrite(on: true, order: 4))
        setting.finishWrite(on, order: 4)
        XCTAssertEqual(setting.isOn, true)
    }

    func testStaleAnswersAreDropped() {
        var setting = WorkAccountConsentSetting(record: off)
        setting.beginRead(order: 1)
        setting.beginRead(order: 2)
        setting.finishRead(on, order: 1)
        XCTAssertEqual(setting.record, off, "an older read")
        XCTAssertTrue(setting.isReading)
        setting.finishRead(off, order: 2)
        XCTAssertFalse(setting.isReading)

        // A read answering during a write never overrides it.
        XCTAssertTrue(setting.beginWrite(on: true, order: 3))
        setting.beginRead(order: 4)
        setting.finishRead(off, order: 4)
        XCTAssertEqual(setting.isOn, true)
        setting.finishWrite(on, order: 99)
        XCTAssertNotNil(setting.writing, "another write's receipt")
        setting.finishWrite(on, order: 3)
        XCTAssertEqual(setting.record, on)
    }

    /// Review r1 P2: a cancelled read or write never leaves the switch locked.
    func testACancelledReadOrWriteUnlocksTheSwitch() {
        var setting = WorkAccountConsentSetting(record: on)
        setting.beginRead(order: 1)
        XCTAssertFalse(setting.acceptsToggle)
        setting.cancelRead(order: 0)
        XCTAssertTrue(setting.isReading, "another read's cancellation")
        setting.cancelRead(order: 1)
        XCTAssertFalse(setting.isReading)
        XCTAssertTrue(setting.acceptsToggle)
        XCTAssertEqual(setting.record, on)
        XCTAssertNil(setting.failure)

        XCTAssertTrue(setting.beginWrite(on: false, order: 2))
        setting.cancelWrite(order: 99)
        XCTAssertNotNil(setting.writing, "another write's cancellation")
        setting.cancelWrite(order: 2)
        XCTAssertNil(setting.writing)
        XCTAssertEqual(setting.isOn, true, "the record it last knew")
        XCTAssertTrue(setting.acceptsToggle)
        setting.finishWrite(off, order: 2)
        XCTAssertEqual(setting.record, on, "a cancelled write's late receipt is dropped")
    }

    func testTheSwitchNeverAsksWithNoPlanAndConsentOff() {
        XCTAssertFalse(WorkAccountConsentSetting().showsSwitch(hasReadyPlan: false))
        XCTAssertFalse(WorkAccountConsentSetting(record: never).showsSwitch(hasReadyPlan: false))
        XCTAssertTrue(WorkAccountConsentSetting().showsSwitch(hasReadyPlan: true), "loading with a plan ready")
        XCTAssertTrue(WorkAccountConsentSetting(record: never).showsSwitch(hasReadyPlan: true))
        XCTAssertTrue(WorkAccountConsentSetting(record: on).showsSwitch(hasReadyPlan: false))
        XCTAssertTrue(WorkAccountConsentSetting(record: Record(state: .off, alsoWhenScheduled: false, revision: 5,
                                                              grantedAt: 1, revokedAt: 2))
            .showsSwitch(hasReadyPlan: false), "consent was granted before")
    }

    func testAPlanPausedWhileTheSwitchIsOnOffersResume() {
        let paused = Record(state: .on, alsoWhenScheduled: true, revision: 6, grantedAt: 1, pausedPlans: [.antigravity])
        let setting = WorkAccountConsentSetting(record: paused)
        XCTAssertTrue(setting.isPaused(.antigravity))
        XCTAssertFalse(setting.isPaused(.claude))
        XCTAssertFalse(WorkAccountConsentSetting(record: off).isPaused(.antigravity))
        XCTAssertFalse(WorkAccountConsentSetting().isPaused(.antigravity))
    }
}
