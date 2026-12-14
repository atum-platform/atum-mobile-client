import AtumChat
import CoreGraphics
import Foundation
import XCTest

/// Sol R1 P1 #5 / #6 / #2: the switcher's dismissal hand-off, the account's
/// saved space and the voice mark's hold target.
final class SpaceShellStateTests: XCTestCase {
    // MARK: Switcher hand-off (P1 #5)

    func testSettingsWaitsForTheSwitchersOnDismiss() {
        var state = SpaceSwitcherSheetState()
        XCTAssertFalse(state.queue(.settings), "closed: Settings presents at once")
        state.present()
        XCTAssertTrue(state.isPresented)
        XCTAssertTrue(state.queue(.settings))
        XCTAssertFalse(state.isPresented, "the switcher starts dismissing")
        XCTAssertTrue(state.isActive, "still animating out: nothing else presents yet")
        XCTAssertEqual(state.didDismiss(), .settings)
        XCTAssertEqual(state.phase, .closed)
        XCTAssertNil(state.didDismiss(), "a second callback opens nothing")
    }

    func testRapidSecondSettingsRequestWhileDismissingIsQueuedNotPresentedEarly() {
        var state = SpaceSwitcherSheetState()
        state.present()
        XCTAssertTrue(state.queue(.settings))
        // A second request while the sheet is still animating out updates the
        // waiting hand-off and still reports "queued".
        XCTAssertTrue(state.queue(.settings))
        XCTAssertTrue(state.isActive)
        XCTAssertEqual(state.didDismiss(), .settings)
        XCTAssertNil(state.didDismiss())
    }

    func testPlainCloseDropsAWaitingHandOff() {
        var state = SpaceSwitcherSheetState()
        state.present()
        XCTAssertTrue(state.queue(.settings))
        state.dismiss()
        XCTAssertNil(state.didDismiss())
        XCTAssertEqual(state.phase, .closed)
    }

    // MARK: Team Space settings hand-off (REQ-SPACE-SWITCHER-ENTITY-UX-01)

    func testCompanySettingsWaitsForTheSwitchersOnDismiss() {
        var state = SpaceSwitcherSheetState()
        state.present()
        let observed = state.generation
        XCTAssertTrue(state.queue(.teamSpaceSettings(companyID: "acme")))
        XCTAssertFalse(state.isPresented, "the switcher starts dismissing")
        XCTAssertTrue(state.isActive, "the company sheet waits for onDismiss")
        XCTAssertEqual(state.didDismiss(observedGeneration: observed), .teamSpaceSettings(companyID: "acme"))
        XCTAssertNil(state.didDismiss(), "a second callback opens nothing")
    }

    func testLatestHandOffWinsBetweenSettingsAndACompany() {
        var state = SpaceSwitcherSheetState()
        state.present()
        XCTAssertTrue(state.queue(.settings))
        XCTAssertTrue(state.queue(.teamSpaceSettings(companyID: "acme")))
        XCTAssertTrue(state.queue(.teamSpaceSettings(companyID: "globex")))
        XCTAssertEqual(state.didDismiss(), .teamSpaceSettings(companyID: "globex"))
    }

    func testCompanySettingsHandOffIsFencedByGenerationAndReset() {
        var state = SpaceSwitcherSheetState()
        state.present()
        let first = state.generation
        XCTAssertTrue(state.queue(.teamSpaceSettings(companyID: "acme")))
        state.present() // reopened before the first sheet finished animating out
        XCTAssertNil(state.didDismiss(observedGeneration: first), "the old sheet's onDismiss is stale")
        XCTAssertTrue(state.isPresented)

        let second = state.generation
        XCTAssertTrue(state.queue(.teamSpaceSettings(companyID: "acme")))
        state.reset() // sign-out while animating out
        XCTAssertNil(state.didDismiss(observedGeneration: second))
        XCTAssertNil(state.didDismiss())
    }

    func testCompanySettingsArmOnlyForTheCompanyStillShown() {
        let handoff = SpaceSwitcherHandoff.teamSpaceSettings(companyID: "acme")
        XCTAssertEqual(handoff.companyID, "acme")
        XCTAssertNil(SpaceSwitcherHandoff.settings.companyID)
        XCTAssertTrue(handoff.armsTeamSpaceSettings(scopeCompanyID: "acme", viewingCompanyChats: true,
                                                   confirmedCompanyIDs: ["acme"]))
        XCTAssertFalse(handoff.armsTeamSpaceSettings(scopeCompanyID: "acme", viewingCompanyChats: true,
                                                    confirmedCompanyIDs: ["globex"]),
                       "membership disappeared before the scope reconciled")
        XCTAssertFalse(handoff.armsTeamSpaceSettings(scopeCompanyID: "globex", viewingCompanyChats: true,
                                                    confirmedCompanyIDs: ["acme", "globex"]),
                       "the scope moved to another company while the switcher closed")
        XCTAssertFalse(handoff.armsTeamSpaceSettings(scopeCompanyID: nil, viewingCompanyChats: true,
                                                    confirmedCompanyIDs: ["acme"]),
                       "back in Personal")
        XCTAssertFalse(handoff.armsTeamSpaceSettings(scopeCompanyID: "acme", viewingCompanyChats: false,
                                                    confirmedCompanyIDs: ["acme"]),
                       "another tab is showing")
        XCTAssertFalse(SpaceSwitcherHandoff.settings.armsTeamSpaceSettings(scopeCompanyID: "acme",
                                                                           viewingCompanyChats: true,
                                                                           confirmedCompanyIDs: ["acme"]))
        XCTAssertFalse(SpaceSwitcherHandoff.teamSpaceSettings(companyID: "")
            .armsTeamSpaceSettings(scopeCompanyID: "", viewingCompanyChats: true, confirmedCompanyIDs: [""]))
    }

    func testResetDuringDismissalMakesTheLateOnDismissInert() {
        var state = SpaceSwitcherSheetState()
        state.present()
        let observed = state.generation
        XCTAssertTrue(state.queue(.settings))
        state.reset() // sign-out / another account while the sheet animates out
        XCTAssertEqual(state.phase, .closed)
        XCTAssertNil(state.didDismiss(observedGeneration: observed))
        XCTAssertNil(state.didDismiss())
        XCTAssertFalse(state.queue(.settings), "the new account presents Settings directly")
    }

    func testRepresentWhileDismissingStartsANewGenerationAndDropsTheOldHandOff() {
        var state = SpaceSwitcherSheetState()
        state.present()
        let first = state.generation
        XCTAssertTrue(state.queue(.settings))
        state.present()
        XCTAssertTrue(state.isPresented)
        XCTAssertNotEqual(state.generation, first)
        // The first sheet's late callback neither closes this one nor opens Settings.
        XCTAssertNil(state.didDismiss(observedGeneration: first))
        XCTAssertTrue(state.isPresented)
    }

    func testStaleObservedGenerationIsIgnored() {
        var state = SpaceSwitcherSheetState()
        state.present()
        state.dismiss(then: .settings)
        XCTAssertNil(state.didDismiss(observedGeneration: state.generation &+ 7))
        XCTAssertEqual(state.didDismiss(observedGeneration: state.generation), .settings)
    }

    // MARK: Saved space (P1 #6)

    private func scratchDefaults() -> UserDefaults {
        let name = "SpaceShellStateTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testSavedSpaceIsKeyedByAnOpaqueHashPerAccount() {
        let defaults = scratchDefaults()
        let memory = SpaceScopeMemory(defaults: defaults)
        let alice = "@alice:atum.example"
        let bob = "@bob:atum.example"
        memory.save(.company(id: "co_1"), accountID: alice)
        XCTAssertEqual(memory.storedValue(accountID: alice), "company:co_1")
        XCTAssertNil(memory.storedValue(accountID: bob), "account B never reads account A's space")
        let key = SpaceScopeMemory.key(accountID: alice)
        XCTAssertTrue(key.hasPrefix(SpaceScopeMemory.keyPrefix))
        XCTAssertFalse(key.contains("alice"))
        XCTAssertFalse(key.contains("atum.example"))
        XCTAssertNotEqual(key, SpaceScopeMemory.key(accountID: bob))
        XCTAssertEqual(key, SpaceScopeMemory.key(accountID: alice), "deterministic")
        memory.save(.personal, accountID: "")
        XCTAssertNil(memory.storedValue(accountID: ""))
    }

    func testRestoreDecisionFailsClosedForUnconfirmedOrMalformedValues() {
        let confirmed: Set<String> = ["co_1"]
        XCTAssertEqual(SpaceScopeMemory.restore(storedValue: nil, confirmedCompanyIDs: confirmed), .none)
        XCTAssertEqual(SpaceScopeMemory.restore(storedValue: "personal", confirmedCompanyIDs: confirmed), .none)
        XCTAssertEqual(SpaceScopeMemory.restore(storedValue: "company:co_1", confirmedCompanyIDs: confirmed),
                       .company(.company(id: "co_1")))
        XCTAssertEqual(SpaceScopeMemory.restore(storedValue: "company:co_2", confirmedCompanyIDs: confirmed),
                       .failClosed)
        XCTAssertEqual(SpaceScopeMemory.restore(storedValue: "company:co_2", confirmedCompanyIDs: confirmed,
                                                loadingCompanyIDs: ["co_2"]), .wait)
        for malformed in ["", "company:", "company: co_1", "Personal", "garbage"] {
            XCTAssertEqual(SpaceScopeMemory.restore(storedValue: malformed, confirmedCompanyIDs: confirmed),
                           .failClosed, malformed)
        }
    }

    // MARK: Voice mark hold target (P1 #2)

    private func frames(_ xs: [CGFloat]) -> [CGRect] {
        xs.map { CGRect(x: $0, y: 0, width: 60, height: 50) }
    }

    func testHeroFrameFollowsTheBarsOrderAndMirrorsInRightToLeft() {
        // Measured out of order (view hierarchy order is not visual order).
        let measured = frames([200, 0, 300, 100])
        XCTAssertEqual(VoiceMarkHoldTarget.heroFrame(itemFrames: measured, heroIndex: 3, slotCount: 4,
                                                     rightToLeft: false)?.minX, 300)
        XCTAssertEqual(VoiceMarkHoldTarget.heroFrame(itemFrames: measured, heroIndex: 1, slotCount: 4,
                                                     rightToLeft: false)?.minX, 100)
        XCTAssertEqual(VoiceMarkHoldTarget.heroFrame(itemFrames: measured, heroIndex: 3, slotCount: 4,
                                                     rightToLeft: true)?.minX, 0)
    }

    func testHeroFrameIsNilWhenMeasurementDoesNotMatchTheSlots() {
        XCTAssertNil(VoiceMarkHoldTarget.heroFrame(itemFrames: frames([0, 100, 200]), heroIndex: 2, slotCount: 4,
                                                   rightToLeft: false))
        XCTAssertNil(VoiceMarkHoldTarget.heroFrame(itemFrames: frames([0, 100]), heroIndex: nil, slotCount: 2,
                                                   rightToLeft: false))
        XCTAssertNil(VoiceMarkHoldTarget.heroFrame(itemFrames: frames([0, 100]), heroIndex: 5, slotCount: 2,
                                                   rightToLeft: false))
        XCTAssertNil(VoiceMarkHoldTarget.heroFrame(itemFrames: [], heroIndex: 0, slotCount: 0, rightToLeft: false))
    }

    func testDetachedTrailingFrameCoversOnlyTheProminentStripInLTRAndRTL() {
        let container = CGRect(x: 0, y: 0, width: 393, height: 852)
        let ltrBar = CGRect(x: 16, y: 760, width: 295, height: 62)
        XCTAssertEqual(
            VoiceMarkHoldTarget.detachedTrailingFrame(containerBounds: container, barFrame: ltrBar, rightToLeft: false),
            CGRect(x: 311, y: 760, width: 82, height: 62)
        )
        let rtlBar = CGRect(x: 82, y: 760, width: 295, height: 62)
        XCTAssertEqual(
            VoiceMarkHoldTarget.detachedTrailingFrame(containerBounds: container, barFrame: rtlBar, rightToLeft: true),
            CGRect(x: 0, y: 760, width: 82, height: 62)
        )
        let fullBar = CGRect(x: 0, y: 760, width: 393, height: 62)
        XCTAssertNil(
            VoiceMarkHoldTarget.detachedTrailingFrame(containerBounds: container, barFrame: fullBar, rightToLeft: false)
        )
    }
}
